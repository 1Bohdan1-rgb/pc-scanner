<#
    ALLOWLIST - Driver updates (category 'driverupdates'). Texts: src\lang\*.json under fixes.<Id> and drvUpd.install.*;
    the button, confirmation, report notes and the restart warning can be set in thresholds.json "driverUpdateTexts".
    Opt-in only: never in "Fix all safe issues" (no -BatchSafe, a choice fix) and never in the Quick tools strip (pro).

      installDriverUpdate      on a "Driver update available" card: that one update, ticked
      installAllDriverUpdates  on the same cards and on "More driver updates": every offered update, ticked; the person
                               can untick any of them in the confirmation, which lists exactly what will be installed

    Never a graphics driver (class Display): a newer version alone is no reason to change it, and a wrong one can leave
    the screen black. A display adapter that really fails (code 43 / 28) gets one from its own device card
    (installDeviceDriver, DeviceDriver.Fixes.ps1) - not from here: not offered on its card, not listed, never a step.
    Only updates the last scan got from the official Windows Update (DriverUpdates.Collect.ps1) can be chosen, whatever
    the dialog hands over, and the install step asks Windows Update again right before it (Install-SafeDriverUpdate in
    Fix.Run.ps1): one step per update, so "Close anyway" stops before the next one and never in the middle of a list.
    A restore point made in this session is a MUST (-RequiresRestorePoint): not created = nothing is installed.
    Pre-checks: Administrator, System Restore available, internet. PC Scanner never restarts the PC: a restart that
    Windows Update asks for is reported. After the re-check the report says honestly what was installed and what is
    still in the list; nothing installed = "nothing was changed".
#>

$script:DriverInstallLimits = @{ StepTimeoutMs = [int](Get-Threshold 'driverUpdates.installTimeoutMs') }

# ============================================================================
#  Decisions (pure)
# ============================================================================
# The updates the last scan of THIS PC got from Windows Update (nothing when it could not ask).
function Get-LastDriverUpdates {
    $facts = if ($script:CheckFacts) { $script:CheckFacts['driverupdates'] } else { $null }
    if (-not $facts -or $facts.Error) { return @() }
    @($facts.Updates | Where-Object { $_ -and $_.Id })
}

# A graphics driver: never installed from "Driver updates" (see the header).
function Test-DisplayDriverUpdate {
    param($Update)
    [bool]($Update -and [string]$Update.Class -eq 'Display')
}

# What "Driver updates" may install: the offered updates without the graphics drivers.
function Get-InstallableDriverUpdates {
    @(Get-LastDriverUpdates | Where-Object { -not (Test-DisplayDriverUpdate -Update $_) })
}

# Missing conditions as text keys (empty = can start).
function Get-DriverInstallPrecheckProblems {
    param([bool]$IsAdmin, [bool]$InternetOk, [bool]$RestoreAvailable)
    $problems = @()
    if (-not $IsAdmin) { $problems += 'fix.precheck.admin' }
    if (-not $RestoreAvailable) { $problems += 'fixes.installDriverUpdate.precheck.restore' }
    if (-not $InternetOk) { $problems += 'fixes.installDriverUpdate.precheck.internet' }
    $problems
}

# The line of one update in the confirmation: device, installed -> offered.
function Get-DriverUpdateChoiceText {
    param([Parameter(Mandatory)]$Update)
    Get-Text -Key 'fixes.installDriverUpdate.item' -Arguments @{
        name    = Get-DriverUpdateName -Update $Update
        current = $(if ($Update.Current) { Format-DriverVersionText -Version $Update.Current.Version -Date $Update.Current.Date } else { '@drvUpd.unknown' })
        offered = Format-DriverVersionText -Version $Update.Version -Date $Update.Date
    }
}

<#
    The devices with an error the offered updates are for (ForDevices, from the Drivers step): per device card, its
    offers in order (exact before generic, newest first) and the ONE preselected (Select-DeviceDriverOffer; $null when
    which is newest cannot be told). Pure. Only ONE driver is ever installed on a device.
#>
function Get-DriverUpdateDeviceGroups {
    param([object[]]$Updates)
    $groups = @{}
    $withIds = @($Updates | Where-Object { $_ -and $_.Id })
    $facts = [pscustomobject]@{ Updates = $withIds }
    $cards = @($withIds | Where-Object { $_.PSObject.Properties['ForDevices'] } | ForEach-Object { @($_.ForDevices | Where-Object { $_ -and $_.CardId } | ForEach-Object { [string]$_.CardId }) } | Select-Object -Unique)
    foreach ($card in $cards) {
        $choice = Select-DeviceDriverOffer -Offers @(Get-DeviceDriverOffers -CardId $card -Facts $facts)
        $groups[$card] = [pscustomobject]@{ Selected = $choice.Selected; Order = @($choice.Offers | ForEach-Object { [string]$_.Id }) }
    }
    $groups
}

