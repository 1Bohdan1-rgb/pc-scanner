<#
    "Fix all safe issues": runs every SAFE fix offered on the current LIVE findings, one after the other,
    with ONE confirmation - through the same safety framework as single fixes (Fixes.ps1): allowlist,
    administrator check, one restore point, background run with progress, re-check, action log.

      safe     -BatchSafe in the fix definition AND Test-FixBatchSafe: low risk, changes something (Kind Fix),
               no restart, does not drop the network, needs no choice, not on the never-list below.
      decide   everything else offered on a problem card (DISM + SFC, renew IP, disk cleanup, ...):
               shown under "Needs your decision" with its own button, never run in the batch.

    "Fix selected (N)": the same safe fixes, listed one by one with a tick box (nothing ticked after a scan); runs only
    the ticked ones through exactly the same path (Invoke-FixAll -Only). Only fixes of the safe plan can be ticked,
    so a fix that needs a restart or a decision can never get into it.

    One failed fix is logged, marked Failed ❌ and the batch continues - but a stop that was not confirmed ends the
    batch: the fixes after it do not start (Not run), and nothing is re-checked or called fixed. At the end every affected category is
    re-checked once and a summary card shows Fixed ✅ / Still a problem ⚠️ / Failed ❌ per fix + total time.
    The decision functions (first block) only work on what they are given - see tests\Batch.Tests.ps1.
#>

# Never in the batch, whatever their flags say: too long / drops the connection / needs a restart / deletes the person's documents /
# Defender deletes or quarantines what it finds (a quick scan, and real-time protection once it is on) / installs a driver.
$script:BatchNeverFixes = @('defenderQuickScan', 'defenderRealtime', 'repairSystem', 'renewIp', 'cleanWuCache', 'resetNetworkStack', 'memoryTest', 'turnOffFastStartup', 'clearPrintQueue',
    'installDeviceDriver')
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
        -not $Fix.NeedsReboot -and -not $Fix.MayDropNetwork -and -not @($Fix.Items).Count -and -not $Fix.DynamicChoice -and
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

# The safe plan narrowed to the ticked fixes. Ids that are not in the safe plan are ignored, so a fix that needs a
# decision or a restart can never be run this way. "Needs your decision" stays as it is.
function Get-SelectedFixPlan {
    param([Parameter(Mandatory)]$Plan, [string[]]$Selected)
    $ids = @($Selected | Where-Object { $_ })
    [pscustomobject]@{ Safe = @($Plan.Safe | Where-Object { $ids -contains $_.Fix.Id }); Decide = @($Plan.Decide) }
}

# For the "Safe fixes" card: how many of the safe fixes are ticked, and the master box (all / none / some = $null).
function Get-FixSelectionState {
    param([Parameter(Mandatory)]$Plan, [string[]]$Selected)
    $total = @($Plan.Safe).Count
    $count = @((Get-SelectedFixPlan -Plan $Plan -Selected $Selected).Safe).Count
    $all = $total -gt 0 -and $count -eq $total
    [pscustomobject]@{
        Count  = $count
        Total  = $total
        All    = $all
        Master = $(if ($all) { $true } elseif ($count -eq 0) { $false } else { $null })
    }
}

# Per fix after the re-check (-FreshResults = the re-check of its category): failed (the command failed), still (a card
# it was meant for is still a problem), unverified (could not be checked: never claimed as fixed), fixed (all its cards
# are OK / Info, or gone after a re-check that could read everything).
function Get-BatchItemOutcome {
    param([bool]$RunSucceeded, [string[]]$ResultIds, [object[]]$FreshResults)
    if (-not $RunSucceeded) { return 'failed' }
    $unread = @($FreshResults | Where-Object { $_.Severity -eq 'Unknown' }).Count -gt 0
    $outcome = 'fixed'
    foreach ($id in $ResultIds) {
        $same = @($FreshResults | Where-Object { $_.Id -eq $id })[0]
        if ($same -and $same.Severity -in 'Critical', 'Warning') { return 'still' }
        if (($same -and $same.Severity -eq 'Unknown') -or (-not $same -and $unread)) { $outcome = 'unverified' }
    }
    return $outcome
}

