<#
    SAFETY FRAMEWORK for fixes (UI thread side). Reused by every future fix.

    Invoke-Fix walks every fix through the same steps (one fix at a time, never during a scan):
      1. allowlist      only ids registered with New-FixDefinition (src\fixes\*.Fixes.ps1) can run
      2. admin          fixes that need Administrator are refused with an explanation otherwise
      3. confirm        dialog: what happens in plain words + the exact command; "Run fix" / "Cancel"
      4. restore point  before the first fix of the session: asks before turning System Protection
                        on, says so when Windows' 24 h limit applies, asks whether to continue on errors
      5. run            each step that changes the PC in a process of its own in a Job Object (Fix.Run.ps1, Fix.Job.ps1).
                        A destructive step whose stop cannot be confirmed = "stop not confirmed": no re-check, fixes
                        wait for a restart. Any other step that times out = failed, re-checked, nothing is blocked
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
        # Quick tools tier: free = in the Quick tools strip; pro = kept and still offered on its cards, but out of the
        # strip until licence gating (v1.2, $script:QuickToolsTiers); filler = only opens a Windows window or starts a
        # program, so never in the strip - only on the cards it belongs to.
        [Parameter(Mandatory)][ValidateSet('free', 'pro', 'filler')][string]$Tier,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Steps,      # empty when -StepsForItems builds them
        [ValidateSet('low', 'medium', 'high')][string]$Risk = 'low',
        # Can it be taken back? Separate from -Risk: a short, harmless-looking fix can still delete for good.
        #   reversible  a setting that can be switched back
        #   deletes     deletes for good: neither "Undo changes" nor a restore point brings it back
        #   removes     wipes settings without a full copy: to be treated as permanent
        #   mayRemove   hands over to something that may delete or quarantine what it finds (Defender)
        #   noUndo      deletes nothing by itself, but there is no way back to promise (the default: promises nothing)
        [ValidateSet('reversible', 'deletes', 'removes', 'mayRemove', 'noUndo')][string]$Reversal = 'noUndo',
        [switch]$NeedsAdmin,
        [switch]$NeedsReboot,
        [switch]$MayDropNetwork,
        [string[]]$OfferedFor = @(),
        [int]$ExpectedMs = 3000,
        [int]$TimeoutMs = 30000,
        [int]$RecheckDelayMs = 0,
        [string]$NoteKey,            # extra warning in the confirmation dialog
        [string]$StillExplainKey,    # explanation shown when the re-check says it did not help
        [string[]]$StillKeys = @(),  # cards that mean "did not help" although they are only Info (OneDrive off after a restart of it)
        # Fix = changes something (restore point + re-check). Open = only opens a Windows tool.
        # Report = creates a file in reports\ and opens it. Open/Report skip restore point and re-check.
        # Restart = restarts the PC (no restore point, no re-check; a countdown that can be cancelled).
        # App = starts something of PC Scanner itself that only reads (e.g. the Drivers step): -AppAction runs at once,
        # no confirmation, no restore point, no re-check; never a change to the PC (so "view only" does not block it).
        [ValidateSet('Fix', 'Open', 'Report', 'Restart', 'App')][string]$Kind = 'Fix',
        [scriptblock]$AppAction,     # App: gets the result id of the card it was pressed on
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
        # ONE choice that exists only on this PC (e.g. which driver for a device): radio buttons, never ticks. Returns a
        # hashtable @{ Caption; Options = [ordered]@{ value = 'text' }; Selected = value or $null; Message = own text
        # instead of fixes.<Id>.what; Notes = @(lines shown first); Acknowledge = text of a box that must be ticked }, or
        # $null / no options = nothing to choose (said as with -DynamicItems). -StepsForItems gets the one value chosen.
        # Nothing chosen, or the box left unticked = nothing runs. Never in "Fix all safe issues".
        [scriptblock]$DynamicChoice,
        # Other checks read again after the fix, BEFORE its own re-check (so its summary sees them), each shown again:
        # e.g. the driver updates after a driver was installed. Only on this PC. One that cannot be read says so.
        [string[]]$AlsoRecheck = @(),
        # A question that must be answered "yes" after the confirmation, e.g. "Teams is running - close it?":
        # returns @{ Key = '<text key prefix: .title/.text/.yes>'; Log = '<yes>'; LogNo = '<no>' }, or $null when nothing to ask.
        [scriptblock]$Ask,
        # After the choice dialog, before anything runs: gets the ticked values, returns the ones to run ($null or none =
        # cancelled). E.g. "close the browser first" - it asks the person, it never changes anything itself.
        [scriptblock]$BeforeRun,
        # When the pre-check says "too little free space" ('fix.precheck.space'): this fix (a disk cleanup) is offered
        # right there as "Free up space now", and afterwards the free space is read again (Maintenance.Fixes.ps1).
        [string]$SpaceFixId,
        # A restore point made in THIS session is a must (driver installs): never "continue without it". Not created
        # (error, System Protection left off, Windows' 24 h limit) = the fix does not run, and the person is told why.
        [switch]$RequiresRestorePoint
    )
    $script:FixRegistry[$Id] = [pscustomobject]@{
        Id             = $Id
        CheckId        = $CheckId
        Tier           = $Tier
        Steps          = $Steps
        Risk           = $Risk
        Reversal       = $Reversal
        NeedsAdmin     = [bool]$NeedsAdmin
        NeedsReboot    = [bool]$NeedsReboot
        MayDropNetwork = [bool]$MayDropNetwork
        OfferedFor     = $OfferedFor
        ExpectedMs     = $ExpectedMs
        TimeoutMs      = $TimeoutMs
        RecheckDelayMs = $RecheckDelayMs
        NoteKey        = $NoteKey
        StillExplainKey = $StillExplainKey
        StillKeys      = $StillKeys
        Kind           = $Kind
        AppAction      = $AppAction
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
        DynamicChoice  = $DynamicChoice
        AlsoRecheck    = @($AlsoRecheck | Where-Object { $_ })
        Ask            = $Ask
        BeforeRun      = $BeforeRun
        SpaceFixId     = $SpaceFixId
        RequiresRestorePoint = [bool]$RequiresRestorePoint
    }
}

# Deletes or removes for good: logged before it starts (Write-DeletionStart) and labelled everywhere it is confirmed.
function Test-FixDeletes {
    param($Fix)
    [bool]($Fix -and $Fix.Reversal -in 'deletes', 'removes', 'mayRemove')
}

