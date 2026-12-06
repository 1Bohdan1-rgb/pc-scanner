. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
foreach ($file in 'checks\Stability.Collect.ps1', 'checks\Hardware.Collect.ps1', 'checks\Disk.Collect.ps1', 'checks\Drivers.Collect.ps1', 'guardian\Guardian.Collect.ps1') {
    . (Join-Path $script:RepoRoot "src\$file")
}

# The guardian, stage 1: the engine that decides what to show and when. Time, idle, power and every fact are given by
# the tests (fakes): nothing is read from or changed on this PC, nothing is shown.

$script:T0 = Get-Date '2026-11-24 09:00'

# The config of the file, switched on (it is off by default).
function New-GuardianTestConfig {
    param([hashtable]$Change = @{})
    $base = Get-GuardianConfig
    $config = @{}
    foreach ($level in $base.Keys) { if ($base[$level] -is [hashtable]) { $copy = @{}; foreach ($k in $base[$level].Keys) { $copy[$k] = $base[$level][$k] }; $config[$level] = $copy } else { $config[$level] = $base[$level] } }
    $config.enabled = $true
    foreach ($path in $Change.Keys) { $level, $name = $path -split '\.', 2; $config[$level][$name] = $Change[$path] }
    $config
}

function New-Volume { param([string]$Drive = 'C:', [double]$Free = 120, [double]$Size = 500, [string]$Kind = 'data') [pscustomobject]@{ drive = $Drive; freeGB = $Free; sizeGB = $Size; freePercent = 100 * $Free / $Size; kind = $Kind } }
function New-Disk { param([string]$Id = '0', [string]$Health = 'Healthy', [string]$Status = 'OK', $Wear = 5, $Temperature = 40, [bool]$External = $false) [pscustomobject]@{ Id = $Id; Name = "Disk $Id"; Health = $Health; Status = $Status; Wear = $Wear; Temperature = $Temperature; External = $External } }

# Emergency facts as Get-GuardianEmergencyFacts gives them; everything read and clean unless told otherwise.
function New-EmergencyFacts {
    param([object[]]$Volumes = @(New-Volume), [object[]]$Disks = @(New-Disk), [object[]]$Smart = @(), [object[]]$Devices = @(), [object[]]$Whea = @(),
        [string[]]$Unread = @(), $ReadAt = $script:T0)
    [pscustomobject]@{
        ReadAt = $ReadAt
        Volumes = $(if ($Unread -contains 'volumes') { $null } else { , @($Volumes) }); VolumesError = $(if ($Unread -contains 'volumes') { 'Access denied' } else { $null })
        Disks = $(if ($Unread -contains 'disks') { $null } else { , @($Disks) }); DisksError = $(if ($Unread -contains 'disks') { 'Storage module not loaded' } else { $null })
        Smart = @($Smart); SmartError = $null
        Devices = $(if ($Unread -contains 'devices') { $null } else { , @($Devices) }); DevicesError = $(if ($Unread -contains 'devices') { 'CIM failed' } else { $null })
        Whea = $(if ($Unread -contains 'whea') { $null } else { , @($Whea) }); WheaError = $(if ($Unread -contains 'whea') { 'event log not readable' } else { $null })
    }
}

function Get-Signals { param($Facts, $Config = (New-GuardianTestConfig)) ConvertTo-GuardianEmergencySignals -Facts $Facts -Config $Config }
function Invoke-Emergency {
    param($State, $Facts, [datetime]$Now, $Config = (New-GuardianTestConfig))
    Invoke-GuardianDecision -Now $Now -State $State -Emergency (Get-Signals $Facts $Config) -Config $Config
}