function Get-BatchTotals {
    param([object[]]$Items)
    [pscustomobject]@{
        Fixed  = @($Items | Where-Object { $_.Outcome -eq 'fixed' }).Count
        Still  = @($Items | Where-Object { $_.Outcome -eq 'still' }).Count
        Failed = @($Items | Where-Object { $_.Outcome -eq 'failed' }).Count
        Unverified = @($Items | Where-Object { $_.Outcome -in 'unverified', 'stopUnconfirmed' }).Count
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
    Update-SafeFixesPanel -Plan $plan
    Update-BatchButtonEnabled
}

function Update-BatchButtonEnabled {
    param([bool]$Blocked = (Test-FixesBlocked))
    $ui = $script:UI
    $enabled = -not $Blocked -and -not $script:FixInProgress -and -not $script:IsScanning -and [bool]$ui.PermissionCheck.IsChecked
    $ui.BatchButton.IsEnabled = $enabled
    foreach ($button in $ui.DecideButtons.Children) { $button.IsEnabled = $enabled }
    if ($ui.FixSelectedButton) {
        $ui.FixSelectedButton.IsEnabled = $enabled -and $script:BatchSelectedCount -gt 0
        $ui.SafeFixesAll.IsEnabled = $enabled
        foreach ($row in $ui.SafeFixesList.Children) { $row.IsEnabled = $enabled }
    }
}

# ============================================================================
#  UI: "Safe fixes" - tick what to apply, "Fix selected (N)"
# ============================================================================
$script:BatchSelection = @{}             # fix id -> ticked; emptied by a new scan (nothing ticked by default)
$script:BatchSelectedCount = 0
$script:BatchSelectionUpdating = $false  # the master box is ticking rows: their own handlers wait

function Get-BatchSelectedIds { @($script:BatchSelection.Keys | Where-Object { $script:BatchSelection[$_] }) }

function Reset-BatchSelection { $script:BatchSelection = @{}; $script:BatchSelectedCount = 0 }

# One row: tick box, what the fix does, which card it is for and how long it takes; the exact command as tooltip.
function New-SafeFixRow {
    param([Parameter(Mandatory)]$Entry, $Tokens)
    $fix = $Entry.Fix
    $box = New-Object Windows.Controls.CheckBox
    $box.Tag = $fix.Id
    $box.Margin = [Windows.Thickness]::new(0, 3, 0, 3)
    $box.VerticalContentAlignment = 'Top'
    $box.IsChecked = [bool]$script:BatchSelection[$fix.Id]

    $text = New-Object Windows.Controls.StackPanel
    $title = New-Object Windows.Controls.TextBlock
    $title.Text = Get-Text -Key "fixes.$($fix.Id).title"
    $title.FontWeight = [Windows.FontWeights]::SemiBold
    $title.TextWrapping = 'Wrap'
    [void]$text.Children.Add($title)
    if ($script:Strings.ContainsKey("fixes.$($fix.Id).short")) {
        $short = New-Object Windows.Controls.TextBlock
        $short.Text = Get-Text -Key "fixes.$($fix.Id).short"
        $short.TextWrapping = 'Wrap'
        $short.FontSize = 12
        [void]$text.Children.Add($short)
    }
    $result = if ($script:LastScan) { @($script:LastScan.Results | Where-Object { $_.Id -eq @($Entry.ResultIds)[0] })[0] }
    $meta = New-Object Windows.Controls.TextBlock
    $meta.Text = Get-Text -Key 'batch.itemFor' -Arguments @{
        card = $(if ($result) { Get-ResultText -Result $result -Field 'title' } else { '-' })
        time = Format-ExpectedTime -Milliseconds $fix.ExpectedMs
    }
    $meta.TextWrapping = 'Wrap'
    $meta.FontSize = 11
    $meta.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextSecondaryBrush')
    [void]$text.Children.Add($meta)
    if (Test-FixDeletes -Fix $fix) {
        $forGood = New-Object Windows.Controls.TextBlock
        $forGood.Text = [string][char]0x26A0 + ' ' + (Get-Text -Key "fix.risk.$($fix.Reversal)")
        $forGood.TextWrapping = 'Wrap'
        $forGood.FontSize = 11
        $forGood.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'WarningBrush')
        [void]$text.Children.Add($forGood)
    }
    $box.Content = $text
    try { $box.ToolTip = Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $fix -Tokens $Tokens) } catch { }

    $handler = {
        param($sender, $e)
        if ($script:BatchSelectionUpdating) { return }
        Invoke-UiAction { Set-SafeFixSelected -Id $sender.Tag -Selected ([bool]$sender.IsChecked) }
    }
    $box.add_Checked($handler)
    $box.add_Unchecked($handler)
    $box
}