# The risk lines of a confirmation. A fix that deletes starts with that, and never gets a "low risk" line.
function Get-FixRiskNotes {
    param([Parameter(Mandatory)]$Fix)
    $reversal = if ($Fix.Reversal) { $Fix.Reversal } else { 'noUndo' }
    if (Test-FixDeletes -Fix $Fix) {
        [string][char]0x26A0 + ' ' + (Get-Text -Key "fix.risk.$reversal")
        if ($Fix.Risk -ne 'low') { Get-Text -Key "fix.risk.$($Fix.Risk)" }
        return
    }
    Get-Text -Key "fix.risk.$($Fix.Risk)"
    Get-Text -Key "fix.risk.$reversal"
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
            elseif ($_.StopUnconfirmed) { 'stop-not-confirmed' }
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

# For tools that do not depend on a card being offered: does the last scan show this finding (-Accepted: as "my setting")?
function Test-FindingInLastScan {
    param([Parameter(Mandatory)][string]$TextKey, [switch]$Accepted)
    if (-not $script:LastScan) { return $false }
    foreach ($result in @($script:LastScan.Results | Where-Object { $_ -and $_.Source -eq 'Live' -and $_.TextKey -eq $TextKey })) {
        if (-not $Accepted -or ($result.PSObject.Properties['Acknowledged'] -and $result.Acknowledged)) { return $true }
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
        [string]$Target,     # another PC it ran on, through its agent
        [switch]$PassThru    # $true = the line is in the log, $false = it could not be written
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
        Add-Content -LiteralPath $file -Value ($parts -join ' | ') -Encoding UTF8 -ErrorAction Stop
        if ($PassThru) { return $true }
    }
    catch {
        Write-Log -Level ERROR -Message "Action log could not be written: $($_.Exception.Message)"
        if ($PassThru) { return $false }
    }
}

# A deletion is never unlogged: its line is written BEFORE it starts, and without that line it does not start.
# The line says "starting", never "done": what really happened is logged when the result is known.
function Write-DeletionStart {
    param([Parameter(Mandatory)][string]$FixId, [string]$Command, [string]$Target)
    $known = $script:FixRegistry[$FixId]
    $what = if ($known -and $known.Reversal -eq 'mayRemove') { 'may delete or quarantine what it finds' } else { 'deletes or removes for good' }
    $written = Write-ActionLog -FixId $FixId -Target $Target -Command $Command -Result "starting: $what (result follows)" -PassThru
    return ($written -ne $false)
}

function Show-NotLogged {
    [void](Show-ConfirmDialog -Title (Get-Text -Key 'fix.notLoggedTitle') -Message (Get-Text -Key 'fix.notLoggedText') -ConfirmText (Get-Text -Key 'dialog.ok'))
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
            if ($step.Error) { $lines.Add([string]$step.Error) }
            if ($step.Output -or -not $step.Error) { $lines.Add([string]$step.Output) }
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
# -Control: the job changes the PC (the hashtable cancels it). Nothing else starts until it has ended; if this window
# has to give up on it, that is a failure - and a block only when a destructive step was running (Control.Blocks).
# $OnDone is the NAME of a function with parameters -Output -ErrorText -Context.
function Start-UiTask {
    param($Job, [int]$DelayMs = 0, [Parameter(Mandatory)][string]$OnDone, [hashtable]$Context = @{}, [int]$TimeoutMs = 60000, [hashtable]$Control)
    $script:UiTasks.Add(@{
            Job       = $Job
            Control   = $Control
            DueAt     = $(if ($Job) { $null } else { (Get-Date).AddMilliseconds($DelayMs) })
            OnDone    = $OnDone
            Context   = $Context
            TimeoutMs = $TimeoutMs
        })
    $script:TaskTimer.Start()
}

# Each task on its own: one that fails takes nobody else with it, and every failure is in the log.
#   the job failed / timed out / could not be polled   its continuation gets the error (it knows how to end its flow)
#   the continuation itself threw                      only this task is dropped, and the fix it belonged to is closed
function Step-UiTasks {
    # Paused while continuations run: their dialogs pump messages and would re-enter this tick.
    $script:TaskTimer.Stop()
    $broken = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($task in $script:UiTasks.ToArray()) {    # snapshot; @($list) throws "Argument types do not match" in PS 5.1
            if (-not $script:UiTasks.Contains($task)) { continue }      # already done by a tick inside a dialog
            try {
                $output = $null
                $errorText = $null
                $finished = $false
                try {
                    if (-not $task.Job) {
                        $finished = (Get-Date) -ge $task.DueAt
                    }
                    elseif ($task.Job.Handle.IsCompleted) {
                        $finished = $true
                        $output = Receive-BackgroundJob -Job $task.Job
                    }
                    elseif ((Get-BackgroundJobRunningMs -Job $task.Job) -gt $task.TimeoutMs) {
                        $finished = $true
                        $errorText = Get-Text -Key 'fix.timeout'
                        Write-UiTaskFailure -Task $task -What 'timed out'
                        if ($null -ne $task.Control) { $output = New-GivenUpRun -Task $task }
                        Stop-BackgroundJob -Job $task.Job
                    }
                }
                catch {
                    $alreadyDone = $finished
                    $finished = $true
                    if (-not $errorText) { $errorText = $_.Exception.Message }
                    Write-UiTaskFailure -Task $task -What "failed: $($_.Exception.Message)"
                    if ($task.Job -and -not $alreadyDone) {
                        if ($null -ne $task.Control) { $output = New-GivenUpRun -Task $task }
                        try { Stop-BackgroundJob -Job $task.Job } catch { Write-UiTaskFailure -Task $task -What "could not be stopped: $($_.Exception.Message)" }
                    }
                }
                if ($finished) {
                    [void]$script:UiTasks.Remove($task)
                    & $task.OnDone -Output $output -ErrorText $errorText -Context $task.Context
                }
            }
            catch {
                $failure = $_
                [void]$script:UiTasks.Remove($task)
                $broken.Add($failure)
                Write-UiTaskFailure -Task $task -What "continuation failed, only this task is dropped: $($failure.Exception.Message)"
                try { Close-BrokenFixFlow -Task $task -Message $failure.Exception.Message }
                catch { Write-UiTaskFailure -Task $task -What "its fix could not be closed: $($_.Exception.Message)" }
            }
        }
        try { Update-FixBanner } catch { Write-Log -Level ERROR -Message "Fix banner: $($_.Exception.Message)" }
    }
    finally {
        if ($script:UiTasks.Count -gt 0) { $script:TaskTimer.Start() }
    }
    # last: the dialogs pump messages, and the tasks that are left must already be polled again
    foreach ($failure in $broken.ToArray()) {
        try { Show-AppError -ErrorRecord $failure } catch { Write-Log -Level ERROR -Message "Error could not be shown: $($_.Exception.Message)" }
    }
}

# The window gave up on a job that changes the PC. The job still ends its processes, and holds the gate until it has.
function New-GivenUpRun {
    param([Parameter(Mandatory)]$Task)
    if ($Task.Control.Blocks) {
        Set-StopUnconfirmed -What ([string]$Task.OnDone)
        return [pscustomobject]@{ Steps = @(); Success = $false; StopUnconfirmed = $true; DurationMs = 0 }
    }
    $step = [pscustomobject]@{
        Command = [string]$Task.Control.Label; ExitCode = $null; TimedOut = $true; Stopped = $false; Skipped = $false; Output = ''
        Error = "Failed: the window's time limit ran out; the end was not confirmed. Fixes are not blocked."; Reason = 'timeoutUnverified'
    }
    [pscustomobject]@{ Steps = @($step); Success = $false; StopUnconfirmed = $false; DurationMs = 0 }
}

function Write-UiTaskFailure {
    param($Task, [string]$What)
    $fix = if ($Task.Context -and $Task.Context.Fix) { " (fix $($Task.Context.Fix.Id))" } else { '' }
    Write-Log -Level ERROR -Message ('Background task {0}{1} {2}' -f $Task.OnDone, $fix, (Hide-SpacePaths -Text $What))
}

# Does the task carry a fix flow (the one that holds the window busy)?
function Test-UiTaskOwnsFix {
    param($Task)
    [bool](($Task.Context -and $Task.Context.Fix) -or $Task.OnDone -in 'Complete-UndoList', 'Complete-UndoRestore')
}

# A continuation threw in the middle of a fix: the fix is not left orphaned. What ran is in the action log and the
# history as "not verified", what it had stopped is started again, and the window is free. A fix flow that still has a
# task of its own is left alone.
function Close-BrokenFixFlow {
    param([Parameter(Mandatory)]$Task, [string]$Message)
    if (-not $script:FixInProgress -or -not (Test-UiTaskOwnsFix -Task $Task)) { return }
    foreach ($other in $script:UiTasks.ToArray()) { if (Test-UiTaskOwnsFix -Task $other) { return } }
    try {
        $context = $Task.Context
        $fixId = if ($context.Fix) { [string]$context.Fix.Id } else { 'undoChanges' }
        Write-ActionLog -FixId $fixId -Command $context.Command -Result "internal error, result not verified: $(ConvertTo-OneLine -Text (Hide-SpacePaths -Text $Message) -Max 160)"
        $ran = if ($context.Items) { @($context.Items | Where-Object { $_.Run }) }
        elseif ($context.Run) { @([pscustomobject]@{ Fix = $context.Fix; Started = $context.Started; Command = $context.Command; Run = $context.Run; ResultIds = @($context.ResultId) }) }
        foreach ($item in @($ran | Where-Object { $_ })) {
            $logged = $false
            foreach ($entry in $script:FixHistory.ToArray()) { if ($entry.FixId -eq $item.Fix.Id -and $entry.Time -eq $item.Started) { $logged = $true } }
            if ($logged) { continue }
            $codes = Get-StepExitCodes -Run $item.Run
            Write-ActionLog -FixId $item.Fix.Id -Command $item.Command -ExitCode $codes -Result 'ran; result not verified (internal error afterwards)'
            $script:FixHistory.Add([pscustomobject]@{
                    Time = $item.Started; FixId = $item.Fix.Id; Command = $item.Command; ExitCode = $codes
                    Outcome = 'unverified'; ResultId = @($item.ResultIds)[0]; Recheck = $null; Output = ''; Target = $context.AgentTarget
                })
        }
        if ($script:RunningFixSteps) { Invoke-FixEmergencyRestore -Cause 'its result could not be handled' }
    }
    finally {
        $script:RunningFixSteps = $null
        $script:FixBannerState = $null
        $script:FixInProgress = $false      # first: also when the window cannot be updated
        Set-FixBusy $false
    }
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
    # the driver installs are part of the Guardian subscription: a small, calm tag says so (information only)
    if ($script:GuardianOfferFixIds -and $script:GuardianOfferFixIds -contains $Fix.Id) {
        $tag = New-Object Windows.Controls.Border
        $tag.Margin = [Windows.Thickness]::new(8, 0, 0, 0)
        $tag.Padding = [Windows.Thickness]::new(6, 1, 6, 1)
        $tag.CornerRadius = [Windows.CornerRadius]::new(4)
        $tag.VerticalAlignment = 'Center'
        $tag.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, 'ProTagBrush')
        $tag.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty, 'ProTagStrokeBrush')
        $tag.BorderThickness = [Windows.Thickness]::new(1)
        # PRO unlocked on this PC (setup\ProUnlock.ps1): "PRO ✓" - it works here; locked: "PRO - Guardian", as before
        $unlocked = Test-ProUnlocked
        $tag.SetResourceReference([Windows.FrameworkElement]::ToolTipProperty, $(if ($unlocked) { 'fix.guardianTagActiveTip' } else { 'fix.guardianTagTip' }))
        $tagText = New-Object Windows.Controls.TextBlock
        $tagText.FontSize = 10.5
        $tagText.FontWeight = [Windows.FontWeights]::SemiBold
        $tagText.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, $(if ($unlocked) { 'fix.guardianTagActive' } else { 'fix.guardianTag' }))
        $tagText.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'ProTagTextBrush')
        $tag.Child = $tagText
        $tag.Tag = 'GuardianTag'
        [void]$row.Children.Add($tag)
    }

    if ($Wide) {
        # a Quick tools tile: the icon, then the title and its short text in one column, both wrapping - a long title
        # (Ukrainian ones are) goes on to a second line instead of being cut off, at any tile width
        $title.FontWeight = [Windows.FontWeights]::SemiBold
        $title.TextWrapping = 'Wrap'
        $short = New-Object Windows.Controls.TextBlock
        $short.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, "fixes.$($Fix.Id).short")
        $short.TextWrapping = 'Wrap'
        $short.FontSize = 11
        $short.Opacity = 0.75
        $short.Margin = [Windows.Thickness]::new(0, 2, 0, 0)
        $row.Children.Clear()
        $icon.VerticalAlignment = 'Top'
        $icon.Margin = [Windows.Thickness]::new(0, 2, 8, 0)
        $text = New-Object Windows.Controls.StackPanel
        [void]$text.Children.Add($title)
        [void]$text.Children.Add($short)
        [Windows.Controls.Grid]::SetColumn($text, 1)
        $content = New-Object Windows.Controls.Grid
        foreach ($width in @([Windows.GridLength]::Auto, [Windows.GridLength]::new(1, 'Star'))) {
            $column = New-Object Windows.Controls.ColumnDefinition
            $column.Width = $width
            $content.ColumnDefinitions.Add($column)
        }
        [void]$content.Children.Add($icon)
        [void]$content.Children.Add($text)
        $button.Content = $content
        $button.HorizontalContentAlignment = 'Stretch'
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

# The tiers shown in the Quick tools strip. v1.1: free only. Where PRO is unlocked (setup\ProUnlock.ps1) 'pro' too;
# the driver installs never (one device, one driver, from its own card).
$script:QuickToolsTiers = @('free')

# A fix locked by PRO - Guardian on this PC: one of the three driver installs, and PRO not unlocked.
function Test-ProLockedFix {
    param([Parameter(Mandatory)]$Fix)
    [bool]($script:GuardianOfferFixIds -contains $Fix.Id -and -not (Test-ProUnlocked))
}

function Get-QuickToolsTiers {
    @($script:QuickToolsTiers) + $(if ((Test-ProUnlocked) -and $script:QuickToolsTiers -notcontains 'pro') { @('pro') } else { @() })
}

