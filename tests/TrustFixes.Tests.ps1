. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')      # background runner functions (nothing runs on load)

# 1.2 trust fixes: PC Scanner never shows what it does not do, and never claims what it did not verify.
#   A  view-only deletes nothing (enforced in the code that deletes); every deletion is logged
#   B  "restore point created" only when it was seen
#   G  a fix that deletes for good says so, in both languages
#   F  after a timeout or an interrupted scan no old result is shown as a current one
#   C  one failed background task does not take the others with it
#
# SAFETY: these tests also have to be safe against code WITHOUT the fixes (that is how they are proved). Whatever could
# change this PC is mocked, or only pointed at $TestDrive. Never call Clear-TempFolders / Clear-UserRecycleBin in a
# background runspace here: mocks do not reach into one.

function New-OldFile {
    param([string]$Folder)
    New-Item -ItemType Directory -Path $Folder -Force | Out-Null
    $file = Join-Path $Folder 'job.SPL'
    Set-Content -LiteralPath $file -Value 'x'
    (Get-Item -LiteralPath $file).LastWriteTime = (Get-Date).AddDays(-5)
    $file
}

function Invoke-InRunspace {
    param([string]$Command, [hashtable]$Parameters)
    $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command $Command -Parameters $Parameters
    [void]$job.Handle.AsyncWaitHandle.WaitOne(60000)
    try { [pscustomobject]@{ Output = (Receive-BackgroundJob -Job $job); Error = $null } }
    catch { [pscustomobject]@{ Output = $null; Error = $_.Exception.GetBaseException().Message } }
}

function New-TestPoint {
    param([int]$Sequence, [string]$Description, [double]$HoursAgo = 0)
    [pscustomobject]@{ SequenceNumber = $Sequence; Description = $Description; CreationTime = [Management.ManagementDateTimeConverter]::ToDmtfDateTime((Get-Date).AddHours(-$HoursAgo)) }
}

# Fresh timers that do not fire by themselves (the default interval is 0: one left running would starve the dispatcher).
function New-TestTimers {
    foreach ($name in 'ScanTimer', 'JobTimer', 'TaskTimer', 'PageScrollTimer') {
        $old = Get-Variable -Name $name -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        if ($old -is [Windows.Threading.DispatcherTimer]) { $old.Stop() }
        $timer = New-Object Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromHours(1)
        Set-Variable -Name $name -Scope Script -Value $timer
    }
}

# Lets the real DispatcherTimers of the window tick, until $Until says stop (or 5 s).
function Wait-Dispatcher {
    param([scriptblock]$Until)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not (& $Until) -and $clock.ElapsedMilliseconds -lt 5000) {
        Start-Sleep -Milliseconds 20
        [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action] { }, [Windows.Threading.DispatcherPriority]::Background)
    }
}

# Continuations for the task tests (Start-UiTask takes the NAME of a function).
function Complete-TestGood { param($Output, $ErrorText, $Context) [void]$global:TrustDone.Add([string]$Context.Name); $global:TrustError = $ErrorText }
function Complete-TestBad { param($Output, $ErrorText, $Context) throw "boom $($Context.Name)" }

# ============================================================================
#  A. View only
# ============================================================================
Describe 'Trust A: view-only deletes nothing, in the code that deletes' {
    $saved = $script:ViewOnlyMode
    Mock Clear-RecycleBin { }
    Mock Restore-Computer { }
    Mock Checkpoint-Computer { }
    Mock Enable-ComputerRestore { }
    Mock Get-TeamsProcesses { @() }
    Mock Get-CleanupTempRoots { Join-Path $TestDrive 'fake-temp' }
    Mock Get-UserRecycleBinBytes { [long]1MB }
    try {
        It 'temp cleanup: the attempt is blocked and the file stays' {
            $file = New-OldFile (Join-Path $TestDrive 'fake-temp')
            $script:ViewOnlyMode = $true
            { Clear-TempFolders } | Should Throw 'View-only mode'
            Test-Path -LiteralPath $file | Should Be $true
        }
        It 'Recycle Bin: the attempt is blocked, Clear-RecycleBin is not called' {
            $script:ViewOnlyMode = $true
            { Clear-UserRecycleBin } | Should Throw 'View-only mode'
            Assert-MockCalled Clear-RecycleBin -Times 0 -Exactly -Scope It
        }
        It 'folder cleanup (browser / Teams / update cache): blocked, the file stays' {
            $folder = Join-Path $TestDrive 'cache'
            $file = New-OldFile $folder
            $script:ViewOnlyMode = $true
            { Remove-FolderContents -Roots @($folder) -OlderThanDays 0 } | Should Throw 'View-only mode'
            Test-Path -LiteralPath $file | Should Be $true
        }
        It 'print queue: blocked, the job stays' {
            $folder = Join-Path $TestDrive 'spool'
            $file = New-OldFile $folder
            $script:ViewOnlyMode = $true
            { Remove-SpoolFiles -Folder $folder } | Should Throw 'View-only mode'
            Test-Path -LiteralPath $file | Should Be $true
        }
        It 'closing Teams, a restore point and System Restore are blocked' {
            $script:ViewOnlyMode = $true
            { Stop-TeamsProcesses } | Should Throw 'View-only mode'
            { New-RestorePoint -Description 'x' } | Should Throw 'View-only mode'
            { Start-SystemRestore -Sequence 1 } | Should Throw 'View-only mode'
            Assert-MockCalled Checkpoint-Computer -Times 0 -Exactly -Scope It
            Assert-MockCalled Restore-Computer -Times 0 -Exactly -Scope It
        }
        foreach ($mode in @(@{ View = $true; Left = $true }, @{ View = $false; Left = $false })) {
            It "the real background runspace, view-only=$($mode.View): file left=$($mode.Left) (folder cleanup)" {
                $folder = Join-Path $TestDrive "bg-folder-$($mode.View)"
                $file = New-OldFile $folder
                $script:ViewOnlyMode = $mode.View
                $answer = Invoke-InRunspace -Command 'Remove-FolderContents' -Parameters @{ Roots = @($folder); OlderThanDays = 0 }
                Test-Path -LiteralPath $file | Should Be $mode.Left
                if ($mode.View) { $answer.Error | Should Match 'View-only mode' } else { $answer.Output.Deleted | Should Be 1 }
            }
            It "the real background runspace, view-only=$($mode.View): file left=$($mode.Left) (print queue)" {
                $folder = Join-Path $TestDrive "bg-spool-$($mode.View)"
                $file = New-OldFile $folder
                $script:ViewOnlyMode = $mode.View
                [void](Invoke-InRunspace -Command 'Remove-SpoolFiles' -Parameters @{ Folder = $folder })
                Test-Path -LiteralPath $file | Should Be $mode.Left
            }
        }
        It 'deny by default: a new action added to the allowlist is refused too' {
            function Invoke-TestFutureAction { 'ran' }
            $AllowedActions = @('Invoke-TestFutureAction')
            $script:ViewOnlyMode = $true
            { Invoke-AllowedAction -Name 'Invoke-TestFutureAction' } | Should Throw 'View-only mode'
        }
        It 'cmdlets of the allowlist are refused (tested with a harmless one)' {
            $AllowedCmdlets = @('Get-Date')
            $script:ViewOnlyMode = $true
            { Invoke-AllowedCmdlet -Name 'Get-Date' } | Should Throw 'View-only mode'
        }
        It 'programs are refused (tested with a harmless ipconfig)' {
            $script:ViewOnlyMode = $true
            { Invoke-AllowedProcess -File 'ipconfig.exe' } | Should Throw 'View-only mode'
        }
        It 'the window tools and the report stay available, the same programs otherwise not' {
            Test-ViewOnlyProcessAllowed -File 'mmc.exe' -NoWait $true | Should Be $true
            Test-ViewOnlyProcessAllowed -File 'powercfg.exe' -Arguments @('/batteryreport') | Should Be $true
            Test-ViewOnlyProcessAllowed -File 'powercfg.exe' -Arguments @('/h', 'off') | Should Be $false
            Test-ViewOnlyProcessAllowed -File 'dism.exe' -NoWait $true | Should Be $false
        }
        It 'every primitive that removes something carries the guard' {
            foreach ($name in 'Remove-FolderContents', 'Remove-SpoolFiles', 'Clear-UserRecycleBin', 'Stop-TeamsProcesses', 'Remove-AutoLogon', 'Reset-UserProxy', 'Reset-OneDrive', 'Reset-SearchIndex', 'Start-SystemRestore') {
                (Get-Command $name).Definition | Should Match 'Assert-ChangesAllowed'
            }
        }
        It 'a new deleting call in Fix.Run.ps1 cannot come without the guard' {
            $ast = [Management.Automation.Language.Parser]::ParseFile($script:Paths.FixRunner, [ref]$null, [ref]$null)
            $functions = $ast.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)
            $deleting = @($functions | Where-Object { $_.Body.Extent.Text -match '\.Delete\(|\bRemove-Item(Property)?\b|\bClear-RecycleBin -' })
            $deleting.Count | Should BeGreaterThan 3
            @($deleting | Where-Object { $_.Body.Extent.Text -notmatch 'Assert-ChangesAllowed' } | ForEach-Object { $_.Name }) -join ',' | Should Be ''
        }
    }
    finally { $script:ViewOnlyMode = $saved }
}

