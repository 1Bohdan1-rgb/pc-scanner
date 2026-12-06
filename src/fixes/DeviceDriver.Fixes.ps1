<#
    ALLOWLIST - a driver for the device with an error (1.2, item 2; category 'drivers').
    Texts: src\lang\*.json under fixes.installDeviceDriver.

    Only on a device card with a Device Manager error (drvProblem / drvProblemMore): a device that works is never
    touched by it ("Driver updates" keeps its own opt-in buttons for those). What may be installed:
      - only a driver the official Windows Update offers (the Drivers step, DriverStep.ps1) - signed by Microsoft;
      - only one Windows Update matched to one of the device's OWN Hardware IDs (exact); a generic driver (a
        Compatible ID match) is only told on the card, never installed from here;
      - exactly ONE driver per device: the newest is preselected, the others are alternatives;
      - a display adapter (graphics) only when it really fails - code 43 (Windows stopped it) or 28 (no driver) -
        never because a newer version exists, and never a generic driver.
    Explicit confirmation (one choice; a display adapter: its warnings, the way back and a box to tick), a restore
    point first (required), then the driver updates and the device cards are read again and the report says honestly
    whether the device works now. The decisions (first block) are pure (tests\DeviceDriver.Tests.ps1).
#>

# A display adapter changes only on these error codes: 43 = Windows stopped it (it reported problems), 28 = no driver.
$script:DisplayDriverInstallCodes = @(43, 28)

# A display adapter (graphics): the device's own class, or a driver of the Display class offered for it.
function Test-DisplayDriverTarget {
    param([string]$DeviceClass, [object[]]$Offers)
    if ($DeviceClass -eq 'Display') { return $true }
    [bool]@($Offers | Where-Object { $_ -and [string]$_.Class -eq 'Display' }).Count
}

# The device card a press is for: its id, error code and whether it is a display adapter (from the card's own
# arguments - no device is read here). $null for any other card.
function Get-DeviceDriverCardTarget {
    param($Result)
    if (-not $Result -or $Result.CheckId -ne 'drivers' -or $Result.TextKey -notin 'drvProblem', 'drvProblemMore') { return $null }
    $textArgs = $Result.TextArgs
    $code = 0
    if ($textArgs -and $null -ne $textArgs.code) { [void][int]::TryParse([string]$textArgs.code, [ref]$code) }
    $class = if ($textArgs) { [string]$textArgs.class } else { '' }
    [pscustomobject]@{ CardId = [string]$Result.Id; Code = $code; IsDisplay = [bool]($class -in '@drv.class.Display', 'Display') }
}

