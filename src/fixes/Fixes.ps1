<#
    SAFETY FRAMEWORK for fixes (UI thread side). Reused by every future fix.

    Invoke-Fix walks every fix through the same steps (one fix at a time, never during a scan):
      1. allowlist      only ids registered with New-FixDefinition (src\fixes\*.Fixes.ps1) can run
      2. admin          fixes that need Administrator are refused with an explanation otherwise
      3. confirm        dialog: what happens in plain words + the exact command; "Run fix" / "Cancel"
      4. restore point  before the first fix of the session: asks before turning System Protection
                        on, says so when Windows' 24 h limit applies, asks whether to continue on errors
      5. run            in a dedicated background runspace (Fix.Run.ps1) with a progress banner
      6. re-check       only the fix's own category; its cards are replaced; Fixed ✅ / Still a problem ⚠️
      7. record         logs\actions-YYYY-MM-DD.log + the fix list in "Copy for ticket"
      8. before / after a card above the results: "Fixed N of M", what is OK now and what is left (Set-FixCompare)

    The steps are chained through Start-UiTask: each background job names the function that
    continues the flow when it finishes (polled by $script:TaskTimer, so the window never waits).
#>

$script:FixRegistry = [ordered]@{}
$script:FixHistory = New-Object System.Collections.Generic.List[object]
$script:FixOutcomes = @{}             # result Id -> outcome key, shown on that card
$script:AgentFixOutcomes = @{}        # the same for the cards of another PC's scan (fixes through its agent: src\remote)
$script:RestorePointHandled = $false  # done (or skipped by choice) for this session
$script:RestorePointStatus = $null    # @{ Key; Time; Detail } for the ticket
$script:FixInProgress = $false
$script:FixBannerState = $null
$script:FixCompare = $null           # before / after of the last fix or batch (Set-FixCompare)
$script:ToolsResult = $null           # last Quick tools result, see Set-ToolsResult
$script:UiTasks = New-Object System.Collections.Generic.List[object]

# Registers a fix in the allowlist. See Network.Fixes.ps1 for the meaning of the parameters.
function New-FixDefinition {
    param(
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$CheckId,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Steps,      # empty when -StepsForItems builds them
        [ValidateSet('low', 'medium', 'high')][string]$Risk = 'low',
        [switch]$NeedsAdmin,
        [switch]$NeedsReboot,
        [switch]$MayDropNetwork,
        [string[]]$OfferedFor = @(),
        [int]$ExpectedMs = 3000,
        [int]$TimeoutMs = 30000,
        [int]$RecheckDelayMs = 0,
        [string]$NoteKey,            # extra warning in the confirmation dialog
        [string]$StillExplainKey,    # explanation shown when the re-check says it did not help
        # Fix = changes something (restore point + re-check). Open = only opens a Windows tool.
        # Report = creates a file in reports\ and opens it. Open/Report skip restore point and re-check.
        # Restart = restarts the PC (no restore point, no re-check; a countdown that can be cancelled).
        [ValidateSet('Fix', 'Open', 'Report', 'Restart')][string]$Kind = 'Fix',
        [string]$ReportFile,         # Report: the file the steps create ('{reports}', '{date}' allowed)
        [scriptblock]$AvailableWhen, # e.g. only on domain members; hidden from cards and Quick tools otherwise
        [switch]$AnySeverity,        # also offered on OK cards (e.g. group policy refresh on a domain PC)
        # Returns text keys of missing conditions (no internet, too little space, ...); any = not started.
        [scriptblock]$PreCheck,
        # The user ticks what to run: steps carry Item = '<id>'; MeasureCommand (in Fix.Run.ps1) returns
        # the size per item for the choice dialog.
        [string[]]$Items = @(),
        [string]$MeasureCommand,
        # Only on some cards of a matching TextKey, e.g. disk cleanup only on the system drive's card.
        [scriptblock]$OfferedWhen,
        # After the re-check: @{ Key; Arguments; Log } - plain-language result shown in a dialog and logged.
        [scriptblock]$Summarize,
        # May run in "Fix all safe issues" (Batch.ps1). Test-FixBatchSafe still refuses long / network-
        # dropping / restart / choice fixes, whatever this flag says.
        [switch]$BatchSafe,
        # Items that exist only on this PC (e.g. startup programs): returns @(@{ Value; Text; IsChecked }) for
        # the choice dialog; -StepsForItems turns the ticked values into resolved steps.
        [scriptblock]$DynamicItems,
        [scriptblock]$StepsForItems,
        # A question that must be answered "yes" after the confirmation, e.g. "Teams is running - close it?":
        # returns @{ Key = '<text key prefix: .title/.text/.yes>'; Log = '<yes>'; LogNo = '<no>' }, or $null when nothing to ask.
        [scriptblock]$Ask
    )
    $script:FixRegistry[$Id] = [pscustomobject]@{
        Id             = $Id
        CheckId        = $CheckId
        Steps          = $Steps
        Risk           = $Risk
        NeedsAdmin     = [bool]$NeedsAdmin
        NeedsReboot    = [bool]$NeedsReboot
        MayDropNetwork = [bool]$MayDropNetwork
        OfferedFor     = $OfferedFor
        ExpectedMs     = $ExpectedMs
        TimeoutMs      = $TimeoutMs
        RecheckDelayMs = $RecheckDelayMs
        NoteKey        = $NoteKey
        StillExplainKey = $StillExplainKey
        Kind           = $Kind
        ReportFile     = $ReportFile
        AvailableWhen  = $AvailableWhen
        AnySeverity    = [bool]$AnySeverity
        PreCheck       = $PreCheck
        Items          = $Items
        MeasureCommand = $MeasureCommand
        OfferedWhen    = $OfferedWhen
        Summarize      = $Summarize
        BatchSafe      = [bool]$BatchSafe
        DynamicItems   = $DynamicItems
        StepsForItems  = $StepsForItems
        Ask            = $Ask
    }
}

function Test-FixAvailable {
    param([Parameter(Mandatory)]$Fix)
    if (-not (Test-FixesAllowed)) { return $false }
    if (-not $Fix.AvailableWhen) { return $true }
    try { return [bool](& $Fix.AvailableWhen) } catch { return $false }
}

# ============================================================================
#  Small helpers
# ============================================================================
function Get-FixAdapterName {
    $facts = (Get-SystemInfo).Network
    if ($facts -and $facts.Primary) {
        $name = [string]$facts.Primary.Name
        if ($name -and $name -notmatch '["\r\n]') { return $name }
    }
    return $null
}

# Values for '{reports}' (PC Scanner's own reports folder) and '{date}' inside step arguments.
function Get-FixTokens {
    @{ reports = $script:Paths.Reports; date = (Get-Date).ToString('yyyy-MM-dd_HHmmss', [Globalization.CultureInfo]::InvariantCulture); system = [Environment]::SystemDirectory }
}

function Expand-FixTokens {
    param([string]$Text, [hashtable]$Tokens)
    foreach ($name in $Tokens.Keys) { $Text = $Text.Replace("{$name}", [string]$Tokens[$name]) }
    return $Text
}

# Fills placeholders; an unknown adapter drops the argument (= ipconfig acts on all adapters).
# -Items: only the steps of these items (choice dialog); steps without Item always run.
function Resolve-FixSteps {
    param([Parameter(Mandatory)]$Fix, [hashtable]$Tokens = (Get-FixTokens), [string[]]$Items)
    foreach ($step in $Fix.Steps) {
        # $step['Item'], not $step.Item: on a hashtable without that key .Item is the indexer itself (not $null),
        # which dropped every step without an item (e.g. stopping the services before a cleanup)
        $item = $step['Item']
        if ($item -and $PSBoundParameters.ContainsKey('Items') -and $Items -notcontains $item) { continue }
        $common = @{ Item = $item; RequiresPrevious = [bool]$step.RequiresPrevious; TimeoutMs = $step.TimeoutMs }
        $resolved = if ($step.Cmdlet) {
            @{ Cmdlet = $step.Cmdlet; Parameters = $(if ($step.Parameters) { $step.Parameters } else { @{} }) }
        }
        elseif ($step.Action) {
            @{ Action = $step.Action; Arguments = $(if ($step.Arguments) { $step.Arguments } else { $null }) }
        }
        else {
            $arguments = New-Object System.Collections.Generic.List[string]
            foreach ($arg in $step.Args) {
                if ($arg -eq '{adapter}') {
                    $adapter = Get-FixAdapterName
                    if ($adapter) { $arguments.Add($adapter) }
                }
                else { $arguments.Add((Expand-FixTokens -Text $arg -Tokens $Tokens)) }
            }
            @{ File = $step.File; Args = $arguments.ToArray(); NoWait = [bool]$step.NoWait; Progress = [bool]$step.Progress; Encoding = $step.Encoding; ReadCbs = [bool]$step.ReadCbs }
        }
        foreach ($key in $common.Keys) { $resolved[$key] = $common[$key] }
        $resolved.Label = Get-FixCommandText -Steps @($resolved)      # shown in the progress banner
        $resolved
    }
}