Describe 'Trust A: view-only refuses the allowlisted actions' {
    $saved = $script:ViewOnlyMode
    try {
        It 'every allowlisted action that changes something is refused before it runs' {
            Get-Command Assert-ChangesAllowed -ErrorAction Stop | Out-Null      # without the guard nothing below may be called
            $changing = @($AllowedActions | Where-Object { $_ -notin 'Open-SettingsPage', 'Open-WindowsSecurityPage', 'Start-OutlookSafeMode' })
            foreach ($name in $changing) { Mock $name { } }
            $script:ViewOnlyMode = $true
            foreach ($name in $changing) {
                { Invoke-AllowedAction -Name $name } | Should Throw 'View-only mode'
                Assert-MockCalled $name -Times 0 -Exactly -Scope It
            }
        }
    }
    finally { $script:ViewOnlyMode = $saved }
}

Describe 'Trust A: reading the Recycle Bin' {
    It 'the Recycle Bin is read for real: files are counted, desktop.ini is not' {
        $bin = Join-Path $TestDrive 'bin'
        [void](New-OldFile $bin)
        Set-Content -LiteralPath (Join-Path $bin 'desktop.ini') -Value 'x'
        Mock Get-UserRecycleBinFolder { Join-Path $TestDrive 'bin' }
        $state = Get-UserRecycleBinState
        "$($state.Items)/$($state.Readable)" | Should Be '1/True'
    }
}