Describe 'Guardian: emergency signals from the facts (pure)' {
    It 'everything read and clean: no finding, every signal "ok"' {
        $signals = Get-Signals (New-EmergencyFacts)
        @($signals.Findings).Count | Should Be 0
        ($signals.Sources.Keys | ForEach-Object { "$_=$($signals.Sources[$_])" }) -join ',' | Should Be 'diskSpace=ok,diskHealth=ok,temperature=ok,wear=ok,smart=none,devices=ok,hardware=ok'
    }
    It 'free space: red below disk.criticalFreeGB (worse below 1 GB), yellow ("filling up") below 15 % or disk.warningFreeGB; other drives do not count' {
        (Get-Signals (New-EmergencyFacts -Volumes @(New-Volume -Free 4))).Findings[0].Rank | Should Be 3
        (Get-Signals (New-EmergencyFacts -Volumes @(New-Volume -Free 0.5))).Findings[0].Rank | Should Be 4
        (Get-Signals (New-EmergencyFacts -Volumes @(New-Volume -Free 0.5))).Findings[0].Key | Should Be 'diskFull:C:'
        @((Get-Signals (New-EmergencyFacts -Volumes @(New-Volume -Drive 'E:' -Free 0.1 -Kind 'system'))).Findings).Count | Should Be 0
    }
    It 'a disk that may fail: Windows'' verdict, predictive failure, wear - always "back up now" (an early sign too), never "repair"' {
        foreach ($case in @(@{ Disk = (New-Disk -Health 'Warning'); Rank = 2; Reason = 'reason.warning'; Kind = 'diskEarly'; Action = 'backup' },
                @{ Disk = (New-Disk -Health 'Unhealthy'); Rank = 3; Reason = 'reason.unhealthy'; Kind = 'diskRisk'; Action = 'backup' },
                @{ Disk = (New-Disk -Status 'Predictive Failure, OK'); Rank = 3; Reason = 'reason.predictive'; Kind = 'diskRisk'; Action = 'backup' },
                @{ Disk = (New-Disk -Wear 92); Rank = 2; Reason = 'reason.wearEarly'; Kind = 'diskEarly'; Action = 'backup' },
                @{ Disk = (New-Disk -Wear 96); Rank = 3; Reason = 'reason.wear'; Kind = 'diskRisk'; Action = 'backup' },
                @{ Disk = (New-Disk -Wear 100); Rank = 3; Reason = 'reason.wearEnd'; Kind = 'diskRisk'; Action = 'backup' })) {
            $finding = @((Get-Signals (New-EmergencyFacts -Disks @($case.Disk))).Findings | Where-Object { $_.Key -eq 'diskRisk:0' })[0]
            $finding.Rank | Should Be $case.Rank
            $finding.Kind | Should Be $case.Kind
            $finding.Reasons -contains $case.Reason | Should Be $true
            $finding.Action | Should Be $case.Action
        }
        $text = Format-GuardianNotification -Notification (New-GuardianNotification -Kind alert -Level emergency -Key 'diskRisk:0' -TextKey 'guardian.emergency.diskRisk' -Arguments @{ name = 'Disk 0' } -Reasons @('reason.warning') -Action backup)
        $text.Text | Should Match 'Back up your important files now'
        $text.Text | Should Match 'A repair cannot save a failing disk'
        $text.Action | Should Match '^BACK UP YOUR FILES NOW\. The guardian does not back up anything itself'
    }
    It 'SMART: predictive failure, pending and reallocated sectors (where the disk gives SMART)' {
        $predict = @((Get-Signals (New-EmergencyFacts -Smart @([pscustomobject]@{ Instance = 'IDE\x_0'; PredictFailure = $true; Reallocated = 0; Pending = 0; Offline = 0 }))).Findings)[0]
        $predict.Rank | Should Be 3
        $predict.Key | Should Match '^smart:[0-9a-f]{10}$'
        $pending = @((Get-Signals (New-EmergencyFacts -Smart @([pscustomobject]@{ Instance = 'x'; PredictFailure = $false; Reallocated = 0; Pending = 3; Offline = 0 }))).Findings)[0]
        $pending.Reasons -contains 'reason.pending' | Should Be $true
        $reallocated = @((Get-Signals (New-EmergencyFacts -Smart @([pscustomobject]@{ Instance = 'x'; PredictFailure = $false; Reallocated = 8; Pending = 0; Offline = 0 }))).Findings)[0]
        $reallocated.Reasons -contains 'reason.sectors' | Should Be $true
        @((Get-Signals (New-EmergencyFacts -Smart @([pscustomobject]@{ Instance = 'x'; PredictFailure = $false; Reallocated = 0; Pending = 0; Offline = 0 }))).Findings).Count | Should Be 0
        @((Get-Signals (New-EmergencyFacts -Smart @([pscustomobject]@{ Instance = 'x'; PredictFailure = $false; Reallocated = $null; Pending = $null; Offline = $null }))).Findings).Count | Should Be 0
    }
    It 'the SMART vendor data is read by its layout (id, flags, values, 6 raw bytes)' {
        $data = New-Object byte[] 512
        $entry = { param($Offset, $Id, [byte[]]$Raw) $data[$Offset] = $Id; for ($i = 0; $i -lt $Raw.Count; $i++) { $data[$Offset + 5 + $i] = $Raw[$i] } }
        & $entry 2 9 ([byte[]](1, 2))
        & $entry 14 5 ([byte[]](8, 1))
        & $entry 26 197 ([byte[]](3))
        $values = Read-SmartAttributes -Data $data
        $values[5] | Should Be 264
        $values[197] | Should Be 3
        $values.ContainsKey(9) | Should Be $false
        (Read-SmartAttributes -Data $null).Count | Should Be 0
    }
    It 'too hot (when the disk reports it); no temperature at all = "none", not a gap' {
        (Get-Signals (New-EmergencyFacts -Disks @(New-Disk -Temperature 75))).Findings[0].Kind | Should Be 'warm'
        (Get-Signals (New-EmergencyFacts -Disks @(New-Disk -Temperature 85))).Findings[0].Kind | Should Be 'overheat'
        (Get-Signals (New-EmergencyFacts -Disks @(New-Disk -Temperature 85))).Findings[0].Rank | Should Be 3
        (Get-Signals (New-EmergencyFacts -Disks @(New-Disk -Temperature $null))).Sources.temperature | Should Be 'none'
    }
    It 'a USB / external disk is not this PC''s disk: never an emergency' {
        @((Get-Signals (New-EmergencyFacts -Disks @(New-Disk -Health 'Unhealthy' -External $true -Temperature 90))).Findings).Count | Should Be 0
    }
    It 'a device with an error code (the scan''s device rules); disabled / not connected ones do not count' {
        $devices = @([pscustomobject]@{ Name = 'GPU'; Class = 'Display'; Code = 43; DeviceId = 'PCI\VEN_1\1'; Present = $true },
            [pscustomobject]@{ Name = 'Off'; Class = 'Net'; Code = 22; DeviceId = 'X\1'; Present = $true },
            [pscustomobject]@{ Name = 'Dock'; Class = 'Net'; Code = 45; DeviceId = 'USB\1'; Present = $false })
        $findings = @((Get-Signals (New-EmergencyFacts -Devices $devices)).Findings)
        $findings.Count | Should Be 1
        $findings[0].Key | Should Be ('device:' + (Get-DeviceCardId -DeviceId 'PCI\VEN_1\1'))
        $findings[0].Rank | Should Be 3          # a display device: Critical in the scan too - red
        $findings[0].Color | Should Be 'red'
    }
    It 'hardware errors (WHEA) of the last wheaHours; a fatal one is the worst; old ones do not count' {
        (Get-Signals (New-EmergencyFacts -Whea @([pscustomobject]@{ Time = $script:T0.AddHours(-2); Id = 19 }))).Findings[0].Rank | Should Be 1
        (Get-Signals (New-EmergencyFacts -Whea @([pscustomobject]@{ Time = $script:T0.AddHours(-2); Id = 18 }))).Findings[0].Rank | Should Be 3
        @((Get-Signals (New-EmergencyFacts -Whea @([pscustomobject]@{ Time = $script:T0.AddDays(-3); Id = 18 }))).Findings).Count | Should Be 0
    }
    It 'not read = "unread", and nothing is claimed about it (never an alarm, never "Critical")' {
        $signals = Get-Signals (New-EmergencyFacts -Unread @('volumes', 'disks', 'devices', 'whea'))
        @($signals.Findings).Count | Should Be 0
        $signals.Sources.diskSpace | Should Be 'unread'
        $signals.Sources.diskHealth | Should Be 'unread'
        $signals.Sources.devices | Should Be 'unread'
        $signals.Sources.hardware | Should Be 'unread'
    }
}

