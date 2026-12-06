. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The guardian, stage 2a: the runner (one tick) and the delivery (tray + toast). Facts, time, idle, power, the background
# jobs and the toast itself are fakes: nothing is read from this PC, no icon or toast appears.

$script:T0 = Get-Date '2026-11-24 09:00'

function New-DeliveryConfig {
    param([hashtable]$Change = @{}, [bool]$Enabled = $true)
    $base = Get-GuardianConfig
    $config = @{}
    foreach ($level in $base.Keys) { if ($base[$level] -is [hashtable]) { $copy = @{}; foreach ($k in $base[$level].Keys) { $copy[$k] = $base[$level][$k] }; $config[$level] = $copy } else { $config[$level] = $base[$level] } }
    $config.enabled = $Enabled
    foreach ($path in $Change.Keys) { $level, $name = $path -split '\.', 2; $config[$level][$name] = $Change[$path] }
    $config
}

function New-Facts {
    param([double]$FreeGB = 120, [string[]]$Unread = @(), $ReadAt = $script:T0)
    $volumes = , @([pscustomobject]@{ drive = 'C:'; freeGB = $FreeGB; sizeGB = 500; freePercent = 100 * $FreeGB / 500; kind = 'data' })
    [pscustomobject]@{
        ReadAt = $ReadAt; Smart = @(); SmartError = $null
        Volumes = $(if ($Unread -contains 'volumes') { $null } else { $volumes }); VolumesError = $(if ($Unread -contains 'volumes') { 'x' } else { $null })
        Disks = @([pscustomobject]@{ Id = '0'; Name = 'Disk 0'; Health = 'Healthy'; Status = 'OK'; Wear = 5; Temperature = 40; External = $false }); DisksError = $null
        Devices = @(); DevicesError = $null; Whea = @(); WheaError = $null
    }
}

Describe 'Guardian delivery: off by default = nothing' {
    $path = Join-Path $TestDrive 'off-state.json'
    It 'a tick does nothing at all: no reading used, no state written, nothing delivered' {
        $global:DeliveryCalls = 0
        $result = Invoke-GuardianTick -Now $script:T0 -EmergencyFacts (New-Facts -FreeGB 0.5) -Config (New-DeliveryConfig -Enabled $false) -StatePath $path -Deliver { $global:DeliveryCalls++ }
        $result.Ran | Should Be $false
        @($result.Notifications).Count | Should Be 0
        $global:DeliveryCalls | Should Be 0
        Test-Path -LiteralPath $path | Should Be $false
    }
    It 'no background reading starts, and no tray is created' {
        Mock Start-BackgroundJob { throw 'must not start' }
        Start-GuardianTick -Now $script:T0 -Config (New-DeliveryConfig -Enabled $false)
        Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
        Start-GuardianTray -Config (New-DeliveryConfig -Enabled $false) | Should Be $false
        $script:GuardianTray | Should Be $null
    }
    It 'the file''s own config has it off, and the start script ends at once then' {
        (Get-GuardianConfig).enabled | Should Be $false
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\guardian\Start-Guardian.ps1') -Raw) | Should Match 'if \(-not \(Get-GuardianConfig\)\.enabled\) \{ exit 0 \}'
    }
}