function Update-SafeFixesPanel {
    param($Plan = (Get-CurrentFixPlan))
    $ui = $script:UI
    if (-not $ui.SafeFixesList) { return }
    $ui.SafeFixesList.Children.Clear()
    $safe = @($Plan.Safe)
    $tokens = if ($safe.Count) { try { Get-FixTokens } catch { $null } }
    foreach ($entry in $safe) { [void]$ui.SafeFixesList.Children.Add((New-SafeFixRow -Entry $entry -Tokens $tokens)) }
    $ui.SafeFixesPanel.Visibility = if ($safe.Count -and -not $script:IsScanning) { 'Visible' } else { 'Collapsed' }
    Update-FixSelectionState -Plan $Plan
}

# The counter, the master box ("Select all" / "Clear all"), the hint under a disabled button.
function Update-FixSelectionState {
    param($Plan = (Get-CurrentFixPlan))
    $ui = $script:UI
    $state = Get-FixSelectionState -Plan $Plan -Selected (Get-BatchSelectedIds)
    $script:BatchSelectedCount = $state.Count
    $ui.FixSelectedText.Text = Get-Text -Key 'batch.fixSelected' -Arguments @{ count = $state.Count }
    $ui.SafeFixesAll.IsChecked = $state.Master
    $ui.SafeFixesAllText.Text = Get-Text -Key $(if ($state.All) { 'batch.selectNone' } else { 'batch.selectAll' })
    $ui.FixSelectedHint.Visibility = if ($state.Count -eq 0) { 'Visible' } else { 'Collapsed' }
    Update-BatchButtonEnabled
}

function Set-SafeFixSelected {
    param([Parameter(Mandatory)][string]$Id, [bool]$Selected)
    $script:BatchSelection[$Id] = $Selected
    Update-FixSelectionState
}

# The master box: ticks every safe fix, or clears them all when every one is ticked already.
function Switch-AllSafeFixes {
    $plan = Get-CurrentFixPlan
    $select = -not (Get-FixSelectionState -Plan $plan -Selected (Get-BatchSelectedIds)).All
    $script:BatchSelectionUpdating = $true
    try {
        foreach ($entry in @($plan.Safe)) { $script:BatchSelection[$entry.Fix.Id] = $select }
        foreach ($row in $script:UI.SafeFixesList.Children) { $row.IsChecked = $select }
    }
    finally { $script:BatchSelectionUpdating = $false }
    Update-FixSelectionState -Plan $plan
}

$script:BatchOutcomeBrush = @{ stopUnconfirmed = 'WarningBrush'; notRun = 'TextSecondaryBrush'; unverified = 'TextSecondaryBrush'; fixed = 'OKBrush'; still = 'WarningBrush'; failed = 'CriticalBrush' }