Describe 'Guardian: emergency alarms - at once, once, and again when worse' {
    It 'a new emergency finding is told at once - also right after another notification (no throttle)' {
        $state = New-GuardianState
        $state.LastNotifyAt = $script:T0.AddMinutes(-1)
        $result = Invoke-Emergency -State $state -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0
        @($result.Notifications).Count | Should Be 1
        $result.Notifications[0].Kind | Should Be 'alert'
        $result.Notifications[0].Key | Should Be 'diskFull:C:'
        $result.State.LastEmergencyAt | Should Be $script:T0
    }
    It 'inform-once: the same finding is not told again' {
        $first = Invoke-Emergency -State (New-GuardianState) -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0
        $again = Invoke-Emergency -State $first.State -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0.AddMinutes(5)
        @($again.Notifications).Count | Should Be 0
    }
    It 'worse: told again at once (marked so); better: quiet; worse again: told again' {
        $s = (Invoke-Emergency -State (New-GuardianState) -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0).State
        $worse = Invoke-Emergency -State $s -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 0.5)) -Now $script:T0.AddMinutes(5)
        @($worse.Notifications).Count | Should Be 1
        $worse.Notifications[0].Worsened | Should Be $true
        (Format-GuardianNotification -Notification $worse.Notifications[0]).Title | Should Match '^Worse than before:'
        $better = Invoke-Emergency -State $worse.State -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0.AddMinutes(10)
        @($better.Notifications).Count | Should Be 0
        $again = Invoke-Emergency -State $better.State -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 0.5)) -Now $script:T0.AddMinutes(15)
        @($again.Notifications).Count | Should Be 1
    }
    It 'gone (its signal read again) and back: told again' {
        $s = (Invoke-Emergency -State (New-GuardianState) -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0).State
        $gone = Invoke-Emergency -State $s -Facts (New-EmergencyFacts) -Now $script:T0.AddMinutes(5)
        $gone.State.Informed.Contains('diskFull:C:') | Should Be $false
        @((Invoke-Emergency -State $gone.State -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0.AddMinutes(10)).Notifications).Count | Should Be 1
    }
    It 'its signal NOT read: it is not "gone" - no second alarm when it is read again' {
        $s = (Invoke-Emergency -State (New-GuardianState) -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0).State
        $unread = Invoke-Emergency -State $s -Facts (New-EmergencyFacts -Unread @('volumes')) -Now $script:T0.AddMinutes(5)
        $unread.State.Informed.Contains('diskFull:C:') | Should Be $true
        @((Invoke-Emergency -State $unread.State -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0.AddMinutes(10)).Notifications).Count | Should Be 0
    }
    It 'several findings at once: all told, the worst first' {
        $facts = New-EmergencyFacts -Volumes @(New-Volume -Free 40) -Disks @(New-Disk -Health 'Unhealthy')          # yellow space, red disk
        $result = Invoke-Emergency -State (New-GuardianState) -Facts $facts -Now $script:T0
        (@($result.Notifications | ForEach-Object Key) -join ',') | Should Be 'diskRisk:0,diskFull:C:'
    }
}