Describe 'Guardian delivery: the runner glues, it does not decide' {
    It 'the notifications and the state are exactly the engine''s, and the state is saved' {
        $config = New-DeliveryConfig
        $path = Join-Path $TestDrive 'glue.json'
        $facts = New-Facts -FreeGB 0.5
        $direct = Invoke-GuardianDecision -Now $script:T0 -State (New-GuardianState) -Emergency (ConvertTo-GuardianEmergencySignals -Facts $facts -Config $config) -Config $config
        $tick = Invoke-GuardianTick -Now $script:T0 -EmergencyFacts $facts -Config $config -StatePath $path
        (ConvertTo-Json -InputObject @($tick.Notifications) -Depth 6) | Should BeExactly (ConvertTo-Json -InputObject @($direct.Notifications) -Depth 6)
        (ConvertTo-GuardianStateJson -State $tick.State) | Should BeExactly (ConvertTo-GuardianStateJson -State $direct.State)
        [IO.File]::ReadAllText($path) | Should BeExactly (ConvertTo-GuardianStateJson -State $direct.State)
    }
    It 'not read = not read: the runner never fills a gap (no alarm, and no "all good")' {
        $config = New-DeliveryConfig
        $tick = Invoke-GuardianTick -Now $script:T0 -EmergencyFacts (New-GuardianUnreadFacts -Now $script:T0) -Config $config -StatePath (Join-Path $TestDrive 'unread.json')
        @($tick.Notifications | Where-Object { $_.Kind -in 'alert', 'reassurance' }).Count | Should Be 0
        $tick.State.Sources.diskSpace | Should Be 'unread'
        (Get-GuardianTrayStatus -State $tick.State -Now $script:T0 -Config $config).Color | Should Be 'yellow'
    }
    It 'the background tick: the engine''s plan decides which readings run (daily only idle + mains power)' {
        $global:DeliveryJobs = New-Object Collections.ArrayList
        Mock Start-BackgroundJob { [void]$global:DeliveryJobs.Add($Command); [pscustomobject]@{ Handle = [pscustomobject]@{ IsCompleted = $false } } }
        Mock Read-GuardianState { New-GuardianState }
        Mock Get-GuardianIdle { $false }
        Mock Get-GuardianOnAC { $true }
        $script:GuardianTick = $null
        Start-GuardianTick -Now $script:T0 -Config (New-DeliveryConfig)
        ($global:DeliveryJobs -join ',') | Should Be 'Get-GuardianEmergencyFacts'
        $script:GuardianTick = $null
        $global:DeliveryJobs.Clear()
        Mock Get-GuardianIdle { $true }
        Start-GuardianTick -Now $script:T0 -Config (New-DeliveryConfig)
        ($global:DeliveryJobs -join ',') | Should Be 'Get-GuardianEmergencyFacts,Get-GuardianDailyFacts'
        $script:GuardianTick = $null
    }
    It 'the background tick ends with the engine''s decision; a reading that failed is "not read", never clean' {
        $path = Join-Path $TestDrive 'bg.json'
        $global:DeliveryShown = New-Object Collections.ArrayList
        Mock Receive-BackgroundJob { throw 'runspace broke' }
        Mock Write-Log { }
        $script:GuardianTick = @{ Started = $script:T0; Config = (New-DeliveryConfig); Deliver = { param($n) foreach ($x in $n) { [void]$global:DeliveryShown.Add($x.Kind) } }
            Jobs = @{ emergency = [pscustomobject]@{ Handle = [pscustomobject]@{ IsCompleted = $true } } } }
        $saved = $script:Paths.GuardianState
        try {
            $script:Paths.GuardianState = $path
            Step-GuardianTick -Now $script:T0
            $script:GuardianTick | Should Be $null
            # the file itself (a mock of Read-GuardianState made by an earlier test stays for the whole Describe in Pester 3)
            (ConvertFrom-GuardianStateJson -Json ([IO.File]::ReadAllText($path))).Sources.diskSpace | Should Be 'unread'
            @($global:DeliveryShown | Where-Object { $_ -in 'alert', 'reassurance' }).Count | Should Be 0
        }
        finally { $script:Paths.GuardianState = $saved }
    }
}

# a Describe of its own: the tests above mock Get-GuardianIdle itself, and a Pester 3 mock stays for the whole Describe
Describe 'Guardian delivery: idle and power' {
    It 'idle and power are measured by the runner (not by the engine); not measurable = not idle / not on mains' {
        # one mock, driven by a value: Pester 3 does not reliably replace a mock inside the same test
        Mock Get-GuardianInputIdleMinutes { if ($global:DeliveryIdle -is [string]) { throw $global:DeliveryIdle }; $global:DeliveryIdle }
        try {
            $global:DeliveryIdle = 15; Get-GuardianIdle -Config (New-DeliveryConfig) | Should Be $true
            $global:DeliveryIdle = 3; Get-GuardianIdle -Config (New-DeliveryConfig) | Should Be $false
            $global:DeliveryIdle = 'no user32'; Get-GuardianIdle -Config (New-DeliveryConfig) | Should Be $false
            $global:DeliveryIdle = $null; Get-GuardianIdle -Config (New-DeliveryConfig) | Should Be $false
        }
        finally { Remove-Variable -Name DeliveryIdle -Scope Global -ErrorAction SilentlyContinue }
        (Get-Command Get-GuardianPlan).Definition | Should Not Match 'Get-GuardianIdle|Get-GuardianOnAC|GetLastInputInfo|PowerStatus'
    }
}