# "0,0", "0x800F0915,skipped", "timeout": per step, for the log and the ticket. Windows error codes
# (negative numbers) are written in hex, the way Windows shows them.
function Get-StepExitCodes {
    param($Run)
    $codes = @($Run.Steps | ForEach-Object {
            if ($_.Skipped) { 'skipped' }
            elseif ($_.TimedOut) { 'timeout' }
            elseif ($null -eq $_.ExitCode) { 'error' }
            elseif ([long]$_.ExitCode -lt 0) { '0x{0:X8}' -f [int]$_.ExitCode }
            else { $_.ExitCode }
        }) -join ','
    if ($codes) { $codes } else { 'none' }
}

function Get-FixCommandText {
    param([object[]]$Steps)
    $commands = foreach ($step in $Steps) {
        if ($step.Action) {
            $parts = @($step.Action)     # PC Scanner's own function (Fix.Run.ps1), e.g. Clear-TempFolders
            if ($step.Arguments) {
                $parts += @($step.Arguments.Keys | Sort-Object | ForEach-Object {
                        $value = $step.Arguments[$_]
                        if ($value -is [bool]) { "-$_ `$$("$value".ToLower())" } else { "-$_ '$value'" }
                    })
            }
        }
        elseif ($step.Cmdlet) {
            # exactly what PowerShell runs, e.g. "Set-MpPreference -DisableRealtimeMonitoring $false"
            $parts = @($step.Cmdlet) + @($step.Parameters.Keys | Sort-Object | ForEach-Object {
                    $value = $step.Parameters[$_]
                    $text = if ($value -is [bool]) { '$' + "$value".ToLower() } elseif ("$value" -match '\s') { "'$value'" } else { "$value" }
                    "-$_ $text"
                })
        }
        else {
            $parts = @($step.File -replace '\.exe$', '') + @($step.Args | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } })
        }
        $parts -join ' '
    }
    return ($commands -join '; ')
}

# Fixes offered on a card: LIVE results with a problem whose TextKey the fix lists in -OfferedFor.
# An agent's results have their own gate and their own short list (src\remote\Fixes.Agent.ps1; without it, none).
function Get-OfferedFixes {
    param([Parameter(Mandatory)]$Result)
    if ($Result.Source -eq 'Agent') { return Get-AgentOfferedFixes -Result $Result }
    if ($Result.Source -ne 'Live' -or -not (Test-FixesAllowed)) { return }
    $problem = $Result.Severity -in 'Critical', 'Warning'
    foreach ($fix in $script:FixRegistry.Values) {
        if ($fix.OfferedFor -contains $Result.TextKey -and ($problem -or $fix.AnySeverity) -and (Test-FixAvailable -Fix $fix)) {
            if ($fix.OfferedWhen -and -not (& $fix.OfferedWhen $Result)) { continue }
            $fix
        }
    }
}

# Quick tools show some fixes only when a card of the last scan offers them (they change settings that
# must not be changed "just in case"): same rules as on the cards (Get-OfferedFixes). -AnySeverity also
# counts OK / Info cards (for fixes defined with -AnySeverity).
function Test-FixOfferedInLastScan {
    param([Parameter(Mandatory)][string]$FixId, [object[]]$Results = $(if ($script:LastScan) { @($script:LastScan.Results) }), [switch]$AnySeverity)
    $fix = $script:FixRegistry[$FixId]
    if (-not $fix) { return $false }
    foreach ($result in @($Results | Where-Object { $_ -and $_.CheckId -eq $fix.CheckId -and $_.Source -eq 'Live' })) {
        if ((-not $AnySeverity -and $result.Severity -notin 'Critical', 'Warning') -or $fix.OfferedFor -notcontains $result.TextKey) { continue }
        if ($fix.OfferedWhen -and -not (& $fix.OfferedWhen $result)) { continue }
        return $true
    }
    $false
}

function ConvertTo-OneLine {
    param([string]$Text, [int]$Max = 200)
    $flat = ($Text -replace '\s+', ' ').Trim()
    if ($flat.Length -gt $Max) { return $flat.Substring(0, $Max - 3) + '...' }
    return $flat
}

<#
    One short line per action in logs\actions-YYYY-MM-DD.log:
      time | PC | user | fix | command | exit code | result | re-check | output (200 chars) | full output file
    Parts that do not apply are left out (e.g. "cancelled by user" has no exit code).
#>
function Write-ActionLog {
    param(
        [Parameter(Mandatory)][string]$FixId,
        [Parameter(Mandatory)][string]$Result,
        [string]$Command, [string]$ExitCode, [string]$Recheck, [string]$Output, [string]$OutputFile,
        [string]$Target      # another PC it ran on, through its agent
    )
    try {
        if (-not (Test-Path -LiteralPath $script:Paths.Logs)) { New-Item -ItemType Directory -Path $script:Paths.Logs -Force | Out-Null }
        $parts = New-Object System.Collections.Generic.List[string]
        $parts.Add((Get-Date).ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture))
        $parts.Add($env:COMPUTERNAME)
        $parts.Add([Security.Principal.WindowsIdentity]::GetCurrent().Name)
        if ($Target) { $parts.Add("on $Target") }
        $parts.Add($FixId)
        if ($Command) { $parts.Add($Command) }
        if ($ExitCode) { $parts.Add("exit $ExitCode") }
        $parts.Add($Result)
        if ($Recheck) { $parts.Add("re-check: $Recheck") }
        if ($Output) { $parts.Add('output: ' + (ConvertTo-OneLine -Text $Output -Max 200)) }
        if ($OutputFile) { $parts.Add("full output: output\$OutputFile") }
        $file = Join-Path $script:Paths.Logs ([string]::Format([Globalization.CultureInfo]::InvariantCulture, 'actions-{0:yyyy-MM-dd}.log', (Get-Date)))
        Add-Content -LiteralPath $file -Value ($parts -join ' | ') -Encoding UTF8
    }
    catch {
        Write-Log -Level ERROR -Message "Action log could not be written: $($_.Exception.Message)"
    }
}

# Full, unshortened output of a fix: logs\output\<date>_<time>_<fixId>.txt. Returns the file name.
function Save-FixOutput {
    param([Parameter(Mandatory)]$Context, [string]$ExitCode, [string]$Recheck)
    try {
        $folder = Join-Path $script:Paths.Logs 'output'
        if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
        $name = [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:yyyy-MM-dd_HHmmss}_{1}.txt', $Context.Started, $Context.Fix.Id)
        $lines = New-Object System.Collections.Generic.List[string]
        $lines.Add("Fix:      $($Context.Fix.Id)")
        $lines.Add("Time:     $($Context.Started.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture))")
        $lines.Add("PC:       $env:COMPUTERNAME")
        $lines.Add("User:     $([Security.Principal.WindowsIdentity]::GetCurrent().Name)")
        $lines.Add("Command:  $($Context.Command)")
        $lines.Add("Exit:     $ExitCode")
        $lines.Add("Re-check: $Recheck")
        if ($Context.RunError) { $lines.Add("Error:    $($Context.RunError)") }
        foreach ($step in $Context.Run.Steps) {
            $lines.Add('')
            $lines.Add("===== $($step.Command)  (exit $(if ($step.TimedOut) { 'timeout' } else { $step.ExitCode }))")
            $lines.Add($(if ($step.Error) { $step.Error } else { $step.Output }))
        }
        [IO.File]::WriteAllLines((Join-Path $folder $name), $lines, (New-Object Text.UTF8Encoding $true))
        return $name
    }
    catch {
        Write-Log -Level ERROR -Message "Fix output could not be saved: $($_.Exception.Message)"
        return $null
    }
}

# "Network 6/6 OK" or "Network 5/6 OK; problems: net-5-dns=Critical" (log, English).
function Get-RecheckSummary {
    param([string]$CheckId, [object[]]$Results)
    $ok = @($Results | Where-Object { $_.Severity -in 'OK', 'Info' }).Count
    $text = '{0} {1}/{2} OK' -f $CheckId, $ok, @($Results).Count
    $problems = @($Results | Where-Object { $_.Severity -notin 'OK', 'Info' } | ForEach-Object { '{0}={1}' -f $_.Id, $_.Severity })
    if ($problems.Count) { $text += '; problems: ' + ($problems -join ', ') }
    return $text
}

# ============================================================================
#  Background tasks with a continuation (polled by $script:TaskTimer)
# ============================================================================
# -Job: continue when the job finishes (or times out). -DelayMs: just wait.
# $OnDone is the NAME of a function with parameters -Output -ErrorText -Context.
function Start-UiTask {
    param($Job, [int]$DelayMs = 0, [Parameter(Mandatory)][string]$OnDone, [hashtable]$Context = @{}, [int]$TimeoutMs = 60000)
    $script:UiTasks.Add(@{
            Job       = $Job
            DueAt     = $(if ($Job) { $null } else { (Get-Date).AddMilliseconds($DelayMs) })
            OnDone    = $OnDone
            Context   = $Context
            TimeoutMs = $TimeoutMs
        })
    $script:TaskTimer.Start()
}