Describe 'Guardian: mute' {
    It 'a muted finding is not told; unmuted while it is still there: told at the next run' {
        $s = Set-GuardianMute -State (New-GuardianState) -Key 'diskFull:C:'
        $muted = Invoke-Emergency -State $s -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0
        @($muted.Notifications).Count | Should Be 0
        $open = Set-GuardianMute -State $muted.State -Key 'diskFull:C:' -Muted $false
        @((Invoke-Emergency -State $open -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0.AddMinutes(5)).Notifications).Count | Should Be 1
    }
    It 'muting changes a copy: the caller''s state stays as it was' {
        $state = New-GuardianState
        [void](Set-GuardianMute -State $state -Key 'x')
        $state.Muted.Count | Should Be 0
    }
}

Describe 'Guardian: the daily level' {
    $config = New-GuardianTestConfig
    It 'due only when idle AND on mains power' {
        (Get-GuardianPlan -Now $script:T0 -Idle $true -OnAC $true -State (New-GuardianState) -Config $config).Daily | Should Be $true
        $busy = Get-GuardianPlan -Now $script:T0 -Idle $false -OnAC $true -State (New-GuardianState) -Config $config
        $busy.Daily | Should Be $false
        $busy.DailyWait | Should Be 'notIdle'
        (Get-GuardianPlan -Now $script:T0 -Idle $true -OnAC $false -State (New-GuardianState) -Config $config).DailyWait | Should Be 'onBattery'
    }
    It 'at most once per day' {
        $state = New-GuardianState
        $state.LastDailyAt = $script:T0.AddHours(-23)
        (Get-GuardianPlan -Now $script:T0 -Idle $true -OnAC $true -State $state -Config $config).DailyWait | Should Be 'notDue'
        $state.LastDailyAt = $script:T0.AddHours(-24)
        (Get-GuardianPlan -Now $script:T0 -Idle $true -OnAC $true -State $state -Config $config).Daily | Should Be $true
    }
    It 'the emergency loop runs every emergency.intervalMinutes, regardless of idle or power' {
        $state = New-GuardianState
        $state.LastEmergencyAt = $script:T0.AddMinutes(-4)
        (Get-GuardianPlan -Now $script:T0 -Idle $false -OnAC $false -State $state -Config $config).Emergency | Should Be $false
        $state.LastEmergencyAt = $script:T0.AddMinutes(-5)
        (Get-GuardianPlan -Now $script:T0 -Idle $false -OnAC $false -State $state -Config $config).Emergency | Should Be $true
    }
    It 'its findings from the checks'' own facts and rules: driver updates, a damaged store, the dead end; not read = unread' {
        $updates = [pscustomobject]@{ Error = $null; Updates = @([pscustomobject]@{ Id = 'a' }, [pscustomobject]@{ Id = 'b' }) }
        $store = [pscustomobject]@{ State = 'Repairable'; DeadEnd = [pscustomobject]@{ Days = 30; Updates = @(); DismCount = 2; DismLast = $script:T0 } }
        $signals = ConvertTo-GuardianDailySignals -DriverUpdateFacts $updates -IntegrityFacts $store
        (@($signals.Findings | ForEach-Object { "$($_.Key):$($_.Kind):$($_.Rank)" }) -join ',') | Should Be 'driverUpdates:driverUpdates:2,store:storeDeadEnd:1'
        $none = ConvertTo-GuardianDailySignals -DriverUpdateFacts ([pscustomobject]@{ Error = 'offline'; Updates = @() }) -IntegrityFacts $null
        @($none.Findings).Count | Should Be 0
        $none.Sources.driverUpdates | Should Be 'unread'
        $none.Sources.store | Should Be 'unread'
    }
    It 'a daily finding waits for the throttle, then is told once (low priority)' {
        $signals = ConvertTo-GuardianDailySignals -DriverUpdateFacts ([pscustomobject]@{ Error = $null; Updates = @([pscustomobject]@{ Id = 'a' }) }) -IntegrityFacts ([pscustomobject]@{ State = 'Healthy' })
        $state = New-GuardianState
        $state.LastNotifyAt = $script:T0.AddMinutes(-30)
        $held = Invoke-GuardianDecision -Now $script:T0 -State $state -Daily $signals -Config $config
        @($held.Notifications).Count | Should Be 0
        $held.State.LastDailyAt | Should Be $script:T0
        $later = Invoke-GuardianDecision -Now $script:T0.AddHours(2) -State $held.State -Config $config        # no new daily run needed
        @($later.Notifications).Count | Should Be 1
        $later.Notifications[0].Kind | Should Be 'info'
        @((Invoke-GuardianDecision -Now $script:T0.AddHours(5) -State $later.State -Config $config).Notifications).Count | Should Be 0
    }
}

