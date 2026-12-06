. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The guardian, stage 3a: the living loop (when the tick runs), Windows' events (what wakes it), the low priority, the
# Task Scheduler start. Time, the tick, the subscriptions and the Scheduler are fakes unless a test says otherwise:
# nothing is registered with Windows, nothing on this PC is changed.

$script:L0 = Get-Date '2026-11-25 09:00'

function New-LoopConfig {
    param([hashtable]$Change = @{}, [bool]$Enabled = $true)
    $base = Get-GuardianConfig
    $config = @{}
    foreach ($level in $base.Keys) { if ($base[$level] -is [hashtable]) { $copy = @{}; foreach ($k in $base[$level].Keys) { $copy[$k] = $base[$level][$k] }; $config[$level] = $copy } else { $config[$level] = $base[$level] } }
    $config.enabled = $Enabled
    foreach ($path in $Change.Keys) { $level, $name = $path -split '\.', 2; $config[$level][$name] = $Change[$path] }
    $config
}

function New-FakeLoop {
    param($Config = (New-LoopConfig), [bool]$Smart = $true)
    $script:GuardianTick = $null
    $script:GuardianLoop = @{ LastLightAt = $null; LastWakeAt = $null; PendingWake = $null; Watchers = @(); SmartAvailable = $Smart; Config = $Config }
}

# Runs the loop second by second like the tray's timer (2 s steps) and returns the minutes at which a tick started.
function Invoke-LoopMinutes {
    param([double]$Minutes, [scriptblock]$EachStep)
    $starts = New-Object Collections.ArrayList
    for ($s = 0; $s -le $Minutes * 60; $s += 2) {
        $now = $script:L0.AddSeconds($s)
        if ($EachStep) { & $EachStep $s }
        $did = Step-GuardianLoop -Now $now
        if ($did -in 'light', 'wake') { [void]$starts.Add([pscustomobject]@{ Minute = $s / 60; Action = $did }) }
    }
    , $starts.ToArray()
}

Describe 'Guardian loop: the light tick on its interval, never more often' {
    It 'every schedule.lightTickMinutes (5): at 0, 5, 10 ... - not one tick more in 30 minutes' {
        New-FakeLoop
        $global:LoopTicks = New-Object Collections.ArrayList
        Mock Start-GuardianTick { [void]$global:LoopTicks.Add([pscustomobject]@{ Now = $Now; Force = [bool]$ForceEmergency }) }
        Mock Get-GuardianWake { $null }
        $starts = Invoke-LoopMinutes -Minutes 30
        (@($starts | ForEach-Object { $_.Minute }) -join ',') | Should Be '0,5,10,15,20,25,30'
        $global:LoopTicks.Count | Should Be 7
        @($global:LoopTicks | Where-Object Force).Count | Should Be 0           # a planned light tick: the engine's own emergency interval
    }
}

Describe 'Guardian loop: the interval comes from the config' {
    It 'lightTickMinutes = 12: 0, 12, 24 in 30 minutes' {
        New-FakeLoop -Config (New-LoopConfig -Change @{ 'schedule.lightTickMinutes' = 12 })
        Mock Start-GuardianTick { }
        Mock Get-GuardianWake { $null }
        (@((Invoke-LoopMinutes -Minutes 30) | ForEach-Object { $_.Minute }) -join ',') | Should Be '0,12,24'
    }
    It 'the default is 5 minutes, and it is in thresholds.json' {
        $script:GuardianDefaults.schedule.lightTickMinutes | Should Be 5
        (Get-GuardianConfig).schedule.lightTickMinutes | Should Be 5
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\config\thresholds.json') -Raw | ConvertFrom-Json).guardian.schedule.lightTickMinutes.value | Should Be 5
    }
}