Describe 'Trust A: the disk usage window in view-only, and its log' {
    $saved = @{ View = $script:ViewOnlyMode; State = $script:DiskUsageDialog; Logs = $script:Paths.Logs; Busy = $script:FixInProgress }
    Mock Start-BackgroundJob { [pscustomobject]@{ Name = 'fake' } }
    Mock Start-UiTask { }
    Mock Start-Process { }
    Mock Show-ConfirmDialog { $true }
    Mock Update-DiskUsageDialog { }
    Mock Start-DiskUsageFactsRead { }
    Mock Test-DiskUsageActionsAllowed { $true }
    $reset = {
        param([bool]$View)
        $script:ViewOnlyMode = $View
        $script:FixInProgress = $false
        $script:DiskUsageDialog = @{ Local = $true; Token = 1; CleanJob = $null; Uninstaller = $null; Timer = (New-Object Windows.Threading.DispatcherTimer) }
        $script:Paths.Logs = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    }
    $readLog = { (Get-ChildItem -LiteralPath $script:Paths.Logs -Filter 'actions-*.log' | Get-Content -Encoding UTF8) -join "`n" }
    try {
        foreach ($item in 'temp', 'recycle') {
            It "Clean ($item) called directly: no job starts, and the refusal is logged" {
                & $reset $true
                Invoke-DiskUsageClean -Item $item
                Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
                & $readLog | Should Match "diskUsageClean\.$item.*view-only"
            }
            It "Clean ($item) clicked on a button left over: no job starts" {
                & $reset $true
                Invoke-DiskUsageAction -Tag @{ DiskUsageAction = 'clean'; Item = $item }
                Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
            }
        }
        It 'Remove (uninstaller) starts nothing, and the refusal is logged' {
            & $reset $true
            Invoke-DiskUsageUninstall -Name 'X' -Command '"C:\X\uninstall.exe"'
            Assert-MockCalled Start-Process -Times 0 -Exactly -Scope It
            & $readLog | Should Match 'diskUsageUninstall.*view-only'
        }
        It 'no Remove and no Clean button, "Open folder" stays' {
            & $reset $true
            (Get-HeavyFolderAction -Path 'C:\X' -Uninstaller 'C:\X\uninstall.exe' -ActionsAllowed $true).Kind | Should Be 'open'
            (Get-ProgramAction -Program ([pscustomobject]@{ Name = 'X'; Uninstall = 'x.exe' }) -ActionsAllowed $true).Kind | Should Be 'none'
            $size = [pscustomobject]@{ Exists = $true; Bytes = 10; Path = 'C:\D' }
            (Get-QuickItemAction -Item temp -Size $size -ActionsAllowed $true).Kind | Should Be 'none'
            (Get-QuickItemAction -Item recycle -Size $size -ActionsAllowed $true).Kind | Should Be 'none'
            (Get-QuickItemAction -Item downloads -Size $size -ActionsAllowed $true).Kind | Should Be 'open'
        }
        It 'outside view-only: the start and the real result of a cleanup are in the action log' {
            & $reset $false
            Invoke-DiskUsageClean -Item temp
            & $readLog | Should Match 'diskUsageClean\.temp.*starting'
            Complete-DiskUsageClean -Output 'Deleted 7 temp files' -Context @{ Item = 'temp'; Token = 1 }
            & $readLog | Should Match 'finished.*Deleted 7 temp files'
        }
        It 'a failed cleanup is logged as not verified, never as finished' {
            & $reset $false
            Complete-DiskUsageClean -ErrorText 'access denied' -Context @{ Item = 'recycle'; Token = 1 }
            $log = & $readLog
            $log | Should Match 'not verified'
            $log | Should Not Match 'finished'
        }
        It 'a log that cannot be written: the cleanup does not start' {
            & $reset $false
            $blocked = Join-Path $TestDrive 'logs-is-a-file'
            Set-Content -LiteralPath $blocked -Value 'x'
            $script:Paths.Logs = $blocked
            Invoke-DiskUsageClean -Item temp
            Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
        }
        It 'outside view-only an uninstaller start is in the action log, without a claim that it removed anything' {
            & $reset $false
            Invoke-DiskUsageUninstall -Name 'X' -Command '"C:\X\uninstall.exe"'
            Assert-MockCalled Start-Process -Times 1 -Exactly -Scope It
            & $readLog | Should Match 'uninstaller was started; whether it removed anything is not known'
        }
    }
    finally { $script:ViewOnlyMode = $saved.View; $script:DiskUsageDialog = $saved.State; $script:Paths.Logs = $saved.Logs; $script:FixInProgress = $saved.Busy }
}

Describe 'Trust A: deletions by fixes are logged, and only what was verified' {
    $saved = @{ View = $script:ViewOnlyMode; Banner = $script:FixBannerState; Running = $script:RunningFixSteps }
    Mock Clear-RecycleBin { }
    Mock Start-BackgroundJob { [void]$global:TrustOrder.Add('job') }
    Mock Start-UiTask { }
    Mock Set-FixStage { }
    Mock Complete-FixFlow { }
    Mock Set-ToolsResult { }
    Mock Show-ConfirmDialog { $true }
    Mock Start-FixRecheck { }
    $script:ViewOnlyMode = $false
    try {
        foreach ($id in 'freeDiskSpace', 'clearPrintQueue', 'clearBrowserCache', 'clearTeamsCache') {
            It "$id`: the log line is written before the job starts" {
                $global:TrustOrder = New-Object Collections.ArrayList
                Mock Write-ActionLog { [void]$global:TrustOrder.Add('log'); $true }
                $script:FixBannerState = @{}
                Start-FixRun -Context @{ Fix = $script:FixRegistry[$id]; Steps = @(); Command = 'x'; ResultId = 'r' }
                $global:TrustOrder -join ',' | Should Be 'log,job'
            }
        }
        It 'no log line = the deleting fix does not start' {
            $global:TrustOrder = New-Object Collections.ArrayList
            Mock Write-ActionLog { $false }
            $script:FixBannerState = @{}
            Start-FixRun -Context @{ Fix = $script:FixRegistry['clearPrintQueue']; Steps = @(); Command = 'x'; ResultId = 'r' }
            Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
        }
        It 'the result is logged at once, before the re-check, and a timeout is not "done"' {
            Mock Write-ActionLog { $global:TrustLogged = $Result }
            $global:TrustLogged = ''
            Complete-FixRun -ErrorText 'timeout' -Context @{ Fix = $script:FixRegistry['freeDiskSpace']; Command = 'x' }
            $global:TrustLogged | Should Match '^FAILED.*no result.*not confirmed: part may have been deleted'
        }
        It 'Recycle Bin: "Emptied" only after it was read again and is empty' {
            $global:TrustReads = 0
            Mock Get-UserRecycleBinState { $global:TrustReads++; [pscustomobject]@{ Items = $(if ($global:TrustReads -eq 1) { 3 } else { 0 }); Bytes = 5MB; Readable = $true } }
            Clear-UserRecycleBin | Should Match '^Emptied'
            $global:TrustReads | Should Be 2
        }
        It 'Recycle Bin: files still there afterwards = an error, not "Emptied"' {
            Mock Get-UserRecycleBinState { [pscustomobject]@{ Items = 3; Bytes = 5MB; Readable = $true } }
            { Clear-UserRecycleBin } | Should Throw 'still in the Recycle Bin'
        }
        It 'Recycle Bin: unreadable afterwards = not verified' {
            Mock Get-UserRecycleBinState { [pscustomobject]@{ Items = 0; Bytes = 0; Readable = $false } }
            { Clear-UserRecycleBin } | Should Throw 'not verified'
        }
    }
    finally { $script:ViewOnlyMode = $saved.View; $script:FixBannerState = $saved.Banner; $script:RunningFixSteps = $saved.Running }
}