Describe 'Guardian: the weekly summary' {
    $config = New-GuardianTestConfig -Change @{ 'reassurance.enabled' = $false }
    It 'the first run only starts the week; after weekly.intervalDays a soft summary' {
        $first = Invoke-Emergency -State (New-GuardianState) -Facts (New-EmergencyFacts) -Now $script:T0 -Config $config
        @($first.Notifications).Count | Should Be 0
        $first.State.LastWeeklyAt | Should Be $script:T0
        $week = Invoke-Emergency -State $first.State -Facts (New-EmergencyFacts) -Now $script:T0.AddDays(7) -Config $config
        @($week.Notifications).Count | Should Be 1
        $week.Notifications[0].Kind | Should Be 'weekly'
        (Format-GuardianNotification -Notification $week.Notifications[0]).Text | Should Match 'Nothing urgent this week'
    }
    It 'not while something urgent is open' {
        $first = Invoke-Emergency -State (New-GuardianState) -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0 -Config $config
        $week = Invoke-Emergency -State $first.State -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0.AddDays(8) -Config $config
        @($week.Notifications | Where-Object Kind -eq 'weekly').Count | Should Be 0
    }
}

Describe 'Guardian: "all good" only when it is true' {
    $config = New-GuardianTestConfig
    $atTen = Get-Date '2026-11-24 10:05'
    $start = { param($Facts) $s = New-GuardianState; $s.LastWeeklyAt = $atTen; (Invoke-Emergency -State $s -Facts $Facts -Now $atTen.AddMinutes(-15) -Config $config).State }
    It 'everything read, recent and clean, at a configured hour: "all good" - once per slot' {
        $s = & $start (New-EmergencyFacts)
        $ok = Invoke-GuardianDecision -Now $atTen -State $s -Config $config
        @($ok.Notifications).Count | Should Be 1
        $ok.Notifications[0].Kind | Should Be 'reassurance'
        (Format-GuardianNotification -Notification $ok.Notifications[0]).Title | Should Be 'All good'
        $ok.State.LastReassuranceSlot | Should Be '2026-11-24 10:00'
        @((Invoke-GuardianDecision -Now $atTen.AddMinutes(30) -State $ok.State -Config (New-GuardianTestConfig -Change @{ 'throttle.minIntervalMinutes' = 0 })).Notifications).Count | Should Be 0
    }
    It 'outside the configured hours: nothing' {
        $s = & $start (New-EmergencyFacts)
        @((Invoke-GuardianDecision -Now (Get-Date '2026-11-24 13:00') -State $s -Config $config).Notifications).Count | Should Be 0
    }
    It 'an emergency finding open (also a muted one): never "all good"' {
        $s = & $start (New-EmergencyFacts -Volumes @(New-Volume -Free 4))
        $s.LastNotifyAt = $null
        @((Invoke-GuardianDecision -Now $atTen -State $s -Config $config).Notifications).Count | Should Be 0
        $muted = Set-GuardianMute -State (New-GuardianState) -Key 'diskFull:C:'
        $muted.LastWeeklyAt = $atTen
        $s = (Invoke-Emergency -State $muted -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $atTen.AddMinutes(-15) -Config $config).State
        @((Invoke-GuardianDecision -Now $atTen -State $s -Config $config).Notifications).Count | Should Be 0
    }
    It 'a critical signal NOT read: no confident "all good" - the honest "not checked" naming it' {
        $s = & $start (New-EmergencyFacts -Unread @('disks'))
        $soft = Invoke-GuardianDecision -Now $atTen -State $s -Config $config
        @($soft.Notifications).Count | Should Be 1
        $soft.Notifications[0].Kind | Should Be 'reassuranceSoft'
        $words = Format-GuardianNotification -Notification $soft.Notifications[0]
        $words.Title | Should Be 'Not everything was checked'
        $words.Text | Should Match 'not checked: disk health'
        $words.Title | Should Not Match 'All good'
    }
    It '... or nothing at all, when the config says skip' {
        $skip = New-GuardianTestConfig -Change @{ 'reassurance.whenUnread' = 'skip' }
        $s = & $start (New-EmergencyFacts -Unread @('whea'))
        $result = Invoke-GuardianDecision -Now $atTen -State $s -Config $skip
        @($result.Notifications).Count | Should Be 0
        $result.State.LastReassuranceSlot | Should Be '2026-11-24 10:00'
    }
    It 'signals too old: not checked, not "all good"' {
        $s = & $start (New-EmergencyFacts)
        $result = Invoke-GuardianDecision -Now $atTen.AddMinutes(50) -State $s -Config (New-GuardianTestConfig -Change @{ 'reassurance.maxSignalAgeMinutes' = 30 })
        $result.Notifications[0].Kind | Should Be 'reassuranceSoft'
    }
    It 'switched off by the person: nothing; switched on again: back' {
        $s = Set-GuardianReassurance -State (& $start (New-EmergencyFacts)) -Enabled $false
        @((Invoke-GuardianDecision -Now $atTen -State $s -Config $config).Notifications).Count | Should Be 0
        $on = Set-GuardianReassurance -State $s -Enabled $true
        @((Invoke-GuardianDecision -Now $atTen -State $on -Config $config).Notifications).Count | Should Be 1
    }
    It 'it waits for the throttle like any non-urgent message' {
        $s = & $start (New-EmergencyFacts)
        $s.LastNotifyAt = $atTen.AddMinutes(-10)
        @((Invoke-GuardianDecision -Now $atTen -State $s -Config $config).Notifications).Count | Should Be 0
    }
}