Describe 'Guardian loop: a running tick is never doubled' {
    It 'while the readings run, the loop only moves that tick on (no second tick starts)' {
        New-FakeLoop
        $script:GuardianTick = @{ Started = $script:L0 }                 # a tick in progress
        Mock Start-GuardianTick { throw 'must not start' }
        Mock Step-GuardianTick { }
        Mock Get-GuardianWake { $null }
        Step-GuardianLoop -Now $script:L0.AddMinutes(20) | Should Be 'busy'
        Assert-MockCalled Step-GuardianTick -Times 1 -Exactly -Scope It
        Assert-MockCalled Start-GuardianTick -Times 0 -Exactly -Scope It
        $script:GuardianTick = $null
    }
}

Describe 'Guardian loop: an event wakes the same tick' {
    It 'a WHEA / device / SMART event: the tick starts at the next step, with a fresh emergency reading' {
        New-FakeLoop
        $script:GuardianLoop.LastLightAt = $script:L0                    # the last light tick just ran
        $global:LoopTicks = New-Object Collections.ArrayList
        Mock Start-GuardianTick { [void]$global:LoopTicks.Add([pscustomobject]@{ Now = $Now; Force = [bool]$ForceEmergency; Config = $Config }) }
        $global:LoopWake = 'device'
        Mock Get-GuardianWake { $w = $global:LoopWake; $global:LoopWake = $null; $w }
        Step-GuardianLoop -Now $script:L0.AddSeconds(40) | Should Be 'wake'
        $global:LoopTicks.Count | Should Be 1
        $global:LoopTicks[0].Force | Should Be $true
        Step-GuardianLoop -Now $script:L0.AddSeconds(42) | Should Be 'none'      # the flag was taken: no second tick
    }
}

Describe 'Guardian loop: a burst of events is one wake' {
    It 'within eventDebounceSeconds (30) a new event waits; after it, the waiting event wakes the tick' {
        New-FakeLoop
        $script:GuardianLoop.LastLightAt = $script:L0
        Mock Start-GuardianTick { }
        $global:LoopWake = 'device'
        Mock Get-GuardianWake { $w = $global:LoopWake; $global:LoopWake = $null; $w }
        Step-GuardianLoop -Now $script:L0.AddSeconds(10) | Should Be 'wake'
        $global:LoopWake = 'device'
        Step-GuardianLoop -Now $script:L0.AddSeconds(20) | Should Be 'none'
        Step-GuardianLoop -Now $script:L0.AddSeconds(30) | Should Be 'none'
        Step-GuardianLoop -Now $script:L0.AddSeconds(40) | Should Be 'wake'      # 30 s after the first wake
        Assert-MockCalled Start-GuardianTick -Times 2 -Exactly -Scope It
    }
}

Describe 'Guardian loop: the event only wakes - the tick decides' {
    It 'a wake reads the emergency level now; the daily level stays the engine''s plan (idle, mains power, once a day)' {
        $config = New-LoopConfig
        $state = New-GuardianState
        $state.LastEmergencyAt = $script:L0                               # the emergency interval is NOT over
        $state.LastDailyAt = $script:L0.AddHours(-2)                      # the daily level is NOT due
        Mock Read-GuardianState { $state }
        Mock Get-GuardianIdle { $true }
        Mock Get-GuardianOnAC { $true }
        $global:LoopJobs = New-Object Collections.ArrayList
        Mock Start-BackgroundJob { [void]$global:LoopJobs.Add($Command); @{ Handle = @{ IsCompleted = $false } } }
        Start-GuardianTick -Now $script:L0.AddMinutes(1) -Config $config -ForceEmergency
        ($global:LoopJobs -join ',') | Should Be 'Get-GuardianEmergencyFacts'
        $script:GuardianTick = $null
        $global:LoopJobs.Clear()
        Start-GuardianTick -Now $script:L0.AddMinutes(1) -Config $config            # no wake: nothing due, nothing read
        $global:LoopJobs.Count | Should Be 0
        $script:GuardianTick = $null
    }
}