if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'src\remote')) {
    Describe 'Trust A: the operator console in view-only runs nothing on another PC' {
        $saved = $script:ViewOnlyMode
        Mock Get-ActiveScanContext { [pscustomobject]@{ Source = 'Agent'; TargetHost = 'VM-1'; AgentSessionId = 7; AgentKey = 'k' } }
        Mock Test-RemoteFixAllowed { $true }
        Mock Test-OperatorSession { $true }
        Mock Confirm-AgentVerificationCode { $true }
        Mock Confirm-FixStart { }
        Mock New-AgentFixJob { }
        Mock Start-UiTask { }
        Mock Set-FixStage { }
        Mock Complete-FixFlow { }
        Mock Write-ActionLog { }
        Mock Show-ConfirmDialog { $true }
        try {
            It 'asked: refused before the confirmation' {
                $script:ViewOnlyMode = $true
                Invoke-AgentFix -FixId 'clearPrintQueue' -ResultId 'r'
                Assert-MockCalled Confirm-FixStart -Times 0 -Exactly -Scope It
                Assert-MockCalled Write-ActionLog -Times 1 -Scope It -ParameterFilter { $Result -match 'view-only' }
            }
            It 'started directly: nothing is sent' {
                $script:ViewOnlyMode = $true
                Start-AgentFixRun -Context @{ Fix = $script:FixRegistry['clearPrintQueue']; AgentTarget = 'VM-1' }
                Assert-MockCalled New-AgentFixJob -Times 0 -Exactly -Scope It
            }
            It 'has its text in both languages' {
                try {
                    foreach ($code in 'en', 'uk') { Set-Language -Code $code; Get-Text -Key 'agent.fix.viewOnly' | Should Not Be 'agent.fix.viewOnly' }
                }
                finally { Set-Language -Code 'en' }
            }
        }
        finally { $script:ViewOnlyMode = $saved }
    }
}

# ============================================================================
#  B. Restore point
# ============================================================================
Describe 'Trust B: Created is the real result' {
    $saved = $script:ViewOnlyMode
    $script:ViewOnlyMode = $false
    Mock Enable-ComputerRestore { }
    Mock Get-SystemProtectionState { $true }
    Mock Start-Sleep { }
    Mock Checkpoint-Computer { $global:TrustMade = $true }
    Mock Get-ComputerRestorePoint { if ($global:TrustMade) { & $global:TrustAfter } else { & $global:TrustBefore } }
    $name = 'PC Scanner - before test'
    $cases = @(
        @{ Name = 'a new point with our description'; Created = $true; Before = { New-TestPoint 10 'older' 50 }; After = { New-TestPoint 10 'older' 50; New-TestPoint 11 'PC Scanner - before test' } }
        @{ Name = 'the first point on this PC'; Created = $true; Before = { }; After = { New-TestPoint 1 'PC Scanner - before test' } }
        @{ Name = 'ours, and another program''s right after it'; Created = $true; Before = { }; After = { New-TestPoint 1 'PC Scanner - before test'; New-TestPoint 2 'Windows Update' } }
        @{ Name = 'nothing new, no warning'; Created = $false; Before = { New-TestPoint 10 'older' 50 }; After = { New-TestPoint 10 'older' 50 } }
        @{ Name = 'an empty list afterwards'; Created = $false; Before = { }; After = { } }
        @{ Name = 'the list cannot be read at all'; Created = $false; Before = { throw 'denied' }; After = { throw 'denied' } }
        @{ Name = 'the list could not be read before (an old point looks new)'; Created = $false; Before = { throw 'denied' }; After = { New-TestPoint 10 'PC Scanner - before test' 30 } }
        @{ Name = 'the list could not be read afterwards'; Created = $false; Before = { New-TestPoint 10 'older' 50 }; After = { throw 'denied' } }
        @{ Name = 'only another program made a point'; Created = $false; Before = { New-TestPoint 10 'older' 50 }; After = { New-TestPoint 10 'older' 50; New-TestPoint 11 'Windows Update' } }
        @{ Name = 'an old point with the same description'; Created = $false; Before = { New-TestPoint 10 'PC Scanner - before test' 50 }; After = { New-TestPoint 10 'PC Scanner - before test' 50 } }
    )
    try {
        foreach ($case in $cases) {
            It "$($case.Name): Created=$($case.Created)" {
                $global:TrustMade = $false; $global:TrustBefore = $case.Before; $global:TrustAfter = $case.After
                $point = New-RestorePoint -Description $name
                $point.Created | Should Be $case.Created
                if ($case.Created) { $point.Error | Should BeNullOrEmpty } else { $point.Error | Should Not BeNullOrEmpty }
            }
        }
        It 'Checkpoint-Computer fails: Created=False, with the error' {
            Mock Checkpoint-Computer { throw 'VSS failed' }
            $global:TrustMade = $false; $global:TrustBefore = { }
            $point = New-RestorePoint -Description $name
            $point.Created | Should Be $false
            $point.Error | Should Match 'VSS failed'
        }
        It 'protection still off after turning it on: Created=False, no checkpoint' {
            Mock Get-SystemProtectionState { $false }
            $point = New-RestorePoint -Description $name -EnableProtection
            $point.Created | Should Be $false
            Assert-MockCalled Checkpoint-Computer -Times 0 -Exactly -Scope It
        }
        It 'a point that shows up a second later is still verified' {
            Mock Get-SystemProtectionState { $true }
            Mock Checkpoint-Computer { }
            $global:TrustReads = 0
            Mock Get-ComputerRestorePoint { $global:TrustReads++; if ($global:TrustReads -ge 3) { New-TestPoint 1 'PC Scanner - before test' } }
            (New-RestorePoint -Description $name).Created | Should Be $true
        }
    }
    finally { $script:ViewOnlyMode = $saved }
}

