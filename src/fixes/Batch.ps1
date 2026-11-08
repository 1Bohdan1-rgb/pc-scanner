<#
    "Fix all safe issues": runs every SAFE fix offered on the current LIVE findings, one after the other,
    with ONE confirmation - through the same safety framework as single fixes (Fixes.ps1): allowlist,
    administrator check, one restore point, background run with progress, re-check, action log.

      safe     -BatchSafe in the fix definition AND Test-FixBatchSafe: low risk, changes something (Kind Fix),
               no restart, does not drop the network, needs no choice, not on the never-list below.
      decide   everything else offered on a problem card (DISM + SFC, renew IP, disk cleanup, ...):
               shown under "Needs your decision" with its own button, never run in the batch.

    One failed fix is logged, marked Failed ❌ and the batch continues. At the end every affected category is
    re-checked once and a summary card shows Fixed ✅ / Still a problem ⚠️ / Failed ❌ per fix + total time.
    The decision functions (first block) only work on what they are given - see tests\Batch.Tests.ps1.
#>

# Never in the batch, whatever their flags say: too long / drops the connection / needs a restart.
$script:BatchNeverFixes = @('repairSystem', 'renewIp', 'cleanWuCache', 'resetNetworkStack', 'memoryTest', 'turnOffFastStartup')
# Categories whose fixes would touch encryption, accounts, security settings or network access (proxy,
# mapped drives, network profile), hardware health (the memory test restarts the PC), OneDrive (a restart / reset
# interrupts syncing, a reset re-syncs everything), Search and browser (a rebuilt index is incomplete for hours, the
# browser cache is cleared only while the browser is closed), System hygiene (a service may be stopped on purpose):
# never in the batch.
$script:BatchNeverCategories = @('bitlocker', 'security', 'access', 'hardware', 'onedrive', 'search', 'hygiene')
$script:BatchSummary = $null          # last run, for the summary card, "Copy for ticket" and the HTML report

# ============================================================================
#  Decisions (pure)
# ============================================================================
function Test-FixBatchSafe {
    param([Parameter(Mandatory)]$Fix)
    return [bool]($Fix.BatchSafe -and $Fix.Kind -eq 'Fix' -and $Fix.Risk -eq 'low' -and
        -not $Fix.NeedsReboot -and -not $Fix.MayDropNetwork -and -not @($Fix.Items).Count -and
        $script:BatchNeverFixes -notcontains $Fix.Id -and $script:BatchNeverCategories -notcontains $Fix.CheckId)
}

# The plan for a list of results: Safe (batch) and Decide (own buttons), each entry
# @{ Fix; ResultIds } - one entry per fix even when several cards offer it. Only LIVE problem cards count;
# Get-OfferedFixes already applies the profile (Home PC: no group policy) and -AvailableWhen / -OfferedWhen.
function Get-FixPlan {
    param([object[]]$Results)
    $safe = [ordered]@{}
    $decide = [ordered]@{}
    foreach ($result in @($Results | Where-Object { $_ })) {
        if ($result.Source -ne 'Live' -or $result.Severity -notin 'Critical', 'Warning') { continue }
        foreach ($fix in @(Get-OfferedFixes -Result $result)) {
            if ($fix.Kind -ne 'Fix') { continue }          # Open / Report tools fix nothing
            $target = if (Test-FixBatchSafe -Fix $fix) { $safe } else { $decide }
            if (-not $target.Contains($fix.Id)) { $target[$fix.Id] = [pscustomobject]@{ Fix = $fix; ResultIds = New-Object System.Collections.Generic.List[string] } }
            $target[$fix.Id].ResultIds.Add($result.Id)
        }
    }
    [pscustomobject]@{ Safe = @($safe.Values); Decide = @($decide.Values) }
}