function Step-UiTasks {
    # Paused while continuations run: their dialogs pump messages and would re-enter this tick.
    $script:TaskTimer.Stop()
    foreach ($task in $script:UiTasks.ToArray()) {    # snapshot; @($list) throws "Argument types do not match" in PS 5.1
        $output = $null
        $errorText = $null
        $finished = $false
        if (-not $task.Job) {
            $finished = (Get-Date) -ge $task.DueAt
        }
        elseif ($task.Job.Handle.IsCompleted) {
            $finished = $true
            try { $output = Receive-BackgroundJob -Job $task.Job } catch { $errorText = $_.Exception.Message }
        }
        elseif ((Get-BackgroundJobRunningMs -Job $task.Job) -gt $task.TimeoutMs) {
            $finished = $true
            Stop-BackgroundJob -Job $task.Job
            $errorText = Get-Text -Key 'fix.timeout'
        }
        if ($finished) {
            [void]$script:UiTasks.Remove($task)
            & $task.OnDone -Output $output -ErrorText $errorText -Context $task.Context
        }
    }
    Update-FixBanner
    if ($script:UiTasks.Count -gt 0) { $script:TaskTimer.Start() }
}

# ============================================================================
#  Dialog, banner, buttons
# ============================================================================
# Dark dialog. Returns $true for the confirm button. Without -CancelText it is an info box.
# -Option @{ Text = '...'; IsChecked = $false } adds a checkbox; its final state is written back into the hashtable.
# -Choice @{ Caption = '...'; Options = [ordered]@{ value = 'text' }; Selected = 'value' } adds radio buttons;
# the chosen value is written back into .Selected.
# -Checks @(@{ Value; Text; IsChecked }, ...) adds a list of checkboxes (what to clean); IsChecked is written back.
function Show-ConfirmDialog {
    param([string]$Title, [string]$Message, [string[]]$Notes = @(), [string]$Command, [string]$ConfirmText, [string]$CancelText,
        [hashtable]$Option, [hashtable]$Choice, [object[]]$Checks)
    $ui = Import-Xaml -Path $script:Paths.ConfirmXaml
    $dialog = $ui.Root
    $dialog.Resources.MergedDictionaries.Add($script:UI.Root.Resources)   # styles + texts of the main window
    $dialog.Owner = $script:UI.Root
    $dialog.Title = Get-Text -Key 'app.title'
    $ui.TitleText.Text = $Title
    $ui.MessageText.Text = $Message
    foreach ($note in $Notes) {
        $line = New-Object Windows.Controls.TextBlock
        $line.Text = $note
        $line.TextWrapping = 'Wrap'
        $line.Margin = [Windows.Thickness]::new(0, 3, 0, 0)
        $line.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $(if ($note.StartsWith([string][char]0x26A0)) { 'WarningBrush' } else { 'TextSecondaryBrush' }))
        [void]$ui.NotesPanel.Children.Add($line)
    }
    if (-not $Notes.Count) { $ui.NotesBox.Visibility = 'Collapsed' }
    if ($Command) { $ui.CommandText.Text = $Command } else { $ui.CommandSection.Visibility = 'Collapsed' }
    $ui.ConfirmText.Text = $ConfirmText
    if ($CancelText) { $ui.CancelText.Text = $CancelText } else { $ui.CancelButton.Visibility = 'Collapsed' }
    $radios = @()
    if ($Choice) {
        $ui.ChoiceCaption.Text = $Choice.Caption
        foreach ($value in $Choice.Options.Keys) {
            $radio = New-Object Windows.Controls.RadioButton
            $radio.Content = $Choice.Options[$value]
            $radio.Tag = $value
            $radio.GroupName = 'DialogChoice'
            $radio.Margin = [Windows.Thickness]::new(0, 0, 18, 4)
            $radio.IsChecked = ($value -eq $Choice.Selected)
            $radio.SetResourceReference([Windows.Controls.Control]::ForegroundProperty, 'TextBrush')
            [void]$ui.ChoicePanel.Children.Add($radio)
            $radios += $radio
        }
        $ui.ChoiceSection.Visibility = 'Visible'
    }
    $boxes = @()
    foreach ($item in @($Checks | Where-Object { $_ })) {
        $box = New-Object Windows.Controls.CheckBox
        $text = New-Object Windows.Controls.TextBlock
        $text.Text = $item.Text
        $text.TextWrapping = 'Wrap'
        $box.Content = $text
        $box.IsChecked = [bool]$item.IsChecked
        $box.Margin = [Windows.Thickness]::new(0, 0, 0, 6)
        $box.Tag = $item
        [void]$ui.ChecksPanel.Children.Add($box)
        $boxes += $box
    }
    if ($boxes.Count) { $ui.ChecksPanel.Visibility = 'Visible' }
    if ($Option) {
        $ui.OptionText.Text = $Option.Text
        $ui.OptionCheck.IsChecked = [bool]$Option.IsChecked
        $ui.OptionCheck.Visibility = 'Visible'
    }
    $ui.ConfirmButton.add_Click({ param($sender, $e) [Windows.Window]::GetWindow($sender).DialogResult = $true })
    if (Initialize-NativeMethods) { Set-DarkTitleBar -Window $dialog }
    $confirmed = [bool]$dialog.ShowDialog()
    if ($Option) { $Option.IsChecked = [bool]$ui.OptionCheck.IsChecked }
    foreach ($box in $boxes) { $box.Tag.IsChecked = [bool]$box.IsChecked }
    $picked = @($radios | Where-Object { $_.IsChecked })[0]
    if ($Choice -and $picked) { $Choice.Selected = [string]$picked.Tag }
    return $confirmed
}

function New-FixButton {
    param([Parameter(Mandatory)]$Fix, [string]$ResultId, [switch]$Accent, [switch]$Wide)
    $button = New-Object Windows.Controls.Button
    if ($Accent) { $button.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'AccentButton') }
    $button.Tag = @{ FixId = $Fix.Id; ResultId = $ResultId }

    $icon = New-Object Windows.Controls.TextBlock
    $icon.Text = [string][char]0xE90F
    $icon.SetResourceReference([Windows.Controls.TextBlock]::FontFamilyProperty, 'IconFont')
    $icon.VerticalAlignment = 'Center'
    $icon.Margin = [Windows.Thickness]::new(0, 0, 8, 0)
    $title = New-Object Windows.Controls.TextBlock
    $title.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, "fixes.$($Fix.Id).title")

    $row = New-Object Windows.Controls.StackPanel
    $row.Orientation = 'Horizontal'
    [void]$row.Children.Add($icon)
    [void]$row.Children.Add($title)

    if ($Wide) {
        $title.FontWeight = [Windows.FontWeights]::SemiBold
        $short = New-Object Windows.Controls.TextBlock
        $short.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, "fixes.$($Fix.Id).short")
        $short.TextWrapping = 'Wrap'
        $short.FontSize = 11
        $short.Opacity = 0.75
        $short.Margin = [Windows.Thickness]::new(24, 2, 0, 0)
        $content = New-Object Windows.Controls.StackPanel
        [void]$content.Children.Add($row)
        [void]$content.Children.Add($short)
        $button.Content = $content
        $button.HorizontalContentAlignment = 'Left'
        $button.Margin = [Windows.Thickness]::new(0, 0, 0, 6)
    }
    else {
        $button.Content = $row
        $button.Margin = [Windows.Thickness]::new(0, 0, 8, 6)
    }
    $button.add_Click({
        param($sender, $e)
        Invoke-UiAction { Invoke-Fix -FixId $sender.Tag.FixId -ResultId $sender.Tag.ResultId }
    })
    return $button
}

function Initialize-ToolsPanel {
    $ui = $script:UI
    $ui.ToolsList.Children.Clear()
    foreach ($fix in $script:FixRegistry.Values) {
        if (Test-FixAvailable -Fix $fix) { [void]$ui.ToolsList.Children.Add((New-FixButton -Fix $fix -Wide)) }
    }
    if ($ui.ResultsPanel) { Update-FixButtonsEnabled }
}

function Switch-ToolsPanel {
    $ui = $script:UI
    $open = $ui.ToolsPanel.Visibility -ne 'Visible'
    $ui.ToolsPanel.Visibility = if ($open) { 'Visible' } else { 'Collapsed' }
    $ui.ToolsChevron.RenderTransform = New-Object Windows.Media.RotateTransform ($(if ($open) { 180 } else { 0 }))
}

# Fix buttons are usable only with the owner's permission, and never during a scan or another fix.
function Update-FixButtonsEnabled {
    $ui = $script:UI
    $enabled = -not $script:FixInProgress -and -not $script:IsScanning -and [bool]$ui.PermissionCheck.IsChecked -and (Test-FixesAllowed)
    # on an agent's cards the person at that PC has already agreed: the box here is about this PC's owner
    $onCards = $enabled -or (-not $script:FixInProgress -and -not $script:IsScanning -and (Test-AgentFixContext))
    foreach ($button in $ui.ToolsList.Children) { $button.IsEnabled = $enabled }
    if ($ui.BatchButton) { Update-BatchButtonEnabled }
    Update-UndoButton
    foreach ($card in $ui.ResultsPanel.Children) {
        foreach ($button in $card.FindName('FixButtons').Children) {
            if ($button.Tag -is [hashtable] -and $button.Tag.FixId) { $button.IsEnabled = $onCards }
            # "What's using space" and the details lists only read: a running fix is no reason to wait
            if ($button.Tag -is [hashtable] -and ($button.Tag.SpaceDrive -or $button.Tag.DetailsKind -or $button.Tag.DiskUsageDrive)) { $button.IsEnabled = [bool]$ui.PermissionCheck.IsChecked }
        }
    }
}