Describe 'Trust B: the caller says it honestly and asks' {
    $saved = @{ Handled = $script:RestorePointHandled; Status = $script:RestorePointStatus }
    Mock Start-FixRun { }
    Mock Start-RestorePoint { }
    Mock Complete-FixFlow { $global:TrustOutcome = $OutcomeKey }
    Mock Set-ToolsResult { }
    Mock Write-ActionLog { [void]$global:TrustLog.Add($Result) }
    Mock Show-ConfirmDialog { $global:TrustAsked = @{ Message = $Message; Cancel = $CancelText }; $global:TrustAnswer }
    $points = @(
        @{ Name = 'an error'; Point = @{ Protection = $true; Created = $false; Error = 'VSS failed' } }
        @{ Name = 'Created=False without an error'; Point = @{ Protection = $true; Created = $false } }
        @{ Name = 'protection still off after enabling'; Point = @{ Protection = $false; Enabled = $true; Created = $false } }
        @{ Name = 'the 24 h limit'; Point = @{ Protection = $true; Created = $false; LimitHit = $true; LatestTime = (Get-Date).AddHours(-3) } }
    )
    $start = {
        param([bool]$Answer)
        $global:TrustAnswer = $Answer; $global:TrustAsked = $null; $global:TrustOutcome = $null
        $global:TrustLog = New-Object Collections.ArrayList
        $script:RestorePointHandled = $false; $script:RestorePointStatus = $null
    }
    try {
        foreach ($case in $points) {
            It "$($case.Name), answer No: asked with a Cancel, the fix does not run" {
                & $start $false
                Complete-RestorePoint -Output ([pscustomobject]$case.Point) -Context @{ Fix = $script:FixRegistry['syncTime']; ResultId = 'r'; Command = 'x' }
                $global:TrustAsked.Cancel | Should Not BeNullOrEmpty
                Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It
                $global:TrustLog -join "`n" | Should Not Match 'restore point created'
            }
            It "$($case.Name), answer Yes: runs, and the log / ticket never say created" {
                & $start $true
                Complete-RestorePoint -Output ([pscustomobject]$case.Point) -Context @{ Fix = $script:FixRegistry['syncTime']; ResultId = 'r'; Command = 'x' }
                $global:TrustAsked.Cancel | Should Not BeNullOrEmpty
                Assert-MockCalled Start-FixRun -Times 1 -Exactly -Scope It
                $global:TrustLog -join "`n" | Should Not Match 'restore point created'
                $script:RestorePointStatus.Key | Should Not Be 'created'
            }
        }
        It 'a verified point: no question, "created" with the point''s own time' {
            & $start $false
            $time = Get-Date '2026-11-22 07:30'
            Complete-RestorePoint -Output ([pscustomobject]@{ Protection = $true; Created = $true; LatestTime = $time }) -Context @{ Fix = $script:FixRegistry['syncTime']; ResultId = 'r' }
            $global:TrustAsked | Should BeNullOrEmpty
            $script:RestorePointStatus.Key | Should Be 'created'
            $script:RestorePointStatus.Time | Should Be $time
        }
        It 'protection was turned on, then cancelled: not "nothing was changed"' {
            & $start $false
            Complete-RestorePoint -Output ([pscustomobject]@{ Protection = $true; Enabled = $true; Created = $false; Error = 'x' }) -Context @{ Fix = $script:FixRegistry['syncTime']; ResultId = 'r'; EnableTried = $true }
            $global:TrustOutcome | Should Be 'cancelledProtection'
            $global:TrustLog -join "`n" | Should Match 'System Protection turned on'
        }
        It 'the question says it could not be created and does not promise the fix can be undone, in both languages' {
            try {
                Set-Language -Code 'en'
                Get-Text -Key 'fix.rp.failedTitle' | Should Match 'could not be created'
                Get-Text -Key 'fix.rp.failedText' | Should Not Match 'can be undone'
                Set-Language -Code 'uk'
                Get-Text -Key 'fix.rp.failedTitle' | Should Match 'створити не вдалося'
                Get-Text -Key 'fix.rp.failedText' | Should Not Match 'його можна скасувати'
            }
            finally { Set-Language -Code 'en' }
        }
    }
    finally { $script:RestorePointHandled = $saved.Handled; $script:RestorePointStatus = $saved.Status }
}