# The summary card: kept as data, so it follows language switches. Hidden by a new scan.
function Update-BatchResult {
    $ui = $script:UI
    $s = $script:BatchSummary
    if (-not $s -or $s.Hidden) { $ui.BatchResult.Visibility = 'Collapsed'; return }
    $ui.BatchResult.Visibility = 'Visible'
    $totals = Get-BatchTotals -Items $s.Items
    $ui.BatchResultTitle.Text = Get-Text -Key 'batch.resultTitle' -Arguments @{ time = $s.Started.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture); duration = (Format-Duration -Milliseconds $s.DurationMs) }
    $ui.BatchResultTotals.Text = Get-Text -Key 'batch.resultTotals' -Arguments @{ fixed = $totals.Fixed; still = $totals.Still; failed = $totals.Failed; unverified = $totals.Unverified }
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
        if ($item.PSObject.Properties['Reason'] -and $item.Reason) {
            [void]$line.Inlines.Add((New-Object Windows.Documents.Run (' - ' + (Get-Text -Key $script:FixFailureTexts[$item.Reason][0]))))
        }
        [void]$ui.BatchResultList.Children.Add($line)
    }
}

# Lines for "Copy for ticket" (and the same data in the HTML report).
function Get-BatchTicketLines {
    $s = $script:BatchSummary
    if (-not $s) { return @() }
    $totals = Get-BatchTotals -Items $s.Items
    @(Get-Text -Key 'batch.ticketTitle' -Arguments @{ time = $s.Started.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture); duration = (Format-Duration -Milliseconds $s.DurationMs); fixed = $totals.Fixed; still = $totals.Still; failed = $totals.Failed; unverified = $totals.Unverified })
    foreach ($item in $s.Items) {
        $outcome = if ($item.PSObject.Properties['Reason'] -and $item.Reason) { New-JoinedTextArg -Keys @("batch.outcome.$($item.Outcome)", $script:FixFailureTexts[$item.Reason][0]) -Separator ' - ' } else { "@batch.outcome.$($item.Outcome)" }
        Get-Text -Key 'batch.ticketItem' -Arguments @{ outcome = $outcome; title = "@fixes.$($item.FixId).title"; command = $item.Command; exit = $item.ExitCode }
    }
}