# Result box inside Quick tools for fixes started there (also when there are no scan results).
# Stays until the next fix or scan starts. Kept as data, so it follows language switches.
function Set-ToolsResult {
    param([string]$FixId, [string]$Outcome, [string]$CheckId, [object[]]$Results, [string]$Output, [datetime]$Time = (Get-Date))
    $script:ToolsResult = if ($FixId) {
        @{
            FixId   = $FixId; Outcome = $Outcome; Time = $Time; CheckId = $CheckId
            Ok      = @($Results | Where-Object { $_.Severity -in 'OK', 'Info' }).Count
            Total   = @($Results).Count
            Output  = $(if ($Output) { ConvertTo-OneLine -Text $Output -Max 160 } else { '' })
        }
    }
    Update-ToolsResult
}

function Update-ToolsResult {
    $ui = $script:UI
    $r = $script:ToolsResult
    if (-not $r) { $ui.ToolsResult.Visibility = 'Collapsed'; return }
    $ui.ToolsResult.Visibility = 'Visible'
    $ui.ToolsResultTitle.Text = '{0} · {1}' -f (Get-Text -Key "fixes.$($r.FixId).title"), $r.Time.ToString('HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
    $ui.ToolsResultOutcome.Text = Get-Text -Key "fix.outcome.$($r.Outcome)"
    $ui.ToolsResultOutcome.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $script:OutcomeBrush[$r.Outcome])
    $ui.ToolsResultIcon.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $script:OutcomeBrush[$r.Outcome])
    $ui.ToolsResult.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty, $script:OutcomeBrush[$r.Outcome])
    $ui.ToolsResultSummary.Text = if ($r.Total) { Get-Text -Key 'fix.recheckSummary' -Arguments @{ category = "@category.$($r.CheckId)"; ok = $r.Ok; total = $r.Total } } else { '' }
    $ui.ToolsResultSummary.Visibility = if ($r.Total) { 'Visible' } else { 'Collapsed' }
    $ui.ToolsResultOutput.Text = $r.Output
    $ui.ToolsResultOutput.Visibility = if ($r.Output) { 'Visible' } else { 'Collapsed' }
}

function Set-FixBusy {
    param([bool]$Busy)
    $script:FixInProgress = $Busy
    Update-FixButtonsEnabled
    Update-ScanButton
    Update-CopyTicketButton
}

$script:OutcomeBrush = @{ fixed = 'OKBrush'; ok = 'OKBrush'; done = 'OKBrush'; still = 'WarningBrush'; failed = 'CriticalBrush'; cancelled = 'TextSecondaryBrush'; blocked = 'TextSecondaryBrush' }

# Progress banner above the results. Stage texts are kept as keys, so they follow language switches.
function Set-FixStage {
    param([Parameter(Mandatory)][string]$Key, [hashtable]$Arguments, [int]$ExpectedMs = 5000)
    $banner = $script:FixBannerState
    $banner.StageKey = $Key
    $banner.StageArgs = $Arguments
    $banner.StageStarted = Get-Date
    $banner.ExpectedMs = $ExpectedMs
    Update-FixBanner
}

function Update-FixBanner {
    $ui = $script:UI
    $banner = $script:FixBannerState
    if (-not $banner) { $ui.FixBanner.Visibility = 'Collapsed'; return }
    # A fix started from a card far down the page: its progress is at the top, so show it.
    $appearing = $ui.FixBanner.Visibility -ne 'Visible'
    $ui.FixBanner.Visibility = 'Visible'
    if ($appearing) { [void]$ui.FixBanner.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::Loaded, [Action] { $script:UI.FixBanner.BringIntoView() }) }
    $ui.FixBannerTitle.Text = Get-Text -Key "fixes.$($banner.FixId).title"
    if ($banner.OutcomeKey) {
        $ui.FixBannerText.Text = Get-Text -Key "fix.outcome.$($banner.OutcomeKey)"
        $ui.FixBannerText.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $script:OutcomeBrush[$banner.OutcomeKey])
        $ui.FixBannerTime.Text = ''
        $ui.FixBannerProgress.Value = 100
        return
    }
    $ui.FixBannerText.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextSecondaryBrush')
    if ($banner.StageKey) {
        $elapsedMs = ((Get-Date) - $banner.StageStarted).TotalMilliseconds
        $ui.FixBannerText.Text = Get-Text -Key $banner.StageKey -Arguments $banner.StageArgs
        $ui.FixBannerTime.Text = Get-ElapsedText -Milliseconds $elapsedMs
        $ui.FixBannerProgress.Value = [math]::Min(95, 100 * $elapsedMs / [math]::Max(1, $banner.ExpectedMs))
        # multi-step fixes: "Step 1 of 2: dism ... - 45%" with the real percent when the tool reports one
        $p = $banner.Progress
        if ($banner.StageKey -eq 'fix.banner.running' -and $p -and $p.Step -gt 0 -and $p.Total -gt 1) {
            $percentText = if ($null -ne $p.Percent) { ' - {0}%' -f ([double]$p.Percent).ToString('0.#', $script:Culture) } else { '' }
            $ui.FixBannerText.Text = Get-Text -Key 'fix.banner.step' -Arguments @{ step = $p.Step; total = $p.Total; command = $p.Label; percent = $percentText }
            $stepShare = if ($null -ne $p.Percent) { [double]$p.Percent / 100 } else { 0 }
            $ui.FixBannerProgress.Value = [math]::Min(99, 100 * (($p.Step - 1) + $stepShare) / $p.Total)
        }
        elseif ($banner.StageKey -eq 'fix.banner.running' -and $p -and $null -ne $p.Percent) {
            $ui.FixBannerProgress.Value = [math]::Min(99, [double]$p.Percent)
        }
        # "Fix all safe issues": overall bar over all fixes; inside a fix the real % or the expected time
        $b = $banner.Batch
        if ($banner.StageKey -eq 'fix.banner.batch' -and $b) {
            $inner = if ($null -ne $b.Progress.Percent) { [double]$b.Progress.Percent / 100 } else { [math]::Min(0.95, $elapsedMs / [math]::Max(1, $banner.ExpectedMs)) }
            $ui.FixBannerProgress.Value = [math]::Min(99, 100 * (($b.Number - 1) + $inner) / $b.Total)
        }
    }
}

function Hide-FixBanner {
    param($Output, $ErrorText, $Context)
    if (-not $script:FixInProgress -and $script:FixBannerState -eq $Context.State) {
        $script:FixBannerState = $null
        Update-FixBanner
    }
}

function Complete-FixFlow {
    param([Parameter(Mandatory)][string]$OutcomeKey)
    Set-FixBusy $false
    if ($script:ToolsResult) {
        # Quick tools fix: the result card above the results replaces the banner
        $script:FixBannerState = $null
        Update-FixBanner
        return
    }
    $script:FixBannerState.OutcomeKey = $OutcomeKey
    Update-FixBanner
    Start-UiTask -DelayMs 10000 -OnDone 'Hide-FixBanner' -Context @{ State = $script:FixBannerState }
}

# ============================================================================
#  The flow
# ============================================================================
# "View only" (-ViewOnly) blocks every fix that changes the PC or restarts it. Opening Windows' own
# settings pages and creating a report in PC Scanner's own folder change nothing, so they stay.
function Test-ViewOnlyBlocksFix {
    param([Parameter(Mandatory)]$Fix)
    return [bool]$script:ViewOnlyMode -and $Fix.Kind -in @('Fix', 'Restart')
}

