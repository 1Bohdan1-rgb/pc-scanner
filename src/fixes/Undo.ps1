<#
    "Undo changes": System Restore back to a restore point - the one PC Scanner creates before its first fix
    (New-RestorePoint, "PC Scanner - before <fixId>"), or an older one the person picks.

      1. the button     in the results header, next to the before / after card. Shown on this PC's own results only
                        (not Remote / Agent / demo), once a fix ran this session or restore points are known to exist.
                        Usable with Administrator rights only (otherwise greyed out with "needs administrator").
      2. the list       read in the background (Get-RestorePointList, Fix.Run.ps1); PC Scanner's points first.
                        System Restore off / no points / list not readable: a plain message, not an error.
      3. confirmation   what goes back, that personal files stay, that the PC RESTARTS - "Yes, roll back" / "Cancel".
      4. the restore    Start-SystemRestore (Fix.Run.ps1): Restore-Computer, which restarts the PC.

    Not a fix: not in the allowlist and never in "Fix all safe issues". Every step is in the action log ('undoChanges').
    The decision functions (first block) only work on what they are given - see tests\Undo.Tests.ps1.
#>

$script:RestorePointsKnown = $false      # a background read found restore points on this PC
$script:PcScannerPointPattern = '^PC Scanner - before '

# ============================================================================
#  Decisions (pure)
# ============================================================================
# The button: hidden for another PC's results and in the demo; shown once a fix ran here or points are known;
# usable only as Administrator, with the owner's permission, and not during a scan or a fix.
function Get-UndoButtonState {
    param($Context, [bool]$DemoMode, [bool]$IsAdmin, [bool]$FixesDone, [bool]$PointsKnown, [bool]$Busy, [bool]$Permission = $true, [bool]$ViewOnly, [bool]$Blocked)
    $local = ($null -eq $Context) -or $Context.Source -eq 'Local'
    $visible = $local -and -not $DemoMode -and ($FixesDone -or $PointsKnown)
    [pscustomobject]@{
        Visible    = [bool]$visible
        Enabled    = [bool]($visible -and $IsAdmin -and $Permission -and -not $Busy -and -not $ViewOnly -and -not $Blocked)
        # the reason that is true: view-only and the block are not "administrator rights needed"
        TooltipKey = $(if ($ViewOnly) { 'undo.viewOnly' } elseif ($Blocked) { 'undo.blocked' } elseif (-not $IsAdmin) { 'undo.needsAdmin' } else { 'undo.tip' })
    }
}

# What the list read says. Status: ok (Points sorted: PC Scanner's newest first, then the others newest first),
# off (System Restore is turned off), none (on, but no point), error (not readable).
function Get-UndoRestoreChoice {
    param($Listing)
    if (-not $Listing) { return [pscustomobject]@{ Status = 'error'; Points = @(); Default = $null; Error = 'no result' } }
    if ($Listing.Error -and -not @($Listing.Points).Count) {
        $status = if ($Listing.Protection -eq $false) { 'off' } else { 'error' }
        return [pscustomobject]@{ Status = $status; Points = @(); Default = $null; Error = [string]$Listing.Error }
    }
    if ($Listing.Protection -eq $false) { return [pscustomobject]@{ Status = 'off'; Points = @(); Default = $null; Error = $null } }
    $all = @($Listing.Points | Where-Object { $_ -and $_.Time } | ForEach-Object {
            [pscustomobject]@{ Sequence = [int]$_.Sequence; Time = [datetime]$_.Time; Description = [string]$_.Description
                IsPcScanner = [string]$_.Description -match $script:PcScannerPointPattern }
        })
    if (-not $all.Count) { return [pscustomobject]@{ Status = 'none'; Points = @(); Default = $null; Error = $null } }
    $sorted = @(@($all | Where-Object IsPcScanner | Sort-Object Time -Descending) + @($all | Where-Object { -not $_.IsPcScanner } | Sort-Object Time -Descending))
    [pscustomobject]@{ Status = 'ok'; Points = $sorted; Default = $sorted[0].Sequence; Error = $null }
}

# Only a point from the list that was shown can be restored.
function Test-UndoPointValid {
    param($Choice, $Sequence)
    if (-not $Choice -or $Choice.Status -ne 'ok' -or $null -eq $Sequence -or [string]$Sequence -notmatch '^\d+$') { return $false }
    [bool](@($Choice.Points | Where-Object { $_.Sequence -eq [int]$Sequence }).Count)
}

