<#
    Drivers: a step of its own after the scan (1.2), NOT part of the scan.
    The scan stays quick and never asks Windows Update. Once a scan of THIS PC has finished, the "Drivers" block in the
    results offers "Check driver updates": it runs the same check as before (driverupdates: the official Windows Update
    Agent, DriverUpdates.Collect.ps1 / DriverUpdates.ps1), in a background job of its own, with its own progress bar.
    What it finds are the same Info cards (no health points; Windows Update not reachable = "Not checked"), shown in this
    block - with their install buttons (src\fixes\DriverUpdates.Fixes.ps1), which work exactly as before.
    The cards are added to the scan's results (ticket, report, re-check after an install), but never to the main list.
    Detection is free; nothing here is gated.

    States: idle (not asked yet) -> running -> done. A new scan, or an interrupted one, puts it back to idle: what the
    step found belongs to the scan it was run on.
#>

$script:DriverStepCheckId = 'driverupdates'
$script:DriverStep = @{ State = 'idle' }
$script:DriverStepTimer = $null          # created with the window; polls the job and moves the progress bar
$script:Paths.DriversIcon = Join-Path $script:AppRoot 'assets\drivers.png'      # optional: the glyph is shown without it

function Get-DriverStepCheck { @($script:CheckRegistry | Where-Object { $_.Id -eq $script:DriverStepCheckId })[0] }

# The checks that are steps of their own, never part of the scan (their cards are not in the main list).
function Get-OnDemandCheckIds { @($script:CheckRegistry | Where-Object { $_.OnDemand } | ForEach-Object { [string]$_.Id }) }

function Get-DriverStepResults {
    param([object[]]$Results)
    @($Results | Where-Object { $_ -and [string]$_.CheckId -eq $script:DriverStepCheckId })
}

# Can the step start now: after a scan of this PC, while nothing else scans or changes the PC.
function Test-DriverStepAllowed {
    [bool]($script:LastScan -and -not $script:IsScanning -and -not $script:FixInProgress -and -not $script:DemoMode -and
        $script:DriverStep.State -ne 'running' -and (Test-ScanIsThisPc))
}

<#
    What the block shows. Pure. -Results: the step's own cards. Updates found = the cards that offer one, plus the
    number on "More driver updates". Not checked = a grey card (Windows Update not reachable, timeout): never a problem.
#>
function Get-DriverStepView {
    param([string]$State = 'idle', [object[]]$Results = @(), [bool]$Allowed, [double]$ElapsedMs = 0, [double]$TimeoutMs = 90000)
    $cards = @($Results | Where-Object { $_ })
    $found = @($cards | Where-Object { $_.TextKey -eq 'drvUpdAvailable' }).Count
    foreach ($more in @($cards | Where-Object { $_.TextKey -eq 'drvUpdMore' })) { $found += [int]$more.TextArgs['count'] }
    $unknown = @($cards | Where-Object { $_.Severity -eq 'Unknown' }).Count -gt 0
    $running = $State -eq 'running'
    $textKey = if ($running) { 'driverStep.running' }
    elseif ($State -ne 'done') { 'driverStep.idle' }
    elseif ($unknown) { 'driverStep.notChecked' }
    elseif ($found) { 'driverStep.found' }
    else { 'driverStep.none' }
    [pscustomobject]@{
        TextKey         = $textKey
        Arguments       = @{ count = [double]$found; seconds = [double][math]::Floor($ElapsedMs / 1000); limit = [double][math]::Round($TimeoutMs / 1000) }
        ButtonKey       = $(if ($running) { 'driverStep.checking' } elseif ($State -eq 'done') { 'driverStep.checkAgain' } else { 'driverStep.check' })
        ButtonEnabled   = [bool]($Allowed -and -not $running)
        ProgressVisible = $running
        # most answers come in well under the limit: half of it fills the bar to 95 %, never 100 % before the answer
        Percent         = $(if ($running -and $TimeoutMs -gt 0) { [int][math]::Min(95, [math]::Floor(100 * $ElapsedMs / ($TimeoutMs / 2))) } else { 0 })
    }
}