<#
    What can be installed on one device with an error. Pure. -Facts: the finished Drivers step of this scan.
    $null (nothing to install, no button) when:
      - there are no facts, Windows Update could not be asked, or the devices could not be read;
      - the device has no error (0), is disabled by the user (22) or is not connected (45);
      - no offer matches one of its own Hardware IDs (a generic driver alone is only said on the card);
      - it is a display adapter and its error is not 43 / 28.
    Else: Selected (the newest exact offer; $null when which is newest cannot be told - the person chooses), Offers
    (the exact ones only, newest first) and IsDisplay (the dialog's extra warning).
#>
function Get-DeviceDriverInstallOffers {
    param([string]$CardId, [int]$Code, [bool]$IsDisplay, $Facts)
    if (-not $CardId -or -not $Facts -or $Facts.Error) { return $null }
    if ($Facts.PSObject.Properties['DevicesError'] -and $Facts.DevicesError) { return $null }
    if ($Code -in 0, 22, 45) { return $null }
    $tied = @(Get-DeviceDriverOffers -CardId $CardId -Facts $Facts)
    $exact = @($tied | Where-Object { $_.Match -eq 'exact' })
    if (-not $exact.Count) { return $null }
    $display = Test-DisplayDriverTarget -DeviceClass $(if ($IsDisplay) { 'Display' } else { '' }) -Offers $tied
    if ($display -and $script:DisplayDriverInstallCodes -notcontains $Code) { return $null }
    $choice = Select-DeviceDriverOffer -Offers $exact
    [pscustomobject]@{ Selected = $choice.Selected; Offers = @($choice.Offers); IsDisplay = [bool]$display }
}

# The ONE install step: only when exactly one offer was chosen and it is one of this device's installable offers,
# whatever the dialog hands over. The step gets the update id and the card id only - never a hardware ID.
function Get-DeviceDriverSteps {
    param([string[]]$Chosen, [string]$CardId, $Install, [int]$StepTimeoutMs = $script:DriverInstallLimits.StepTimeoutMs)
    if (-not $CardId -or -not $Install) { return }
    $picked = @($Chosen | Where-Object { $_ } | Select-Object -Unique)
    if ($picked.Count -ne 1) { return }
    $known = @($Install.Offers | Where-Object { $_ -and $_.Id } | ForEach-Object { [string]$_.Id })
    if ($known -notcontains $picked[0]) { return }
    @{ Item = [string]$picked[0]; Action = 'Install-DeviceDriver'; Arguments = @{ UpdateId = [string]$picked[0]; CardId = $CardId }; TimeoutMs = $StepTimeoutMs }
}

<#
    The honest report after the re-check of the device cards (and of the driver updates, -AlsoRecheck). Installed =
    Windows Update said so; nothing else counts. The device's card, from the re-check, says whether it helped:
      fixed       installed, and the device no longer reports an error (its card is gone)
      restart     installed, Windows asks for a restart: whether it helped shows after it (never done by PC Scanner)
      still       installed, but the device still reports an error (its code now); the step could not take it back
      rolledBack  installed, the device still reported an error, and the step took the driver back at once (Fix.Run.ps1)
      unverified  installed, but the device cards could not be read again
      nothing     not installed, and why (the step's own words: none of them carries a hardware ID)
      unknown     the step broke off where Windows may still have installed it: never "nothing was changed"
    Notes: the way back (restore point / Roll Back Driver) whenever something may have been installed; what next when
    it did not help; "nothing was changed" when nothing was installed.
#>
function Get-DeviceDriverInstallSummary {
    param([Parameter(Mandatory)]$Context, [object[]]$Results)
    $step = @($Context.Run.Steps | Where-Object { $_ -and $_.Item })[0]
    $data = if ($step -and $step.Data) { $step.Data } else { @{} }
    $chosen = [string]@($Context.Chosen | Where-Object { $_ })[0]
    $names = if ($Context.DriverNames) { $Context.DriverNames } else { @{} }
    $name = if ($chosen -and $names.ContainsKey($chosen)) { $names[$chosen] } elseif ($data['Title']) { [string]$data['Title'] } else { $chosen }
    $installed = [bool]($step -and -not $step.Error -and -not $step.TimedOut -and -not $step.Skipped -and $data['Installed'] -eq $true)
    $card = @($Results | Where-Object { $_ -and $_.Id -eq $Context.ResultId })[0]
    $unread = [bool]@($Results | Where-Object { $_ -and $_.Severity -eq 'Unknown' }).Count -or -not @($Results).Count
    $key = if ($installed) {
        if ($data['RebootRequired'] -eq $true) { 'restart' }
        elseif ($data['RolledBack'] -eq $true) { 'rolledBack' }
        elseif ($card -and $card.TextKey -in 'drvProblem', 'drvProblemMore') { 'still' }
        elseif ($unread) { 'unverified' }
        else { 'fixed' }
    }
    elseif (Test-DriverStepEndUnknown -Step $step) { 'unknown' }
    else { 'nothing' }
    $reason = if ($step -and $step.Error) { ConvertTo-OneLine -Text ([string]$step.Error) -Max 300 } elseif ($Context.RunError) { ConvertTo-OneLine -Text ([string]$Context.RunError) -Max 300 } else { '@fixes.installDeviceDriver.noReason' }
    $notes = @()
    if ($key -eq 'nothing') { $notes += 'fixes.installDeviceDriver.nothingChanged' }
    if ($key -in 'still', 'rolledBack') { $notes += 'fixes.installDeviceDriver.stillNext' }
    if ($key -eq 'still' -and $data['Verified'] -eq 'still') { $notes += 'fixes.installDeviceDriver.rollbackFailed' }
    if ($key -notin 'nothing', 'rolledBack') { $notes += $(if ($Context.DeviceDisplay) { 'fixes.installDeviceDriver.display.rescue' } else { 'fixes.installDeviceDriver.rollback' }) }
    $codeNow = if ($card -and $card.TextArgs) { $card.TextArgs.code } else { $null }
    @{
        Key       = "fixes.installDeviceDriver.result.$key"
        Notes     = $notes
        Arguments = @{ name = $name; code = $(if ($null -ne $codeNow) { [string]$codeNow } else { '' }); reason = $reason }
        Restart   = [bool]($installed -and $data['RebootRequired'] -eq $true)
        Log       = 'installed: {0}; device after: {1}; restart asked: {2}' -f $(if ($installed) { $chosen } elseif ($key -eq 'unknown') { 'not known' } else { 'none' }),
            $(switch ($key) { 'fixed' { 'no error' } 'still' { "error code $codeNow" } 'rolledBack' { 'still an error: the driver was taken back' } 'restart' { 'after the restart' } default { 'not checked' } }),
            $(if ($data['RebootRequired'] -eq $true) { 'yes (not restarted by PC Scanner)' } else { 'no' })
    }
}

# ============================================================================
#  From what is on screen now (UI thread)
# ============================================================================
# What can be installed on the device of this card: only for a scan of THIS PC on screen (not another PC's, not the
# demo), and only from a finished Drivers step of this scan. $null = no button.
function Get-CurrentDeviceDriverInstall {
    param($Result)
    $target = Get-DeviceDriverCardTarget -Result $Result
    if (-not $target) { return $null }
    if (-not $script:LastScan -or $script:DemoMode -or -not (Test-ScanIsThisPc)) { return $null }
    if (-not $script:DriverStep -or [string]$script:DriverStep.State -ne 'done') { return $null }
    $facts = if ($script:CheckFacts) { $script:CheckFacts[$script:DriverStepCheckId] } else { $null }
    Get-DeviceDriverInstallOffers -CardId $target.CardId -Code $target.Code -IsDisplay $target.IsDisplay -Facts $facts
}

<#
    The confirmation's ONE choice (-DynamicChoice): every exact offer for this device, the newest preselected (none
    when that is not known). Its own message names the device and its error. A display adapter: the warnings and the
    way back come first, and "I have read how to get back" must be ticked. The names are kept in the context for the
    report (the re-check no longer lists what was installed).
#>
function Get-DeviceDriverChoice {
    param($Context)
    $result = if ($script:LastScan -and $Context) { @($script:LastScan.Results | Where-Object { $_ -and $_.Id -eq $Context.ResultId })[0] } else { $null }
    $install = Get-CurrentDeviceDriverInstall -Result $result
    if (-not $install -or -not @($install.Offers).Count) { return $null }
    $options = [ordered]@{}
    $names = @{}
    foreach ($offer in @($install.Offers)) {
        $name = Get-DriverUpdateName -Update $offer
        $names[[string]$offer.Id] = $name
        $options[[string]$offer.Id] = Get-Text -Key 'fixes.installDeviceDriver.option' -Arguments @{ name = $name; version = (Format-DriverVersionText -Version $offer.Version -Date $offer.Date) }
    }
    if ($Context -is [Collections.IDictionary]) {
        $Context.DeviceDriverInstall = $install
        $Context.DriverNames = $names
        $Context.DeviceDisplay = [bool]$install.IsDisplay
    }
    $choice = @{
        Caption  = Get-Text -Key 'fixes.installDeviceDriver.caption'
        Options  = $options
        Selected = $(if ($install.Selected) { [string]$install.Selected } else { $null })
        Message  = Get-Text -Key 'fixes.installDeviceDriver.message' -Arguments @{ device = [string]$result.TextArgs.name; code = [string]$result.TextArgs.code }
    }
    if ($install.IsDisplay) {
        $warn = [string][char]0x26A0 + ' '
        $choice.Notes = @(($warn + (Get-Text -Key 'fixes.installDeviceDriver.display.warning')), ($warn + (Get-Text -Key 'fixes.installDeviceDriver.display.rescue')),
            (Get-Text -Key 'fixes.installDeviceDriver.display.ddu'))
        $choice.Acknowledge = Get-Text -Key 'fixes.installDeviceDriver.display.acknowledge'
    }
    $choice
}

# ============================================================================
#  The fix
# ============================================================================
# Kind Fix, pro, Administrator, a restore point made in this session is a MUST; never in "Fix all safe issues"
# (a choice, medium risk, and on BatchNeverFixes) and never in the Quick tools strip (pro). After it: the driver updates
# are asked again (-AlsoRecheck: the installed one leaves the list), then the device cards say whether it helped.
New-FixDefinition -Id 'installDeviceDriver' -Tier 'pro' -Reversal noUndo -CheckId 'drivers' -Risk medium -NeedsAdmin -RequiresRestorePoint -AnySeverity `
    -ExpectedMs 180000 -TimeoutMs $script:DriverInstallLimits.StepTimeoutMs -RecheckDelayMs 3000 -NoteKey 'fixes.installDeviceDriver.note' -Steps @() `
    -OfferedFor @('drvProblem', 'drvProblemMore') `
    -OfferedWhen { param($Result) $null -ne (Get-CurrentDeviceDriverInstall -Result $Result) } `
    -AvailableWhen { [bool]($script:DriverStep -and [string]$script:DriverStep.State -eq 'done') } `
    -PreCheck { Get-DriverInstallPrecheckProblems -IsAdmin (Test-IsAdmin) -InternetOk (Test-InternetQuick) -RestoreAvailable (Test-SystemRestoreAvailable) } `
    -DynamicChoice { param($Context) Get-DeviceDriverChoice -Context $Context } `
    -StepsForItems { param($Chosen, $Context) Get-DeviceDriverSteps -Chosen $Chosen -CardId ([string]$Context.ResultId) -Install $Context.DeviceDriverInstall } `
    -Summarize { param($Context, $Results) Get-DeviceDriverInstallSummary -Context $Context -Results $Results } `
    -AlsoRecheck @('driverupdates')