Describe 'Guardian loop: the heavy level stays once a day' {
    It 'wakes and light ticks all day long: the daily reading is started only when the engine says so (once in 24 h)' {
        $config = New-LoopConfig
        $global:LoopState = New-GuardianState
        Mock Read-GuardianState { $global:LoopState }
        Mock Get-GuardianIdle { $true }
        Mock Get-GuardianOnAC { $true }
        $global:LoopDaily = New-Object Collections.ArrayList
        Mock Start-BackgroundJob { if ($Command -eq 'Get-GuardianDailyFacts') { [void]$global:LoopDaily.Add($true) }; @{ Handle = @{ IsCompleted = $true } } }
        Mock Step-GuardianTick {
            # the engine's own bookkeeping, as a finished tick saves it (the tick's time: $global:LoopNow)
            if ($script:GuardianTick.Jobs.ContainsKey('daily')) { $global:LoopState.LastDailyAt = $global:LoopNow }
            if ($script:GuardianTick.Jobs.ContainsKey('emergency')) { $global:LoopState.LastEmergencyAt = $global:LoopNow }
            $script:GuardianTick = $null
        }
        for ($minute = 0; $minute -lt 30 * 60; $minute += 5) {
            $global:LoopNow = $script:L0.AddMinutes($minute)
            Start-GuardianTick -Now $global:LoopNow -Config $config -ForceEmergency:($minute % 15 -eq 0)
            $script:GuardianTick | Should Be $null
        }
        $global:LoopDaily.Count | Should Be 2                             # 30 hours: at 0 h and at 24 h, never more
    }
}

Describe 'Guardian loop: no SMART event here - an honest fallback' {
    It 'the subscription Windows refuses is noted as not available; the light tick runs every fallbackTickMinutes, each reading anew' {
        $config = New-LoopConfig
        Mock Write-Log { }
        $ok = Start-GuardianLoop -Config $config -StartWatcher { param($Spec) if ($Spec.Kind -eq 'smart') { throw 'Invalid class' }; "watcher-$($Spec.Kind)" }
        $ok | Should Be $true
        $script:GuardianLoop.SmartAvailable | Should Be $false
        $smart = @($script:GuardianLoop.Watchers | Where-Object Kind -eq 'smart')[0]
        $smart.Available | Should Be $false
        $smart.Error | Should Match 'Invalid class'
        @($script:GuardianLoop.Watchers | Where-Object Available).Count | Should Be 2
        $global:LoopTicks = New-Object Collections.ArrayList
        Mock Start-GuardianTick { [void]$global:LoopTicks.Add([bool]$ForceEmergency) }
        Mock Get-GuardianWake { $null }
        (@((Invoke-LoopMinutes -Minutes 10) | ForEach-Object { $_.Minute }) -join ',') | Should Be '0,2,4,6,8,10'
        @($global:LoopTicks | Where-Object { $_ }).Count | Should Be 6     # each one a fresh emergency reading
        $script:GuardianLoop = $null
    }
    It 'with the SMART event: the normal interval, and the engine''s own emergency interval' {
        $action = Get-GuardianLoopAction -Now $script:L0 -Loop @{ LastLightAt = $null; SmartAvailable = $true } -Config (New-LoopConfig)
        $action.IntervalMinutes | Should Be 5
        $action.Force | Should Be $false
        (Get-GuardianLoopAction -Now $script:L0 -Loop @{ LastLightAt = $null; SmartAvailable = $false } -Config (New-LoopConfig)).IntervalMinutes | Should Be 2
    }
    It 'the SMART event is Windows'' own WMI class (root\wmi MSStorageDriver_FailurePredictEvent) - never a guessed state' {
        $smart = @($script:GuardianWatchSpecs | Where-Object Kind -eq 'smart')[0]
        $smart.Scope | Should Be 'root\wmi'
        $smart.Query | Should Be 'SELECT * FROM MSStorageDriver_FailurePredictEvent'
    }
}