# The device cards with an error on screen: card id -> the device's name (for "for <device>" in the list).
function Get-ErrorDeviceNames {
    $names = @{}
    if ($script:LastScan) {
        foreach ($result in @($script:LastScan.Results | Where-Object { $_ -and $_.CheckId -eq 'drivers' -and $_.TextKey -in 'drvProblem', 'drvProblemMore' })) {
            $names[[string]$result.Id] = [string]$result.TextArgs.name
        }
    }
    $names
}

<#
    What the confirmation lists. -All: every offered update, ticked - except for a device with an error that more than
    one is offered for: only its preselected one is ticked ("for <device>"), the others are listed unticked as
    alternatives (only one driver per device; when which is newest cannot be told, none is ticked). Otherwise only the
    update of the card the button was pressed on (-ResultId), ticked. The names are kept in -Context (DriverNames) for
    the report: after the install the re-check no longer lists what was installed.
#>
function Get-DriverUpdateChoices {
    param([object[]]$Updates, $Context, [switch]$All, [hashtable]$DeviceNames = $(Get-ErrorDeviceNames))
    $resultId = if ($Context) { [string]$Context.ResultId } else { '' }
    $groups = if ($All) { Get-DriverUpdateDeviceGroups -Updates $Updates } else { @{} }
    $names = @{}
    foreach ($update in @($Updates | Where-Object { $_ -and $_.Id } | Sort-Object @{ Expression = { Get-DriverUpdateName -Update $_ } }, Title)) {
        $ownCard = (Get-DriverUpdateCardId -Key $update.Id) -eq $resultId
        if (-not $All -and -not $ownCard) { continue }
        $names[[string]$update.Id] = Get-DriverUpdateName -Update $update
        $text = Get-DriverUpdateChoiceText -Update $update
        $checked = $true
        $tied = @(if ($update.PSObject.Properties['ForDevices']) { @($update.ForDevices | Where-Object { $_ -and $groups.ContainsKey([string]$_.CardId) } | ForEach-Object { [string]$_.CardId } | Select-Object -Unique) })
        if ($tied.Count) {
            $checked = -not @($tied | Where-Object { [string]$groups[$_].Selected -ne [string]$update.Id }).Count
            $device = (@($tied | ForEach-Object { if ($DeviceNames -and $DeviceNames[$_]) { $DeviceNames[$_] } else { Get-Text -Key 'drvUpd.unknown' } }) -join ', ')
            $text += Get-Text -Key $(if ($checked) { 'fixes.installAllDriverUpdates.forDevice' } else { 'fixes.installAllDriverUpdates.alternative' }) -Arguments @{ device = $device }
        }
        @{ Value = [string]$update.Id; IsChecked = $checked; Text = $text }
    }
    if ($Context -is [Collections.IDictionary]) { $Context.DriverNames = $names }
}

<#
    One install step per ticked update - only for updates the last scan listed, whatever the dialog hands over. Never
    two drivers on one device with an error: of the ones ticked for it, only the first in its order (exact before
    generic, newest first) runs; the others are left out and logged (the report counts them as not installed).
#>
function Get-DriverUpdateSteps {
    param([string[]]$Chosen, [object[]]$Updates, [int]$StepTimeoutMs = $script:DriverInstallLimits.StepTimeoutMs)
    $known = @($Updates | Where-Object { $_ -and $_.Id } | ForEach-Object { [string]$_.Id })
    $picked = @($Chosen | Where-Object { $_ -and $known -contains $_ } | Select-Object -Unique)
    $groups = Get-DriverUpdateDeviceGroups -Updates $Updates
    $left = @()
    foreach ($card in $groups.Keys) {
        $mine = @($groups[$card].Order | Where-Object { $picked -contains $_ })
        if ($mine.Count -gt 1) { $left += @($mine | Select-Object -Skip 1) }
    }
    if ($left.Count) { Write-Log -Level WARN -Message "Driver updates: only one driver per device with an error - left out: $(@($left | Select-Object -Unique) -join ', ')" }
    foreach ($id in @($picked | Where-Object { $left -notcontains $_ })) {
        @{ Item = $id; Action = 'Install-SafeDriverUpdate'; Arguments = @{ UpdateId = $id }; TimeoutMs = $StepTimeoutMs }
    }
}

# A step whose end is not known: it timed out, was stopped, gave no result, or broke off inside the install itself.
function Test-DriverStepEndUnknown {
    param($Step)
    if (-not $Step) { return $false }
    if ($Step.TimedOut -or $Step.Reason -in 'timeoutUnverified', 'timeoutStopped', 'noResult', 'stopUnconfirmed') { return $true }
    $data = $Step.Data
    [bool]($Step.Error -and $data -and $data['Stage'] -eq 'install' -and $null -eq $data['ResultCode'])
}