function Initialize-ToolsPanel {
    $ui = $script:UI
    $ui.ToolsList.Children.Clear()
    $tiers = @(Get-QuickToolsTiers)
    foreach ($fix in $script:FixRegistry.Values) {
        if ($script:GuardianOfferFixIds -contains $fix.Id) { continue }
        if ($tiers -contains $fix.Tier -and (Test-FixAvailable -Fix $fix)) {
            $button = New-FixButton -Fix $fix -Wide
            $button.Margin = [Windows.Thickness]::new(0, 0, 8, 6)      # tiles side by side in the strip
            [void]$ui.ToolsList.Children.Add($button)
        }
    }
    if ($ui.ResultsPanel) { Update-FixButtonsEnabled }
    Update-ToolsSection
}

# Quick tools are a strip right above the results (they used to be a collapsed list at the bottom of the scan panel,
# where people did not find them). Shown once a scan of THIS PC has finished - quick or full, home or work - and there
# is a tool to offer; not during a scan, not for another PC's results, not in demo mode.
function Update-ToolsSection {
    $ui = $script:UI
    if (-not $ui.ToolsSection) { return }
    $show = $script:LastScan -and -not $script:IsScanning -and -not $script:DemoMode -and (Test-ScanIsThisPc) -and $ui.ToolsList.Children.Count -gt 0
    $ui.ToolsSection.Visibility = if ($show) { 'Visible' } else { 'Collapsed' }
}

# Quick tools tiles: as many columns as fit at $script:ToolsTileMinWidth each, 1 to 3 (wide window 3, middle 2,
# narrow 1). The tiles share the whole width, so no empty space is left on the right. Pure.
$script:ToolsTileMinWidth = 280
function Get-ToolsColumns {
    param([double]$Width)
    if ($Width -le 0) { return 1 }
    [int][math]::Max(1, [math]::Min(3, [math]::Floor($Width / $script:ToolsTileMinWidth)))
}

# Sets the tile width from the width the list has now (called when the open list changes size).
function Update-ToolsGrid {
    $list = $script:UI.ToolsList
    $width = $list.ActualWidth
    if ($width -le 0) { return }
    $list.ItemWidth = [math]::Floor($width / (Get-ToolsColumns -Width $width))
}

function Switch-ToolsPanel {
    $ui = $script:UI
    $open = $ui.ToolsPanel.Visibility -ne 'Visible'
    $ui.ToolsPanel.Visibility = if ($open) { 'Visible' } else { 'Collapsed' }
    $ui.ToolsChevron.RenderTransform = New-Object Windows.Media.RotateTransform ($(if ($open) { 180 } else { 0 }))
    $ui.ToolsToggleText.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, $(if ($open) { 'tools.hide' } else { 'tools.show' }))
}