# ============================================================================
#  The flow
# ============================================================================
function Start-DriverStep {
    if (-not (Test-DriverStepAllowed)) { return }
    $check = Get-DriverStepCheck
    if (-not $check) { return }
    $bg = $check.Background
    $job = Start-BackgroundJob -Dedicated -Files $bg.Files -Command $bg.Command -Parameters (Get-BackgroundParameters -Background $bg)
    $script:DriverStep = @{ State = 'running'; Job = $job; Started = Get-Date; Scan = $script:LastScan; TimeoutMs = [int]$check.TimeoutMs }
    Write-Log 'Drivers: checking driver updates through Windows Update (a step of its own, not part of the scan).'
    Update-DriversSection
    # the device cards say "being asked" now and lose "Find a driver for this device" (the end redraws them again)
    if ($script:LastScan) { Show-ScanResults -Results $script:LastScan.Results }
    if ($script:DriverStepTimer) { $script:DriverStepTimer.Start() }
}

# ============================================================================
#  A driver for the device with an error (1.2): the line on the device's card
# ============================================================================
# The offers of the step tied to one device card (ForDevices of DriverUpdates.Collect.ps1), each with its match.
function Get-DeviceDriverOffers {
    param([string]$CardId, $Facts)
    if (-not $CardId -or -not $Facts) { return }
    foreach ($update in @($Facts.Updates | Where-Object { $_ -and $_.Id })) {
        $tie = if ($update.PSObject.Properties['ForDevices']) { @($update.ForDevices | Where-Object { $_ -and $_.CardId -eq $CardId })[0] }
        if ($tie) {
            $offer = $update.PSObject.Copy()
            $offer | Add-Member -NotePropertyName Match -NotePropertyValue ([string]$tie.Match) -Force
            $offer
        }
    }
}