Describe 'Guardian loop: the subscriptions are made and closed' {
    It 'the three: WHEA-Logger in the System log, Win32_DeviceChangeEvent, the SMART failure prediction' {
        $kinds = @($script:GuardianWatchSpecs | ForEach-Object { $_.Kind }) -join ','
        $kinds | Should Be 'whea,device,smart'
        (@($script:GuardianWatchSpecs | Where-Object Kind -eq 'whea')[0]).Query | Should Match "Microsoft-Windows-WHEA-Logger"
        (@($script:GuardianWatchSpecs | Where-Object Kind -eq 'device')[0]).Query | Should Be 'SELECT * FROM Win32_DeviceChangeEvent'
    }
    It 'each one made at the start is closed at the end; the ones never made are not touched' {
        $config = New-LoopConfig
        Mock Write-Log { }
        [void](Start-GuardianLoop -Config $config -StartWatcher { param($Spec) if ($Spec.Kind -eq 'device') { throw 'no' }; "watcher-$($Spec.Kind)" })
        $global:LoopClosed = New-Object Collections.ArrayList
        Unregister-GuardianWatchers -Watchers $script:GuardianLoop.Watchers -Stop { param($Watcher) [void]$global:LoopClosed.Add($Watcher) }
        ($global:LoopClosed -join ',') | Should Be 'watcher-whea,watcher-smart'
        $script:GuardianLoop = $null
    }
    It 'Stop-GuardianLoop closes them and the loop is gone' {
        New-FakeLoop
        $script:GuardianLoop.Watchers = @([pscustomobject]@{ Kind = 'whea'; Available = $true; Watcher = 'w1'; Error = $null })
        Mock Unregister-GuardianWatchers { }
        Stop-GuardianLoop
        Assert-MockCalled Unregister-GuardianWatchers -Times 1 -Exactly -Scope It
        $script:GuardianLoop | Should Be $null
        Step-GuardianLoop -Now $script:L0 | Should Be 'none'                # nothing lives after it
    }
    It 'for real (read-only): a device-change and a WHEA subscription open and close on this PC' {
        $specs = @($script:GuardianWatchSpecs | Where-Object { $_.Kind -in 'whea', 'device' })
        $made = @(Register-GuardianWatchers -Specs $specs)
        @($made | Where-Object Available).Count | Should Be 2
        { Unregister-GuardianWatchers -Watchers $made } | Should Not Throw
    }
    It 'the wake flag: an event''s signal is taken once (the subscriptions run no PowerShell, they only set it)' {
        Initialize-GuardianWakeType
        [void](Get-GuardianWake)
        [PCScanner.GuardianWake]::Signal('whea')
        Get-GuardianWake | Should Be 'whea'
        Get-GuardianWake | Should Be $null
    }
    It 'the tray''s Exit closes the loop; the start script closes it too, whatever happens' {
        (Get-Command Stop-GuardianTray).Definition | Should Match 'Stop-GuardianLoop'
        $start = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\guardian\Start-Guardian.ps1') -Raw
        $start | Should Match '(?s)finally \{\s+Stop-GuardianLoop'
        (Get-Command Start-GuardianTray).Definition | Should Match 'Start-GuardianLoop -Config \$Config'
        (Get-Command Start-GuardianTray).Definition | Should Match 'Step-GuardianLoop -Deliver'
    }
}