# Per fix after the re-check: failed (the command failed), still (a card it was meant for is still a
# problem or could not be checked), fixed (all its cards are OK / Info or gone).
function Get-BatchItemOutcome {
    param([bool]$RunSucceeded, [string[]]$ResultIds, [object[]]$FreshResults)
    if (-not $RunSucceeded) { return 'failed' }
    foreach ($id in $ResultIds) {
        $same = @($FreshResults | Where-Object { $_.Id -eq $id })[0]
        if ($same -and $same.Severity -in 'Critical', 'Warning', 'Unknown') { return 'still' }
    }
    return 'fixed'
}

function Get-BatchTotals {
    param([object[]]$Items)
    [pscustomobject]@{
        Fixed  = @($Items | Where-Object { $_.Outcome -eq 'fixed' }).Count
        Still  = @($Items | Where-Object { $_.Outcome -eq 'still' }).Count
        Failed = @($Items | Where-Object { $_.Outcome -eq 'failed' }).Count
        Total  = @($Items).Count
    }
}

# "about 5 s", "about 4 min" for the plan dialog (from the fix's -ExpectedMs).
function Format-ExpectedTime {
    param([int]$Milliseconds)
    $seconds = [math]::Max(1, [int][math]::Round($Milliseconds / 1000))
    if ($seconds -lt 60) { return Get-Text -Key 'batch.timeSec' -Arguments @{ s = $seconds } }
    return Get-Text -Key 'batch.timeMin' -Arguments @{ m = [int][math]::Ceiling($seconds / 60) }
}

function Format-Duration {
    param([double]$Milliseconds)
    $seconds = [int]($Milliseconds / 1000)
    if ($seconds -lt 60) { return Get-Text -Key 'fix.banner.elapsed' -Arguments @{ seconds = $seconds } }
    return Get-Text -Key 'time.unitMin' -Arguments @{ m = [int][math]::Floor($seconds / 60); s = $seconds % 60 }
}

# ============================================================================
#  UI: button, "Needs your decision", summary card
# ============================================================================
function Get-CurrentFixPlan {
    if (-not $script:LastScan) { return [pscustomobject]@{ Safe = @(); Decide = @() } }
    Get-FixPlan -Results @($script:LastScan.Results)
}

function Update-BatchButton {
    $ui = $script:UI
    $plan = Get-CurrentFixPlan
    $count = @($plan.Safe).Count
    $ui.BatchButton.Visibility = if ($count -gt 0 -and -not $script:IsScanning) { 'Visible' } else { 'Collapsed' }
    $ui.BatchButtonText.Text = Get-Text -Key 'batch.button' -Arguments @{ count = $count }
    $ui.DecideButtons.Children.Clear()
    foreach ($entry in @($plan.Decide)) {
        [void]$ui.DecideButtons.Children.Add((New-FixButton -Fix $entry.Fix -ResultId $entry.ResultIds[0]))
    }
    $ui.DecidePanel.Visibility = if ($ui.DecideButtons.Children.Count -and -not $script:IsScanning) { 'Visible' } else { 'Collapsed' }
    Update-BatchButtonEnabled
}

function Update-BatchButtonEnabled {
    $ui = $script:UI
    $enabled = -not $script:FixInProgress -and -not $script:IsScanning -and [bool]$ui.PermissionCheck.IsChecked
    $ui.BatchButton.IsEnabled = $enabled
    foreach ($button in $ui.DecideButtons.Children) { $button.IsEnabled = $enabled }
}

$script:BatchOutcomeBrush = @{ fixed = 'OKBrush'; still = 'WarningBrush'; failed = 'CriticalBrush' }