function Show-ViewOnlyBlocked {
    param([string]$Title, [string]$Command)
    [void](Show-ConfirmDialog -Title (Get-Text -Key 'fix.viewOnlyTitle' -Arguments @{ title = $Title }) `
            -Message (Get-Text -Key 'fix.viewOnlyText') -Command $Command -ConfirmText (Get-Text -Key 'dialog.ok'))
}

function Invoke-Fix {
    param([Parameter(Mandatory)][string]$FixId, [string]$ResultId)
    if ($script:FixInProgress -or $script:IsScanning) { return }
    if (Test-AgentFixContext) {
        Invoke-AgentFix -FixId $FixId -ResultId $ResultId
        return
    }
    if (-not (Test-FixesAllowed)) {
        Write-ActionLog -FixId $FixId -Result 'rejected: remote scan results, fixes only act on this PC'
        return
    }
    $fix = $script:FixRegistry[$FixId]
    if (-not $fix) {
        Write-ActionLog -FixId $FixId -Result 'rejected: not in the allowlist'
        throw "Fix '$FixId' is not in the allowlist."
    }
    Set-ToolsResult      # a new action replaces the previous Quick tools result
    $tokens = Get-FixTokens
    $steps = @(Resolve-FixSteps -Fix $fix -Tokens $tokens)
    $context = @{
        Fix = $fix; ResultId = $ResultId; Steps = $steps; Command = Get-FixCommandText -Steps $steps; Run = $null; RunError = $null; Started = Get-Date
        ReportFile = $(if ($fix.ReportFile) { Expand-FixTokens -Text $fix.ReportFile -Tokens $tokens } else { $null })
    }
    $title = Get-Text -Key "fixes.$FixId.title"

    # 0. "view only" (started without Administrator rights from the USB launcher): nothing that changes the PC
    if (Test-ViewOnlyBlocksFix -Fix $fix) {
        Show-ViewOnlyBlocked -Title $title -Command $context.Command
        Write-ActionLog -FixId $FixId -Command $context.Command -Result 'not run: PC Scanner runs in view-only mode'
        if (-not $ResultId) { Set-ToolsResult -FixId $FixId -Outcome 'blocked' }
        return
    }

    # 1. administrator
    if ($fix.NeedsAdmin -and -not (Test-IsAdmin)) {
        [void](Show-ConfirmDialog -Title (Get-Text -Key 'fix.needsAdminTitle' -Arguments @{ title = $title }) `
                -Message (Get-Text -Key 'fix.needsAdminText') -Command $context.Command -ConfirmText (Get-Text -Key 'dialog.ok'))
        Write-ActionLog -FixId $FixId -Command $context.Command -Result 'not run: PC Scanner is not running as Administrator'
        if (-not $ResultId) { Set-ToolsResult -FixId $FixId -Outcome 'blocked' }
        return
    }

    # 2. pre-checks (internet, free space, ...): explain what is missing and do not start
    if ($fix.PreCheck) {
        $missing = @(& $fix.PreCheck)
        if ($missing.Count) {
            $lines = @($missing | ForEach-Object { [string][char]0x2022 + ' ' + (Get-Text -Key $_) })
            [void](Show-ConfirmDialog -Title (Get-Text -Key 'fix.precheck.title' -Arguments @{ title = $title }) `
                    -Message (Get-Text -Key 'fix.precheck.text') -Notes $lines -ConfirmText (Get-Text -Key 'dialog.ok'))
            Write-ActionLog -FixId $FixId -Command $context.Command -Result "not run: pre-check failed ($(@($missing | ForEach-Object { $_.Split('.')[-1] }) -join ', '))"
            if (-not $ResultId) { Set-ToolsResult -FixId $FixId -Outcome 'blocked' }
            return
        }
    }

    # 3. items to choose from (e.g. what to clean): measured in the background first
    if ($fix.MeasureCommand) {
        $script:FixBannerState = @{ FixId = $FixId; OutcomeKey = $null; StageKey = $null }
        Set-FixBusy $true
        Set-FixStage -Key 'fix.banner.measuring' -ExpectedMs 8000
        $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command $fix.MeasureCommand
        Start-UiTask -Job $job -OnDone 'Complete-FixMeasure' -Context $context -TimeoutMs 120000
        return
    }
    Confirm-FixStart -Context $context
}

function Complete-FixMeasure {
    param($Output, $ErrorText, $Context)
    Set-FixBusy $false
    $script:FixBannerState = $null
    Update-FixBanner
    if ($ErrorText) { Write-Log -Level WARN -Message "Measuring for $($Context.Fix.Id) failed: $ErrorText" }
    $Context.Sizes = $Output
    Confirm-FixStart -Context $Context
}

# 4. confirmation (with the item choice when the fix has items), then restore point and run
function Confirm-FixStart {
    param([Parameter(Mandatory)]$Context)
    $fix = $Context.Fix
    $FixId = $fix.Id
    $ResultId = $Context.ResultId
    $title = Get-Text -Key "fixes.$FixId.title"
    $checks = $null
    if ($fix.DynamicItems) {
        $checks = @(& $fix.DynamicItems)
        if (-not $checks.Count) {
            [void](Show-ConfirmDialog -Title $title -Message (Get-Text -Key "fixes.$FixId.nothing") -ConfirmText (Get-Text -Key 'dialog.ok'))
            Write-ActionLog -FixId $FixId -Result 'not run: nothing to choose on this PC'
            if (-not $ResultId) { Set-ToolsResult -FixId $FixId -Outcome 'cancelled' }
            return
        }
    }
    elseif ($fix.Items.Count) {
        $checks = @(foreach ($item in $fix.Items) {
                $bytes = if ($Context.Sizes) { $Context.Sizes.$item } else { $null }
                @{
                    Value     = $item
                    Text      = Get-Text -Key "fixes.$FixId.item.$item" -Arguments @{ size = (Format-CleanupSize -Bytes $bytes) }
                    IsChecked = (Get-CleanupItemDefault -Item $item -Bytes $bytes)
                }
            })
    }
    $notes = New-Object System.Collections.Generic.List[string]
    $warn = [string][char]0x26A0 + ' '
    if ($fix.Kind -eq 'Fix') {
        $notes.Add((Get-Text -Key "fix.risk.$($fix.Risk)"))
        if ($fix.MayDropNetwork) { $notes.Add($warn + (Get-Text -Key 'fix.note.dropsNetwork')) }
        if ($fix.NoteKey) { $notes.Add($warn + (Get-Text -Key $fix.NoteKey)) }
        $notes.Add($(if ($fix.NeedsReboot) { $warn + (Get-Text -Key 'fix.note.reboot') } else { Get-Text -Key 'fix.note.noReboot' }))
        if ($Context.TargetNote) { $notes.Add($warn + $Context.TargetNote) }      # a fix on another PC says where it runs
        elseif (-not $script:RestorePointHandled) { $notes.Add((Get-Text -Key 'fix.note.restorePoint')) }
        $notes.Add((Get-Text -Key 'fix.note.recheck' -Arguments @{ category = "@category.$($fix.CheckId)" }))
    }
    elseif ($fix.Kind -eq 'Open') {
        # a Windows tool that can restart the PC itself (Windows Memory Diagnostic): say so before it opens
        if ($fix.NoteKey) { $notes.Add($warn + (Get-Text -Key $fix.NoteKey)) }
        $notes.Add($(if ($fix.NeedsReboot) { $warn + (Get-Text -Key 'fix.note.openRestart') } else { Get-Text -Key 'fix.note.openOnly' }))
    }
    elseif ($fix.Kind -eq 'Restart') { $notes.Add($warn + (Get-Text -Key 'fix.note.restart')) }
    else { $notes.Add((Get-Text -Key 'fix.note.report' -Arguments @{ file = $context.ReportFile })) }
    $confirmed = Show-ConfirmDialog -Title (Get-Text -Key 'fix.confirmTitle' -Arguments @{ title = $title }) `
        -Message (Get-Text -Key "fixes.$FixId.what") -Notes $notes.ToArray() -Command $context.Command `
        -ConfirmText (Get-Text -Key 'fix.run') -CancelText (Get-Text -Key 'dialog.cancel') -Checks $checks
    $chosen = if ($checks) { @($checks | Where-Object { $_.IsChecked } | ForEach-Object { $_.Value }) } else { $null }
    if ($confirmed -and $checks -and -not $chosen.Count) { $confirmed = $false }      # nothing ticked = nothing to do
    if (-not $confirmed) {
        Write-ActionLog -FixId $FixId -Command $context.Command -Result 'cancelled by user'
        if (-not $ResultId) { Set-ToolsResult -FixId $FixId -Outcome 'cancelled' }
        return
    }
    # the fix's own question (e.g. close Teams first): "no" cancels, nothing runs
    $question = if ($fix.Ask) { & $fix.Ask } else { $null }
    if ($question) {
        $agreed = Show-ConfirmDialog -Title (Get-Text -Key "$($question.Key).title") -Message (Get-Text -Key "$($question.Key).text") `
            -ConfirmText (Get-Text -Key "$($question.Key).yes") -CancelText (Get-Text -Key 'dialog.cancel')
        if (-not $agreed) {
            Write-ActionLog -FixId $FixId -Command $context.Command -Result "cancelled by user: $($question.LogNo)"
            if (-not $ResultId) { Set-ToolsResult -FixId $FixId -Outcome 'cancelled' }
            return
        }
        Write-ActionLog -FixId $FixId -Result $question.Log
    }
    if ($checks) {
        # only the ticked items run; the logged command is exactly what runs
        $context.Steps = if ($fix.StepsForItems) {
            @(& $fix.StepsForItems $chosen | ForEach-Object { $_.Label = Get-FixCommandText -Steps @($_); $_ })
        }
        else { @(Resolve-FixSteps -Fix $fix -Items $chosen) }
        $context.Command = Get-FixCommandText -Steps $context.Steps
        $context.Chosen = $chosen
        $sizes = @($checks | ForEach-Object { '{0}={1}' -f $_.Value, $(if ($_.IsChecked) { 'yes' } else { 'no' }) }) -join ', '
        Write-ActionLog -FixId $FixId -Result "items chosen: $sizes"
    }
    Write-ActionLog -FixId $FixId -Result "confirmed by user ($(if ($ResultId) { "card $ResultId" } else { 'Quick tools' }))"

    if ($fix.Kind -eq 'Report' -and -not (Test-Path -LiteralPath $script:Paths.Reports)) {
        New-Item -ItemType Directory -Path $script:Paths.Reports -Force | Out-Null
    }
    $script:FixBannerState = @{ FixId = $FixId; OutcomeKey = $null; StageKey = $null }
    Set-FixBusy $true

    # on another PC, the restore point and the run happen there, whatever this PC does
    if ($Context.Agent) { Start-AgentFixRun -Context $Context; return }

    # 5. restore point (first real fix of the session), then 6. run
    if ($fix.Kind -ne 'Fix' -or $script:RestorePointHandled) { Start-FixRun -Context $context }
    else { Start-RestorePoint -Context $context }
}

function Start-RestorePoint {
    param([Parameter(Mandatory)]$Context, [switch]$EnableProtection)
    Set-FixStage -Key $(if ($EnableProtection) { 'fix.banner.enabling' } else { 'fix.banner.restorePoint' }) -ExpectedMs 30000
    $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command 'New-RestorePoint' `
        -Parameters @{ Description = "PC Scanner - before $($Context.Fix.Id)"; EnableProtection = [bool]$EnableProtection }
    Start-UiTask -Job $job -OnDone 'Complete-RestorePoint' -Context $Context -TimeoutMs 180000
}

function Complete-RestorePoint {
    param($Output, $ErrorText, $Context)
    $fixId = $Context.Fix.Id
    $rp = $Output
    $problem = if ($ErrorText) { $ErrorText } elseif (-not $rp) { 'no result' } elseif ($rp.Error) { $rp.Error } else { $null }
    $logProblem = $problem                                  # the log stays English and short

    # System Protection is off: explain and ask before turning it on
    if (-not $problem -and $rp.Protection -eq $false -and -not $rp.Enabled) {
        $enable = Show-ConfirmDialog -Title (Get-Text -Key 'fix.rp.offTitle') -Message (Get-Text -Key 'fix.rp.offText') `
            -Command ('Enable-ComputerRestore -Drive "{0}\"; Checkpoint-Computer -Description "PC Scanner - before {1}" -RestorePointType MODIFY_SETTINGS' -f $env:SystemDrive, $fixId) `
            -ConfirmText (Get-Text -Key 'fix.rp.enable') -CancelText (Get-Text -Key 'fix.rp.notNow')
        if ($enable) {
            Write-ActionLog -FixId $fixId -Result 'System Protection was off; user agreed to turn it on'
            Start-RestorePoint -Context $Context -EnableProtection
            return
        }
        $problem = Get-Text -Key 'fix.rp.offShort'
        $logProblem = 'System Protection is off (user chose not to turn it on)'
    }

    if ($problem) {
        $continue = Show-ConfirmDialog -Title (Get-Text -Key 'fix.rp.failedTitle') `
            -Message (Get-Text -Key 'fix.rp.failedText' -Arguments @{ error = $problem }) `
            -ConfirmText (Get-Text -Key 'fix.rp.continueWithout') -CancelText (Get-Text -Key 'dialog.cancel')
        if (-not $continue) {
            Write-ActionLog -FixId $fixId -Command $Context.Command -Result "cancelled by user: no restore point ($(ConvertTo-OneLine -Text $logProblem -Max 120))"
            if (-not $Context.ResultId) { Set-ToolsResult -FixId $fixId -Outcome 'cancelled' }
            Complete-FixFlow -OutcomeKey 'cancelled'
            return
        }
        $script:RestorePointStatus = @{ Key = 'skipped'; Detail = $problem }
        Write-ActionLog -FixId $fixId -Result "restore point skipped: $(ConvertTo-OneLine -Text $logProblem -Max 120); user chose to continue"
    }
    elseif ($rp.LimitHit) {
        $when = if ($rp.LatestTime) { $rp.LatestTime.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) } else { Get-Text -Key 'disk.unknown' }
        [void](Show-ConfirmDialog -Title (Get-Text -Key 'fix.rp.limitTitle') -Message (Get-Text -Key 'fix.rp.limitText' -Arguments @{ time = $when }) `
                -ConfirmText (Get-Text -Key 'fix.rp.continue'))
        $script:RestorePointStatus = @{ Key = 'limit'; Time = $rp.LatestTime }
        $whenLog = if (-not $rp.LatestTime) { 'in the last 24 h' }
        elseif ($rp.LatestTime.Date -eq (Get-Date).Date) { 'today at ' + $rp.LatestTime.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture) }
        else { 'on ' + $rp.LatestTime.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) + ' at ' + $rp.LatestTime.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture) }
        Write-ActionLog -FixId $fixId -Result "restore point skipped: one already created $whenLog"
    }
    else {
        $script:RestorePointStatus = @{ Key = 'created'; Time = Get-Date }
        Write-ActionLog -FixId $fixId -Result "restore point created$(if ($rp.Enabled) { ' (System Protection turned on first)' })"
    }
    $script:RestorePointHandled = $true
    # "Fix all safe issues" continues with its own list (Batch.ps1) after the one restore point
    if ($Context.Continue) { & $Context.Continue -Context $Context } else { Start-FixRun -Context $Context }
}