<#
    What a device card says about a driver from Windows Update. Pure. -Shown: a scan of THIS PC is on screen (not
    another PC's, not the demo) - else nothing is said, as there is nothing to press. Returns $null or Key + Arguments:
      idle      drv.offer.notRun     how to look for one (the card's "Find a driver for this device", or the block)
      running   drv.offer.running
      done      the step could not ask Windows Update = drv.offer.unknown; the devices could not be read =
                drv.offer.devicesUnknown; else by the offers tied to this card: none = drv.offer.none, one =
                drv.offer.found, several = drv.offer.foundMany (the preselected newest) or drv.offer.foundChoose
                (which is newest is not known). A generic driver (a Compatible ID match) says so.
    -Code / -IsDisplay: the card's error and whether it is a display adapter (0 = not known: nothing said about
    installing). Then the line ends with how to install it (install), or why PC Scanner does not: only a generic driver
    (genericOnly), a display adapter not failing with code 43 / 28 (displayOnly).
#>
function Get-DeviceDriverOfferView {
    param([string]$CardId, [string]$State, $Facts, [bool]$Shown, [int]$Code = 0, [bool]$IsDisplay = $false)
    if (-not $Shown -or -not $CardId) { return $null }
    switch ($State) {
        'idle' { return @{ Key = 'drv.offer.notRun'; Arguments = @{} } }
        'running' { return @{ Key = 'drv.offer.running'; Arguments = @{} } }
        'done' { }
        default { return $null }
    }
    if (-not $Facts -or $Facts.Error) { return @{ Key = 'drv.offer.unknown'; Arguments = @{} } }
    if ($Facts.PSObject.Properties['DevicesError'] -and $Facts.DevicesError) { return @{ Key = 'drv.offer.devicesUnknown'; Arguments = @{} } }
    $offers = @(Get-DeviceDriverOffers -CardId $CardId -Facts $Facts)
    if (-not $offers.Count) { return @{ Key = 'drv.offer.none'; Arguments = @{} } }
    $install = ''
    if ($Code) {
        if (Get-DeviceDriverInstallOffers -CardId $CardId -Code $Code -IsDisplay $IsDisplay -Facts $Facts) { $install = '@drv.offer.install' }
        elseif (-not @($offers | Where-Object { $_.Match -eq 'exact' }).Count) { $install = '@drv.offer.genericOnly' }
        elseif ((Test-DisplayDriverTarget -DeviceClass $(if ($IsDisplay) { 'Display' } else { '' }) -Offers $offers) -and $script:DisplayDriverInstallCodes -notcontains $Code) { $install = '@drv.offer.displayOnly' }
    }
    $choice = Select-DeviceDriverOffer -Offers $offers
    $selected = @($choice.Offers | Where-Object { [string]$_.Id -eq [string]$choice.Selected })[0]
    if (-not $selected) { return @{ Key = 'drv.offer.foundChoose'; Arguments = @{ count = [double]$offers.Count; install = $install } } }
    $arguments = @{
        name    = Get-DriverUpdateName -Update $selected
        version = Format-DriverVersionText -Version $selected.Version -Date $selected.Date
        generic = $(if ($selected.Match -eq 'compatible') { '@drv.offer.generic' } else { '' })
        count   = [double]$offers.Count
        install = $install
    }
    @{ Key = $(if ($offers.Count -eq 1) { 'drv.offer.found' } else { 'drv.offer.foundMany' }); Arguments = $arguments }
}

# The line itself, from what is on screen now (a device card's TextArgs.driverOffer calls it when the card is drawn,
# so it follows the step and the language). '' = nothing to say.
function Get-DeviceDriverOfferText {
    param([string]$CardId)
    $shown = [bool]($script:LastScan -and -not $script:DemoMode -and (Test-ScanIsThisPc))
    $state = if ($script:DriverStep) { [string]$script:DriverStep.State } else { 'idle' }
    $facts = if ($state -eq 'done' -and $script:CheckFacts) { $script:CheckFacts[$script:DriverStepCheckId] } else { $null }
    # the card itself: its error and whether it is a display adapter (for what can be installed)
    $result = if ($script:LastScan) { @($script:LastScan.Results | Where-Object { $_ -and $_.Id -eq $CardId })[0] } else { $null }
    $target = Get-DeviceDriverCardTarget -Result $result
    $view = Get-DeviceDriverOfferView -CardId $CardId -State $state -Facts $facts -Shown $shown `
        -Code $(if ($target) { $target.Code } else { 0 }) -IsDisplay $(if ($target) { $target.IsDisplay } else { $false })
    if (-not $view) { return '' }
    Get-Text -Key $view.Key -Arguments $view.Arguments
}

# One tick: the answer, the time limit, or the progress bar.
function Step-DriverStep {
    $step = $script:DriverStep
    if ($step.State -ne 'running' -or -not $step.Job) {
        if ($script:DriverStepTimer) { $script:DriverStepTimer.Stop() }
        return
    }
    $runningMs = Get-BackgroundJobRunningMs -Job $step.Job
    if ($step.Job.Handle.IsCompleted) {
        $output = $null
        $failure = $null
        try { $output = Receive-BackgroundJob -Job $step.Job } catch { $failure = $_.Exception.Message }
        Complete-DriverStep -Output $output -ErrorText $failure
    }
    elseif ($runningMs -gt $step.TimeoutMs) {
        try { Stop-BackgroundJob -Job $step.Job } catch { Write-Log -Level WARN -Message "Drivers: the job could not be stopped: $($_.Exception.Message)" }
        Complete-DriverStep -ErrorText '@driverStep.timeout'
    }
    else { Update-DriversSection }
}

<#
    The answer becomes the step's cards, by the check's own rules (Info / OK / "Not checked"), and replaces the cards of
    a run before. Nothing answered = "Not checked" (grey), never a problem. An answer for a scan that is no longer on
    screen (a new scan started meanwhile) is dropped.
#>
function Complete-DriverStep {
    param($Output, [string]$ErrorText)
    $step = $script:DriverStep
    if ($script:DriverStepTimer) { $script:DriverStepTimer.Stop() }
    if ($step.State -ne 'running') { return }
    if (-not $script:LastScan -or -not [object]::ReferenceEquals($step.Scan, $script:LastScan)) {
        $script:DriverStep = @{ State = 'idle' }
        Write-Log 'Drivers: the answer belongs to a scan that is no longer shown - dropped.'
        Update-DriversSection
        return
    }
    $check = Get-DriverStepCheck
    $results = @()
    try {
        if ($null -ne $Output -and -not $ErrorText) {
            $script:CheckFacts[$check.Id] = $Output              # the install buttons and their re-check read these
            $results = @(& $check.Evaluate $Output)
        }
        else {
            Clear-CheckCache -CheckId $check.Id
            $results = @(New-CheckFailedResult -CheckId $check.Id -Id "$($check.Id)-error" -PartKey "category.$($check.Id)" `
                    -Message $(if ($ErrorText) { $ErrorText } else { 'No result' }) -Command $check.ManualCommand)
        }
    }
    catch {
        Clear-CheckCache -CheckId $check.Id
        $results = @(New-CheckFailedResult -CheckId $check.Id -Id "$($check.Id)-error" -PartKey "category.$($check.Id)" -Message $_.Exception.Message -Command $check.ManualCommand)
    }
    foreach ($result in $results) { $result | Add-Member -NotePropertyName ProducedBy -NotePropertyValue $check.Id -Force }
    $seconds = if ($step.Started) { [math]::Round(((Get-Date) - $step.Started).TotalSeconds, 1) } else { 0 }
    $script:DriverStep = @{ State = 'done'; Finished = Get-Date }
    $counts = @($results | Group-Object Severity | ForEach-Object { '{0}={1}' -f $_.Name, $_.Count }) -join ', '
    Write-Log "Drivers: driver update check finished in $seconds s ($counts)."
    Update-CategoryResults -CheckId $check.Id -Results $results          # the scan's results; shown in this block
    Update-DriversSection
}