# The summary card: kept as data, so it follows language switches. Hidden by a new scan.
function Update-BatchResult {
    $ui = $script:UI
    $s = $script:BatchSummary
    if (-not $s -or $s.Hidden) { $ui.BatchResult.Visibility = 'Collapsed'; return }
    $ui.BatchResult.Visibility = 'Visible'
    $totals = Get-BatchTotals -Items $s.Items
    $ui.BatchResultTitle.Text = Get-Text -Key 'batch.resultTitle' -Arguments @{ time = $s.Started.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture); duration = (Format-Duration -Milliseconds $s.DurationMs) }
    $ui.BatchResultTotals.Text = Get-Text -Key 'batch.resultTotals' -Arguments @{ fixed = $totals.Fixed; still = $totals.Still; failed = $totals.Failed }
    $ui.BatchResultList.Children.Clear()
    foreach ($item in $s.Items) {
        $line = New-Object Windows.Controls.TextBlock
        $line.TextWrapping = 'Wrap'
        $line.Margin = [Windows.Thickness]::new(0, 1, 0, 1)
        $outcome = New-Object Windows.Documents.Run (Get-Text -Key "batch.outcome.$($item.Outcome)")
        $outcome.FontWeight = [Windows.FontWeights]::SemiBold
        $outcome.SetResourceReference([Windows.Documents.TextElement]::ForegroundProperty, $script:BatchOutcomeBrush[$item.Outcome])
        [void]$line.Inlines.Add($outcome)
        [void]$line.Inlines.Add((New-Object Windows.Documents.Run ('   ' + (Get-Text -Key "fixes.$($item.FixId).title"))))
        [void]$ui.BatchResultList.Children.Add($line)
    }
}

# Lines for "Copy for ticket" (and the same data in the HTML report).
function Get-BatchTicketLines {
    $s = $script:BatchSummary
    if (-not $s) { return @() }
    $totals = Get-BatchTotals -Items $s.Items
    @(Get-Text -Key 'batch.ticketTitle' -Arguments @{ time = $s.Started.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture); duration = (Format-Duration -Milliseconds $s.DurationMs); fixed = $totals.Fixed; still = $totals.Still; failed = $totals.Failed })
    foreach ($item in $s.Items) {
        Get-Text -Key 'batch.ticketItem' -Arguments @{ outcome = "@batch.outcome.$($item.Outcome)"; title = "@fixes.$($item.FixId).title"; command = $item.Command; exit = $item.ExitCode }
    }
}