function Start-FixRun {
    param([Parameter(Mandatory)]$Context)
    $fix = $Context.Fix
    Set-FixStage -Key 'fix.banner.running' -Arguments @{ command = $Context.Command } -ExpectedMs $fix.ExpectedMs
    # shared with the background run: step number, command and live % (read by Update-FixBanner)
    $Context.Progress = [hashtable]::Synchronized(@{ Step = 0; Total = @($Context.Steps).Count; Label = ''; Percent = $null })
    $script:FixBannerState.Progress = $Context.Progress
    $script:RunningFixSteps = $Context.Steps        # for Invoke-FixEmergencyRestore if the window is closed now
    $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command 'Invoke-FixSteps' `
        -Parameters @{ Steps = $Context.Steps; TimeoutMs = $fix.TimeoutMs; Progress = $Context.Progress }
    Start-UiTask -Job $job -OnDone 'Complete-FixRun' -Context $Context -TimeoutMs ($fix.TimeoutMs + 75000)    # + the guaranteed 60 s of a final Start-Service
}

function Complete-FixRun {
    param($Output, $ErrorText, $Context)
    $script:RunningFixSteps = $null
    $Context.Run = if ($Output) { $Output } else { [pscustomobject]@{ Steps = @(); Success = $false; DurationMs = 0 } }
    $Context.RunError = $ErrorText
    if ($Context.Fix.Kind -ne 'Fix') { Complete-ToolRun -Context $Context; return }
    $delay = $Context.Fix.RecheckDelayMs
    if ($delay -gt 0) {
        Set-FixStage -Key 'fix.banner.waiting' -ExpectedMs $delay
        Start-UiTask -DelayMs $delay -OnDone 'Start-FixRecheck' -Context $Context
    }
    else {
        Start-FixRecheck -Context $Context
    }
}

function Start-FixRecheck {
    param($Output, $ErrorText, $Context)
    $check = @($script:CheckRegistry | Where-Object { $_.Id -eq $Context.Fix.CheckId })[0]
    Set-FixStage -Key 'fix.banner.recheck' -Arguments @{ category = "@category.$($check.Id)" } -ExpectedMs 3000
    $bg = $check.Background
    $job = Start-BackgroundJob -Files $bg.Files -Command $bg.Command -Parameters (Get-BackgroundParameters -Background $bg)
    Start-UiTask -Job $job -OnDone 'Complete-FixRecheck' -Context $Context -TimeoutMs $check.TimeoutMs
}

function Complete-FixRecheck {
    param($Output, $ErrorText, $Context)
    $fix = $Context.Fix
    $check = @($script:CheckRegistry | Where-Object { $_.Id -eq $fix.CheckId })[0]

    $results = if ($Output -and -not $ErrorText) {
        $evaluate = $check.Evaluate
        # the local fixes read CheckFacts: another PC's facts must never reach them
        if ($Context.Agent) { $script:RemoteCheckFacts[$check.Id] = $Output } else { $script:CheckFacts[$check.Id] = $Output }
        @(& $evaluate $Output)
    }
    else {
        @(New-CheckFailedResult -CheckId $check.Id -Id "$($check.Id)-error" -PartKey "category.$($check.Id)" `
                -Message $(if ($ErrorText) { $ErrorText } else { 'No result' }) -Command $check.ManualCommand)
    }
    foreach ($result in $results) {
        $result | Add-Member -NotePropertyName ProducedBy -NotePropertyValue $check.Id -Force
        if ($Context.Agent) { $result.Source = 'Agent' }
    }

    $run = $Context.Run
    $outcome = if (-not $run.Success) { 'failed' }
    elseif ($Context.ResultId) {
        $same = @($results | Where-Object { $_.Id -eq $Context.ResultId })[0]
        if (-not $same -or $same.Severity -in 'OK', 'Info') { 'fixed' } else { 'still' }
    }
    elseif (@($results | Where-Object { $_.Severity -in 'Critical', 'Warning' }).Count) { 'still' }
    else { 'ok' }

    $exitCodes = Get-StepExitCodes -Run $run
    # Short output for the log line and the Quick tools box: the text of every step, errors first
    $output = @($run.Steps | ForEach-Object { if ($_.Error) { $_.Error } else { $_.Output } } | Where-Object { $_ }) -join ' / '
    if ($Context.RunError) { $output = "$($Context.RunError) $output" }
    $recheck = Get-RecheckSummary -CheckId $check.Id -Results $results
    # plain-language result of the fix itself (e.g. what SFC found, how much space was freed)
    $summary = if ($fix.Summarize) { & $fix.Summarize $Context $results } else { $null }
    $outputFile = Save-FixOutput -Context $Context -ExitCode $exitCodes -Recheck $recheck
    if ($Context.Agent) { $output = "restore point: $($Context.RestorePoint). $output" }
    Write-ActionLog -FixId $fix.Id -Target $Context.AgentTarget -Command $Context.Command -ExitCode $exitCodes -Result $(if ($summary) { "$outcome; $($summary.Log)" } else { $outcome }) `
        -Recheck $recheck -Output $output -OutputFile $outputFile
    if (-not $Context.ResultId) {
        Set-ToolsResult -FixId $fix.Id -Outcome $outcome -CheckId $check.Id -Results $results -Output $output -Time $Context.Started
    }

    # Some settings can be refused or silently ignored (tamper protection, company policy): say so clearly.
    # Only when the problem is really still there (a failed command on an already-good PC needs no story).
    $problemRemains = @($results | Where-Object { $_.Severity -in 'Critical', 'Warning' }).Count -gt 0
    if ($fix.StillExplainKey -and ($outcome -eq 'still' -or ($outcome -eq 'failed' -and $problemRemains))) {
        Write-ActionLog -FixId $fix.Id -Result 'not applied: explained to the user (tamper protection / policy / other antivirus)'
        [void](Show-ConfirmDialog -Title (Get-Text -Key 'fix.notAppliedTitle' -Arguments @{ title = "@fixes.$($fix.Id).title" }) `
                -Message (Get-Text -Key $fix.StillExplainKey) -ConfirmText (Get-Text -Key 'dialog.ok'))
    }

    $script:FixHistory.Add([pscustomobject]@{
            Time = $Context.Started; FixId = $fix.Id; Command = $Context.Command
            ExitCode = $exitCodes; Outcome = $outcome; ResultId = $Context.ResultId
            Recheck = $recheck; Output = (ConvertTo-OneLine -Text $output -Max 300)    # for the HTML report
            RecheckCheckId = $check.Id; RecheckTotal = @($results).Count
            RecheckOk = @($results | Where-Object { $_.Severity -in 'OK', 'Info' }).Count
            Target = $Context.AgentTarget
        })
    if ($Context.ResultId) {
        if ($Context.Agent) { $script:AgentFixOutcomes[$Context.ResultId] = $outcome } else { $script:FixOutcomes[$Context.ResultId] = $outcome }
    }

    # before / after: the card as it was, against the results of the re-check (local and agent fixes; Quick tools have no card)
    $before = if ($Context.ResultId -and $script:LastScan) { @($script:LastScan.Results | Where-Object { $_.Id -eq $Context.ResultId }) } else { @() }
    Set-SystemHeader -Info (Get-SystemInfo)              # the check refreshed the live header values
    Update-CategoryResults -CheckId $check.Id -Results $results      # the health score is counted again here, from the re-check
    if ($Context.ResultId -and $script:LastScan) { Set-FixCompare -FixId $fix.Id -Before $before -After @($script:LastScan.Results) -Time $Context.Started }
    Complete-FixFlow -OutcomeKey $outcome

    if ($Context.ResultId) {
        $card = @($script:UI.ResultsPanel.Children | Where-Object { $_.Tag.Id -eq $Context.ResultId })[0]
        if ($card) {
            Switch-CardExpanded -Card $card
            $card.BringIntoView()
        }
    }
    if ($summary) {
        [void](Show-ConfirmDialog -Title (Get-Text -Key "fixes.$($fix.Id).title") -Message (Get-Text -Key $summary.Key -Arguments $summary.Arguments) `
                -Notes @($summary.Notes | Where-Object { $_ } | ForEach-Object { Get-Text -Key $_ -Arguments $summary.Arguments }) -ConfirmText (Get-Text -Key 'dialog.ok'))
    }
}

# The fixes to report with a scan: of the PC it describes, and no other's.
function Get-ScanFixHistory {
    param($Context)
    $target = if ($Context -and $Context.Source -ne 'Local') { $Context.TargetHost } else { $null }
    @($script:FixHistory | Where-Object { [string]$_.Target -eq [string]$target })
}

# Elapsed time in the progress banner: "42 s", "12 min 5 s" (long repairs).
function Get-ElapsedText {
    param([double]$Milliseconds)
    $seconds = [int]($Milliseconds / 1000)
    if ($seconds -lt 60) { return Get-Text -Key 'fix.banner.elapsed' -Arguments @{ seconds = $seconds } }
    return Get-Text -Key 'time.unitMin' -Arguments @{ m = [int][math]::Floor($seconds / 60); s = $seconds % 60 }
}

# Open / Report tools: nothing was changed, so no re-check. A report is opened when it was created.
function Complete-ToolRun {
    param([Parameter(Mandatory)]$Context)
    $fix = $Context.Fix
    $run = $Context.Run
    $exitCodes = Get-StepExitCodes -Run $run
    $output = @($run.Steps | ForEach-Object { if ($_.Error) { $_.Error } else { $_.Output } } | Where-Object { $_ }) -join ' / '
    if ($Context.RunError) { $output = "$($Context.RunError) $output" }

    $outcome = if ($run.Success) { 'done' } else { 'failed' }
    $result = $outcome
    $shown = $output
    if ($fix.Kind -eq 'Report') {
        # only ever opens the file this tool just wrote into PC Scanner's own reports folder
        $file = $Context.ReportFile
        $inReports = $file -and [IO.Path]::GetFullPath($file).StartsWith([IO.Path]::GetFullPath($script:Paths.Reports), [StringComparison]::OrdinalIgnoreCase)
        if ($run.Success -and $inReports -and (Test-Path -LiteralPath $file)) {
            Start-Process -FilePath $file
            $result = "done; report opened: $file"
            $shown = $file
        }
        else { $outcome = 'failed'; $result = 'failed: report file was not created' }
    }
    $outputFile = if ($fix.Kind -eq 'Report') { Save-FixOutput -Context $Context -ExitCode $exitCodes -Recheck '-' } else { $null }
    Write-ActionLog -FixId $fix.Id -Command $Context.Command -ExitCode $exitCodes -Result $result -Output $output -OutputFile $outputFile
    if ($fix.Kind -eq 'Restart' -and $run.Success) {
        # Windows restarts in 60 s: show the countdown; "Cancel restart" runs shutdown /a
        $cancelled = Show-RestartCountdown -Seconds 60
        if ($cancelled) { $outcome = 'cancelled' }
    }

    $script:FixHistory.Add([pscustomobject]@{
            Time = $Context.Started; FixId = $fix.Id; Command = $Context.Command
            ExitCode = $exitCodes; Outcome = $outcome; ResultId = $Context.ResultId
            Recheck = $null; Output = (ConvertTo-OneLine -Text $output -Max 300)
        })
    if (-not $Context.ResultId) { Set-ToolsResult -FixId $fix.Id -Outcome $outcome -Output $shown -Time $Context.Started }
    Complete-FixFlow -OutcomeKey $outcome
}

# 60 s countdown after "shutdown /r /t 60". Returns $true when the user cancelled the restart in time
# ("shutdown /a", run through the allowlisted runner and logged).
function Show-RestartCountdown {
    param([int]$Seconds = 60)
    $ui = Import-Xaml -Path $script:Paths.ConfirmXaml
    $dialog = $ui.Root
    $dialog.Resources.MergedDictionaries.Add($script:UI.Root.Resources)
    $dialog.Owner = $script:UI.Root
    $dialog.Title = Get-Text -Key 'app.title'
    $ui.TitleText.Text = Get-Text -Key 'fix.restart.title'
    $ui.NotesBox.Visibility = 'Collapsed'
    $ui.CommandSection.Visibility = 'Collapsed'
    $ui.ConfirmText.Text = Get-Text -Key 'fix.restart.cancel'
    $ui.CancelText.Text = Get-Text -Key 'fix.restart.continue'
    $ui.MessageText.Text = Get-Text -Key 'fix.restart.text' -Arguments @{ seconds = $Seconds }
    $ui.ConfirmButton.add_Click({ param($sender, $e) [Windows.Window]::GetWindow($sender).DialogResult = $true })
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromSeconds(1)
    $timer.Tag = @{ Dialog = $dialog; Message = $ui.MessageText; Left = $Seconds }
    $timer.add_Tick({
        param($sender, $e)
        $state = $sender.Tag
        $state.Left--
        if ($state.Left -le 0) { $sender.Stop(); $state.Dialog.DialogResult = $false; return }
        $state.Message.Text = Get-Text -Key 'fix.restart.text' -Arguments @{ seconds = $state.Left }
    })
    $timer.Start()
    if (Initialize-NativeMethods) { Set-DarkTitleBar -Window $dialog }
    $cancel = [bool]$dialog.ShowDialog()
    $timer.Stop()
    if (-not $cancel) { Write-ActionLog -FixId 'restartPc' -Result 'countdown not cancelled: Windows restarts the PC'; return $false }

    $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command 'Invoke-FixSteps' `
        -Parameters @{ Steps = @(@{ File = 'shutdown.exe'; Args = @('/a') }); TimeoutMs = 10000 }
    [void]$job.Handle.AsyncWaitHandle.WaitOne(12000)
    $run = try { Receive-BackgroundJob -Job $job } catch { $null }
    if ($run -and $run.Success) {
        Write-ActionLog -FixId 'restartPc' -Command 'shutdown /a' -ExitCode '0' -Result 'restart cancelled by user'
        return $true
    }
    Write-ActionLog -FixId 'restartPc' -Command 'shutdown /a' -Result 'restart could NOT be cancelled'
    [void](Show-ConfirmDialog -Title (Get-Text -Key 'fix.restart.title') -Message (Get-Text -Key 'fix.restart.cancelFailed') -ConfirmText (Get-Text -Key 'dialog.ok'))
    return $false
}

# Replaces the cards of one check in the current scan with fresh results.
function Update-CategoryResults {
    param([Parameter(Mandatory)][string]$CheckId, [object[]]$Results)
    $scan = $script:LastScan
    if (-not $scan) { return }
    $kept = @($scan.Results | Where-Object { $_.ProducedBy -ne $CheckId })
    $scan.Results = Sort-ScanResults -Results ($kept + @($Results))
    Show-ScanResults -Results $scan.Results
}

# ============================================================================
#  Before / after: what the re-check of a fix (or of "Fix all safe issues") changed
# ============================================================================
# Pure. -Before = the cards the fix(es) were meant for, as they were before; only problems (Critical / Warning) count.
# -After = the results after the re-check. Per problem: fixed (now OK / Info, or gone after a re-check that worked),
# remains (still Critical / Warning), unverified (its check could not run: never claimed as fixed).
function Get-FixComparison {
    param([AllowEmptyCollection()][AllowNull()][object[]]$Before, [AllowEmptyCollection()][AllowNull()][object[]]$After)
    $seen = @{}
    $items = foreach ($old in @($Before | Where-Object { $_ -and $_.Severity -in 'Critical', 'Warning' })) {
        if ($seen.ContainsKey($old.Id)) { continue }
        $seen[$old.Id] = $true
        $now = @($After | Where-Object { $_ -and $_.Id -eq $old.Id })[0]
        $state = if ($now) {
            if ($now.Severity -in 'OK', 'Info') { 'fixed' } elseif ($now.Severity -eq 'Unknown') { 'unverified' } else { 'remains' }
        }
        elseif (@($After | Where-Object { $_ -and $_.CheckId -eq $old.CheckId -and $_.Severity -eq 'Unknown' }).Count) { 'unverified' }
        else { 'fixed' }
        [pscustomobject]@{ Id = $old.Id; State = $state; Before = $old; After = $now }
    }
    $items = @($items)
    $fixed = @($items | Where-Object { $_.State -eq 'fixed' }).Count
    [pscustomobject]@{
        Total     = $items.Count
        Fixed     = $fixed
        Remaining = $items.Count - $fixed
        Items     = $items
        Kind      = $(if (-not $items.Count) { 'empty' } elseif ($fixed -eq $items.Count) { 'all' } elseif ($fixed) { 'partial' } else { 'none' })
    }
}

# Ukrainian has three plural forms (1 / 2-4 / 5+, but 11-14 are "many"); English two.
function Get-PluralForm {
    param([int]$Count, [string]$Language = $script:Language)
    $n = [math]::Abs($Count)
    if ($Language -eq 'uk') {
        if ($n % 10 -eq 1 -and $n % 100 -ne 11) { return 'one' }
        if ($n % 10 -ge 2 -and $n % 10 -le 4 -and ($n % 100 -lt 12 -or $n % 100 -gt 14)) { return 'few' }
        return 'many'
    }
    if ($n -eq 1) { 'one' } else { 'many' }
}

# Pure: the headline of the summary card as a text key + arguments + colour, so it follows a language switch.
function Get-FixComparisonTitle {
    param([Parameter(Mandatory)]$Comparison, [string]$Language = $script:Language)
    $arguments = @{ fixed = $Comparison.Fixed; total = $Comparison.Total; left = $Comparison.Remaining; n = $Comparison.Total }
    switch ($Comparison.Kind) {
        'all' {
            $key = if ($Comparison.Total -eq 1) { 'fix.compare.single' } else { "fix.compare.all.$(Get-PluralForm -Count $Comparison.Total -Language $Language)" }
            [pscustomobject]@{ Key = $key; Arguments = $arguments; Brush = 'OKBrush' }
        }
        'partial' { [pscustomobject]@{ Key = 'fix.compare.partial'; Arguments = $arguments; Brush = 'WarningBrush' } }
        default { [pscustomobject]@{ Key = 'fix.compare.none'; Arguments = $arguments; Brush = 'CriticalBrush' } }
    }
}

# Kept as data (the comparison + which fix + when), so the card follows language switches. Hidden by a new scan.
function Set-FixCompare {
    param([Parameter(Mandatory)][string]$FixId, [object[]]$Before, [object[]]$After, [datetime]$Time = (Get-Date))
    $comparison = Get-FixComparison -Before $Before -After $After
    $script:FixCompare = if ($comparison.Kind -eq 'empty') { $null } else { [pscustomobject]@{ FixId = $FixId; Time = $Time; Comparison = $comparison } }
    if ($script:FixCompare) {
        Write-Log ('Before / after ({0}): fixed {1} of {2}, {3} left.' -f $FixId, $comparison.Fixed, $comparison.Total, $comparison.Remaining)
    }
    Update-FixCompare
}

$script:FixCompareStateBrush = @{ fixed = 'OKBrush'; remains = 'WarningBrush'; unverified = 'TextSecondaryBrush' }

function Update-FixCompare {
    $ui = $script:UI
    if (-not $ui -or -not $ui.FixCompare) { return }
    $s = $script:FixCompare
    if (-not $s) { $ui.FixCompare.Visibility = 'Collapsed'; return }
    $comparison = $s.Comparison
    $title = Get-FixComparisonTitle -Comparison $comparison
    $ui.FixCompareTitle.Text = Get-Text -Key $title.Key -Arguments $title.Arguments
    $ui.FixCompareTitle.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $title.Brush)
    $ui.FixCompareIcon.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $title.Brush)
    $time = $s.Time.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture)
    $ui.FixCompareSubtitle.Text = if ($s.FixId -eq 'fixAllSafe') { Get-Text -Key 'fix.compare.afterBatch' -Arguments @{ time = $time } }
    else { Get-Text -Key 'fix.compare.afterOne' -Arguments @{ title = "@fixes.$($s.FixId).title"; time = $time } }
    $ui.FixCompareList.Children.Clear()
    # fixed first, then what is left
    foreach ($item in @($comparison.Items | Sort-Object { if ($_.State -eq 'fixed') { 0 } else { 1 } })) {
        $line = New-Object Windows.Controls.TextBlock
        $line.TextWrapping = 'Wrap'
        $line.Margin = [Windows.Thickness]::new(0, 1, 0, 1)
        $label = New-Object Windows.Documents.Run (Get-Text -Key "fix.compare.state.$($item.State)")
        $label.FontWeight = [Windows.FontWeights]::SemiBold
        $label.SetResourceReference([Windows.Documents.TextElement]::ForegroundProperty, $script:FixCompareStateBrush[$item.State])
        [void]$line.Inlines.Add($label)
        # the problem as it was (a fixed card may be gone, or now say the opposite)
        [void]$line.Inlines.Add((New-Object Windows.Documents.Run ('   ' + (Get-ResultText -Result $item.Before -Field 'title'))))
        [void]$ui.FixCompareList.Children.Add($line)
    }
    $ui.FixCompare.Visibility = 'Visible'
}