# ============================================================================
#  G. Risk labels
# ============================================================================
Describe 'Trust G: fixes that delete say so, in both languages' {
    $expected = @{
        deletes    = 'freeDiskSpace clearPrintQueue clearBrowserCache clearTeamsCache cleanWuCache rebuildSearchIndex flushDns'
        removes    = 'removeAutoLogon resetUserProxy resetOneDrive resetNetworkStack'
        reversible = 'resetWinHttpProxy setNetworkPrivate enableCrashDumps startAutoService vendorServiceManual startSpooler disableStartup enableStartup turnOffFastStartup enableFirewall enableUac uacDefaultPrompt disableSmb1 enableRdpNla disableBuiltinAdmin disableGuest disableAutoRun'
        mayRemove  = 'defenderQuickScan defenderRealtime'
        noUndo     = 'reconnectDrives restartAudio scanHardware renewIp restartOneDrive repairSystem defenderSignatures restartWuService syncTime refreshPolicy installDriverUpdate installAllDriverUpdates repairFromIso installDeviceDriver'
    }
    It 'every fix is classified on purpose: a new one has to be added here' {
        foreach ($kind in $expected.Keys) {
            $actual = @($script:FixRegistry.Values | Where-Object { $_.Kind -eq 'Fix' -and $_.Reversal -eq $kind } | ForEach-Object Id | Sort-Object) -join ','
            $actual | Should Be (@($expected[$kind] -split ' ' | Sort-Object) -join ',')
        }
    }
    It 'a fix with a deleting step cannot carry a harmless label' {
        $deleting = 'Clear-TempFolders', 'Clear-UserRecycleBin', 'Clear-SpoolFolder', 'Clear-WuDownloadCache', 'Clear-TeamsCache', 'Clear-BrowserCache', 'Reset-SearchIndex', 'Delete-DeliveryOptimizationCache', 'Remove-AutoLogon', 'Reset-UserProxy', 'Reset-OneDrive'
        $found = @($script:FixRegistry.Values | Where-Object {
                $text = (@($_.Steps | ForEach-Object { [string]$_.Action; [string]$_.Cmdlet }) -join ' ') + ' ' + [string]$_.StepsForItems
                @($deleting | Where-Object { $text -match [regex]::Escape($_) }).Count })
        $found.Count | Should BeGreaterThan 8
        @($found | Where-Object { $_.Reversal -notin 'deletes', 'removes' } | ForEach-Object Id) -join ',' | Should Be ''
    }
    $words = @{
        en = @{ Good = 'deletes for good.*will not bring it back'; Bad = 'nothing permanent|Risk[^\r\n]*: low' }
        uk = @{ Good = 'видаляє назавжди.*не поверне'; Bad = 'нічого не змінюється назавжди|Ризик[^\r\n]*: низький' }
    }
    Mock Write-ActionLog { }
    Mock Set-ToolsResult { }
    Mock Start-FixRun { }
    Mock Start-RestorePoint { }
    Mock Show-ConfirmDialog { $global:TrustNotes = $Notes -join "`n"; $false }
    foreach ($code in 'en', 'uk') {
        foreach ($id in ($expected.deletes -split ' ')) {
            It "$code : the confirmation of $id says it is for good, and never low risk" {
                Set-Language -Code $code
                try {
                    $fix = $script:FixRegistry[$id].PSObject.Copy()
                    $fix.DynamicItems = $null; $fix.Items = @()      # the dialog only, without reading this PC
                    $global:TrustNotes = ''
                    Confirm-FixStart -Context @{ Fix = $fix; ResultId = 'r'; Command = 'x' }
                    $global:TrustNotes | Should Match $words[$code].Good
                    $global:TrustNotes | Should Not Match $words[$code].Bad
                }
                finally { Set-Language -Code 'en' }
            }
        }
        It "$code : all four labels exist, and the old false one is gone" {
            Set-Language -Code $code
            try {
                foreach ($kind in 'reversible', 'deletes', 'removes', 'noUndo') { Get-Text -Key "fix.risk.$kind" | Should Not Be "fix.risk.$kind" }
                Get-Text -Key 'fix.risk.low' | Should Not Match 'nothing permanent|нічого не змінюється назавжди'
            }
            finally { Set-Language -Code 'en' }
        }
        It "$code : no short text calls a deleting fix safe, and the strip does not either" {
            Set-Language -Code $code
            try {
                foreach ($key in 'fixes.flushDns.short', 'fixes.clearPrintQueue.short', 'tools.strip', 'tools.hint') { Get-Text -Key $key | Should Not Match '\bsafe\b|безпечн' }
                Get-Text -Key 'diskUsage.modeLocal' | Should Not Match 'never deletes|сам нічого не видаляє'
            }
            finally { Set-Language -Code 'en' }
        }
    }
    It 'the print queue is not in "Fix all safe issues", even with the flag' {
        $fix = $script:FixRegistry['clearPrintQueue'].PSObject.Copy()
        $fix.BatchSafe = $true
        Test-FixBatchSafe -Fix $fix | Should Be $false
    }
    It 'flushDns stays in the batch, and the plan says it deletes' {
        Mock Get-CurrentFixPlan { [pscustomobject]@{ Safe = @([pscustomobject]@{ Fix = $script:FixRegistry['flushDns']; ResultIds = @('n') }); Decide = @() } }
        Mock Test-FixesAllowed { $true }
        Mock Test-IsAdmin { $true }
        Mock Test-ViewOnlyBlocksFix { $false }
        Mock Show-ConfirmDialog { $global:TrustNotes = (@($Checks | ForEach-Object { $_.Text }) -join "`n"); $false }
        $script:FixInProgress = $false; $script:IsScanning = $false
        Invoke-FixAll
        $global:TrustNotes | Should Match 'deletes for good'
    }
}