# ============================================================================
#  The run
# ============================================================================
function Invoke-FixAll {
    if ($script:FixInProgress -or $script:IsScanning) { return }
    if (-not (Test-FixesAllowed)) {
        Write-ActionLog -FixId 'fixAllSafe' -Result 'rejected: remote scan results, fixes only act on this PC'
        return
    }
    $plan = Get-CurrentFixPlan
    if (-not @($plan.Safe).Count) { return }
    $title = Get-Text -Key 'fixes.fixAllSafe.title'

    # "view only": every fix in the batch changes the PC
    if (@($plan.Safe | Where-Object { Test-ViewOnlyBlocksFix -Fix $_.Fix }).Count) {
        Show-ViewOnlyBlocked -Title $title
        Write-ActionLog -FixId 'fixAllSafe' -Result 'not run: PC Scanner runs in view-only mode'
        return
    }

    # administrator: every fix in the batch needs it
    if (@($plan.Safe | Where-Object { $_.Fix.NeedsAdmin }).Count -and -not (Test-IsAdmin)) {
        [void](Show-ConfirmDialog -Title (Get-Text -Key 'fix.needsAdminTitle' -Arguments @{ title = $title }) `
                -Message (Get-Text -Key 'fix.needsAdminText') -ConfirmText (Get-Text -Key 'dialog.ok'))
        Write-ActionLog -FixId 'fixAllSafe' -Result 'not run: PC Scanner is not running as Administrator'
        return
    }

    # ONE dialog with the whole plan: order, exact command, expected time; untick what should not run
    $tokens = Get-FixTokens
    $number = 0
    $entries = foreach ($entry in $plan.Safe) {
        $number++
        $steps = @(Resolve-FixSteps -Fix $entry.Fix -Tokens $tokens)
        $command = Get-FixCommandText -Steps $steps
        [pscustomobject]@{ Fix = $entry.Fix; ResultIds = @($entry.ResultIds); Steps = $steps; Command = $command; Number = $number }
    }
    $checks = @(foreach ($e in $entries) {
            # a fix's own warning (e.g. "waiting documents are deleted") is shown in the plan too
            $text = Get-Text -Key 'batch.planItem' -Arguments @{ n = $e.Number; title = "@fixes.$($e.Fix.Id).title"; time = (Format-ExpectedTime -Milliseconds $e.Fix.ExpectedMs); command = $e.Command }
            if ($e.Fix.NoteKey) { $text += "`n    " + [string][char]0x26A0 + ' ' + (Get-Text -Key $e.Fix.NoteKey) }
            @{ Value = $e.Fix.Id; IsChecked = $true; Text = $text }
        })
    $notes = New-Object System.Collections.Generic.List[string]
    $notes.Add((Get-Text -Key 'batch.noteOrder'))
    if (-not $script:RestorePointHandled) { $notes.Add((Get-Text -Key 'fix.note.restorePoint')) }
    $notes.Add((Get-Text -Key 'batch.noteRecheck'))
    if (@($plan.Decide).Count) {
        $notes.Add([string][char]0x26A0 + ' ' + (Get-Text -Key 'batch.noteDecide' -Arguments @{ list = (@($plan.Decide | ForEach-Object { Get-Text -Key "fixes.$($_.Fix.Id).title" }) -join ', ') }))
    }
    $confirmed = Show-ConfirmDialog -Title (Get-Text -Key 'batch.dialogTitle' -Arguments @{ count = @($entries).Count }) `
        -Message (Get-Text -Key 'batch.dialogText') -Notes $notes.ToArray() -Checks $checks `
        -ConfirmText (Get-Text -Key 'batch.run') -CancelText (Get-Text -Key 'dialog.cancel')
    $chosen = @($checks | Where-Object { $_.IsChecked } | ForEach-Object { $_.Value })
    $unticked = @($checks | Where-Object { -not $_.IsChecked } | ForEach-Object { $_.Value })
    if (-not $confirmed -or -not $chosen.Count) {
        Write-ActionLog -FixId 'fixAllSafe' -Result 'cancelled by user'
        return
    }
    $items = @($entries | Where-Object { $chosen -contains $_.Fix.Id } | ForEach-Object {
            [pscustomobject]@{ Fix = $_.Fix; ResultIds = $_.ResultIds; Steps = $_.Steps; Command = $_.Command; Run = $null; RunError = $null; Started = $null; Outcome = $null }
        })
    Write-ActionLog -FixId 'fixAllSafe' -Result ("confirmed by user: {0}{1}" -f ($chosen -join ', '), $(if ($unticked.Count) { " (unticked: $($unticked -join ', '))" } else { '' }))

    $context = @{
        Fix = [pscustomobject]@{ Id = 'fixAllSafe'; Kind = 'Fix' }       # for the restore point step and the log
        ResultId = 'batch'                                                # not a Quick tools run
        Command = ($items | ForEach-Object { $_.Command }) -join '; '
        Items = $items; Index = 0; Started = Get-Date; Fresh = @{}; CheckIds = @(); RecheckIndex = 0
        # before / after: the cards the chosen fixes are meant for, as they are now
        Before = @($script:LastScan.Results | Where-Object { @($items | ForEach-Object { $_.ResultIds }) -contains $_.Id })
        Continue = 'Start-BatchNext'
    }
    Set-ToolsResult
    $script:BatchSummary = $null
    Update-BatchResult
    Hide-FixCompare
    $script:FixBannerState = @{ FixId = 'fixAllSafe'; OutcomeKey = $null; StageKey = $null }
    Set-FixBusy $true
    if ($script:RestorePointHandled) { Start-BatchNext -Context $context }
    else { Start-RestorePoint -Context $context }          # same rules as single fixes; continues with Start-BatchNext
}