Describe 'Guardian loop: low priority, one guardian' {
    It 'the process is set below normal priority' {
        $fake = [pscustomobject]@{ PriorityClass = 'Normal' }
        Set-GuardianLowPriority -Process $fake | Should Be $true
        [string]$fake.PriorityClass | Should Be 'BelowNormal'
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\guardian\Start-Guardian.ps1') -Raw) | Should Match 'Set-GuardianLowPriority'
    }
    It 'a priority that cannot be set is logged, not fatal' {
        Mock Write-Log { }
        $locked = [pscustomobject]@{} | Add-Member -MemberType ScriptProperty -Name PriorityClass -Value { 'Normal' } -SecondValue { throw 'denied' } -PassThru
        Set-GuardianLowPriority -Process $locked | Should Be $false
    }
    It 'one guardian per user: a second start ends at once' {
        $name = "Local\PCScanner.Guardian.Test.$PID"
        Enter-GuardianInstance -Name $name | Should Be $true
        $other = [PowerShell]::Create()
        [void]$other.AddScript("`$c = `$false; `$m = New-Object Threading.Mutex(`$true, '$name', [ref]`$c); if (`$c) { `$m.ReleaseMutex() }; `$m.Dispose(); `$c")
        $other.Invoke()[0] | Should Be $false                                 # another thread / process: already taken
        $other.Dispose()
        Exit-GuardianInstance
        $script:GuardianInstance | Should Be $null
    }
}

Describe 'Guardian loop: off = nothing lives' {
    It 'enabled = false: no loop, no subscription, no tick' {
        $script:GuardianLoop = $null
        $global:LoopStarted = 0
        Start-GuardianLoop -Config (New-LoopConfig -Enabled $false) -StartWatcher { $global:LoopStarted++ } | Should Be $false
        $global:LoopStarted | Should Be 0
        $script:GuardianLoop | Should Be $null
        Mock Start-GuardianTick { throw 'must not tick' }
        Step-GuardianLoop -Now $script:L0 | Should Be 'none'
        (Get-GuardianLoopAction -Now $script:L0 -Loop @{ PendingWake = 'whea' } -Config (New-LoopConfig -Enabled $false)).Action | Should Be 'none'
    }
    It 'enabled = false: no task is registered with the Task Scheduler' {
        Mock Register-ScheduledTask { throw 'must not register' }
        Mock Write-Log { }
        $result = Register-GuardianSchedule -Config (New-LoopConfig -Enabled $false)
        $result.Registered | Should Be $false
        Assert-MockCalled Register-ScheduledTask -Times 0 -Exactly -Scope It
    }
    It 'the file''s own config has the guardian off, and the start script ends before the loop or the priority' {
        (Get-GuardianConfig).enabled | Should Be $false
        $start = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\guardian\Start-Guardian.ps1') -Raw
        $start.IndexOf('if (-not (Get-GuardianConfig).enabled) { exit 0 }') | Should BeLessThan $start.IndexOf('Set-GuardianLowPriority')
        $start.IndexOf('if (-not (Get-GuardianConfig).enabled) { exit 0 }') | Should BeLessThan $start.IndexOf('Start-GuardianTray')
    }
}