# ============================================================================
#  F. Stale results
# ============================================================================
Describe 'Trust F: after a timeout or an interrupted scan the cache is empty' {
    $saved = @{}
    foreach ($name in 'UI', 'CheckFacts', 'RemoteCheckFacts', 'LastScan', 'ScanState', 'ScanTimer', 'JobTimer', 'TaskTimer', 'PageScrollTimer', 'IsScanning', 'DemoMode', 'SystemInfo', 'FixOutcomes', 'ScanTransport', 'HeaderJob', 'CardXamlText', 'ScanStatus', 'ActiveFilter', 'FixInProgress') {
        $saved[$name] = Get-Variable -Name $name -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:CardXamlText = Get-Content -LiteralPath $script:Paths.CardXaml -Raw -Encoding UTF8
    Update-UiStrings
    Mock Start-HeaderJob { }
    Mock Show-AppError { }
    Mock Start-UiTask { }
    $seed = {
        New-TestTimers
        $script:DemoMode = $false; $script:IsScanning = $false; $script:FixInProgress = $false; $script:HeaderJob = $null; $script:LastScan = $null
        $script:ActiveFilter = ''
        $script:CheckFacts = @{ disk = 'old'; bitlocker = 'old'; performance = 'old' }
        $script:RemoteCheckFacts = @{ disk = 'old' }
        $script:FixOutcomes = @{ 'disk-1' = 'fixed' }
        $script:SystemInfo = $null
        Initialize-SystemInfo
        $script:SystemInfo.disks = @([pscustomobject]@{ drive = 'C:'; label = 'OLD'; sizeGB = 100; freeGB = 50; freePercent = 50 })
        $script:UI.PermissionCheck.IsChecked = $true
        $global:TrustDiskOk = $false
        Set-ScanTransport -Transport ([pscustomobject]@{
                Source       = 'Local'
                ReportDir    = $null
                Open         = { New-ScanContext -Source Local -Elevated $true }
                StartCheck   = { param($Files, $Command, $Parameters) [pscustomobject]@{ Name = $Command; Handle = [pscustomobject]@{ IsCompleted = ($global:TrustDiskOk -and $Command -eq 'Get-TestOk') }; State = @{ Started = Get-Date }; Submitted = Get-Date } }
                GetRunningMs = { param($Job) 99999999 }
                Receive      = { param($Job) 'fresh' }
                Stop         = { param($Job) }
                Close        = { }
            })
    }
    $scan = { Start-Scan; $script:ScanTimer.Stop(); $guard = 0; while ($script:IsScanning -and $guard -lt 50) { Step-Scan; $guard++ } }
    $stuck = New-CheckDefinition -Id 'disk' -Background @{ Files = @(); Command = 'Get-TestStuck' } -Evaluate { } -ManualCommand 'x'
    try {
        It 'the scan times out: CheckFacts is empty' {
            & $seed
            $global:TrustChecks = @($stuck)
            Mock Get-ScanChecks { , $global:TrustChecks }
            & $scan
            $script:IsScanning | Should Be $false
            @($script:LastScan.Results | Where-Object { $_.Id -eq 'disk-timeout' }).Count | Should Be 1
            $script:CheckFacts.Count | Should Be 0
            $script:RemoteCheckFacts.Count | Should Be 0
        }
        It 'the scan times out: no old header value and no old "Fixed" mark' {
            & $seed
            $global:TrustChecks = @($stuck)
            Mock Get-ScanChecks { , $global:TrustChecks }
            & $scan
            $script:SystemInfo.disks | Should BeNullOrEmpty
            $script:SystemInfo.diskError | Should Not BeNullOrEmpty
            $script:FixOutcomes.Count | Should Be 0
        }
        It 'Home / Work after a timed-out scan: nothing old to re-rate from' {
            & $seed
            $global:TrustChecks = @($stuck)
            Mock Get-ScanChecks { , $global:TrustChecks }
            & $scan
            $checks = @([pscustomobject]@{ Id = 'disk'; ProfileAware = $true; Evaluate = { New-ScanResult -CheckId disk -Id 'stale' -Severity OK -TextKey 'diskWearOK' } })
            Get-ProfileReratedResults -Scan $script:LastScan -Store $script:CheckFacts -Checks $checks | Should BeNullOrEmpty
        }
        It 'one check times out: the others keep what THIS scan read, and only that' {
            & $seed
            $ok = New-CheckDefinition -Id 'time' -Background @{ Files = @(); Command = 'Get-TestOk' } -Evaluate { } -ManualCommand 'x'
            $global:TrustChecks = @($ok, $stuck)
            Mock Get-ScanChecks { , $global:TrustChecks }
            $global:TrustDiskOk = $true
            & $scan
            @($script:CheckFacts.Keys) -join ',' | Should Be 'time'
            $script:CheckFacts['time'] | Should Be 'fresh'
        }
        It 'the window''s real timer: a scan that breaks off leaves an empty cache and no results' {
            & $seed
            Register-UiEvents
            $script:IsScanning = $true
            $script:ScanState = $null
            Mock Step-Scan { throw 'scan broke' }
            $script:ScanTimer.Interval = [TimeSpan]::FromMilliseconds(10)
            $script:ScanTimer.Start()
            Wait-Dispatcher -Until { -not $script:IsScanning }
            $script:ScanTimer.Stop()
            $script:IsScanning | Should Be $false
            $script:LastScan | Should BeNullOrEmpty
            $script:CheckFacts.Count | Should Be 0
        }
        It 'a failed header read does not keep the values of the read before' {
            & $seed
            $script:SystemInfo.Computer = [pscustomobject]@{ Name = 'OLD' }
            $script:HeaderJob = [pscustomobject]@{ Handle = [pscustomobject]@{ IsCompleted = $false } }
            Mock Get-BackgroundJobRunningMs { 99999 }
            Mock Stop-BackgroundJob { }
            Mock Set-SystemHeader { }
            Receive-HeaderJob
            $script:SystemInfo.Computer | Should BeNullOrEmpty
        }
    }
    finally {
        foreach ($name in 'ScanTimer', 'TaskTimer') { $timer = Get-Variable -Name $name -Scope Script -ValueOnly -ErrorAction SilentlyContinue; if ($timer) { $timer.Stop() } }
        foreach ($name in $saved.Keys) { Set-Variable -Name $name -Scope Script -Value $saved[$name] }
    }
}

Describe 'Trust F: a re-check that timed out is never "fixed"' {
    $saved = @{ Facts = $script:CheckFacts; Last = $script:LastScan; History = $script:FixHistory; Outcomes = $script:FixOutcomes; Info = $script:SystemInfo }
    Mock Set-SystemHeader { }
    Mock Update-CategoryResults { }
    Mock Set-ToolsResult { }
    Mock Show-FixFailure { }
    Mock Show-ConfirmDialog { $true }
    Mock Save-FixOutput { }
    Mock Get-ResultCards { }
    Mock Write-ActionLog { $global:TrustLogged = $Result }
    Mock Complete-FixFlow { $global:TrustOutcome = $OutcomeKey }
    $run = [pscustomobject]@{ Success = $true; Steps = @([pscustomobject]@{ Command = 'x'; ExitCode = 0; Error = $null; TimedOut = $false; Output = 'ok'; Skipped = $false }) }
    $start = {
        $script:LastScan = $null; $script:FixOutcomes = @{}
        $script:CheckFacts = @{ network = 'old'; office = 'old'; search = 'old' }
        $script:FixHistory = New-Object System.Collections.Generic.List[object]
        $global:TrustOutcome = ''; $global:TrustLogged = ''
    }
    try {
        foreach ($resultId in 'net-5-dns', '') {
            It "re-check timeout (card '$resultId'): unverified in the result, the log and the ticket history; old facts forgotten" {
                & $start
                Complete-FixRecheck -ErrorText 'timeout' -Context @{ Fix = $script:FixRegistry['flushDns']; ResultId = $resultId; Run = $run; Started = (Get-Date); Command = 'x' }
                $global:TrustOutcome | Should Be 'unverified'
                $global:TrustLogged | Should Not Match '^(fixed|ok)'
                $script:FixHistory[0].Outcome | Should Be 'unverified'
                $script:CheckFacts.ContainsKey('network') | Should Be $false
            }
        }
        It 'batch: a check that could not run is unverified, not fixed' {
            Get-BatchItemOutcome -RunSucceeded $true -ResultIds @('net-5-dns') -FreshResults @([pscustomobject]@{ Id = 'network-error'; Severity = 'Unknown' }) | Should Be 'unverified'
        }
        It 'Teams / browser summaries do not read "cleared, nothing left" out of no facts' {
            $context = @{ Run = $run; Chosen = @('newTeams'); Sizes = [pscustomobject]@{ newTeams = 1GB } }
            (Get-TeamsCacheSummary -Context $context -After $null).Key | Should Be 'fix.summaryNotVerified'
            (Get-BrowserCacheSummary -Context $context -After $null).Key | Should Be 'fix.summaryNotVerified'
        }
        It 'a run without any result gets no "cleared" summary' {
            & $start
            Complete-FixRecheck -ErrorText 'timeout' -Context @{ Fix = $script:FixRegistry['clearBrowserCache']; ResultId = 'b'; Run = [pscustomobject]@{ Success = $false; Steps = @() }; RunError = 'timeout'; Started = (Get-Date); Command = 'x'; Chosen = @('edge') }
            $global:TrustLogged | Should Not Match 'cleared'
        }
    }
    finally { $script:CheckFacts = $saved.Facts; $script:LastScan = $saved.Last; $script:FixHistory = $saved.History; $script:FixOutcomes = $saved.Outcomes; $script:SystemInfo = $saved.Info }
}

# ============================================================================
#  C. Background tasks
# ============================================================================
Describe 'Trust C: one failed background task does not clear the others' {
    $saved = @{}
    foreach ($name in 'UI', 'ScanTimer', 'JobTimer', 'TaskTimer', 'PageScrollTimer', 'FixInProgress', 'FixBannerState', 'RunningFixSteps', 'FixHistory') {
        $saved[$name] = Get-Variable -Name $name -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    }
    $savedTasks = $script:UiTasks.ToArray()
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Mock Update-FixBanner { }
    Mock Set-FixBusy { $script:FixInProgress = $Busy }
    Mock Write-ActionLog { }
    Mock Write-Log { [void]$global:TrustLog.Add($Message) }
    Mock Show-AppError { }
    Mock Invoke-FixEmergencyRestore { }
    $reset = {
        New-TestTimers
        $script:UiTasks.Clear()
        $script:FixInProgress = $false; $script:RunningFixSteps = $null
        $script:FixHistory = New-Object System.Collections.Generic.List[object]
        $global:TrustDone = New-Object Collections.ArrayList
        $global:TrustLog = New-Object Collections.ArrayList
        $global:TrustError = $null
    }
    $fix = [pscustomobject]@{ Id = 'syncTime'; Kind = 'Fix' }
    try {
        It 'a failing continuation: the next task still completes, the waiting one stays' {
            & $reset
            Start-UiTask -OnDone 'Complete-TestBad' -Context @{ Name = 'bad' }
            Start-UiTask -OnDone 'Complete-TestGood' -Context @{ Name = 'good' }
            Start-UiTask -DelayMs 600000 -OnDone 'Complete-TestGood' -Context @{ Name = 'later' }
            { Step-UiTasks } | Should Not Throw
            $global:TrustDone -join ',' | Should Be 'good'
            $script:UiTasks.Count | Should Be 1
            $script:UiTasks[0].Context.Name | Should Be 'later'
            $script:TaskTimer.IsEnabled | Should Be $true
        }
        It 'the window''s real timer: a failure does not clear the queue' {
            & $reset
            Register-UiEvents
            $script:TaskTimer.Interval = [TimeSpan]::FromMilliseconds(10)
            Start-UiTask -OnDone 'Complete-TestBad' -Context @{ Name = 'bad' }
            Start-UiTask -DelayMs 600000 -OnDone 'Complete-TestGood' -Context @{ Name = 'later' }
            Wait-Dispatcher -Until { $script:UiTasks.Count -lt 2 }
            $script:TaskTimer.Stop()
            $script:UiTasks.Count | Should Be 1
            $script:UiTasks[0].Context.Name | Should Be 'later'
        }
        It 'every failure is logged, not only the first' {
            & $reset
            Start-UiTask -OnDone 'Complete-TestBad' -Context @{ Name = 'one' }
            Start-UiTask -OnDone 'Complete-TestBad' -Context @{ Name = 'two' }
            { Step-UiTasks } | Should Not Throw
            $log = $global:TrustLog -join "`n"
            $log | Should Match 'boom one'
            $log | Should Match 'boom two'
        }
        It 'a job that cannot be polled: its continuation gets the error, the others live' {
            & $reset
            Mock Get-BackgroundJobRunningMs { throw 'poll broke' }
            Mock Stop-BackgroundJob { }
            Start-UiTask -Job ([pscustomobject]@{ Handle = [pscustomobject]@{ IsCompleted = $false } }) -OnDone 'Complete-TestGood' -Context @{ Name = 'polled' }
            Start-UiTask -DelayMs 600000 -OnDone 'Complete-TestGood' -Context @{ Name = 'later' }
            { Step-UiTasks } | Should Not Throw
            $global:TrustDone -join ',' | Should Be 'polled'
            $global:TrustError | Should Match 'poll broke'
            $script:UiTasks.Count | Should Be 1
        }
        It 'a job that returns an error is logged and delivered' {
            & $reset
            Mock Receive-BackgroundJob { throw 'receive broke' }
            Start-UiTask -Job ([pscustomobject]@{ Handle = [pscustomobject]@{ IsCompleted = $true } }) -OnDone 'Complete-TestGood' -Context @{ Name = 'received' }
            Step-UiTasks
            $global:TrustError | Should Match 'receive broke'
            $global:TrustLog -join "`n" | Should Match 'receive broke'
        }
        It 'a side task fails during a fix: the fix stays busy and keeps its task' {
            & $reset
            $script:FixInProgress = $true
            Start-UiTask -OnDone 'Complete-TestBad' -Context @{ Name = 'side' }
            Start-UiTask -DelayMs 600000 -OnDone 'Complete-TestGood' -Context @{ Name = 'fix'; Fix = $fix }
            { Step-UiTasks } | Should Not Throw
            $script:FixInProgress | Should Be $true
            $script:UiTasks.Count | Should Be 1
        }
        It 'the fix''s own continuation fails: not orphaned - free, restored, "not verified" in the history' {
            & $reset
            $script:FixInProgress = $true
            $script:RunningFixSteps = @(@{ Cmdlet = 'Start-Service'; Parameters = @{ Name = 'w32time' } })
            $run = [pscustomobject]@{ Success = $true; Steps = @([pscustomobject]@{ ExitCode = 0 }) }
            Start-UiTask -OnDone 'Complete-TestBad' -Context @{ Name = 'fix'; Fix = $fix; Run = $run; Started = (Get-Date); Command = 'x' }
            { Step-UiTasks } | Should Not Throw
            $script:FixInProgress | Should Be $false
            Assert-MockCalled Invoke-FixEmergencyRestore -Times 1 -Exactly -Scope It
            $script:FixHistory[0].Outcome | Should Be 'unverified'
            Assert-MockCalled Write-ActionLog -Scope It -ParameterFilter { $Result -match 'not verified' }
        }
    }
    finally {
        if ($script:TaskTimer) { $script:TaskTimer.Stop() }
        $script:UiTasks.Clear()
        foreach ($task in $savedTasks) { $script:UiTasks.Add($task) }
        foreach ($name in $saved.Keys) { Set-Variable -Name $name -Scope Script -Value $saved[$name] }
    }
}