function Start-BatchNext {
    param([Parameter(Mandatory)]$Context)
    if ($Context.Index -ge $Context.Items.Count) { Start-BatchRecheck -Context $Context; return }
    $item = $Context.Items[$Context.Index]
    $item.Started = Get-Date
    $script:RunningFixSteps = $item.Steps           # for Invoke-FixEmergencyRestore if the window is closed now
    $progress = [hashtable]::Synchronized(@{ Step = 0; Total = @($item.Steps).Count; Label = ''; Percent = $null })
    $script:FixBannerState.Batch = @{ Number = $Context.Index + 1; Total = $Context.Items.Count; FixId = $item.Fix.Id; Progress = $progress }
    Set-FixStage -Key 'fix.banner.batch' -Arguments @{ n = $Context.Index + 1; total = $Context.Items.Count; title = "@fixes.$($item.Fix.Id).title"; command = $item.Command } -ExpectedMs $item.Fix.ExpectedMs
    $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command 'Invoke-FixSteps' `
        -Parameters @{ Steps = $item.Steps; TimeoutMs = $item.Fix.TimeoutMs; Progress = $progress }
    Start-UiTask -Job $job -OnDone 'Complete-BatchStep' -Context $Context -TimeoutMs ($item.Fix.TimeoutMs + 75000)    # + the guaranteed 60 s of a final Start-Service
}

function Complete-BatchStep {
    param($Output, $ErrorText, $Context)
    $script:RunningFixSteps = $null
    $item = $Context.Items[$Context.Index]
    $item.Run = if ($Output) { $Output } else { [pscustomobject]@{ Steps = @(); Success = $false; DurationMs = 0 } }
    $item.RunError = $ErrorText
    if (-not $item.Run.Success) {
        # logged now; the batch goes on with the next fix
        Write-ActionLog -FixId $item.Fix.Id -Command $item.Command -ExitCode (Get-BatchExitCodes -Run $item.Run) `
            -Result "failed (Fix all safe issues); continuing with the next fix$(if ($ErrorText) { ": $ErrorText" })"
    }
    $Context.Index++
    Start-BatchNext -Context $Context
}

function Get-BatchExitCodes {
    param($Run)
    Get-StepExitCodes -Run $Run
}

# Every affected category once, after the longest re-check delay of the fixes that ran.
function Start-BatchRecheck {
    param([Parameter(Mandatory)]$Context)
    $Context.CheckIds = @($Context.Items | ForEach-Object { $_.Fix.CheckId } | Select-Object -Unique)
    $Context.RecheckIndex = 0
    $delay = [int](@($Context.Items | ForEach-Object { $_.Fix.RecheckDelayMs }) | Measure-Object -Maximum).Maximum
    $script:FixBannerState.Batch = $null
    if ($delay -gt 0) {
        Set-FixStage -Key 'fix.banner.waiting' -ExpectedMs $delay
        Start-UiTask -DelayMs $delay -OnDone 'Start-BatchRecheckNext' -Context $Context
    }
    else { Start-BatchRecheckNext -Context $Context }
}

function Start-BatchRecheckNext {
    param($Output, $ErrorText, $Context)
    if ($Context.RecheckIndex -ge $Context.CheckIds.Count) { Complete-Batch -Context $Context; return }
    $check = @($script:CheckRegistry | Where-Object { $_.Id -eq $Context.CheckIds[$Context.RecheckIndex] })[0]
    Set-FixStage -Key 'fix.banner.recheck' -Arguments @{ category = "@category.$($check.Id)" } -ExpectedMs 3000
    $job = Start-BackgroundJob -Files $check.Background.Files -Command $check.Background.Command -Parameters (Get-BackgroundParameters -Background $check.Background)
    Start-UiTask -Job $job -OnDone 'Complete-BatchRecheck' -Context $Context -TimeoutMs $check.TimeoutMs
}