# ============================================================================
#  The run
# ============================================================================
# -Only: "Fix selected" - just these ids of the safe plan (others are ignored); without it every safe fix.
function Invoke-FixAll {
    param([string[]]$Only)
    if ($script:FixInProgress -or $script:IsScanning) { return }
    $selectedRun = $PSBoundParameters.ContainsKey('Only')
    if (-not (Test-FixesAllowed)) {
        Write-ActionLog -FixId 'fixAllSafe' -Result 'rejected: remote scan results, fixes only act on this PC'
        return
    }
    $plan = Get-CurrentFixPlan
    if ($selectedRun) { $plan = Get-SelectedFixPlan -Plan $plan -Selected $Only }
    if (-not @($plan.Safe).Count) { return }
    $title = Get-Text -Key 'fixes.fixAllSafe.title'

    # "view only": every fix in the batch changes the PC
    if (@($plan.Safe | Where-Object { Test-ViewOnlyBlocksFix -Fix $_.Fix }).Count) {
        Show-ViewOnlyBlocked -Title $title
        Write-ActionLog -FixId 'fixAllSafe' -Result 'not run: PC Scanner runs in view-only mode'
        return
    }

    $state = Get-ChangeState
    if ($state -ne 'free') {
        Write-ActionLog -FixId 'fixAllSafe' -Result $script:RunEndLog[$state]
        Show-ChangeRefused -State $state -Title $title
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
            if (Test-FixDeletes -Fix $e.Fix) { $text += "`n    " + [string][char]0x26A0 + ' ' + (Get-Text -Key "fix.risk.$($e.Fix.Reversal)") }
            if ($e.Fix.NoteKey) { $text += "`n    " + [string][char]0x26A0 + ' ' + (Get-Text -Key $e.Fix.NoteKey) }
            @{ Value = $e.Fix.Id; IsChecked = $true; Text = $text }
        })
    $notes = New-Object System.Collections.Generic.List[string]
    $notes.Add((Get-Text -Key 'batch.noteOrder'))
    if (-not $script:RestorePointHandled) { $notes.Add((Get-Text -Key 'fix.note.restorePoint')) }
    elseif (Test-NoNewRestorePoint) { $notes.Add([string][char]0x26A0 + ' ' + (Get-Text -Key 'fix.note.noRestorePoint')) }
    $notes.Add((Get-Text -Key 'batch.noteRecheck'))
    if (@($plan.Decide).Count) {
        $notes.Add([string][char]0x26A0 + ' ' + (Get-Text -Key 'batch.noteDecide' -Arguments @{ list = (@($plan.Decide | ForEach-Object { Get-Text -Key "fixes.$($_.Fix.Id).title" }) -join ', ') }))
    }
    $confirmed = Show-ConfirmDialog -Title (Get-Text -Key $(if ($selectedRun) { 'batch.dialogTitleSelected' } else { 'batch.dialogTitle' }) -Arguments @{ count = @($entries).Count }) `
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
    Write-ActionLog -FixId 'fixAllSafe' -Result ("confirmed by user{0}: {1}{2}" -f $(if ($selectedRun) { ' (Fix selected)' } else { '' }), ($chosen -join ', '), $(if ($unticked.Count) { " (unticked: $($unticked -join ', '))" } else { '' }))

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
    $state = Get-ChangeState
    if ($state -ne 'free') {
        $item.Run = [pscustomobject]@{ Steps = @(); Success = $false; Refused = $state; DurationMs = 0 }
        Stop-Batch -Context $Context -End $state
        return
    }
    if ((Test-FixDeletes -Fix $item.Fix) -and -not (Write-DeletionStart -FixId $item.Fix.Id -Command $item.Command)) {
        # no line in the log = it does not run; the rest of the batch does
        $item.Run = [pscustomobject]@{ Steps = @(); Success = $false; DurationMs = 0 }
        $item.RunError = 'not run: the action log could not be written'
        $Context.Index++
        Start-BatchNext -Context $Context
        return
    }
    $script:RunningFixSteps = $item.Steps           # for Invoke-FixEmergencyRestore if the window is closed now
    $progress = [hashtable]::Synchronized(@{ Step = 0; Total = @($item.Steps).Count; Label = ''; Percent = $null; Cancel = $false })
    $script:FixBannerState.Batch = @{ Number = $Context.Index + 1; Total = $Context.Items.Count; FixId = $item.Fix.Id; Progress = $progress }
    Set-FixStage -Key 'fix.banner.batch' -Arguments @{ n = $Context.Index + 1; total = $Context.Items.Count; title = "@fixes.$($item.Fix.Id).title"; command = $item.Command } -ExpectedMs $item.Fix.ExpectedMs
    $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command 'Invoke-FixSteps' `
        -Parameters @{ Steps = $item.Steps; TimeoutMs = $item.Fix.TimeoutMs; Progress = $progress }
    Start-UiTask -Job $job -OnDone 'Complete-BatchStep' -Context $Context -Control $progress -TimeoutMs (Get-FixRunLimitMs -Fix $item.Fix -Steps $item.Steps)
}