# A new or an interrupted scan: the step starts again from "not asked". A job still running is stopped.
function Reset-DriverStep {
    $step = $script:DriverStep
    if ($step -and $step.State -eq 'running' -and $step.Job) {
        try { Stop-BackgroundJob -Job $step.Job } catch { }
    }
    if ($script:DriverStepTimer) { $script:DriverStepTimer.Stop() }
    $script:DriverStep = @{ State = 'idle' }
    Update-DriversSection
}

# ============================================================================
#  The block on screen
# ============================================================================
# The step's cards, drawn in the block (Show-ScanResults hands them over; the main list never shows them).
function Show-DriverStepCards {
    param([object[]]$Results)
    $ui = $script:UI
    if (-not $ui -or -not $ui.DriversCards) { return }
    $ui.DriversCards.Children.Clear()
    foreach ($result in @($Results | Where-Object { $_ })) { [void]$ui.DriversCards.Children.Add((New-ResultCard -Result $result)) }
    Update-DriversSection
}

# The icon of the block: assets\drivers.png when it is there and readable, otherwise the glyph.
function Set-DriversIcon {
    param([string]$Path = $script:Paths.DriversIcon)
    $ui = $script:UI
    if (-not $ui -or -not $ui.DriversIconImage) { return }
    $image = $null
    if ($Path -and (Test-Path -LiteralPath $Path -PathType Leaf)) {
        try {
            $image = New-Object Windows.Media.Imaging.BitmapImage
            $image.BeginInit()
            $image.CacheOption = [Windows.Media.Imaging.BitmapCacheOption]::OnLoad
            $image.UriSource = New-Object Uri $Path
            $image.EndInit()
            $image.Freeze()
        }
        catch { Write-Log -Level WARN -Message "Drivers icon not readable, the glyph is shown: $($_.Exception.Message)"; $image = $null }
    }
    $ui.DriversIconImage.Source = $image
    $ui.DriversIconImage.Visibility = if ($image) { 'Visible' } else { 'Collapsed' }
    $ui.DriversIconGlyph.Visibility = if ($image) { 'Collapsed' } else { 'Visible' }
}

function Update-DriversSection {
    $ui = $script:UI
    if (-not $ui -or -not $ui.DriversSection) { return }
    $shown = [bool]($script:LastScan -and -not $script:IsScanning -and -not $script:DemoMode -and (Test-ScanIsThisPc))
    $ui.DriversSection.Visibility = if ($shown) { 'Visible' } else { 'Collapsed' }
    $step = $script:DriverStep
    $elapsed = if ($step.State -eq 'running' -and $step.Job) { Get-BackgroundJobRunningMs -Job $step.Job } else { 0 }
    $results = if ($script:LastScan) { Get-DriverStepResults -Results @($script:LastScan.Results) } else { @() }
    $view = Get-DriverStepView -State $step.State -Results $results -Allowed (Test-DriverStepAllowed) -ElapsedMs $elapsed `
        -TimeoutMs $(if ($step.TimeoutMs) { $step.TimeoutMs } else { $script:DriverUpdateLimits.TimeoutMs })
    $ui.DriversText.Text = Get-Text -Key $view.TextKey -Arguments $view.Arguments
    $ui.DriversCheckText.Text = Get-Text -Key $view.ButtonKey
    $ui.DriversCheckButton.IsEnabled = $view.ButtonEnabled
    $ui.DriversProgressArea.Visibility = if ($view.ProgressVisible) { 'Visible' } else { 'Collapsed' }
    $ui.DriversProgress.Value = $view.Percent
    $ui.DriversPercentText.Text = "$($view.Percent)%"
    $ui.DriversProgressText.Text = Get-Text -Key 'driverStep.progress' -Arguments $view.Arguments
    $ui.DriversCards.Visibility = if ($ui.DriversCards.Children.Count) { 'Visible' } else { 'Collapsed' }
}