function Complete-BatchRecheck {
    param($Output, $ErrorText, $Context)
    $check = @($script:CheckRegistry | Where-Object { $_.Id -eq $Context.CheckIds[$Context.RecheckIndex] })[0]
    $results = if ($Output -and -not $ErrorText) {
        $evaluate = $check.Evaluate
        $script:CheckFacts[$check.Id] = $Output
        @(& $evaluate $Output)
    }
    else {
        @(New-CheckFailedResult -CheckId $check.Id -Id "$($check.Id)-error" -PartKey "category.$($check.Id)" `
                -Message $(if ($ErrorText) { $ErrorText } else { 'No result' }) -Command $check.ManualCommand)
    }
    foreach ($result in $results) { $result | Add-Member -NotePropertyName ProducedBy -NotePropertyValue $check.Id -Force }
    $Context.Fresh[$check.Id] = $results
    Update-CategoryResults -CheckId $check.Id -Results $results
    $Context.RecheckIndex++
    Start-BatchRecheckNext -Context $Context
}

function Complete-Batch {
    param([Parameter(Mandatory)]$Context)
    $fresh = @($Context.Fresh.Values | ForEach-Object { $_ })
    foreach ($item in $Context.Items) {
        $item.Outcome = Get-BatchItemOutcome -RunSucceeded ([bool]$item.Run.Success) -ResultIds $item.ResultIds -FreshResults $fresh
        $checkResults = @($Context.Fresh[$item.Fix.CheckId])
        $recheck = Get-RecheckSummary -CheckId $item.Fix.CheckId -Results $checkResults
        $exitCodes = Get-BatchExitCodes -Run $item.Run
        $output = @($item.Run.Steps | ForEach-Object { if ($_.Error) { $_.Error } else { $_.Output } } | Where-Object { $_ }) -join ' / '
        $itemContext = @{ Fix = $item.Fix; Started = $item.Started; Command = $item.Command; Run = $item.Run; RunError = $item.RunError }
        $outputFile = Save-FixOutput -Context $itemContext -ExitCode $exitCodes -Recheck $recheck
        Write-ActionLog -FixId $item.Fix.Id -Command $item.Command -ExitCode $exitCodes -Result "$($item.Outcome) (Fix all safe issues)" `
            -Recheck $recheck -Output $output -OutputFile $outputFile
        $script:FixHistory.Add([pscustomobject]@{
                Time = $item.Started; FixId = $item.Fix.Id; Command = $item.Command; ExitCode = $exitCodes
                Outcome = @{ fixed = 'fixed'; still = 'still'; failed = 'failed' }[$item.Outcome]; ResultId = $item.ResultIds[0]
                Recheck = $recheck; Output = (ConvertTo-OneLine -Text $output -Max 300)
                RecheckCheckId = $item.Fix.CheckId; RecheckTotal = $checkResults.Count
                RecheckOk = @($checkResults | Where-Object { $_.Severity -in 'OK', 'Info' }).Count
            })
        foreach ($id in $item.ResultIds) { $script:FixOutcomes[$id] = $item.Outcome }
    }
    $duration = ((Get-Date) - $Context.Started).TotalMilliseconds
    $script:BatchSummary = [pscustomobject]@{
        Started = $Context.Started; DurationMs = $duration; Hidden = $false
        Items = @($Context.Items | ForEach-Object { [pscustomobject]@{ FixId = $_.Fix.Id; Outcome = $_.Outcome; Command = $_.Command; ExitCode = (Get-BatchExitCodes -Run $_.Run) } })
    }
    $totals = Get-BatchTotals -Items $script:BatchSummary.Items
    Write-ActionLog -FixId 'fixAllSafe' -Result ('done in {0:N0} s: fixed {1}, still a problem {2}, failed {3} ({4})' -f ($duration / 1000), $totals.Fixed, $totals.Still, $totals.Failed,
        (@($script:BatchSummary.Items | ForEach-Object { "$($_.FixId)=$($_.Outcome)" }) -join ', '))

    $script:FixBannerState = $null
    Update-FixBanner
    Set-FixBusy $false
    Show-ScanResults -Results $script:LastScan.Results      # cards show their outcome; button / decide panel refresh; health score from the re-check
    Set-FixCompare -FixId 'fixAllSafe' -Before $Context.Before -After @($script:LastScan.Results) -Time $Context.Started
    Update-BatchResult
    Show-ResultsTop
}