function Hide-FixCompare {
    $script:FixCompare = $null
    Update-FixCompare
}

# Closing the window in the middle of "ipconfig /release" could leave the PC offline.
function Confirm-CloseDuringFix {
    if (-not $script:FixInProgress) { return $true }
    $close = Show-ConfirmDialog -Title (Get-Text -Key 'fix.closeTitle') -Message (Get-Text -Key 'fix.closeText') `
        -ConfirmText (Get-Text -Key 'fix.closeAnyway') -CancelText (Get-Text -Key 'fix.closeWait')
    if ($close) { Invoke-FixEmergencyRestore }
    return $close
}

# Closing PC Scanner ends the background run in the middle: whatever the running fix would bring back at
# its end (services it starts again, the IP address after "ipconfig /release") is restored right now.
function Invoke-FixEmergencyRestore {
    $steps = @($script:RunningFixSteps)
    if (-not $steps.Count) { return }
    foreach ($step in @($steps | Where-Object { $_.Cmdlet -in 'Start-Service', 'Restart-Service' })) {
        $name = [string]$step.Parameters.Name
        try {
            $service = Get-Service -Name $name -ErrorAction Stop
            if ($service.Status -eq 'StopPending') { $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(20)) }
            if ((Get-Service -Name $name).Status -ne 'Running') { Start-Service -Name $name -ErrorAction Stop }
            Write-ActionLog -FixId 'closed-during-fix' -Result "service $name running again (PC Scanner was closed during a fix)"
        }
        catch { Write-ActionLog -FixId 'closed-during-fix' -Result "service $name could NOT be started again: $($_.Exception.Message)" }
    }
    if (@($steps | Where-Object { $_.File -eq 'ipconfig.exe' -and @($_.Args) -contains '/release' }).Count) {
        try {
            [void](& (Join-Path ([Environment]::SystemDirectory) 'ipconfig.exe') /renew)
            Write-ActionLog -FixId 'closed-during-fix' -Result 'ipconfig /renew run (PC Scanner was closed during a fix)'
        }
        catch { }
    }
}