Describe 'Guardian delivery: one notification = one toast, never twice' {
    $config = New-DeliveryConfig
    $path = Join-Path $TestDrive 'toast.json'
    $toasts = New-Object Collections.ArrayList
    $deliver = { param($Notifications) [void](Send-GuardianNotifications -Notifications $Notifications -Show { param($Words, $Notification) [void]$toasts.Add($Words) }) }
    It 'a new emergency finding: exactly one toast, with the engine''s own words' {
        $toasts.Clear()
        $tick = Invoke-GuardianTick -Now $script:T0 -EmergencyFacts (New-Facts -FreeGB 4) -Config $config -StatePath $path -Deliver $deliver
        $toasts.Count | Should Be 1
        $toasts[0].Title | Should BeExactly (Format-GuardianNotification -Notification $tick.Notifications[0]).Title
        $toasts[0].Title | Should Be 'Drive C: is almost full'
    }
    It 'the next tick with the same finding: no second toast (the engine''s inform-once, not the delivery''s)' {
        $toasts.Clear()
        [void](Invoke-GuardianTick -Now $script:T0.AddMinutes(5) -EmergencyFacts (New-Facts -FreeGB 4) -Config $config -StatePath $path -Deliver $deliver)
        $toasts.Count | Should Be 0
    }
    It 'worse: the engine says so again, and the toast says "worse"' {
        $toasts.Clear()
        [void](Invoke-GuardianTick -Now $script:T0.AddMinutes(10) -EmergencyFacts (New-Facts -FreeGB 0.5) -Config $config -StatePath $path -Deliver $deliver)
        $toasts.Count | Should Be 1
        $toasts[0].Title | Should Match '^Worse than before:'
    }
    It 'several notifications: one toast each, in the engine''s order; "skip" shows nothing' {
        $shown = New-Object Collections.ArrayList
        $list = @((New-GuardianNotification -Kind alert -Level emergency -Key 'a' -TextKey 'guardian.emergency.hardware' -Arguments @{ count = 1; fatal = 0; hours = 24 }),
            (New-GuardianNotification -Kind skip -Level reassurance -Key 'reassurance' -TextKey ''),
            (New-GuardianNotification -Kind info -Level daily -Key 'driverUpdates' -TextKey 'guardian.daily.driverUpdates' -Arguments @{ count = 2 }))
        Send-GuardianNotifications -Notifications $list -Show { param($Words, $Notification) [void]$shown.Add($Notification.Key) } | Should Be 2
        ($shown -join ',') | Should Be 'a,driverUpdates'
    }
    It 'nothing to say: no toast' {
        Send-GuardianNotifications -Notifications @() -Show { throw 'must not show' } | Should Be 0
    }
    It 'Ukrainian: the engine''s Ukrainian words' {
        try {
            Set-Language -Code 'uk'
            $words = Format-GuardianNotification -Notification (New-GuardianNotification -Kind alert -Level emergency -Key 'diskRisk:0' -TextKey 'guardian.emergency.diskRisk' -Arguments @{ name = 'Disk 0' } -Reasons @('reason.warning') -Action backup)
            $words.Action | Should Match '^ЗРОБІТЬ БЕКАП ЗАРАЗ\.'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Guardian delivery: mute from the tray' {
    $config = New-DeliveryConfig
    $path = Join-Path $TestDrive 'mute.json'
    It 'a muted finding: gone from the mute menu, no toast when it comes again, the icon not red (still yellow: it is there)' {
        $toasts = New-Object Collections.ArrayList
        $deliver = { param($Notifications) [void](Send-GuardianNotifications -Notifications $Notifications -Show { param($Words, $Notification) [void]$toasts.Add($Words) }) }
        $tick = Invoke-GuardianTick -Now $script:T0 -EmergencyFacts (New-Facts -FreeGB 4) -Config $config -StatePath $path -Deliver $deliver
        (Get-GuardianTrayStatus -State $tick.State -Now $script:T0 -Config $config).Color | Should Be 'red'
        (@(Get-GuardianMuteChoices -State $tick.State | ForEach-Object Key) -join ',') | Should Be 'diskFull:C:'
        $muted = Invoke-GuardianMute -Key 'diskFull:C:' -StatePath $path
        @(Get-GuardianMuteChoices -State $muted).Count | Should Be 0
        (Get-GuardianTrayStatus -State $muted -Now $script:T0 -Config $config).Color | Should Be 'yellow'
        # gone, then back: muted, so no toast
        [void](Invoke-GuardianTick -Now $script:T0.AddMinutes(5) -EmergencyFacts (New-Facts) -Config $config -StatePath $path -Deliver $deliver)
        $toasts.Clear()
        [void](Invoke-GuardianTick -Now $script:T0.AddMinutes(10) -EmergencyFacts (New-Facts -FreeGB 4) -Config $config -StatePath $path -Deliver $deliver)
        $toasts.Count | Should Be 0
        (Read-GuardianState -Path $path).Muted.Contains('diskFull:C:') | Should Be $true
    }
    It 'unmuted: it is told again' {
        [void](Invoke-GuardianMute -Key 'diskFull:C:' -StatePath $path -Muted $false)
        $tick = Invoke-GuardianTick -Now $script:T0.AddMinutes(15) -EmergencyFacts (New-Facts -FreeGB 4) -Config $config -StatePath $path
        @($tick.Notifications | Where-Object Key -eq 'diskFull:C:').Count | Should Be 1
    }
}

Describe 'Guardian delivery: the tray colour and tooltip (pure)' {
    $config = New-DeliveryConfig
    $after = { param($Facts, $Now = $script:T0) (Invoke-GuardianDecision -Now $Now -State (New-GuardianState) -Emergency (ConvertTo-GuardianEmergencySignals -Facts $Facts -Config $config) -Config $config).State }
    It 'green: nothing open, every required signal read recently and clean' {
        $status = Get-GuardianTrayStatus -State (& $after (New-Facts)) -Now $script:T0.AddMinutes(5) -Config $config
        $status.Color | Should Be 'green'
        Format-GuardianTooltip -Status $status | Should Be 'PC Scanner - All good (checked at 09:00)'
    }
    It 'red: an emergency finding is open' {
        $status = Get-GuardianTrayStatus -State (& $after (New-Facts -FreeGB 4)) -Now $script:T0 -Config $config
        $status.Color | Should Be 'red'
        Format-GuardianTooltip -Status $status | Should Be 'PC Scanner - Urgent: 1 problem(s)'
    }
    It 'yellow: a daily finding open' {
        $state = New-GuardianState
        $state.Active.daily = @(New-GuardianFinding -Key 'driverUpdates' -Level daily -Kind driverUpdates -Rank 2 -Source driverUpdates -Arguments @{ count = 2 })
        (Get-GuardianTrayStatus -State $state -Now $script:T0 -Config $config).Color | Should Be 'yellow'
    }
    It 'yellow "not checked" - never red, never green - when nothing was read yet, a signal is not read, or readings are old' {
        $none = Get-GuardianTrayStatus -State (New-GuardianState) -Now $script:T0 -Config $config
        $none.Color | Should Be 'yellow'
        Format-GuardianTooltip -Status $none | Should Be 'PC Scanner - Not checked yet'
        $unread = Get-GuardianTrayStatus -State (& $after (New-Facts -Unread @('volumes'))) -Now $script:T0 -Config $config
        $unread.Color | Should Be 'yellow'
        Format-GuardianTooltip -Status $unread | Should Be 'PC Scanner - Not checked: free space'
        (Get-GuardianTrayStatus -State (& $after (New-Facts)) -Now $script:T0.AddHours(3) -Config $config).TextKey | Should Be 'guardian.tray.notChecked'
    }
    It 'a tooltip is never longer than Windows allows (63)' {
        $status = [pscustomobject]@{ Color = 'yellow'; TextKey = 'guardian.tray.notChecked'; Args = @{ sources = ('x' * 200) } }
        (Format-GuardianTooltip -Status $status).Length | Should Be 63
    }
    It 'Ukrainian' {
        try { Set-Language -Code 'uk'; Format-GuardianTooltip -Status (Get-GuardianTrayStatus -State (New-GuardianState) -Now $script:T0 -Config $config) | Should Be 'PC Scanner - Ще не перевірено' }
        finally { Set-Language -Code 'en' }
    }
    It 'one icon per colour, drawn in code' {
        foreach ($color in 'green', 'yellow', 'red') {
            $icon = New-GuardianTrayIcon -Color $color
            $icon.Width | Should Be 16
            $icon.Dispose()
        }
    }
}

Describe 'Guardian delivery: the tray menu (as data)' {
    $config = New-DeliveryConfig
    It 'the four entries; "open the latest report" only when there is one, and it is the newest' {
        $reports = Join-Path $TestDrive 'reports'
        $model = Get-GuardianMenuModel -State (New-GuardianState) -ReportsFolder $reports -Config $config
        $model.OpenReport.Enabled | Should Be $false
        $model.Mute.Enabled | Should Be $false
        $model.Exit.TextKey | Should Be 'guardian.tray.menu.exit'
        [void](New-Item -ItemType Directory -Path $reports -Force)
        Set-Content -LiteralPath (Join-Path $reports 'old.html') -Value 'a'
        (Get-Item (Join-Path $reports 'old.html')).LastWriteTime = $script:T0.AddDays(-1)
        Set-Content -LiteralPath (Join-Path $reports 'new.html') -Value 'b'
        $model = Get-GuardianMenuModel -State (New-GuardianState) -ReportsFolder $reports -Config $config
        $model.OpenReport.Enabled | Should Be $true
        Split-Path -Leaf $model.OpenReport.Path | Should Be 'new.html'
    }
    It 'settings: "all good" messages on / off is the engine''s switch, kept in its state' {
        $path = Join-Path $TestDrive 'menu.json'
        (Get-GuardianMenuModel -State (New-GuardianState) -Config $config).Settings.Reassurance.Checked | Should Be $true
        $off = Invoke-GuardianReassuranceSwitch -Enabled $false -StatePath $path
        (Get-GuardianMenuModel -State $off -Config $config).Settings.Reassurance.Checked | Should Be $false
        (Read-GuardianState -Path $path).ReassuranceOff | Should Be $true
    }
    It 'every menu and tray text exists in both languages' {
        foreach ($code in 'en', 'uk') {
            $table = Import-LanguageFile -Code $code
            foreach ($key in 'red', 'attention', 'notYet', 'notChecked', 'green', 'menu.openReport', 'menu.mute', 'menu.settings', 'menu.reassurance', 'menu.settingsFile', 'menu.exit') {
                if (-not $table["guardian.tray.$key"]) { throw "${code}: guardian.tray.$key" }
            }
        }
    }
}

Describe 'Guardian delivery: light, and never part of a scan' {
    It 'the tray drives the guardian''s loop (one cheap 2 s timer: the tick on schedule or woken by an event, the readings polled)' {
        $code = (Get-Command Start-GuardianTray).Definition
        $code | Should Match '\$loop\.Interval = 2000'
        $code | Should Match 'Step-GuardianLoop -Deliver \$sender\.Tag'
        (Get-Command Step-GuardianLoop).Definition | Should Match 'Step-GuardianTick'
        (Get-Command Step-GuardianTick).Definition | Should Match 'IsCompleted'
        $code | Should Not Match 'while \(\$true\)|Start-Sleep'
    }
    It 'the scan and the window do not start it' {
        (Get-Command Start-Scan).Definition | Should Not Match 'Guardian'
        $main = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\PCScanner.ps1') -Raw
        $main | Should Not Match 'Start-GuardianTray|Start-GuardianTick'
    }
    It 'nothing in the runner or the tray changes the PC (only the guardian''s own state file)' {
        foreach ($file in 'Guardian.Run.ps1', 'Guardian.Tray.ps1') {
            $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepoRoot "src\guardian\$file"), [ref]$null, [ref]$null)
            $calls = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } |
                    Where-Object { $_ -match '^(Set|Remove|Restart|Clear|Enable|Disable|Install|Uninstall)-' -and $_ -notmatch '^Set-(Guardian|Language)' })
            ($calls -join ',') | Should Be ''
        }
    }
}