function Complete-BatchStep {
    param($Output, $ErrorText, $Context)
    $script:RunningFixSteps = $null
    $item = $Context.Items[$Context.Index]
    $item.Run = if ($Output) { $Output } else { [pscustomobject]@{ Steps = @(); Success = $false; DurationMs = 0 } }
    $item.RunError = $ErrorText
    if (Test-FixDeletes -Fix $item.Fix) { Write-DeletionEnd -FixId $item.Fix.Id -Command $item.Command -Run $item.Run -RunError $ErrorText }
    $end = Get-RunEnd -Run $item.Run -ErrorText $ErrorText
    if ($end) { Stop-Batch -Context $Context -End $end; return }          # the next fix does not start
    if (-not $item.Run.Success) {
        # logged now; the batch goes on with the next fix
        Write-ActionLog -FixId $item.Fix.Id -Command $item.Command -ExitCode (Get-BatchExitCodes -Run $item.Run) `
            -Result "failed (Fix all safe issues); continuing with the next fix$(if ($ErrorText) { ": $ErrorText" })"
    }
    $Context.Index++
    Start-BatchNext -Context $Context
}

# The batch ends here. The fix it stopped at gets what is known of it; the ones after it were not run.
function Stop-Batch {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$End)
    $Context.Halted = $End
    Write-ActionLog -FixId 'fixAllSafe' -Result "ended at $($Context.Items[$Context.Index].Fix.Id), the fixes after it are not run: $($script:RunEndLog[$End])"
    for ($i = $Context.Index + 1; $i -lt $Context.Items.Count; $i++) {
        $Context.Items[$i].Run = [pscustomobject]@{ Steps = @(); Success = $false; Refused = $End; DurationMs = 0 }
    }
    if ($script:FixBannerState) { $script:FixBannerState.Batch = $null }
    Complete-Batch -Context $Context
}

# The outcome of one fix in a batch that was ended early: nothing was re-checked, so nothing is "fixed".
function Get-HaltedItemOutcome {
    param($Run)
    if ($Run.StopUnconfirmed) { return 'stopUnconfirmed' }
    if ($Run.Refused) { return 'notRun' }
    if ($Run.Success) { return 'unverified' }
    'failed'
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
    if (-not $Output -or $ErrorText) { Clear-CheckCache -CheckId $check.Id }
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
    for ($position = 0; $position -lt $Context.Items.Count; $position++) {
        $item = $Context.Items[$position]
        $item.Outcome = if (-not $Context.Halted) { Get-BatchItemOutcome -RunSucceeded ([bool]$item.Run.Success) -ResultIds $item.ResultIds -FreshResults @($Context.Fresh[$item.Fix.CheckId]) }
        elseif ($position -eq $Context.Index -and $Context.Halted -eq 'stopUnconfirmed') { 'stopUnconfirmed' }      # also a job that broke off
        else { Get-HaltedItemOutcome -Run $item.Run }
        $item | Add-Member -NotePropertyName Reason -NotePropertyValue $(if ($item.Outcome -eq 'failed') { Get-FixFailureReason -Run $item.Run -RunError $item.RunError } else { $null }) -Force
        if ($item.Outcome -eq 'notRun') {
            Write-ActionLog -FixId $item.Fix.Id -Command $item.Command -Result "not run (Fix all safe issues): the batch ended before it ($($Context.Halted))"
            foreach ($id in $item.ResultIds) { $script:FixOutcomes[$id] = 'notRun' }
            continue
        }
        $checkResults = @($Context.Fresh[$item.Fix.CheckId] | Where-Object { $_ })
        $recheck = if ($Context.Halted) { 'not checked again' } else { Get-RecheckSummary -CheckId $item.Fix.CheckId -Results $checkResults }
        $exitCodes = Get-BatchExitCodes -Run $item.Run
        $output = @($item.Run.Steps | ForEach-Object { if ($_.Error) { $_.Error } else { $_.Output } } | Where-Object { $_ }) -join ' / '
        $itemContext = @{ Fix = $item.Fix; Started = $item.Started; Command = $item.Command; Run = $item.Run; RunError = $item.RunError }
        $outputFile = Save-FixOutput -Context $itemContext -ExitCode $exitCodes -Recheck $recheck
        Write-ActionLog -FixId $item.Fix.Id -Command $item.Command -ExitCode $exitCodes -Result "$($item.Outcome)$(if ($item.Reason) { " (reason: $($item.Reason))" }) (Fix all safe issues)" `
            -Recheck $recheck -Output $output -OutputFile $outputFile
        $script:FixHistory.Add([pscustomobject]@{
                Time = $item.Started; FixId = $item.Fix.Id; Command = $item.Command; ExitCode = $exitCodes
                Outcome = @{ fixed = 'fixed'; still = 'still'; failed = 'failed'; unverified = 'unverified'; stopUnconfirmed = 'stopUnconfirmed' }[$item.Outcome]; ResultId = $item.ResultIds[0]; Reason = $item.Reason
                Recheck = $recheck; Output = (ConvertTo-OneLine -Text $output -Max 300)
                RecheckCheckId = $item.Fix.CheckId; RecheckTotal = $checkResults.Count
                RecheckOk = @($checkResults | Where-Object { $_.Severity -in 'OK', 'Info' }).Count
            })
        foreach ($id in $item.ResultIds) { $script:FixOutcomes[$id] = $item.Outcome }
    }
    $duration = ((Get-Date) - $Context.Started).TotalMilliseconds
    $script:BatchSummary = [pscustomobject]@{
        Started = $Context.Started; DurationMs = $duration; Hidden = $false
        Items = @($Context.Items | ForEach-Object { [pscustomobject]@{ FixId = $_.Fix.Id; Outcome = $_.Outcome; Command = $_.Command; ExitCode = (Get-BatchExitCodes -Run $_.Run); Reason = $_.Reason } })
    }
    $totals = Get-BatchTotals -Items $script:BatchSummary.Items
    Write-ActionLog -FixId 'fixAllSafe' -Result ($(if ($Context.Halted) { 'ended early, NOT done, after ' } else { 'done in ' }) + '{0:N0} s: fixed {1}, still a problem {2}, failed {3}, not verified {5} ({4})' -f ($duration / 1000), $totals.Fixed, $totals.Still, $totals.Failed,
        (@($script:BatchSummary.Items | ForEach-Object { "$($_.FixId)=$($_.Outcome)" }) -join ', '), $totals.Unverified)

    $script:FixBannerState = $null
    Update-FixBanner
    Set-FixBusy $false
    Show-ScanResults -Results $script:LastScan.Results      # cards show their outcome; button / decide panel refresh; health score from the re-check
    # nothing was checked again in a batch that was ended early: no "before / after"
    if (-not $Context.Halted) { Set-FixCompare -FixId 'fixAllSafe' -Before $Context.Before -After @($script:LastScan.Results) -Time $Context.Started }
    Update-BatchResult
    Show-ResultsTop
    Show-BatchFailures -Items $script:BatchSummary.Items
    if ($Context.Halted -eq 'stopUnconfirmed') { Show-RestartRequired -TitleKey 'fix.block.unconfirmedTitle' -MessageKey 'fix.block.unconfirmedText' }
    elseif ($Context.Halted -in 'blocked', 'busy', 'gate') { Show-ChangeRefused -State $Context.Halted }
    Close-WhenStopped
}

# One dialog at the end of the batch for the fixes that failed: why each one failed, and what to do.
function Show-BatchFailures {
    param([object[]]$Items)
    $failed = @($Items | Where-Object { $_.Outcome -eq 'failed' -and $_.Reason })
    if (-not $failed.Count) { return }
    $notes = @(foreach ($item in $failed) {
            Get-Text -Key 'batch.failedItem' -Arguments @{ title = "@fixes.$($item.FixId).title"; reason = '@' + $script:FixFailureTexts[$item.Reason][1] }
        })
    [void](Show-ConfirmDialog -Title (Get-Text -Key 'batch.failedTitle') -Message (Get-Text -Key 'batch.failedText') `
            -Notes (@($notes) + @(Get-Text -Key 'fix.failedLog')) -ConfirmText (Get-Text -Key 'dialog.ok'))
}