Describe 'Guardian: off by default, and never part of a scan' {
    It 'the config of the file has it off: no plan, no decision' {
        $config = Get-GuardianConfig
        $config.enabled | Should Be $false
        $plan = Get-GuardianPlan -Now $script:T0 -Idle $true -OnAC $true -State (New-GuardianState) -Config $config
        $plan.Emergency | Should Be $false
        $plan.Daily | Should Be $false
        @((Invoke-GuardianDecision -Now $script:T0 -State (New-GuardianState) -Emergency (Get-Signals (New-EmergencyFacts -Volumes @(New-Volume -Free 0.1))) -Config $config).Notifications).Count | Should Be 0
    }
    It 'the scan does not run it: no check of the registry, Start-Scan never calls it' {
        @($script:CheckRegistry | Where-Object { $_.Background.Command -match 'Guardian' }).Count | Should Be 0
        (Get-Command Start-Scan).Definition | Should Not Match 'Guardian'
        (Get-Command Step-Scan).Definition | Should Not Match 'Guardian'
    }
    It 'the engine and its collector change nothing on the PC' {
        foreach ($file in 'Guardian.ps1', 'Guardian.Collect.ps1') {
            $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepoRoot "src\guardian\$file"), [ref]$null, [ref]$null)
            $calls = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } |
                    Where-Object { $_ -match '^(Set|Remove|New|Start|Stop|Restart|Clear|Invoke|Enable|Disable|Install|Uninstall)-' -and $_ -notmatch '^New-(Guardian|Object)' -and $_ -notmatch '^Invoke-GuardianDecision$' })
            ($calls -join ',') | Should Be ''
        }
    }
}