function Format-UndoTime {
    param([datetime]$Time)
    $Time.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-UndoPointLabel {
    param([Parameter(Mandatory)]$Point)
    if ($Point.IsPcScanner) { return Get-Text -Key 'undo.pointPcScanner' -Arguments @{ time = (Format-UndoTime $Point.Time) } }
    $description = if ($Point.Description) { $Point.Description } else { Get-Text -Key 'undo.pointNoName' }
    Get-Text -Key 'undo.pointOther' -Arguments @{ name = $description; time = (Format-UndoTime $Point.Time) }
}

# ============================================================================
#  UI
# ============================================================================
function Update-UndoButton {
    $ui = $script:UI
    if (-not $ui -or -not $ui.UndoButton) { return }
    $state = Get-UndoButtonState -Context (Get-ActiveScanContext) -DemoMode $script:DemoMode -IsAdmin (Test-IsAdmin) -ViewOnly $script:ViewOnlyMode -Blocked (Test-FixesBlocked) `
        -FixesDone $script:RestorePointHandled -PointsKnown $script:RestorePointsKnown `
        -Busy ($script:FixInProgress -or $script:IsScanning) -Permission ([bool]$ui.PermissionCheck.IsChecked)
    $ui.UndoButton.Visibility = if ($state.Visible) { 'Visible' } else { 'Collapsed' }
    $ui.UndoButton.IsEnabled = $state.Enabled
    $ui.UndoButton.SetResourceReference([Windows.FrameworkElement]::ToolTipProperty, $state.TooltipKey)
}

# At start-up, as Administrator: are there restore points at all? (Without the rights Windows does not say.)
function Start-RestorePointProbe {
    if ($script:DemoMode -or -not (Test-IsAdmin)) { return }
    $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command 'Get-RestorePointList'
    Start-UiTask -Job $job -OnDone 'Complete-RestorePointProbe' -TimeoutMs 60000
}

function Complete-RestorePointProbe {
    param($Output, $ErrorText, $Context)
    $choice = Get-UndoRestoreChoice -Listing $(if ($ErrorText) { $null } else { $Output })
    $script:RestorePointsKnown = $choice.Status -eq 'ok'
    Update-UndoButton
}

# ============================================================================
#  The flow
# ============================================================================
function Invoke-UndoChanges {
    if ($script:FixInProgress -or $script:IsScanning) { return }
    $state = Get-UndoButtonState -Context (Get-ActiveScanContext) -DemoMode $script:DemoMode -IsAdmin (Test-IsAdmin) -FixesDone $true -PointsKnown $true -Busy $false
    if (-not $state.Visible) {
        Write-ActionLog -FixId 'undoChanges' -Result 'rejected: remote scan results or demo, System Restore only acts on this PC'
        return
    }
    if ($script:ViewOnlyMode) {
        Show-ViewOnlyBlocked -Title (Get-Text -Key 'fixes.undoChanges.title')
        Write-ActionLog -FixId 'undoChanges' -Result 'not run: PC Scanner runs in view-only mode'
        return
    }
    $change = Get-ChangeState
    if ($change -ne 'free') {
        Write-ActionLog -FixId 'undoChanges' -Result $script:RunEndLog[$change]
        Show-ChangeRefused -State $change -Title (Get-Text -Key 'fixes.undoChanges.title')
        return
    }
    if (-not $state.Enabled) {
        [void](Show-ConfirmDialog -Title (Get-Text -Key 'fix.needsAdminTitle' -Arguments @{ title = '@fixes.undoChanges.title' }) `
                -Message (Get-Text -Key 'fix.needsAdminText') -ConfirmText (Get-Text -Key 'dialog.ok'))
        Write-ActionLog -FixId 'undoChanges' -Result 'not run: PC Scanner is not running as Administrator'
        return
    }
    $script:FixBannerState = @{ FixId = 'undoChanges'; OutcomeKey = $null; StageKey = $null }
    Set-FixBusy $true
    Set-FixStage -Key 'undo.reading' -ExpectedMs 3000
    $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command 'Get-RestorePointList'
    Start-UiTask -Job $job -OnDone 'Complete-UndoList' -Context @{} -TimeoutMs 60000
}

function Stop-UndoFlow {
    Set-FixBusy $false
    $script:FixBannerState = $null
    Update-FixBanner
}

function Complete-UndoList {
    param($Output, $ErrorText, $Context)
    Stop-UndoFlow
    $choice = Get-UndoRestoreChoice -Listing $(if ($ErrorText) { $null } else { $Output })
    if ($ErrorText) { $choice.Error = $ErrorText }
    $title = Get-Text -Key 'fixes.undoChanges.title'
    if ($choice.Status -ne 'ok') {
        $notes = if ($choice.Status -eq 'error' -and $choice.Error) { @(Get-Text -Key 'undo.errorDetail' -Arguments @{ error = (ConvertTo-OneLine -Text $choice.Error -Max 160) }) } else { @() }
        [void](Show-ConfirmDialog -Title $title -Message (Get-Text -Key "undo.status.$($choice.Status)") -Notes $notes -ConfirmText (Get-Text -Key 'dialog.ok'))
        Write-ActionLog -FixId 'undoChanges' -Result "not run: $($choice.Status)$(if ($choice.Error) { ' (' + (ConvertTo-OneLine -Text $choice.Error -Max 120) + ')' })"
        $script:RestorePointsKnown = $false
        Update-UndoButton
        return
    }

    # 1. which point (PC Scanner's first and chosen)
    $options = [ordered]@{}
    foreach ($point in $choice.Points) { $options[[string]$point.Sequence] = Get-UndoPointLabel -Point $point }
    $pick = @{ Caption = (Get-Text -Key 'undo.pickCaption'); Options = $options; Selected = [string]$choice.Default }
    $next = Show-ConfirmDialog -Title $title -Message (Get-Text -Key 'undo.pickText') -Choice $pick `
        -ConfirmText (Get-Text -Key 'undo.next') -CancelText (Get-Text -Key 'dialog.cancel')
    if (-not $next) { Write-ActionLog -FixId 'undoChanges' -Result 'cancelled by user (choosing a restore point)'; return }
    if (-not (Test-UndoPointValid -Choice $choice -Sequence $pick.Selected)) {
        Write-ActionLog -FixId 'undoChanges' -Result 'not run: no valid restore point chosen'
        return
    }
    $point = @($choice.Points | Where-Object { $_.Sequence -eq [int]$pick.Selected })[0]
    $when = Format-UndoTime $point.Time
    $command = "Restore-Computer -RestorePoint $($point.Sequence)"

    # 2. what it does, said plainly
    $confirmed = Show-ConfirmDialog -Title $title -Message (Get-Text -Key 'undo.confirmText' -Arguments @{ time = $when }) `
        -Notes @(Get-UndoPointLabel -Point $point) -Command $command `
        -ConfirmText (Get-Text -Key 'undo.confirmYes') -CancelText (Get-Text -Key 'dialog.cancel')
    if (-not $confirmed) {
        Write-ActionLog -FixId 'undoChanges' -Command $command -Result "cancelled by user (restore point $($point.Sequence), $when)"
        return
    }
    Write-ActionLog -FixId 'undoChanges' -Command $command -Result "confirmed by user: System Restore to restore point $($point.Sequence) ($when); the PC restarts"

    # 3. the restore - Windows restarts the PC
    $script:FixBannerState = @{ FixId = 'undoChanges'; OutcomeKey = $null; StageKey = $null }
    Set-FixBusy $true
    Set-FixStage -Key 'undo.starting' -ExpectedMs 60000
    $control = [hashtable]::Synchronized(@{ Cancel = $false })
    $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command 'Invoke-ContainedSystemRestore' -Parameters @{ Sequence = $point.Sequence; Progress = $control }
    Start-UiTask -Job $job -OnDone 'Complete-UndoRestore' -Context @{ Command = $command; Sequence = $point.Sequence; Time = $when } -TimeoutMs 900000 -Control $control
}

# Normally the PC is restarting by now. Reached with an error when Windows refused.
function Complete-UndoRestore {
    param($Output, $ErrorText, $Context)
    Stop-UndoFlow
    if ((Get-RunEnd -Run $Output -ErrorText $ErrorText) -eq 'stopUnconfirmed') {
        # not "nothing was changed": System Restore may be under way
        Write-ActionLog -FixId 'undoChanges' -Command $Context.Command -Result $script:RunEndLog.stopUnconfirmed
        Show-RestartRequired -TitleKey 'fix.block.unconfirmedTitle' -MessageKey 'fix.block.unconfirmedText'
        Close-WhenStopped
        return
    }
    if ($script:CloseWhenStopped) {
        Write-ActionLog -FixId 'undoChanges' -Command $Context.Command -Result $script:RunEndLog.cancelled
        Close-WhenStopped
        return
    }
    if ($ErrorText) {
        Write-ActionLog -FixId 'undoChanges' -Command $Context.Command -Result "failed: $(ConvertTo-OneLine -Text $ErrorText -Max 160)"
        [void](Show-ConfirmDialog -Title (Get-Text -Key 'fixes.undoChanges.title') -Message (Get-Text -Key 'undo.failed') `
                -Notes @(Get-Text -Key 'undo.errorDetail' -Arguments @{ error = (ConvertTo-OneLine -Text $ErrorText -Max 160) }) -ConfirmText (Get-Text -Key 'dialog.ok'))
        return
    }
    Write-ActionLog -FixId 'undoChanges' -Command $Context.Command -Result "started: $(ConvertTo-OneLine -Text ([string]$Output) -Max 160)"
    [void](Show-ConfirmDialog -Title (Get-Text -Key 'fixes.undoChanges.title') -Message (Get-Text -Key 'undo.started') -ConfirmText (Get-Text -Key 'dialog.ok'))
}