Describe 'Guardian loop: the Task Scheduler - only when asked' {
    It 'nothing registers it by itself: in the guardian only Register-GuardianSchedule calls Register-ScheduledTask, and nothing anywhere calls Register-GuardianSchedule but -Schedule on (run as Administrator by the automatic registration and "Turn on 24/7 protection", one UAC) and the removal when PRO is gone' {
        $guardian = Join-Path $script:RepoRoot 'src\guardian'
        $calls = foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'src') -Recurse -Filter *.ps1) {
            $ast = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            foreach ($cmd in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)) {
                # (the remote help's own consent task, src\remote, is another feature: not the guardian's)
                if ($cmd.GetCommandName() -eq 'Register-GuardianSchedule' -or ($cmd.GetCommandName() -eq 'Register-ScheduledTask' -and $file.DirectoryName -eq $guardian)) {
                    $fn = $cmd.Parent; while ($fn -and $fn -isnot [Management.Automation.Language.FunctionDefinitionAst]) { $fn = $fn.Parent }
                    '{0}:{1}:{2}' -f $file.Name, $(if ($fn) { $fn.Name } else { 'script' }), $cmd.GetCommandName()
                }
            }
        }
        (@($calls | Sort-Object) -join ' | ') | Should Be 'Guardian.Loop.ps1:Register-DiskReaderTask:Register-ScheduledTask | Guardian.Loop.ps1:Register-GuardianSchedule:Register-ScheduledTask | GuardianConsent.ps1:Invoke-GuardianScheduleFollowPro:Register-GuardianSchedule | Start-Guardian.ps1:script:Register-GuardianSchedule | Start-Guardian.ps1:script:Register-GuardianSchedule'
        # the app's old registering start (Start-GuardianFromApp) is gone: nothing calls it
        $starters = foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'src') -Recurse -Filter *.ps1) {
            $ast = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            foreach ($cmd in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Start-GuardianFromApp' }, $true)) {
                $fn = $cmd.Parent; while ($fn -and $fn -isnot [Management.Automation.Language.FunctionDefinitionAst]) { $fn = $fn.Parent }
                '{0}:{1}' -f $file.Name, $(if ($fn) { $fn.Name } else { 'script' })
            }
        }
        (@($starters) -join ' | ') | Should Be ''
        # Guardian's process: only from the app's own start where PRO is
        # active (Invoke-GuardianAutoStart, PremiumManage.Tests.ps1) - which never registers a task (the list above)
        $processes = foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'src') -Recurse -Filter *.ps1) {
            $ast = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            foreach ($cmd in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Start-GuardianProcess' }, $true)) {
                $fn = $cmd.Parent; while ($fn -and $fn -isnot [Management.Automation.Language.FunctionDefinitionAst]) { $fn = $fn.Parent }
                '{0}:{1}' -f $file.Name, $(if ($fn) { $fn.Name } else { 'script' })
            }
        }
        (@($processes | Sort-Object) -join ' | ') | Should Be 'PCScanner.ps1:Invoke-GuardianAutoStart'
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\guardian\Start-Guardian.ps1') -Raw) | Should Match "if \(\`$Schedule\) \{"
    }
    It 'the two tasks: at log on; Windows'' idle trigger + plugged in, only idle and only on mains power, never stopped by the Scheduler' {
        $tasks = @(Get-GuardianScheduleTasks -Config (New-LoopConfig) -Script 'C:\x\Start-Guardian.ps1' -User $env:USERNAME)
        $tasks.Count | Should Be 2
        $logon = $tasks[0].Task
        (@($logon.Triggers | ForEach-Object { $_.CimClass.CimClassName }) -join ',') | Should Be 'MSFT_TaskLogonTrigger'
        $logon.Settings.DisallowStartIfOnBatteries | Should Be $false
        $heavy = $tasks[1].Task
        (@($heavy.Triggers | ForEach-Object { $_.CimClass.CimClassName }) -join ',') | Should Be 'MSFT_TaskIdleTrigger,MSFT_TaskEventTrigger'
        @($heavy.Triggers)[1].Subscription | Should Match "Microsoft-Windows-Kernel-Power'\] and EventID=105"
        $heavy.Settings.RunOnlyIfIdle | Should Be $true
        $heavy.Settings.DisallowStartIfOnBatteries | Should Be $true
        $heavy.Settings.StopIfGoingOnBatteries | Should Be $false
        $heavy.Settings.IdleSettings.StopOnIdleEnd | Should Be $false
        $heavy.Settings.IdleSettings.IdleDuration | Should Be 'PT10M'          # daily.idleMinutes
        foreach ($t in $logon, $heavy) {
            $t.Settings.Priority | Should Be 7                                  # below normal
            $t.Principal.RunLevel | Should Be 'Limited'                          # no Administrator rights
            @($t.Actions)[0].Arguments | Should Match '-WindowStyle Hidden -STA -File "C:\\x\\Start-Guardian\.ps1"'
        }
    }
    It 'no window at all (1.2): both tasks run "PC Scanner.exe" /guardian of the same copy; without the .exe, powershell.exe as before' {
        $app = Join-Path $TestDrive 'app'
        New-Item -ItemType Directory -Path "$app\src\guardian" -Force | Out-Null
        $script = "$app\src\guardian\Start-Guardian.ps1"
        Get-GuardianLauncher -Script $script | Should BeNullOrEmpty
        $tasks = @(Get-GuardianScheduleTasks -Config (New-LoopConfig) -Script $script -User $env:USERNAME)
        foreach ($t in $tasks) { @($t.Task.Actions)[0].Execute | Should Be (Join-Path $PSHOME 'powershell.exe') }
        Set-Content -LiteralPath "$app\PC Scanner.exe" -Value 'x'
        Get-GuardianLauncher -Script $script | Should Be "$app\PC Scanner.exe"
        Get-GuardianLauncher -Script 'C:\x\Start-Guardian.ps1' | Should BeNullOrEmpty
        $tasks = @(Get-GuardianScheduleTasks -Config (New-LoopConfig) -Script $script -User $env:USERNAME)
        $tasks.Count | Should Be 2
        foreach ($t in $tasks) {
            @($t.Task.Actions)[0].Execute | Should Be "$app\PC Scanner.exe"
            @($t.Task.Actions)[0].Arguments | Should Be '/guardian'
            $t.Task.Principal.RunLevel | Should Be 'Limited'
        }
    }
    It 'on: both registered (the Scheduler a fake here); off: both removed' {
        $global:LoopRegistered = New-Object Collections.ArrayList
        Mock Register-ScheduledTask { [void]$global:LoopRegistered.Add($TaskName) }
        $on = Register-GuardianSchedule -Config (New-LoopConfig)
        $on.Registered | Should Be $true
        ($global:LoopRegistered -join ' | ') | Should Be 'PC Scanner Guardian (log on) | PC Scanner Guardian (idle, on mains power)'
        Mock Get-ScheduledTask { [pscustomobject]@{ TaskName = $TaskName } }
        $global:LoopRemoved = New-Object Collections.ArrayList
        Mock Unregister-ScheduledTask { [void]$global:LoopRemoved.Add($TaskName) }
        $off = Register-GuardianSchedule -Disable
        # the SYSTEM disk reader (1.2 item 3c) goes with them - the fake Scheduler says it is there too
        ($off.Removed -join ' | ') | Should Be 'PC Scanner Guardian (log on) | PC Scanner Guardian (idle, on mains power) | Disk health reader'
    }
}