Describe 'Guardian: the emergency collector (fakes)' {
    It 'reuses the scan''s collectors; a part that cannot be read keeps its error, the rest is read' {
        Mock Get-LocalVolumes { @(New-Volume) }
        Mock Get-GuardianDiskHealth { @(New-Disk) }
        Mock Get-GuardianSmartFacts { throw 'Not supported' }
        Mock Get-DeviceFacts { [pscustomobject]@{ Devices = @() } }
        Mock Get-WheaFacts { throw 'The event log is not readable' }
        $facts = Get-GuardianEmergencyFacts
        @($facts.Volumes).Count | Should Be 1
        $facts.SmartError | Should Be 'Not supported'
        $facts.WheaError | Should Match 'not readable'
        $facts.Whea | Should Be $null
        (ConvertTo-GuardianEmergencySignals -Facts $facts -Config (New-GuardianTestConfig)).Sources.hardware | Should Be 'unread'
    }
}

Describe 'Guardian: the state is kept next to settings.json' {
    It 'the path: guardian-state.json next to settings.json in a portable copy, in its own guardian folder when installed (not reports, not logs)' {
        Split-Path -Leaf $script:Paths.GuardianState | Should Be 'guardian-state.json'
        $portable = Get-DataPaths -AppRoot 'E:\PC Scanner' -Kind portable
        Split-Path -Parent $portable.GuardianState | Should Be (Split-Path -Parent $portable.Settings)
        $installed = Get-DataPaths -AppRoot 'C:\Program Files\PC Scanner' -Kind installed -MachineRoot 'C:\ProgramData\PCScanner' -UserRoot 'C:\Users\x\AppData\Local\PCScanner' -GuardianShared $true
        $installed.GuardianState | Should Be 'C:\ProgramData\PCScanner\guardian\guardian-state.json'
    }
    It 'saved and read back: what was told, muted and when, the same; the same state = the same file' {
        $result = Invoke-Emergency -State (Set-GuardianMute -State (New-GuardianState) -Key 'whea') -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0
        $path = Join-Path $TestDrive 'guardian-state.json'
        Save-GuardianState -State $result.State -Path $path
        $first = [IO.File]::ReadAllText($path)
        $back = Read-GuardianState -Path $path
        $back.LastEmergencyAt | Should Be $script:T0
        $back.Informed['diskFull:C:'].Rank | Should Be 3
        $back.Informed['diskFull:C:'].At | Should Be $script:T0
        $back.Muted.Contains('whea') | Should Be $true
        @($back.Active.emergency).Count | Should Be 1
        Save-GuardianState -State $back -Path $path
        [IO.File]::ReadAllText($path) | Should BeExactly $first
        @((Invoke-Emergency -State $back -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0.AddMinutes(5)).Notifications).Count | Should Be 0
    }
    It 'missing or broken: a new state, nothing invented' {
        (Read-GuardianState -Path (Join-Path $TestDrive 'none.json')).Informed.Count | Should Be 0
        $broken = Join-Path $TestDrive 'broken.json'
        Set-Content -LiteralPath $broken -Value '{ broken'
        Mock Write-Log { }
        (Read-GuardianState -Path $broken).Informed.Count | Should Be 0
    }
    It 'a decision never changes the caller''s state' {
        $state = New-GuardianState
        [void](Invoke-Emergency -State $state -Facts (New-EmergencyFacts -Volumes @(New-Volume -Free 4)) -Now $script:T0)
        $state.Informed.Count | Should Be 0
        $state.LastEmergencyAt | Should Be $null
    }
}