<#
    The honest report after the re-check. Installed = Windows Update said so for that update; nothing else counts.
      done      every chosen update installed
      partial   some installed, the others not (they stay in the list)
      nothing   none installed and every failure is known: "nothing was changed"
      unknown   none confirmed, but a step broke off where Windows may still have installed it: not "nothing changed"
    Notes: still in the list (from the re-check; unknown when it could not ask Windows Update), restart (never done by
    PC Scanner), and the way back through the restore point.
#>
function Get-DriverInstallSummary {
    param([Parameter(Mandatory)]$Context, $Facts = $(if ($script:CheckFacts) { $script:CheckFacts['driverupdates'] } else { $null }))
    $names = if ($Context.DriverNames) { $Context.DriverNames } else { @{} }
    $chosen = @($Context.Chosen | Where-Object { $_ })
    $steps = @($Context.Run.Steps | Where-Object { $_ -and $_.Item })
    $nameOf = {
        param($Id)
        $step = @($steps | Where-Object { $_.Item -eq $Id })[0]
        if ($names.ContainsKey([string]$Id)) { $names[[string]$Id] } elseif ($step -and $step.Data -and $step.Data['Title']) { [string]$step.Data['Title'] } else { [string]$Id }
    }
    # taken back by the safe install (the device worked worse after it): not installed, and said so
    $rolledBack = @($steps | Where-Object { $_.Data -and $_.Data['RolledBack'] -eq $true } | ForEach-Object { [string]$_.Item })
    # it made the device worse and could not be taken back by itself: the restore point is the way back
    $stuck = @($steps | Where-Object { $_.Data -and $_.Data['Verified'] -in 'error', 'gone' -and $_.Data['RolledBack'] -ne $true } | ForEach-Object { [string]$_.Item })
    $installed = @($steps | Where-Object { -not $_.Error -and -not $_.TimedOut -and -not $_.Skipped -and $_.Data -and $_.Data['Installed'] -eq $true -and $_.Data['RolledBack'] -ne $true } | ForEach-Object { [string]$_.Item })
    $unknown = @($steps | Where-Object { $installed -notcontains [string]$_.Item -and $rolledBack -notcontains [string]$_.Item -and (Test-DriverStepEndUnknown -Step $_) } | ForEach-Object { [string]$_.Item })
    $notInstalled = @($chosen | Where-Object { $installed -notcontains $_ -and $unknown -notcontains $_ })
    $restart = @($steps | Where-Object { $installed -contains [string]$_.Item -and $_.Data['RebootRequired'] -eq $true }).Count -gt 0
    # still offered after the re-check; $null = not known (the re-check could not ask Windows Update)
    $left = $null
    if ($Facts -and -not $Facts.Error) { $left = @($chosen | Where-Object { $id = $_; @($Facts.Updates | Where-Object { $_ -and [string]$_.Id -eq $id }).Count }) }

    $key = if (-not $installed.Count -and -not $unknown.Count) { 'nothing' }
    elseif (-not $installed.Count) { 'unknown' }
    elseif ($installed.Count -eq $chosen.Count) { 'done' }
    else { 'partial' }
    $notes = @()
    if ($key -eq 'nothing' -and -not $rolledBack.Count) { $notes += 'drvUpd.install.nothingChanged' }
    if ($rolledBack.Count) { $notes += 'drvUpd.install.rolledBack' }
    if ($stuck.Count) { $notes += 'drvUpd.install.worse' }
    if ($null -eq $left) { if ($key -ne 'nothing') { $notes += 'drvUpd.install.leftUnknown' } }
    elseif ($left.Count) { $notes += 'drvUpd.install.left' }
    if ($restart) { $notes += 'drvUpd.install.reboot' }
    if ($installed.Count -or $unknown.Count -or $rolledBack.Count) { $notes += 'drvUpd.install.rollback' }
    $join = { param($Ids) (@($Ids | ForEach-Object { & $nameOf $_ }) -join '; ') }
    @{
        Key       = "drvUpd.install.result.$key"
        Notes     = $notes
        Arguments = @{
            count = [double]$installed.Count; total = [double]$chosen.Count; installed = (& $join $installed)
            failed = (& $join @($notInstalled + $unknown)); failedCount = [double]($notInstalled.Count + $unknown.Count)
            left = $(if ($left) { & $join $left } else { '' }); leftCount = [double]$(if ($left) { $left.Count } else { 0 })
            rolledBack = (& $join $rolledBack); worse = (& $join $stuck)
        }
        Restart   = $restart
        Log       = 'installed: {0}; not installed: {1}; end unknown: {2}; still offered: {3}; restart asked: {4}; taken back: {5}' -f `
            $(if ($installed.Count) { $installed -join ', ' } else { 'none' }), $(if ($notInstalled.Count) { $notInstalled -join ', ' } else { 'none' }),
            $(if ($unknown.Count) { $unknown -join ', ' } else { 'none' }), $(if ($null -eq $left) { 'not known' } elseif ($left.Count) { $left -join ', ' } else { 'none' }),
            $(if ($restart) { 'yes (not restarted by PC Scanner)' } else { 'no' }), $(if ($rolledBack.Count) { $rolledBack -join ', ' } else { 'none' })
    }
}

<#
    "Update driver" in the window: PRO not active = the Premium panel (Test-ProLockedFix, Invoke-Fix). PRO active = the
    SAFE install (Install-SafeDriverUpdate in Fix.Run.ps1: restore point, install, check the device, roll back when
    worse). Switched on for the 1.2 release, together with Fix.Run.ps1's $SafeDriverInstallLive (a test holds the two
    the same). It stays a switch: $false = the click says so honestly and nothing starts - no restore point, no install.
#>
$script:SafeDriverInstallEnabled = $true
# every driver install: the two updates and the driver for a device with an error (installDeviceDriver)
$script:SafeDriverFixIds = @('installDriverUpdate', 'installAllDriverUpdates', 'installDeviceDriver')

function Test-SafeDriverInstallBlocked {
    param([Parameter(Mandatory)]$Fix, [bool]$Enabled = $script:SafeDriverInstallEnabled)
    [bool]($script:SafeDriverFixIds -contains $Fix.Id -and -not $Enabled)
}

function Show-SafeDriverInstallNotReady {
    param([Parameter(Mandatory)][string]$FixId)
    [void](Show-ConfirmDialog -Title (Get-Text -Key "fixes.$FixId.title") -Message (Get-Text -Key 'drvUpd.install.notReady') `
            -Notes @((Get-Text -Key 'drvUpd.install.notReadyNote')) -ConfirmText (Get-Text -Key 'premium.close'))
}