# Fix buttons are usable only with the owner's permission, and never during a scan or another fix.
function Update-FixButtonsEnabled {
    $ui = $script:UI
    $enabled = -not $script:FixInProgress -and -not $script:IsScanning -and [bool]$ui.PermissionCheck.IsChecked -and (Test-FixesAllowed)
    $blocked = [bool](Test-FixesBlocked)
    Update-FixBlockedPanel -Blocked $blocked
    # blocked = no fix of this PC; opening a Windows tool, a report and the restart that lifts the block stay
    $held = { param($Tag) $blocked -and $Tag -is [hashtable] -and $Tag.FixId -and $script:FixRegistry[$Tag.FixId].Kind -eq 'Fix' }
    # on an agent's cards the person at that PC has already agreed: the box here is about this PC's owner
    $agentCards = -not $script:FixInProgress -and -not $script:IsScanning -and (Test-AgentFixContext)
    $onCards = $enabled -or $agentCards
    foreach ($button in $ui.ToolsList.Children) { $button.IsEnabled = $enabled -and -not (& $held $button.Tag) }
    if ($ui.BatchButton) { Update-BatchButtonEnabled -Blocked $blocked }
    Update-UndoButton
    foreach ($card in @(Get-ResultCards)) {
        foreach ($button in $card.FindName('FixButtons').Children) {
            if ($button.Tag -is [hashtable] -and $button.Tag.FixId) { $button.IsEnabled = $onCards -and ($agentCards -or -not (& $held $button.Tag)) }
            # "This is my setting" changes nothing on the PC: only not while a scan or a fix is running
            if ($button.Tag -is [hashtable] -and $button.Tag.Acknowledge) { $button.IsEnabled = -not $script:FixInProgress -and -not $script:IsScanning }
            # "What's using space" and the details lists only read: a running fix is no reason to wait
            if ($button.Tag -is [hashtable] -and ($button.Tag.SpaceDrive -or $button.Tag.DetailsKind -or $button.Tag.DiskUsageDrive)) { $button.IsEnabled = [bool]$ui.PermissionCheck.IsChecked }
        }
    }
    Update-DriversSection      # "Check driver updates": not while a fix runs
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

$script:OutcomeBrush = @{ stopUnconfirmed = 'WarningBrush'; partial = 'WarningBrush'; endUnknown = 'WarningBrush'; stopped = 'WarningBrush'; rebootRequired = 'WarningBrush'
    busy = 'TextSecondaryBrush'; viewOnly = 'TextSecondaryBrush'; precheck = 'TextSecondaryBrush'; noInternet = 'TextSecondaryBrush'; noSpace = 'TextSecondaryBrush'
    pendingRestart = 'TextSecondaryBrush'; updatesInstalling = 'TextSecondaryBrush'; programRunning = 'TextSecondaryBrush'; refused = 'TextSecondaryBrush'; noRestorePoint = 'TextSecondaryBrush'
    unverified = 'WarningBrush'; notRun = 'TextSecondaryBrush'; cancelledProtection = 'TextSecondaryBrush'; fixed = 'OKBrush'; ok = 'OKBrush'; done = 'OKBrush'; restart = 'OKBrush'; still = 'WarningBrush'; failed = 'CriticalBrush'; cancelled = 'TextSecondaryBrush'; blocked = 'TextSecondaryBrush' }

# ============================================================================
#  Why a fix failed - only what the run really says (never guessed from a message in Windows' language)
# ============================================================================
# HResults and Windows error numbers with a known meaning.
$script:FixFailureCodes = [ordered]@{
    inUse  = @(-2147024864, -2147024863, 32, 33)          # 0x80070020 / 0x80070021: sharing / lock violation
    admin  = @(-2147024891, -2147024156, 5, 740)          # 0x80070005 access denied, 0x800702E4 / 740 elevation required
    policy = @(-2147023636, 1260)                         # 0x800704EC: blocked by group policy
}
$script:FixFailureExitCodes = @{ admin = @(5, 740) }      # program exit codes: access denied, elevation required
# "admin" is said only without Administrator rights: the same codes with the rights there are 'accessDenied'.
# Reason -> short text (banner, summary, ticket) and what to do (dialog).
$script:FixFailureTexts = @{
    inUse   = @('fix.failed.inUse.short', 'fix.failed.inUse.text')
    admin   = @('fix.failed.admin.short', 'fix.failed.admin.text')
    policy  = @('fix.failed.policy.short', 'fix.failed.policy.text')
    viewOnly = @('fix.failed.viewOnly.short', 'fix.failed.viewOnly.text')
    timeout = @('fix.failed.timeout.short', 'fix.failed.timeout.text')
    accessDenied    = @('fix.failed.accessDenied.short', 'fix.failed.accessDenied.text')
    browserRunning  = @('fix.failed.browserRunning.short', 'fix.failed.browserRunning.text')
    profileUnknown  = @('fix.failed.profileUnknown.short', 'fix.failed.profileUnknown.text')
    deleteFailed    = @('fix.failed.deleteFailed.short', 'fix.failed.deleteFailed.text')
    mixed           = @('fix.failed.mixed.short', 'fix.failed.mixed.text')
    timeoutStopped  = @('fix.failed.timeoutStopped.short', 'fix.failed.timeoutStopped.text')
    timeoutUnverified = @('fix.failed.timeoutUnverified.short', 'fix.failed.timeoutUnverified.text')
    stopUnconfirmed = @('fix.failed.stopUnconfirmed.short', 'fix.failed.stopUnconfirmed.text')
    notStarted      = @('fix.failed.notStarted.short', 'fix.failed.notStarted.text')
    noResult        = @('fix.failed.noResult.short', 'fix.failed.noResult.text')
    cancelled       = @('fix.failed.cancelled.short', 'fix.failed.cancelled.text')
    unknown = @('fix.failed.unknown.short', 'fix.failed.unknown.text')
}

# One of $script:FixFailureTexts, or unknown. From the first failed step that says something for sure. Pure with -IsAdmin.
# -IsAdmin: did the step run with Administrator rights? With them a refusal is never "administrator rights needed".
function Get-FixFailureReason {
    param($Run, [string]$RunError, [bool]$IsAdmin = (Test-IsAdmin))
    if ($Run -and $Run.StopUnconfirmed) { return 'stopUnconfirmed' }
    $denied = if ($IsAdmin) { 'accessDenied' } else { 'admin' }
    $failed = @($Run.Steps | Where-Object { $_ -and -not $_.Skipped -and ($_.Error -or $_.TimedOut -or ($_.ExitCode -ne 0 -and -not ($_.PSObject.Properties['RebootNeeded'] -and $_.RebootNeeded))) })
    foreach ($step in $failed) {
        if ($step.PSObject.Properties['Reason'] -and $step.Reason -and $script:FixFailureTexts.Contains([string]$step.Reason)) {
            if ($step.Reason -eq 'admin') { return $denied }
            return [string]$step.Reason
        }
        foreach ($kind in $script:FixFailureCodes.Keys) {
            foreach ($name in 'ErrorCode', 'NativeCode') {
                if ($step.PSObject.Properties[$name] -and $null -ne $step.$name -and $script:FixFailureCodes[$kind] -contains [long]$step.$name) {
                    if ($kind -eq 'admin') { return $denied }
                    return $kind
                }
            }
        }
        if ($step.TimedOut) { return 'timeout' }
        if (-not $step.Error -and $null -ne $step.ExitCode) {
            foreach ($kind in $script:FixFailureExitCodes.Keys) { if ($script:FixFailureExitCodes[$kind] -contains [int]$step.ExitCode) { return $denied } }
        }
    }
    # nothing failed, but a step was not started because the time was used up
    if (-not $failed.Count -and @($Run.Steps | Where-Object { $_ -and $_.Skipped -and $_.Reason -eq 'timeout' }).Count) { return 'timeout' }
    'unknown'
}

# Some of it was done and some was not: neither "fixed" nor "failed".
function Test-RunPartial {
    param($Run)
    $steps = @($Run.Steps | Where-Object { $_ })
    if (@($steps | Where-Object { $_.Data -and $_.Data.Partial }).Count) { return $true }
    $items = @($steps | Where-Object { $_.Item })
    if ($Run.Success -or $items.Count -lt 2) { return $false }
    [bool]@($items | Where-Object { -not $_.Skipped -and -not $_.Error -and -not $_.TimedOut -and $_.ExitCode -eq 0 }).Count
}

# Why a fix was not started, as an outcome: "administrator rights" only when that IS the missing condition.
$script:PrecheckOutcome = @{
    'fix.precheck.admin' = 'blocked'; 'fix.precheck.internet' = 'noInternet'; 'fix.precheck.space' = 'noSpace'
    'fixes.cleanWuCache.precheck.reboot' = 'pendingRestart'; 'fixes.cleanWuCache.precheck.installing' = 'updatesInstalling'
    'fixes.outlookSafeMode.precheck.running' = 'programRunning'; 'fixes.installDriverUpdate.precheck.internet' = 'noInternet'
}
function Get-PrecheckOutcome {
    param([string[]]$Missing)
    $keys = @($Missing | Where-Object { $_ })
    if ($keys -contains 'fix.precheck.admin') { return 'blocked' }
    if ($keys.Count -eq 1 -and $script:PrecheckOutcome.ContainsKey($keys[0])) { return $script:PrecheckOutcome[$keys[0]] }
    'precheck'
}

# "Fix failed - a file is in use by another program"
function Get-FixOutcomeText {
    param([Parameter(Mandatory)][string]$Outcome, [string]$Reason)
    if ($Outcome -eq 'failed' -and $Reason -and $script:FixFailureTexts.Contains($Reason)) {
        return Get-Text -Key 'fix.outcome.failedReason' -Arguments @{ reason = '@' + $script:FixFailureTexts[$Reason][0] }
    }
    Get-Text -Key "fix.outcome.$Outcome"
}

# The dialog after a failed fix: why, and what to do.
function Show-FixFailure {
    param([Parameter(Mandatory)][string]$FixId, [Parameter(Mandatory)][string]$Reason)
    [void](Show-ConfirmDialog -Title (Get-Text -Key 'fix.failedTitle' -Arguments @{ title = "@fixes.$FixId.title" }) `
            -Message (Get-Text -Key $script:FixFailureTexts[$Reason][1]) -Notes @(Get-Text -Key 'fix.failedLog') -ConfirmText (Get-Text -Key 'dialog.ok'))
}

# ============================================================================
#  A stop that was not confirmed: fixes wait for a restart of the PC
# ============================================================================
$script:StopUnconfirmedHere = $false   # also when it could not be written to the gate
$script:CloseWhenStopped = $false      # "Close anyway": the window closes when the running change has really ended

# The task of the change that runs now (its -Control is what "Close anyway" cancels).
function Get-RunningChangeTask {
    foreach ($task in $script:UiTasks.ToArray()) { if ($task -and $null -ne $task.Control) { return $task } }
}

# free | busy | blocked. busy = a change runs, in this window or in another PC Scanner.
function Get-ChangeState {
    if ($script:StopUnconfirmedHere) { return 'blocked' }
    $state = (Get-FixGateState).State
    if ($state -eq 'free' -and (Get-RunningChangeTask)) { return 'busy' }
    $state
}

function Test-FixesBlocked {
    (Get-ChangeState) -eq 'blocked'
}

function Set-StopUnconfirmed {
    param([string]$What)
    $script:StopUnconfirmedHere = $true
    if (-not (Set-FixGateUnconfirmed -What $What)) { Write-Log -Level ERROR -Message 'The block until a restart could not be recorded: it holds in this window only.' }
    Write-Log -Level WARN -Message "Stop not confirmed ($What): fixes are blocked until the PC restarts."
}

# The same for every refused change: why, and for a block the restart that lifts it.
function Show-ChangeRefused {
    param([Parameter(Mandatory)][string]$State, [string]$Title)
    if ($State -eq 'blocked') { Show-RestartRequired -TitleKey 'fix.block.title' -MessageKey 'fix.block.text'; return }
    $key = if ($State -eq 'gate') { 'fix.block.gateText' } else { 'fix.block.busyText' }
    [void](Show-ConfirmDialog -Title $(if ($Title) { $Title } else { Get-Text -Key 'app.title' }) -Message (Get-Text -Key $key) -ConfirmText (Get-Text -Key 'dialog.ok'))
}

function Show-RestartRequired {
    param([Parameter(Mandatory)][string]$TitleKey, [Parameter(Mandatory)][string]$MessageKey)
    $dialog = @{ Title = (Get-Text -Key $TitleKey); Message = (Get-Text -Key $MessageKey); Notes = @(Get-Text -Key 'fix.block.restartNote') }
    if ($script:ViewOnlyMode) {
        # view-only restarts nothing: the person does it from the Start menu
        [void](Show-ConfirmDialog @dialog -ConfirmText (Get-Text -Key 'dialog.ok'))
        return
    }
    if (Show-ConfirmDialog @dialog -ConfirmText (Get-Text -Key 'fix.block.restart') -CancelText (Get-Text -Key 'fix.block.later')) { Invoke-PcRestart }
}

# "Restart PC" of the block: restartPc with its own confirmation and countdown. Always THIS PC, whatever results are shown.
function Invoke-PcRestart {
    if ($script:FixInProgress -or $script:IsScanning) { return }
    $fix = $script:FixRegistry['restartPc']
    if (Test-ViewOnlyBlocksFix -Fix $fix) {
        Show-ViewOnlyBlocked -Title (Get-Text -Key 'fixes.restartPc.title')
        Write-ActionLog -FixId 'restartPc' -Result 'not run: PC Scanner runs in view-only mode'
        return
    }
    Set-ToolsResult
    $steps = @(Resolve-FixSteps -Fix $fix)
    Confirm-FixStart -Context @{
        Fix = $fix; ResultId = 'restart-required'; Steps = $steps; Command = Get-FixCommandText -Steps $steps
        Run = $null; RunError = $null; Started = Get-Date; ReportFile = $null
    }
}

function Update-FixBlockedPanel {
    param([bool]$Blocked)
    $ui = $script:UI
    if (-not $ui -or -not $ui.FixBlockedPanel) { return }
    $ui.FixBlockedPanel.Visibility = if ($Blocked) { 'Visible' } else { 'Collapsed' }
    $ui.FixBlockedRestart.Visibility = if ($script:ViewOnlyMode) { 'Collapsed' } else { 'Visible' }
    $ui.FixBlockedRestart.IsEnabled = -not $script:FixInProgress -and -not $script:IsScanning
}

# How a run ended when it is not an ordinary result: stopUnconfirmed | blocked | busy | gate (refused) | cancelled.
function Get-RunEnd {
    param($Run, [string]$ErrorText)
    if ($Run) {
        if ($Run.StopUnconfirmed) { return 'stopUnconfirmed' }
        if ($Run.Refused) { return [string]$Run.Refused }
        if ($Run.Cancelled) { return 'cancelled' }
    }
    # the job broke off: the gate, written before the step, knows whether something is still at risk
    if ($ErrorText -and (Test-FixesBlocked)) { return 'stopUnconfirmed' }
    if ($script:CloseWhenStopped) { return 'cancelled' }          # it ended just before it could be stopped: nothing follows it
}

$script:RunEndOutcome = @{ stopUnconfirmed = 'stopUnconfirmed'; blocked = 'rebootRequired'; busy = 'busy'; gate = 'notRun'; cancelled = 'stopped' }
$script:RunEndLog = @{
    stopUnconfirmed = 'STOP NOT CONFIRMED: it may still be running; fixes are blocked until the PC restarts; not checked again'
    blocked         = 'not run: fixes are blocked until the PC restarts (an earlier stop was not confirmed)'
    busy            = 'not run: another change is still running'
    gate            = 'not run: the running change could not be recorded'
    cancelled       = 'interrupted by "Close anyway": part may have been done; not checked again'
}

# Ends a flow without a re-check: what may still be running cannot be "fixed", and what did not run is not "failed".
function Stop-FixFlowEnded {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$End, [string]$During)
    $fix = $Context.Fix
    $outcome = $script:RunEndOutcome[$End]
    $run = $Context.Run
    $steps = @(if ($run) { $run.Steps | Where-Object { $_ } })
    $codes = if ($steps.Count) { Get-StepExitCodes -Run $run } else { 'none' }
    $output = @($steps | ForEach-Object { if ($_.Error) { $_.Error } else { $_.Output } } | Where-Object { $_ }) -join ' / '
    $file = if ($steps.Count) { Save-FixOutput -Context $Context -ExitCode $codes -Recheck '-' }
    Write-ActionLog -FixId $fix.Id -Command $Context.Command -ExitCode $codes -Result "$During$($script:RunEndLog[$End])" -Output $output -OutputFile $file
    $script:FixHistory.Add([pscustomobject]@{
            Time = $Context.Started; FixId = $fix.Id; Command = $Context.Command; ExitCode = $codes; Outcome = $outcome
            ResultId = $Context.ResultId; Recheck = $null; Output = (ConvertTo-OneLine -Text $output -Max 300)
        })
    if ($Context.ResultId) { $script:FixOutcomes[$Context.ResultId] = $outcome }
    else { Set-ToolsResult -FixId $fix.Id -Outcome $outcome -Time $Context.Started }
    if ($End -eq 'stopUnconfirmed' -and $fix.CheckId) { Clear-CheckCache -CheckId $fix.CheckId }       # what was read before is not true any more
    Complete-FixFlow -OutcomeKey $outcome
    if ($Context.ResultId -and $script:LastScan) { Show-ScanResults -Results $script:LastScan.Results }
    if ($End -eq 'stopUnconfirmed') { Show-RestartRequired -TitleKey 'fix.block.unconfirmedTitle' -MessageKey 'fix.block.unconfirmedText' }
    elseif ($End -ne 'cancelled') { Show-ChangeRefused -State $End -Title (Get-Text -Key "fixes.$($fix.Id).title") }
    Close-WhenStopped
}

# "Close anyway" closes the window only now. After a stop that was not confirmed it stays: the block and its button show.
function Close-WhenStopped {
    if (-not $script:CloseWhenStopped) { return }
    $script:CloseWhenStopped = $false
    if (Test-FixesBlocked) { return }
    if ($script:UI -and $script:UI.Root) { $script:UI.Root.Close() }
}

# The window's backstop for a job: the runner stops each step by itself long before this.
function Get-FixRunLimitMs {
    param([Parameter(Mandatory)]$Fix, [object[]]$Steps)
    $own = [double]0
    foreach ($step in @($Steps | Where-Object { $_ })) { if ($step.TimeoutMs) { $own += [double]$step.TimeoutMs } }
    # per step: its process starts (60 s), children end (120 s), a kill is confirmed (15 s), a service is awaited (30 + 60 s)
    [int][math]::Min([int]::MaxValue, [math]::Max([double]$Fix.TimeoutMs, $own) + 300000 * [math]::Max(1, @($Steps).Count))
}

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
        $ui.FixBannerText.Text = Get-FixOutcomeText -Outcome $banner.OutcomeKey -Reason $banner.Reason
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
    param([Parameter(Mandatory)][string]$OutcomeKey, [string]$Reason)
    Set-FixBusy $false
    if ($script:ToolsResult) {
        # Quick tools fix: the result card above the results replaces the banner
        $script:FixBannerState = $null
        Update-FixBanner
        return
    }
    $script:FixBannerState.OutcomeKey = $OutcomeKey
    $script:FixBannerState.Reason = $Reason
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
    # -FollowUp: what to do after this fix's re-check (e.g. "Free up space now" for a blocked repair: read the free
    # space again and offer the repair). It travels in the context, so a cancelled confirmation simply drops it.
    param([Parameter(Mandatory)][string]$FixId, [string]$ResultId, [hashtable]$FollowUp)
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
    # PRO - Guardian (the three driver installs, $script:GuardianOfferFixIds): locked unless unlocked on this PC
    # (setup\ProUnlock.ps1) - then the Premium description panel instead (Show-PremiumPanel), nothing runs. The other fixes of the 'pro'
    # Quick tools tier stay free on their cards.
    if (Test-ProLockedFix -Fix $fix) {
        Write-ActionLog -FixId $FixId -Result 'not run: a PRO action (Guardian), locked on this PC'
        Show-PremiumPanel
        return
    }
    # PRO active, "Update driver": where the safe install is switched off (DriverUpdates.Fixes.ps1; on in the 1.2
    # release) - said honestly, nothing starts: no restore point, no install
    if (Test-SafeDriverInstallBlocked -Fix $fix) {
        Write-ActionLog -FixId $FixId -Result 'not run: the safe driver install is not switched on in this version; nothing was changed'
        Show-SafeDriverInstallNotReady -FixId $FixId
        return
    }
    # something of PC Scanner itself that only reads (Kind App): no confirmation, nothing changes on the PC
    if ($fix.Kind -eq 'App') {
        if (-not (Test-FixAvailable -Fix $fix)) { return }
        Write-ActionLog -FixId $FixId -Result 'started (PC Scanner itself, reads only)'
        if ($fix.AppAction) { & $fix.AppAction $ResultId }
        return
    }
    Set-ToolsResult      # a new action replaces the previous Quick tools result
    $tokens = Get-FixTokens
    $steps = @(Resolve-FixSteps -Fix $fix -Tokens $tokens)
    $context = @{
        Fix = $fix; ResultId = $ResultId; Steps = $steps; Command = Get-FixCommandText -Steps $steps; Run = $null; RunError = $null; Started = Get-Date
        ReportFile = $(if ($fix.ReportFile) { Expand-FixTokens -Text $fix.ReportFile -Tokens $tokens } else { $null })
        FollowUp = $FollowUp
    }
    $title = Get-Text -Key "fixes.$FixId.title"

    # 0. "view only" (started without Administrator rights from the USB launcher): nothing that changes the PC
    if (Test-ViewOnlyBlocksFix -Fix $fix) {
        Show-ViewOnlyBlocked -Title $title -Command $context.Command
        Write-ActionLog -FixId $FixId -Command $context.Command -Result 'not run: PC Scanner runs in view-only mode'
        if (-not $ResultId) { Set-ToolsResult -FixId $FixId -Outcome 'viewOnly' }
        return
    }

    # a change still runs, or a stop was not confirmed: no fix before that is over
    if ($fix.Kind -eq 'Fix') {
        $state = Get-ChangeState
        if ($state -ne 'free') {
            Write-ActionLog -FixId $FixId -Command $context.Command -Result $script:RunEndLog[$state]
            if (-not $ResultId) { Set-ToolsResult -FixId $FixId -Outcome $script:RunEndOutcome[$state] }
            Show-ChangeRefused -State $state -Title $title
            return
        }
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
            Write-ActionLog -FixId $FixId -Command $context.Command -Result "not run: pre-check failed ($(@($missing | ForEach-Object { $_.Split('.')[-1] }) -join ', '))"
            $notStarted = Get-PrecheckOutcome -Missing $missing
            $missingText = @($missing | ForEach-Object { Get-Text -Key $_ }) -join ' '
            # too little space and a cleanup that can help: offer it right here (one more consent comes with its plan)
            if (Test-SpaceUnblockOffered -Fix $fix -Missing $missing) {
                if (-not $ResultId) { Set-ToolsResult -FixId $FixId -Outcome $notStarted -Output $missingText }
                Request-SpaceUnblock -Fix $fix -Missing $missing -ResultId $ResultId
                return
            }
            $lines = @($missing | ForEach-Object { [string][char]0x2022 + ' ' + (Get-Text -Key $_) })
            [void](Show-ConfirmDialog -Title (Get-Text -Key 'fix.precheck.title' -Arguments @{ title = $title }) `
                    -Message (Get-Text -Key 'fix.precheck.text') -Notes $lines -ConfirmText (Get-Text -Key 'dialog.ok'))
            if (-not $ResultId) { Set-ToolsResult -FixId $FixId -Outcome $notStarted -Output $missingText }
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
    $choice = $null
    if ($fix.DynamicChoice) { $choice = & $fix.DynamicChoice $Context }      # one value of this PC (e.g. a driver), the context: the card
    if ($fix.DynamicItems) { $checks = @(& $fix.DynamicItems $Context) }      # the context: e.g. the card it was started from
    if (($fix.DynamicItems -and -not $checks.Count) -or ($fix.DynamicChoice -and -not ($choice -is [hashtable] -and $choice.Options -and @($choice.Options.Keys).Count))) {
        # the fix may say itself why there is nothing (Context.NothingKey / NothingArgs / NothingLog), e.g. no source chosen
        $nothingKey = if ($Context.NothingKey) { $Context.NothingKey } else { "fixes.$FixId.nothing" }
        [void](Show-ConfirmDialog -Title $title -Message (Get-Text -Key $nothingKey -Arguments $Context.NothingArgs) -ConfirmText (Get-Text -Key 'dialog.ok'))
        Write-ActionLog -FixId $FixId -Result $(if ($Context.NothingLog) { $Context.NothingLog } else { 'not run: nothing to choose on this PC' })
        if (-not $ResultId) { Set-ToolsResult -FixId $FixId -Outcome 'cancelled' }
        return
    }
    if (-not $fix.DynamicItems -and $fix.Items.Count) {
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
    if ($choice) { foreach ($line in @($choice.Notes | Where-Object { $_ })) { $notes.Add([string]$line) } }      # the choice's own warnings first
    if ($fix.Kind -eq 'Fix') {
        foreach ($line in @(Get-FixRiskNotes -Fix $fix)) { $notes.Add($line) }
        if ($fix.MayDropNetwork) { $notes.Add($warn + (Get-Text -Key 'fix.note.dropsNetwork')) }
        if ($fix.NoteKey) { $notes.Add($warn + (Get-Text -Key $fix.NoteKey)) }
        $notes.Add($(if ($fix.NeedsReboot) { $warn + (Get-Text -Key 'fix.note.reboot') } else { Get-Text -Key 'fix.note.noReboot' }))
        if ($Context.TargetNote) { $notes.Add($warn + $Context.TargetNote) }      # a fix on another PC says where it runs
        elseif ($fix.RequiresRestorePoint) { $notes.Add($warn + (Get-Text -Key 'fix.note.restorePointRequired')) }
        elseif (-not $script:RestorePointHandled) { $notes.Add((Get-Text -Key 'fix.note.restorePoint')) }
        elseif (Test-NoNewRestorePoint) { $notes.Add($warn + (Get-Text -Key 'fix.note.noRestorePoint')) }
        $notes.Add((Get-Text -Key 'fix.note.recheck' -Arguments @{ category = "@category.$($fix.CheckId)" }))
    }
    elseif ($fix.Kind -eq 'Open') {
        # a Windows tool that can restart the PC itself (Windows Memory Diagnostic): say so before it opens
        if ($fix.NoteKey) { $notes.Add($warn + (Get-Text -Key $fix.NoteKey)) }
        $notes.Add($(if ($fix.NeedsReboot) { $warn + (Get-Text -Key 'fix.note.openRestart') } else { Get-Text -Key 'fix.note.openOnly' }))
    }
    elseif ($fix.Kind -eq 'Restart') { $notes.Add($warn + (Get-Text -Key 'fix.note.restart')) }
    else { $notes.Add((Get-Text -Key 'fix.note.report' -Arguments @{ file = $context.ReportFile })) }
    $message = if ($choice -and $choice.Message) { [string]$choice.Message } else { Get-Text -Key "fixes.$FixId.what" }
    $acknowledge = if ($choice -and $choice.Acknowledge) { @{ Text = [string]$choice.Acknowledge; IsChecked = $false } } else { $null }
    $confirmed = Show-ConfirmDialog -Title (Get-Text -Key 'fix.confirmTitle' -Arguments @{ title = $title }) `
        -Message $message -Notes $notes.ToArray() -Command $context.Command `
        -ConfirmText (Get-Text -Key 'fix.run') -CancelText (Get-Text -Key 'dialog.cancel') -Checks $checks -Choice $choice -Option $acknowledge
    $chosen = if ($checks) { @($checks | Where-Object { $_.IsChecked } | ForEach-Object { $_.Value }) } else { $null }
    $cancelled = 'cancelled by user'
    if ($confirmed -and $checks -and -not $chosen.Count) { $confirmed = $false }      # nothing ticked = nothing to do
    if ($choice) {
        # exactly one of the values offered, whatever the dialog hands over
        $chosen = @(if ($choice.Selected -and @($choice.Options.Keys | ForEach-Object { [string]$_ }) -contains [string]$choice.Selected) { [string]$choice.Selected })
        if ($confirmed -and -not $chosen.Count) { $confirmed = $false; $cancelled = 'not run: nothing chosen' }
        elseif ($confirmed -and $acknowledge -and -not $acknowledge.IsChecked) { $confirmed = $false; $cancelled = 'not run: the box that must be ticked was left unticked' }
    }
    if (-not $confirmed) {
        Write-ActionLog -FixId $FixId -Command $context.Command -Result $cancelled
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
    # the fix's own last check on what was ticked (e.g. a browser still open): it may ask, drop items or cancel
    if (($checks -or $choice) -and $fix.BeforeRun) {
        $kept = & $fix.BeforeRun $chosen
        if ($null -eq $kept -or -not @($kept).Count) {
            Write-ActionLog -FixId $FixId -Command $context.Command -Result 'cancelled by user before the run (nothing left to run)'
            if (-not $ResultId) { Set-ToolsResult -FixId $FixId -Outcome 'cancelled' }
            return
        }
        $dropped = @($chosen | Where-Object { @($kept) -notcontains $_ })
        if ($dropped.Count) { Write-ActionLog -FixId $FixId -Result "left out before the run: $($dropped -join ', ')" }
        $chosen = @($kept)
    }
    if ($checks -or $choice) {
        # only the ticked items (the one chosen value) run; the logged command is exactly what runs
        $context.Steps = if ($fix.StepsForItems) {
            @(& $fix.StepsForItems $chosen $Context | ForEach-Object { $_.Label = Get-FixCommandText -Steps @($_); $_ })
        }
        else { @(Resolve-FixSteps -Fix $fix -Items $chosen) }
        $context.Command = Get-FixCommandText -Steps $context.Steps
        $context.Chosen = $chosen
        $sizes = if ($checks) { @($checks | ForEach-Object { '{0}={1}' -f $_.Value, $(if ($_.IsChecked) { 'yes' } else { 'no' }) }) -join ', ' } else { "$($chosen -join ', ') (one of $(@($choice.Options.Keys).Count))" }
        Write-ActionLog -FixId $FixId -Result "items chosen: $sizes"
    }
    Write-ActionLog -FixId $FixId -Result "confirmed by user ($(if ($ResultId) { "card $ResultId" } else { 'Quick tools' }))"

    if ($fix.Kind -eq 'Report' -and -not (Test-Path -LiteralPath $script:Paths.Reports)) {
        New-Item -ItemType Directory -Path $script:Paths.Reports -Force | Out-Null
    }
    $script:FixBannerState = @{ FixId = $FixId; OutcomeKey = $null; StageKey = $null }
    Set-FixBusy $true

    # on another PC, the restore point and the run happen there, whatever this PC does
    if ($Context.Agent) {
        if ((Test-FixDeletes -Fix $fix) -and -not (Write-DeletionStart -FixId $FixId -Command $Context.Command -Target $Context.AgentTarget)) { Stop-FixNotLogged -Context $Context; return }
        Start-AgentFixRun -Context $Context
        return
    }

    # 5. restore point (first real fix of the session; for a fix that requires one: until one was made), then 6. run
    if ($fix.Kind -ne 'Fix' -or ($script:RestorePointHandled -and -not (Test-RestorePointNeeded -Fix $fix))) { Start-FixRun -Context $context }
    else { Start-RestorePoint -Context $context }
}

# A fix that requires a restore point runs only after one was really created in this session ("skipped" or Windows'
# 24 h limit are not enough): until then a new one is tried before it.
function Test-RestorePointNeeded {
    param([Parameter(Mandatory)]$Fix)
    [bool]($Fix.RequiresRestorePoint -and -not ($script:RestorePointStatus -and $script:RestorePointStatus.Key -eq 'created'))
}

# No restore point for a fix that requires one: it does not run, and the person is told so plainly - never "continue
# without it". Its own words ("fixes.<id>.noRestorePoint") when it has them, and the reason.
function Stop-FixWithoutRestorePoint {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$Problem, [string]$LogProblem)
    $fixId = $Context.Fix.Id
    $outcome = if ($Context.EnableTried) { 'cancelledProtection' } else { 'noRestorePoint' }
    $textKey = if ($null -ne (Get-Text -Key "fixes.$fixId.noRestorePoint" -Optional)) { "fixes.$fixId.noRestorePoint" } else { 'fix.rp.requiredText' }
    Write-ActionLog -FixId $fixId -Command $Context.Command -Result "not run: a restore point is required and was not created ($(ConvertTo-OneLine -Text $LogProblem -Max 120)); nothing was installed or changed"
    if (-not $Context.ResultId) { Set-ToolsResult -FixId $fixId -Outcome $outcome }
    Complete-FixFlow -OutcomeKey $outcome
    $notes = @((Get-Text -Key 'fix.rp.requiredReason' -Arguments @{ error = $Problem }))
    if ($Context.EnableTried) { $notes += Get-Text -Key 'fix.rp.requiredProtection' }
    [void](Show-ConfirmDialog -Title (Get-Text -Key 'fix.rp.requiredTitle' -Arguments @{ title = "@fixes.$fixId.title" }) `
            -Message (Get-Text -Key $textKey) -Notes $notes -ConfirmText (Get-Text -Key 'dialog.ok'))
}

# The person chose earlier in this session to go on without a new restore point.
function Test-NoNewRestorePoint {
    [bool]($script:RestorePointStatus -and $script:RestorePointStatus.Key -in 'skipped', 'limit')
}

function Start-RestorePoint {
    param([Parameter(Mandatory)]$Context, [switch]$EnableProtection)
    if ($EnableProtection) { $Context.EnableTried = $true }      # from here on "nothing was changed" may be untrue
    $state = Get-ChangeState
    if ($state -ne 'free') { Stop-FixFlowEnded -Context $Context -End $state; return }          # asked again: dialogs were open
    Set-FixStage -Key $(if ($EnableProtection) { 'fix.banner.enabling' } else { 'fix.banner.restorePoint' }) -ExpectedMs 30000
    $control = [hashtable]::Synchronized(@{ Cancel = $false })
    $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command 'Invoke-ContainedRestorePoint' `
        -Parameters @{ Description = "PC Scanner - before $($Context.Fix.Id)"; EnableProtection = [bool]$EnableProtection; Progress = $control }
    # the runner allows 180 s and confirms the stop; this is only the backstop behind it
    Start-UiTask -Job $job -OnDone 'Complete-RestorePoint' -Context $Context -TimeoutMs 480000 -Control $control
}

function Complete-RestorePoint {
    param($Output, $ErrorText, $Context)
    $fixId = $Context.Fix.Id
    $rp = $Output
    $end = Get-RunEnd -Run $rp -ErrorText $ErrorText
    if ($end) {
        # no "continue without a restore point" here: the fix must not start beside what may still be running
        Stop-FixFlowEnded -Context $Context -End $end -During 'restore point, the fix did not run: '
        return
    }
    $problem = if ($ErrorText) { $ErrorText } elseif (-not $rp) { 'no result' } elseif ($rp.Error) { $rp.Error } else { $null }
    $logProblem = $problem                                  # the log stays English and short
    if (-not $ErrorText -and $rp -and $rp.Reason -in 'notVerified', 'notListed', 'timedOut') { $problem = Get-Text -Key "fix.rp.$($rp.Reason)" }
    # turning System Protection on is a change of its own, whatever becomes of the restore point
    if ($rp -and $rp.Enabled) {
        Write-ActionLog -FixId $fixId -Result $(if ($rp.Protection -eq $true) { 'System Protection turned on (read back)' } else { 'Enable-ComputerRestore ran; System Protection was not seen as on afterwards' })
    }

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

    # only a point that was verified counts: every other answer is "not created", and the person decides
    $created = -not $problem -and $rp.Created -eq $true
    $limit = -not $problem -and -not $created -and $rp.LimitHit -eq $true
    if (-not $problem -and -not $created -and -not $limit) {
        $problem = Get-Text -Key 'fix.rp.notListed'
        $logProblem = 'not created (no new restore point verified)'
    }
    $cancelKey = if ($Context.EnableTried) { 'cancelledProtection' } else { 'cancelled' }

    # a restore point is a must for this fix: no "continue without it", whatever the reason
    if ($Context.Fix.RequiresRestorePoint -and ($problem -or $limit)) {
        if ($limit) {
            $when = if ($rp.LatestTime) { $rp.LatestTime.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) } else { Get-Text -Key 'disk.unknown' }
            $problem = Get-Text -Key 'fix.rp.requiredLimit' -Arguments @{ time = $when }
            $logProblem = "Windows' 24 h limit, no new restore point"
        }
        Stop-FixWithoutRestorePoint -Context $Context -Problem $problem -LogProblem $logProblem
        return
    }

    if ($problem) {
        $continue = Show-ConfirmDialog -Title (Get-Text -Key 'fix.rp.failedTitle') `
            -Message (Get-Text -Key 'fix.rp.failedText' -Arguments @{ error = $problem }) `
            -ConfirmText (Get-Text -Key 'fix.rp.continueWithout') -CancelText (Get-Text -Key 'dialog.cancel')
        if (-not $continue) {
            Write-ActionLog -FixId $fixId -Command $Context.Command -Result "cancelled by user: no restore point ($(ConvertTo-OneLine -Text $logProblem -Max 120))"
            if (-not $Context.ResultId) { Set-ToolsResult -FixId $fixId -Outcome $cancelKey }
            Complete-FixFlow -OutcomeKey $cancelKey
            return
        }
        $script:RestorePointStatus = @{ Key = 'skipped'; Detail = $problem }
        Write-ActionLog -FixId $fixId -Result "restore point skipped: $(ConvertTo-OneLine -Text $logProblem -Max 120); user chose to continue"
    }
    elseif ($limit) {
        $when = if ($rp.LatestTime) { $rp.LatestTime.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) } else { Get-Text -Key 'disk.unknown' }
        $continue = Show-ConfirmDialog -Title (Get-Text -Key 'fix.rp.limitTitle') -Message (Get-Text -Key 'fix.rp.limitText' -Arguments @{ time = $when }) `
            -ConfirmText (Get-Text -Key 'fix.rp.continueWithout') -CancelText (Get-Text -Key 'dialog.cancel')
        if (-not $continue) {
            Write-ActionLog -FixId $fixId -Command $Context.Command -Result "cancelled by user: no new restore point (Windows' 24 h limit)"
            if (-not $Context.ResultId) { Set-ToolsResult -FixId $fixId -Outcome $cancelKey }
            Complete-FixFlow -OutcomeKey $cancelKey
            return
        }
        $script:RestorePointStatus = @{ Key = 'limit'; Time = $rp.LatestTime }
        $whenLog = if (-not $rp.LatestTime) { 'in the last 24 h' }
        elseif ($rp.LatestTime.Date -eq (Get-Date).Date) { 'today at ' + $rp.LatestTime.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture) }
        else { 'on ' + $rp.LatestTime.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) + ' at ' + $rp.LatestTime.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture) }
        Write-ActionLog -FixId $fixId -Result "restore point skipped: one already created $whenLog; user chose to continue without a new one"
    }
    else {
        $script:RestorePointStatus = @{ Key = 'created'; Time = $(if ($rp.LatestTime) { $rp.LatestTime } else { Get-Date }) }
        Write-ActionLog -FixId $fixId -Result "restore point created$(if ($rp.Enabled) { ' (System Protection turned on first)' })"
    }
    $script:RestorePointHandled = $true
    # "Fix all safe issues" continues with its own list (Batch.ps1) after the one restore point
    if ($Context.Continue) { & $Context.Continue -Context $Context } else { Start-FixRun -Context $Context }
}

function Stop-FixNotLogged {
    param([Parameter(Mandatory)]$Context)
    if (-not $Context.ResultId) { Set-ToolsResult -FixId $Context.Fix.Id -Outcome 'notRun' }
    Complete-FixFlow -OutcomeKey 'notRun'
    Show-NotLogged
}

# What a deleting run really returned, logged at once: the re-check that follows may never finish.
# Only a run without any failure gets a line that does not start with "FAILED" / "PARTLY" / "STOP NOT CONFIRMED".
function Write-DeletionEnd {
    param([Parameter(Mandatory)][string]$FixId, [string]$Command, $Run, [string]$RunError)
    $steps = @($Run.Steps | Where-Object { $_ })
    $timedOut = @($steps | Where-Object { $_.TimedOut })
    $result = if ($Run.StopUnconfirmed) { 'STOP NOT CONFIRMED: part may have been deleted, or still be being deleted; fixes are blocked until the PC restarts' }
    elseif ($Run.Refused) { "not run ($($Run.Refused)): nothing was deleted" }
    elseif ($RunError -or -not $steps.Count) { 'FAILED, no result, end not confirmed: part may have been deleted, or still be being deleted' }
    elseif ($timedOut.Count) {
        if (@($timedOut | Where-Object { -not $_.Stopped }).Count) { 'FAILED, timed out, stop not confirmed: part may have been deleted, or still be being deleted' }
        else { 'FAILED, timed out and stopped (0 processes left): part may have been deleted' }
    }
    elseif ($Run.Cancelled) { 'FAILED, interrupted by "Close anyway": part may have been deleted' }
    elseif (Test-RunPartial -Run $Run) { 'PARTLY done: not everything was deleted (re-check follows)' }
    elseif (-not $Run.Success) { 'FAILED with an error: part may have been deleted (re-check follows)' }
    else { 'run ended without an error (re-check follows)' }
    $output = @($steps | ForEach-Object { if ($_.Error) { $_.Error } else { $_.Output } } | Where-Object { $_ }) -join ' / '
    if ($RunError) { $output = "$RunError $output" }
    Write-ActionLog -FixId $FixId -Command $Command -ExitCode (Get-StepExitCodes -Run $Run) -Result $result -Output (Hide-SpacePaths -Text $output)
}

function Start-FixRun {
    param([Parameter(Mandatory)]$Context)
    $fix = $Context.Fix
    if ($fix.Kind -eq 'Fix') {
        $state = Get-ChangeState
        if ($state -ne 'free') { Stop-FixFlowEnded -Context $Context -End $state; return }
    }
    if ((Test-FixDeletes -Fix $fix) -and -not (Write-DeletionStart -FixId $fix.Id -Command $Context.Command)) { Stop-FixNotLogged -Context $Context; return }
    Set-FixStage -Key 'fix.banner.running' -Arguments @{ command = $Context.Command } -ExpectedMs $fix.ExpectedMs
    # shared with the background run: step number, command and live % (read by Update-FixBanner)
    $Context.Progress = [hashtable]::Synchronized(@{ Step = 0; Total = @($Context.Steps).Count; Label = ''; Percent = $null; Cancel = $false })
    $script:FixBannerState.Progress = $Context.Progress
    $script:RunningFixSteps = $Context.Steps        # for Invoke-FixEmergencyRestore if the window is closed now
    $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command 'Invoke-FixSteps' `
        -Parameters @{ Steps = $Context.Steps; TimeoutMs = $fix.TimeoutMs; Progress = $Context.Progress }
    # each step is stopped by the runner; the window's own limit is only the backstop behind it
    $task = @{ Job = $job; OnDone = 'Complete-FixRun'; Context = $Context; TimeoutMs = $fix.TimeoutMs + 150000 }          # a tool changes nothing: no long wait
    if ($fix.Kind -eq 'Fix') { $task.Control = $Context.Progress; $task.TimeoutMs = Get-FixRunLimitMs -Fix $fix -Steps $Context.Steps }
    Start-UiTask @task
}

function Complete-FixRun {
    param($Output, $ErrorText, $Context)
    $script:RunningFixSteps = $null
    $Context.Run = if ($Output) { $Output } else { [pscustomobject]@{ Steps = @(); Success = $false; DurationMs = 0 } }
    $Context.RunError = $ErrorText
    if (Test-FixDeletes -Fix $Context.Fix) { Write-DeletionEnd -FixId $Context.Fix.Id -Command $Context.Command -Run $Context.Run -RunError $ErrorText }
    if ($Context.Fix.Kind -ne 'Fix') { Complete-ToolRun -Context $Context; return }
    $end = Get-RunEnd -Run $Context.Run -ErrorText $ErrorText
    if ($end) { Stop-FixFlowEnded -Context $Context -End $end; return }          # no re-check of what may still be running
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
    # first the other checks the fix names (-AlsoRecheck), one after the other, then its own: its summary sees them
    if ($null -eq $Context.AlsoLeft) {
        $Context.AlsoLeft = @(if (-not $Context.Agent) { $Context.Fix.AlsoRecheck | Where-Object { $_ -and $_ -ne $Context.Fix.CheckId } })
    }
    while (@($Context.AlsoLeft).Count) {
        $alsoId = [string]@($Context.AlsoLeft)[0]
        $Context.AlsoLeft = @($Context.AlsoLeft | Select-Object -Skip 1)
        $also = @($script:CheckRegistry | Where-Object { $_.Id -eq $alsoId })[0]
        if (-not $also) { Write-Log -Level WARN -Message "Fix $($Context.Fix.Id): no check '$alsoId' to read again."; continue }
        $Context.AlsoCheckId = $alsoId
        Set-FixStage -Key 'fix.banner.recheck' -Arguments @{ category = "@category.$alsoId" } -ExpectedMs 3000
        $bg = $also.Background
        $job = Start-BackgroundJob -Files $bg.Files -Command $bg.Command -Parameters (Get-BackgroundParameters -Background $bg)
        Start-UiTask -Job $job -OnDone 'Complete-FixAlsoRecheck' -Context $Context -TimeoutMs $also.TimeoutMs
        return
    }
    $check = @($script:CheckRegistry | Where-Object { $_.Id -eq $Context.Fix.CheckId })[0]
    Set-FixStage -Key 'fix.banner.recheck' -Arguments @{ category = "@category.$($check.Id)" } -ExpectedMs 3000
    $bg = $check.Background
    $job = Start-BackgroundJob -Files $bg.Files -Command $bg.Command -Parameters (Get-BackgroundParameters -Background $bg)
    Start-UiTask -Job $job -OnDone 'Complete-FixRecheck' -Context $Context -TimeoutMs $check.TimeoutMs
}

# One of the other checks a fix reads again (-AlsoRecheck): its facts and cards are replaced - by "could not be read"
# when that failed, never left as they were before the fix (they may not be true any more). Then the next one.
function Complete-FixAlsoRecheck {
    param($Output, $ErrorText, $Context)
    $check = @($script:CheckRegistry | Where-Object { $_.Id -eq $Context.AlsoCheckId })[0]
    if ($check) {
        $read = [bool]($Output -and -not $ErrorText)
        $results = if ($read) {
            $script:CheckFacts[$check.Id] = $Output
            @(& $check.Evaluate $Output)
        }
        else {
            Clear-CheckCache -CheckId $check.Id      # its facts too: what was read before the fix is not true any more
            @(New-CheckFailedResult -CheckId $check.Id -Id "$($check.Id)-error" -PartKey "category.$($check.Id)" `
                    -Message $(if ($ErrorText) { $ErrorText } else { 'No result' }) -Command $check.ManualCommand)
        }
        foreach ($result in $results) { $result | Add-Member -NotePropertyName ProducedBy -NotePropertyValue $check.Id -Force }
        Write-ActionLog -FixId $Context.Fix.Id -Result "also re-checked: $(Get-RecheckSummary -CheckId $check.Id -Results $results)$(if (-not $read) { ' (could not be read)' })"
        Update-CategoryResults -CheckId $check.Id -Results $results
    }
    Start-FixRecheck -Context $Context
}

function Complete-FixRecheck {
    param($Output, $ErrorText, $Context)
    $fix = $Context.Fix
    $check = @($script:CheckRegistry | Where-Object { $_.Id -eq $fix.CheckId })[0]

    $verified = [bool]($Output -and -not $ErrorText)
    if (-not $verified) { Clear-CheckCache -CheckId $check.Id -Remote:([bool]$Context.Agent) }
    $results = if ($verified) {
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
    $unread = @($results | Where-Object { $_.Severity -eq 'Unknown' }).Count -gt 0
    $notReached = [bool]@($results | Where-Object { $_.TextKey -and $fix.StillKeys -contains $_.TextKey }).Count
    $outcome = if (Test-RunPartial -Run $run) { 'partial' }
    elseif (-not $run.Success) { 'failed' }
    elseif (-not $verified) { 'unverified' }          # the re-check gave nothing: not "fixed", not "still"
    elseif ($notReached) { 'still' }
    elseif ($Context.ResultId) {
        $same = @($results | Where-Object { $_.Id -eq $Context.ResultId })[0]
        if ($same) {
            if ($same.Severity -in 'OK', 'Info') { 'fixed' } elseif ($same.Severity -eq 'Unknown') { 'unverified' } else { 'still' }
        }
        elseif ($unread) { 'unverified' }             # the card is gone, but part of the check could not be read
        else { 'fixed' }
    }
    elseif (@($results | Where-Object { $_.Severity -in 'Critical', 'Warning' }).Count) { 'still' }
    elseif ($unread) { 'unverified' }
    else { 'ok' }
    # done, but Windows applies it after a restart (exit code 3010 / 1641): the re-check cannot see it yet
    if ($outcome -in 'still', 'ok', 'unverified' -and $run.PSObject.Properties['RebootNeeded'] -and $run.RebootNeeded) { $outcome = 'restart' }
    # on another PC the steps run in the agent's elevated part: a refusal there is not for want of rights
    $asAdmin = if ($Context.Agent) { $true } else { [bool](Test-IsAdmin) }
    $reason = if ($outcome -eq 'failed') { Get-FixFailureReason -Run $run -RunError $Context.RunError -IsAdmin $asAdmin } else { $null }

    $exitCodes = Get-StepExitCodes -Run $run
    # Short output for the log line and the Quick tools box: the text of every step, errors first
    $output = @($run.Steps | ForEach-Object { if ($_.Error) { $_.Error } else { $_.Output } } | Where-Object { $_ }) -join ' / '
    if ($Context.RunError) { $output = "$($Context.RunError) $output" }
    $recheck = Get-RecheckSummary -CheckId $check.Id -Results $results
    # plain-language result of the fix itself (e.g. what SFC found, how much space was freed)
    $summary = if ($fix.Summarize -and ($run.Success -or @($run.Steps).Count)) { & $fix.Summarize $Context $results } else { $null }      # no step came back = nothing to report as done
    $outputFile = Save-FixOutput -Context $Context -ExitCode $exitCodes -Recheck $recheck
    if ($Context.Agent) { $output = "restore point: $($Context.RestorePoint). $output" }
    $logResult = if ($reason) { "$outcome (reason: $reason)" } else { $outcome }
    Write-ActionLog -FixId $fix.Id -Target $Context.AgentTarget -Command $Context.Command -ExitCode $exitCodes -Result $(if ($summary) { "$logResult; $($summary.Log)" } else { $logResult }) `
        -Recheck $recheck -Output $output -OutputFile $outputFile
    if (-not $Context.ResultId) {
        Set-ToolsResult -FixId $fix.Id -Outcome $outcome -CheckId $check.Id -Results $results -Output $output -Time $Context.Started
    }

    # Some settings can be refused or silently ignored (tamper protection, company policy): say so clearly.
    # Only when the problem is really still there (a failed command on an already-good PC needs no story).
    $problemRemains = @($results | Where-Object { $_.Severity -in 'Critical', 'Warning' }).Count -gt 0
    $explained = $false
    # ... but not as the story of a step that was stopped or never ran: that has its own reason
    $stoppedEarly = $reason -in 'timeout', 'timeoutStopped', 'timeoutUnverified', 'notStarted', 'noResult', 'stopUnconfirmed'
    if ($fix.StillExplainKey -and -not $notReached -and ($outcome -eq 'still' -or ($outcome -eq 'failed' -and $problemRemains -and -not $stoppedEarly))) {
        $explained = $true
        Write-ActionLog -FixId $fix.Id -Result 'not applied: explained to the user (tamper protection / policy / other antivirus)'
        [void](Show-ConfirmDialog -Title (Get-Text -Key 'fix.notAppliedTitle' -Arguments @{ title = "@fixes.$($fix.Id).title" }) `
                -Message (Get-Text -Key $fix.StillExplainKey) -ConfirmText (Get-Text -Key 'dialog.ok'))
    }

    $script:FixHistory.Add([pscustomobject]@{
            Time = $Context.Started; FixId = $fix.Id; Command = $Context.Command
            ExitCode = $exitCodes; Outcome = $outcome; ResultId = $Context.ResultId; Reason = $reason
            Recheck = $recheck; Output = (ConvertTo-OneLine -Text $output -Max 300)    # for the HTML report
            RecheckCheckId = $check.Id; RecheckTotal = @($results).Count
            RecheckOk = @($results | Where-Object { $_.Severity -in 'OK', 'Info' }).Count
            Target = $Context.AgentTarget
        })
    if ($Context.ResultId) {
        if ($Context.Agent) { $script:AgentFixOutcomes[$Context.ResultId] = $outcome } else { $script:FixOutcomes[$Context.ResultId] = $outcome }
    }

    # before / after: the card as it was, against the results of the re-check (local and agent fixes; Quick tools have no card)
    $before = if ($Context.ResultId -and $script:LastScan -and -not $notReached) { @($script:LastScan.Results | Where-Object { $_.Id -eq $Context.ResultId }) } else { @() }
    Set-SystemHeader -Info (Get-SystemInfo)              # the check refreshed the live header values
    Update-CategoryResults -CheckId $check.Id -Results $results      # the health score is counted again here, from the re-check
    if ($Context.ResultId -and $script:LastScan) { Set-FixCompare -FixId $fix.Id -Before $before -After @($script:LastScan.Results) -Time $Context.Started }
    Complete-FixFlow -OutcomeKey $outcome -Reason $reason
    # a failed fix always says why (as far as it is known) and what to do - unless its own explanation was just shown
    if ($reason -and -not $explained -and -not $summary) { Show-FixFailure -FixId $fix.Id -Reason $reason }      # a fix's own summary already says why

    if ($Context.ResultId) {
        $card = @(Get-ResultCards | Where-Object { $_.Tag.Id -eq $Context.ResultId })[0]
        if ($card) {
            Show-ResultCard -Card $card      # inside a closed section: open it first
            Switch-CardExpanded -Card $card
            $card.BringIntoView()
        }
    }
    # a follow-up (the space unblock of a repair) says the result itself, with before / after - one dialog, not two
    if ($Context.FollowUp) { Complete-FixFollowUp -Context $Context; return }
    if ($summary) {
        [void](Show-ConfirmDialog -Title (Get-Text -Key "fixes.$($fix.Id).title") -Message (Get-Text -Key $summary.Key -Arguments $summary.Arguments) `
                -Notes @($summary.Notes | Where-Object { $_ } | ForEach-Object { Get-Text -Key $_ -Arguments $summary.Arguments }) -ConfirmText (Get-Text -Key 'dialog.ok'))
    }
}

function Complete-FixFollowUp {
    param([Parameter(Mandatory)]$Context)
    switch ($Context.FollowUp.Kind) {
        'spaceUnblock' { Complete-SpaceUnblock -Context $Context }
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
# Closing does not just leave a change behind: the running step is stopped and the window closes when that is confirmed.
function Confirm-CloseDuringFix {
    $task = Get-RunningChangeTask
    if (-not $script:FixInProgress -and -not $task) { return $true }
    $close = Show-ConfirmDialog -Title (Get-Text -Key 'fix.closeTitle') `
        -Message (Get-Text -Key $(if ($task -and $script:CloseWhenStopped) { 'fix.closeAgainText' } else { 'fix.closeText' })) `
        -ConfirmText (Get-Text -Key 'fix.closeAnyway') -CancelText (Get-Text -Key 'fix.closeWait')
    if (-not $close) { return $false }
    $task = Get-RunningChangeTask          # it may have ended while the dialog was open
    if (-not $task) {
        Invoke-FixEmergencyRestore
        return $true
    }
    $id = if ($task.Context -and $task.Context.Fix) { [string]$task.Context.Fix.Id } else { 'closed-during-change' }
    if ($script:CloseWhenStopped) {
        # asked twice: the job ends with this process, and the gate (written before the step) keeps what is at risk
        Write-ActionLog -FixId $id -Result 'PC Scanner closed before the stop was confirmed: the step''s processes end with it'
        return $true
    }
    $script:CloseWhenStopped = $true
    $task.Control.Cancel = $true
    Write-ActionLog -FixId $id -Result '"Close anyway": stopping the running step; the window closes when it has ended'
    if ($script:FixBannerState) { Set-FixStage -Key 'fix.banner.stopping' -ExpectedMs 15000 }
    $false
}

# A fix flow broke off: whatever the fix would bring back at its end (services it starts again, the IP address after
# "ipconfig /release") is restored right now - each step in a job, like any other change.
function Invoke-FixEmergencyRestore {
    param([string]$Cause = 'PC Scanner was closed during a fix')
    $id = if ($PSBoundParameters.ContainsKey('Cause')) { 'interrupted-fix' } else { 'closed-during-fix' }
    $restore = @(foreach ($step in @($script:RunningFixSteps | Where-Object { $_ })) {
            if ($step.Cmdlet -in 'Start-Service', 'Restart-Service') { @{ Cmdlet = 'Start-Service'; Parameters = @{ Name = [string]$step.Parameters.Name }; TimeoutMs = 60000 } }
            elseif ($step.File -eq 'ipconfig.exe' -and @($step.Args) -contains '/release') { @{ File = 'ipconfig.exe'; Args = @('/renew'); TimeoutMs = 60000 } }
        })
    if (-not $restore.Count) { return }
    $command = Get-FixCommandText -Steps $restore
    try {
        $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command 'Invoke-FixSteps' -Parameters @{ Steps = $restore; TimeoutMs = 60000 * $restore.Count }
        if (-not $job.Handle.AsyncWaitHandle.WaitOne(120000 * $restore.Count)) {
            Write-ActionLog -FixId $id -Command $command -Result "putting back did not finish in time: not confirmed ($Cause)"
            return
        }
        $run = Receive-BackgroundJob -Job $job
        $result = if ($run -and $run.Success) { "put back ($Cause)" }
        elseif ($run -and $run.Refused) { "NOT put back ($($run.Refused)): a restart of the PC starts the services and the network again" }
        else { "could NOT be put back completely ($Cause)" }
        Write-ActionLog -FixId $id -Command $command -ExitCode (Get-StepExitCodes -Run $run) -Result $result
    }
    catch { Write-ActionLog -FixId $id -Command $command -Result "could NOT be put back: $($_.Exception.Message)" }
}