Describe 'Guardian: the config' {
    $original = $script:Paths.Thresholds
    $temp = Join-Path $script:TestTemp 'thresholds-guardian.json'
    try {
        It 'per level in thresholds.json "guardian"; a value that is not valid falls back to its default' {
            $json = Get-Content -LiteralPath $original -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($level in 'throttle', 'schedule', 'emergency', 'daily', 'shared', 'trend', 'weekly', 'reassurance') {
                # "_comment": a note for the reader, not a value
                foreach ($entry in @($json.guardian.$level.PSObject.Properties | Where-Object { $_.Name -notlike '_*' })) { if (-not $entry.Value.description -or -not $entry.Value.source) { throw "incomplete: guardian.$level.$($entry.Name)" } }
            }
            $text = (Get-Content -LiteralPath $original -Raw -Encoding UTF8).Replace('"hours":               { "value": ["10:00", "18:00"]', '"hours":               { "value": ["25:00"]').Replace(
                '"intervalMinutes":  { "value": 5,', '"intervalMinutes":  { "value": 7,')
            Set-Content -LiteralPath $temp -Value $text -Encoding UTF8
            $script:Paths.Thresholds = $temp
            Import-Thresholds
            ((Get-GuardianConfig).reassurance.hours -join ',') | Should Be '10:00,18:00'
            (Get-GuardianConfig).emergency.intervalMinutes | Should Be 7
        }
    }
    finally {
        $script:Paths.Thresholds = $original
        Import-Thresholds
        Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue
    }
    It 'every notification has its words in both languages' {
        $keys = @('guardian.emergency.diskFull', 'guardian.emergency.diskRisk', 'guardian.emergency.overheat', 'guardian.emergency.device', 'guardian.emergency.hardware',
            'guardian.daily.driverUpdates', 'guardian.daily.store', 'guardian.daily.storeDeadEnd', 'guardian.weekly.clear', 'guardian.weekly.open',
            'guardian.reassurance.clear', 'guardian.reassurance.notChecked')
        foreach ($code in 'en', 'uk') {
            $table = Import-LanguageFile -Code $code
            foreach ($key in $keys) { foreach ($part in 'title', 'text') { if (-not $table["$key.$part"]) { throw "${code}: $key.$part" } } }
        }
        try { Set-Language -Code 'uk'; Get-Text -Key 'guardian.action.backup' | Should Match '^ЗРОБІТЬ БЕКАП ЗАРАЗ\.' } finally { Set-Language -Code 'en' }
    }
}