# ============================================================================
#  Reads for the pre-check (UI thread, quick)
# ============================================================================
# System Restore can be used on this Windows: not switched off by policy (DisableSR), and its component is there.
# Whether System Protection is on for C: is asked by the restore point step itself (it offers to turn it on).
function Test-SystemRestoreAvailable {
    try {
        $policy = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore' -ErrorAction Stop
        if ($policy.DisableSR -eq 1) { return $false }
    }
    catch { }
    Test-Path -LiteralPath (Join-Path ([Environment]::SystemDirectory) 'srclient.dll')
}

# ============================================================================
#  The fixes
# ============================================================================
$script:DriverInstallFixParameters = @{
    Tier = 'pro'; Reversal = 'noUndo'; CheckId = 'driverupdates'; Risk = 'medium'; NeedsAdmin = $true; RequiresRestorePoint = $true
    ExpectedMs = 180000; TimeoutMs = $script:DriverInstallLimits.StepTimeoutMs; RecheckDelayMs = 3000; Steps = @(); AnySeverity = $true
    AvailableWhen = { @(Get-InstallableDriverUpdates).Count -gt 0 }
    PreCheck = { Get-DriverInstallPrecheckProblems -IsAdmin (Test-IsAdmin) -InternetOk (Test-InternetQuick) -RestoreAvailable (Test-SystemRestoreAvailable) }
    StepsForItems = { param($Chosen) Get-DriverUpdateSteps -Chosen $Chosen -Updates @(Get-InstallableDriverUpdates) }
    Summarize = { param($Context, $Results) Get-DriverInstallSummary -Context $Context }
}

$parameters = $script:DriverInstallFixParameters
New-FixDefinition -Id 'installDriverUpdate' @parameters -NoteKey 'fixes.installDriverUpdate.note' -OfferedFor @('drvUpdAvailable') `
    -OfferedWhen { param($Result) @(Get-InstallableDriverUpdates | Where-Object { (Get-DriverUpdateCardId -Key $_.Id) -eq $Result.Id }).Count -gt 0 } `
    -DynamicItems { param($Context) Get-DriverUpdateChoices -Updates @(Get-InstallableDriverUpdates) -Context $Context }
New-FixDefinition -Id 'installAllDriverUpdates' @parameters -NoteKey 'fixes.installAllDriverUpdates.note' -OfferedFor @('drvUpdAvailable', 'drvUpdMore') `
    -DynamicItems { param($Context) Get-DriverUpdateChoices -Updates @(Get-InstallableDriverUpdates) -Context $Context -All }
Remove-Variable -Name parameters