Describe 'Guardian loop: an honest Scheduler result' {
    It 'a task Windows refuses is reported, never claimed as registered' {
        Mock Register-ScheduledTask { if ($TaskName -like '*idle*') { throw 'Access is denied.' } }
        Mock Write-Log { }
        $result = Register-GuardianSchedule -Config (New-LoopConfig)
        $result.Registered | Should Be $false
        ($result.Tasks -join ',') | Should Be 'PC Scanner Guardian (log on)'
        $result.Errors[0] | Should Match 'idle.*Access is denied'
    }
    It 'off with nothing registered: nothing to remove, no error' {
        Mock Get-ScheduledTask { $null }
        Mock Unregister-ScheduledTask { throw 'must not' }
        $result = Register-GuardianSchedule -Disable
        @($result.Removed).Count | Should Be 0
        @($result.Errors).Count | Should Be 0
    }
}

Describe 'Guardian loop: changes nothing on the PC' {
    It 'the loop file calls no changing command but its own (the priority of its own process, the opt-in tasks)' {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepoRoot 'src\guardian\Guardian.Loop.ps1'), [ref]$null, [ref]$null)
        $calls = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } |
                Where-Object { $_ -match '^(Set|Remove|Restart|Clear|Enable|Disable|Install|Uninstall|Register|Unregister|Stop|Start)-' -and $_ -notmatch '-Guardian' } | Sort-Object -Unique)
        ($calls -join ',') | Should Be 'Register-DiskReaderTask,Register-ScheduledTask,Unregister-DiskReaderTask,Unregister-ScheduledTask'
        $code = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\guardian\Guardian.Loop.ps1') -Raw
        $code | Should Not Match 'Start-Scan|while \(\$true\)|Start-Sleep'
    }
}
