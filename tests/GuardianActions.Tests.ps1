. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
foreach ($file in 'checks\Stability.Collect.ps1', 'checks\Hardware.Collect.ps1', 'checks\Disk.Collect.ps1', 'checks\Drivers.Collect.ps1', 'guardian\Guardian.Collect.ps1') {
    . (Join-Path $script:RepoRoot "src\$file")
}

# The guardian, stage 3c: every finding carries its recommended action; where a tool for it already exists, a click
# OPENS that tool - never by itself. Windows, PC Scanner and the request file are fakes or live in $TestDrive: nothing
# is opened, started or changed on this PC.

$script:A0 = Get-Date '2026-11-25 10:30'
$script:SysDrive = $env:SystemDrive

function New-ActionConfig {
    $base = Get-GuardianConfig
    $config = @{}
    foreach ($level in $base.Keys) { if ($base[$level] -is [hashtable]) { $copy = @{}; foreach ($k in $base[$level].Keys) { $copy[$k] = $base[$level][$k] }; $config[$level] = $copy } else { $config[$level] = $base[$level] } }
    $config.enabled = $true
    $config
}

function New-ActionFacts {
    param([object[]]$Volumes = @(), [object[]]$Disks = @(), [object[]]$Smart = @(), [object[]]$Devices = @(), [object[]]$Whea = @())
    [pscustomobject]@{ ReadAt = $script:A0; Volumes = @($Volumes); VolumesError = $null; Disks = @($Disks); DisksError = $null; Smart = @($Smart); SmartError = $null
        Devices = @($Devices); DevicesError = $null; Whea = @($Whea); WheaError = $null }
}
function New-ActionDisk { param([string]$Health = 'Healthy', $Wear = 5, $Temperature = 40) [pscustomobject]@{ Id = '0'; Name = 'Disk 0'; Health = $Health; Status = 'OK'; MediaType = 'SSD'; Wear = $Wear; Temperature = $Temperature; TemperatureMax = $null; External = $false; Counters = $true } }
function New-ActionVolume { param([string]$Drive = $script:SysDrive, [double]$Free = 4) [pscustomobject]@{ drive = $Drive; freeGB = $Free; sizeGB = 500; freePercent = 100 * $Free / 500; kind = 'data' } }
function Get-ActionFindings { param($Facts) @((ConvertTo-GuardianEmergencySignals -Facts $Facts -Config (New-ActionConfig)).Findings) }

Describe 'Guardian 3c: every finding carries the right recommended action' {
    It 'a disk that may fail (Windows'' verdict, SMART prediction, wear, bad sectors): BACK UP NOW - opens Windows'' own backup' {
        $findings = @(Get-ActionFindings (New-ActionFacts -Disks @(New-ActionDisk -Health 'Unhealthy')))
        $findings += Get-ActionFindings (New-ActionFacts -Disks @(New-ActionDisk -Wear 96))
        $findings += Get-ActionFindings (New-ActionFacts -Disks @(New-ActionDisk -Health 'Warning'))
        $findings += Get-ActionFindings (New-ActionFacts -Smart @([pscustomobject]@{ Instance = 'x'; PredictFailure = $true; Reallocated = 0; Pending = 0; Offline = 0 }))
        $findings += Get-ActionFindings (New-ActionFacts -Smart @([pscustomobject]@{ Instance = 'y'; PredictFailure = $false; Reallocated = 1; Pending = 0; Offline = 0 }))
        $findings.Count | Should Be 5
        foreach ($f in $findings) { $f.Action | Should Be 'backup'; $f.Trigger | Should Be 'windowsBackup' }
        (Get-GuardianAdvice -Kind trendSectors).Trigger | Should Be 'windowsBackup'
    }
    It 'the Windows drive (almost) full: PC Scanner''s own "Free up disk space"; another drive: advice only (that tool cleans the Windows drive)' {
        foreach ($free in 4, 60) {
            $f = @(Get-ActionFindings (New-ActionFacts -Volumes @(New-ActionVolume -Free $free)))[0]
            $f.Action | Should Be 'freeSpace'
            $f.Trigger | Should Be 'scanner:freeDiskSpace'
        }
        (Get-GuardianAdvice -Kind trendSpace -Arguments @{ name = $script:SysDrive }).Trigger | Should Be 'scanner:freeDiskSpace'
        $other = @(Get-ActionFindings (New-ActionFacts -Volumes @(New-ActionVolume -Drive 'Q:' -Free 4)))[0]
        $other.Action | Should Be 'freeSpaceOther'
        $other.Trigger | Should Be ''
    }
    It 'driver updates: PC Scanner''s Drivers step; the component store: its repair; the dead end: its repair from an ISO' {
        $daily = ConvertTo-GuardianDailySignals -DriverUpdateFacts ([pscustomobject]@{ Updates = @('a', 'b'); Error = $null }) -IntegrityFacts ([pscustomobject]@{ State = 'Repairable'; DeadEnd = $null }) -Config (New-ActionConfig)
        $byKey = @{}; foreach ($f in $daily.Findings) { $byKey[$f.Key] = $f }
        $byKey.driverUpdates.Trigger | Should Be 'scanner:drivers'
        $byKey.store.Kind | Should Be 'store'
        $byKey.store.Trigger | Should Be 'scanner:repairSystem'
        (Get-GuardianAdvice -Kind storeDeadEnd).Trigger | Should Be 'scanner:repairFromIso'
    }
    It 'too hot / getting hotter, battery wear, a device error, hardware errors: advice in words only - no button' {
        $hot = @(Get-ActionFindings (New-ActionFacts -Disks @(New-ActionDisk -Temperature 85)) | Where-Object { $_.Key -like 'overheat:*' })[0]
        $hot.Action | Should Be 'cooling'
        $hot.Trigger | Should Be ''
        foreach ($kind in 'warm', 'trendTemperature') { (Get-GuardianAdvice -Kind $kind).Action | Should Be 'cooling'; (Get-GuardianAdvice -Kind $kind).Trigger | Should Be '' }
        $battery = @((ConvertTo-GuardianDailySignals -BatteryFacts ([pscustomobject]@{ Present = $true; Health = 50; FullWh = 25; DesignWh = 50 }) -Config (New-ActionConfig)).Findings)[0]
        $battery.Action | Should Be 'battery'
        $battery.Trigger | Should Be ''
        foreach ($kind in 'device', 'hardware') { (Get-GuardianAdvice -Kind $kind).Trigger | Should Be '' }
    }
    It 'every kind of finding has its action in words, in both languages; every button its label' {
        $kinds = 'diskFull', 'diskLow', 'diskRisk', 'diskEarly', 'overheat', 'warm', 'device', 'hardware', 'trendSpace', 'trendSectors', 'trendTemperature', 'driverUpdates', 'store', 'storeDeadEnd', 'batteryWorn', 'batteryOld'
        foreach ($code in 'en', 'uk') {
            $table = Import-LanguageFile -Code $code
            foreach ($kind in $kinds) {
                $advice = Get-GuardianAdvice -Kind $kind -Arguments @{ drive = $script:SysDrive }
                if (-not $advice.Action) { throw "no action: $kind" }
                if (-not $table["guardian.action.$($advice.Action)"]) { throw "${code}: guardian.action.$($advice.Action)" }
                if ($advice.Trigger -and -not $table['guardian.trigger.' + ($advice.Trigger -replace '^scanner:', '')]) { throw "${code}: trigger $($advice.Trigger)" }
            }
            foreach ($tool in $script:GuardianTools) { if (-not $table["guardian.open.$tool"]) { throw "${code}: guardian.open.$tool" } }
        }
    }
    It 'the notification carries the action and its button; the words say the guardian backs up nothing itself' {
        $result = Invoke-GuardianDecision -Now $script:A0 -State (New-GuardianState) -Emergency (ConvertTo-GuardianEmergencySignals -Facts (New-ActionFacts -Disks @(New-ActionDisk -Health 'Unhealthy')) -Config (New-ActionConfig)) -Config (New-ActionConfig)
        $note = $result.Notifications[0]
        $note.Trigger | Should Be 'windowsBackup'
        $words = Format-GuardianNotification -Notification $note
        $words.Action | Should Match '^BACK UP YOUR FILES NOW\. The guardian does not back up anything itself'
        $words.Button | Should Be 'Open Windows Backup'
        $words.Trigger | Should Be 'windowsBackup'
    }
}

Describe 'Guardian 3c: the backup action opens Windows'' backup - and backs up nothing' {
    It 'a click opens ms-settings:backup, and only that: no PC Scanner, no request, no copy' {
        $global:ActOpened = New-Object Collections.ArrayList
        $global:ActLaunched = 0
        $request = Join-Path $TestDrive 'backup-request.json'
        Mock Write-Log { }
        Invoke-GuardianTrigger -Trigger windowsBackup -Open { param($Uri) [void]$global:ActOpened.Add($Uri) } -Launch { $global:ActLaunched++ } -RequestPath $request | Should Be 'windowsBackup'
        ($global:ActOpened -join ',') | Should Be 'ms-settings:backup'
        $global:ActLaunched | Should Be 0
        Test-Path -LiteralPath $request | Should Be $false
    }
    It 'no backup engine anywhere in the guardian: no wbadmin, robocopy, File History or copy command' {
        foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'src\guardian') -Filter *.ps1) {
            $ast = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            $calls = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } |
                    Where-Object { $_ -match '^(wbadmin|robocopy|xcopy|Copy-Item|Start-WBBackup|Start-WBFileRecovery|Enable-ComputerRestore)' })
            ($calls -join ',') | Should Be ''
        }
    }
}

Describe 'Guardian 3c: the scanner''s existing tools, opened on a click' {
    It 'a click on a scanner tool: a request for that tool next to the app, and PC Scanner started as the shortcut does' {
        $request = Join-Path $TestDrive 'open-request.json'
        $global:ActLaunched = New-Object Collections.ArrayList
        Mock Get-GuardianScannerTarget { 'C:\PCS\PC Scanner.exe' }
        Mock Write-Log { }
        Invoke-GuardianTrigger -Trigger 'scanner:freeDiskSpace' -Launch { param($Target) [void]$global:ActLaunched.Add($Target) } -RequestPath $request -Now $script:A0 | Should Be 'scanner:freeDiskSpace'
        ($global:ActLaunched -join ',') | Should Be 'C:\PCS\PC Scanner.exe'
        $saved = Get-Content -LiteralPath $request -Raw | ConvertFrom-Json
        $saved.tool | Should Be 'freeDiskSpace'
        Read-GuardianToolRequest -Path $request -Now $script:A0.AddMinutes(1) | Should Be 'freeDiskSpace'
        Test-Path -LiteralPath $request | Should Be $false                       # read once
    }
    It 'PC Scanner not found: nothing started, nothing claimed; an unknown trigger does nothing' {
        Mock Get-GuardianScannerTarget { $null }
        Mock Write-Log { }
        $request = Join-Path $TestDrive 'nf-request.json'
        Invoke-GuardianTrigger -Trigger 'scanner:repairSystem' -Launch { throw 'must not start' } -RequestPath $request | Should Be 'notFound'
        Test-Path -LiteralPath $request | Should Be $false
        Invoke-GuardianTrigger -Trigger 'scanner:formatDisk' -Launch { throw 'must not start' } -Open { throw 'must not open' } -RequestPath $request | Should Be 'none'
        Invoke-GuardianTrigger -Trigger '' -Launch { throw 'must not start' } -Open { throw 'must not open' } -RequestPath $request | Should Be 'none'
        { Write-GuardianToolRequest -Tool 'formatDisk' -Path $request } | Should Throw
    }
    It 'the request: only an allowlisted tool, only a few minutes old; it is deleted whatever it holds' {
        $path = Join-Path $TestDrive 'req.json'
        Mock Write-Log { }
        Write-GuardianToolRequest -Tool repairSystem -Path $path -Now $script:A0
        Read-GuardianToolRequest -Path $path -Now $script:A0.AddMinutes(10) | Should Be $null           # too old: never opens later
        Test-Path -LiteralPath $path | Should Be $false
        Set-Content -LiteralPath $path -Value ('{ "tool": "formatDisk", "at": "' + $script:A0.ToString('o') + '" }')
        Read-GuardianToolRequest -Path $path -Now $script:A0 | Should Be $null
        Test-Path -LiteralPath $path | Should Be $false
        Set-Content -LiteralPath $path -Value '{ broken'
        Read-GuardianToolRequest -Path $path -Now $script:A0 | Should Be $null
        Read-GuardianToolRequest -Path (Join-Path $TestDrive 'none.json') -Now $script:A0 | Should Be $null
    }
    It 'each tool is one PC Scanner already has (the same fix, with its own gates) - none is new' {
        foreach ($fixId in 'freeDiskSpace', 'repairSystem', 'repairFromIso') {
            $script:FixRegistry.Contains($fixId) | Should Be $true
            (Get-GuardianToolPlan -Tool $fixId).FixId | Should Be $fixId
        }
        $script:FixRegistry['repairFromIso'].RequiresRestorePoint | Should Be $true          # its restore point stays as it is
        (Get-GuardianToolPlan -Tool drivers).Kind | Should Be 'scanFirst'                        # the Drivers step needs a scan: never started here
        $script:GuardianTools -join ',' | Should Be 'freeDiskSpace,repairSystem,repairFromIso,drivers'
    }
}

Describe 'Guardian 3c: PC Scanner asks first, then opens the tool' {
    It 'a yes with the permission box ticked: the existing fix opens (its own flow asks again before any change)' {
        $path = Join-Path $TestDrive 'ask1.json'
        Write-GuardianToolRequest -Tool freeDiskSpace -Path $path -Now $script:A0
        $global:ActOpened = New-Object Collections.ArrayList
        Show-GuardianToolRequest -Path $path -Now $script:A0 -Ask { $true } -Open { param($FixId) [void]$global:ActOpened.Add($FixId) } -Permitted { $true } | Should Be 'opened'
        ($global:ActOpened -join ',') | Should Be 'freeDiskSpace'
    }
    It 'a no: nothing opens' {
        $path = Join-Path $TestDrive 'ask2.json'
        Write-GuardianToolRequest -Tool repairSystem -Path $path -Now $script:A0
        Mock Write-Log { }
        Show-GuardianToolRequest -Path $path -Now $script:A0 -Ask { $false } -Open { throw 'must not open' } -Permitted { $true } | Should Be 'declined'
    }
    It 'without the owner''s permission box: it waits; ticking the box opens it, once' {
        $path = Join-Path $TestDrive 'ask3.json'
        Write-GuardianToolRequest -Tool repairFromIso -Path $path -Now $script:A0
        Mock Write-Log { }
        $global:ActNotes = $null
        Show-GuardianToolRequest -Path $path -Now $script:A0 -Ask { param($Title, $Message, $Notes) $global:ActNotes = $Notes; $true } -Open { throw 'must not open yet' } -Permitted { $false } | Should Be 'pending'
        ($global:ActNotes -join ' ') | Should Match 'permission'
        $global:ActOpened = New-Object Collections.ArrayList
        Invoke-GuardianPendingTool -Open { param($FixId) [void]$global:ActOpened.Add($FixId) } | Should Be $true
        Invoke-GuardianPendingTool -Open { param($FixId) [void]$global:ActOpened.Add($FixId) } | Should Be $false
        ($global:ActOpened -join ',') | Should Be 'repairFromIso'
    }
    It 'drivers: it explains (scan, then Drivers) and starts nothing - no scan, no search' {
        $path = Join-Path $TestDrive 'ask4.json'
        Write-GuardianToolRequest -Tool drivers -Path $path -Now $script:A0
        Mock Start-Scan { throw 'must not scan' }
        Mock Start-DriverStep { throw 'must not search' }
        Show-GuardianToolRequest -Path $path -Now $script:A0 -Ask { $true } -Open { throw 'must not open' } -Permitted { $true } | Should Be 'scanFirst'
    }
    It 'no request (the usual start): nothing asked, nothing opened; demo mode: nothing' {
        Show-GuardianToolRequest -Path (Join-Path $TestDrive 'none.json') -Ask { throw 'must not ask' } -Open { throw 'must not open' } | Should Be 'none'
        $path = Join-Path $TestDrive 'ask5.json'
        Write-GuardianToolRequest -Tool freeDiskSpace -Path $path -Now $script:A0
        $saved = $script:DemoMode
        try { $script:DemoMode = $true; Show-GuardianToolRequest -Path $path -Now $script:A0 -Ask { throw 'must not ask' } -Open { throw 'must not open' } | Should Be 'none' }
        finally { $script:DemoMode = $saved }
    }
    It 'wired into PC Scanner: asked once the window is up; the permission box continues a waiting tool' {
        $events = (Get-Command Register-UiEvents).Definition
        $events | Should Match 'add_ContentRendered\(\{ Invoke-UiAction \{ \[void\]\(Show-GuardianToolRequest\) \} \}\)'
        $events | Should Match 'PermissionCheck\.add_Checked\(\{ Invoke-UiAction \{ Update-ScanButton; Update-FixButtonsEnabled; \[void\]\(Invoke-GuardianPendingTool\) \} \}\)'
        # the app's own path (the tests point it into their temp folder: TestIsolation.Tests.ps1)
        (Get-DataPaths -AppRoot 'E:\PC Scanner' -Kind portable).GuardianRequest | Should Be 'E:\PC Scanner\guardian-open.json'
        (Get-DataPaths -AppRoot 'C:\Program Files\PC Scanner' -Kind installed -MachineRoot 'C:\ProgramData\PCScanner' -UserRoot 'C:\U\PCScanner' -GuardianShared $true).GuardianRequest | Should Be 'C:\ProgramData\PCScanner\guardian\guardian-open.json'
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot '.gitignore') -Raw) | Should Match '(?m)^guardian-open\.json\r?$'
    }
}

Describe 'Guardian 3c: the tray and the toast show the button; nothing runs by itself' {
    It 'the tray menu: one action per open finding with a tool; advice-only findings and muted ones have none' {
        $state = New-GuardianState
        $state.LastEmergencyAt = $script:A0
        $state.Active.emergency = @(
            (ConvertTo-GuardianPlain (New-GuardianFinding -Key 'diskRisk:0' -Level emergency -Kind diskRisk -Rank 3 -Source diskHealth -Arguments @{ name = 'Disk 0' }))
            (ConvertTo-GuardianPlain (New-GuardianFinding -Key 'overheat:0' -Level emergency -Kind overheat -Rank 3 -Source temperature -Arguments @{ name = 'Disk 0'; temperature = 85; limit = 80 }))
            (ConvertTo-GuardianPlain (New-GuardianFinding -Key "diskFull:$($script:SysDrive)" -Level emergency -Kind diskFull -Rank 3 -Source diskSpace -Arguments @{ drive = $script:SysDrive; free = 4; size = 500; percent = 1 })))
        $state.Active.daily = @((ConvertTo-GuardianPlain (New-GuardianFinding -Key 'battery' -Level daily -Kind batteryOld -Rank 3 -Source battery -Arguments @{ wear = 50; full = 25; design = 50 })))
        $model = Get-GuardianMenuModel -State $state -ReportsFolder (Join-Path $TestDrive 'reports')
        (@($model.Actions | ForEach-Object { '{0}={1}' -f $_.Key, $_.Trigger }) -join ',') | Should Be ("diskRisk:0=windowsBackup,diskFull:$($script:SysDrive)=scanner:freeDiskSpace")
        $model.Actions[0].TextKey | Should Be 'guardian.trigger.windowsBackup'
        $model.Actions[1].TextKey | Should Be 'guardian.trigger.freeDiskSpace'
        $muted = Set-GuardianMute -State $state -Key 'diskRisk:0'
        (@((Get-GuardianMenuModel -State $muted -ReportsFolder (Join-Path $TestDrive 'reports')).Actions | ForEach-Object Key) -join ',') | Should Be "diskFull:$($script:SysDrive)"
    }
    It 'the menu item: a click calls the trigger - the only place a trigger is called' {
        (Get-Command Update-GuardianMenu).Definition | Should Match 'add_Click\(\{ param\(\$sender, \$e\) try \{ \[void\]\(Invoke-GuardianTrigger -Trigger \(\[string\]\$sender\.Tag\)\)'
        $callers = foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'src') -Recurse -Filter *.ps1) {
            $ast = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$null, [ref]$null)
            foreach ($cmd in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in 'Invoke-GuardianTrigger', 'Write-GuardianToolRequest' }, $true)) {
                $fn = $cmd.Parent; while ($fn -and $fn -isnot [Management.Automation.Language.FunctionDefinitionAst]) { $fn = $fn.Parent }
                '{0}>{1}' -f $(if ($fn) { $fn.Name } else { $file.Name }), $cmd.GetCommandName()
            }
        }
        (@($callers | Sort-Object) -join ',') | Should Be 'Invoke-GuardianTrigger>Write-GuardianToolRequest,Update-GuardianMenu>Invoke-GuardianTrigger'
    }
    It 'the toast: the action in words; a button only for Windows'' backup (a link Windows itself opens)' {
        $backup = New-GuardianNotification -Kind alert -Level emergency -Key 'diskRisk:0' -TextKey 'guardian.emergency.diskRisk' -Arguments @{ name = 'Disk 0' } -Action backup -Trigger windowsBackup
        $xml = Get-GuardianToastXml -Words (Format-GuardianNotification -Notification $backup) -Notification $backup
        $xml | Should Match '<action content="Open Windows Backup" activationType="protocol" arguments="ms-settings:backup"/>'
        $xml | Should Match 'BACK UP YOUR FILES NOW'
        $space = New-GuardianNotification -Kind alert -Level emergency -Key 'diskFull:C:' -TextKey 'guardian.emergency.diskFull' -Arguments @{ drive = 'C:'; free = 4; size = 500 } -Action freeSpace -Trigger 'scanner:freeDiskSpace'
        Get-GuardianToastXml -Words (Format-GuardianNotification -Notification $space) -Notification $space | Should Not Match '<actions>'
        $hot = New-GuardianNotification -Kind alert -Level emergency -Key 'overheat:0' -TextKey 'guardian.emergency.overheat' -Arguments @{ name = 'Disk 0'; temperature = 85 } -Action cooling
        $hotXml = Get-GuardianToastXml -Words (Format-GuardianNotification -Notification $hot) -Notification $hot
        $hotXml | Should Not Match '<actions>'
        $hotXml | Should Match 'Clean the vents and fans'
    }
    It 'a whole tick with a failing disk: told with its action, and NOTHING opened, started or backed up' {
        Mock Start-Process { throw 'must not start anything' }
        Mock Invoke-GuardianTrigger { throw 'must not trigger' }
        Mock Invoke-Fix { throw 'must not fix' }
        $global:ActShown = New-Object Collections.ArrayList
        $path = Join-Path $TestDrive 'tick-state.json'
        $tick = Invoke-GuardianTick -Now $script:A0 -EmergencyFacts (New-ActionFacts -Disks @(New-ActionDisk -Health 'Unhealthy')) -Config (New-ActionConfig) -StatePath $path `
            -Deliver { param($Notifications) [void](Send-GuardianNotifications -Notifications $Notifications -Show { param($Words, $Notification) [void]$global:ActShown.Add($Words.Button) }) }
        @($tick.Notifications).Count | Should Be 1
        ($global:ActShown -join ',') | Should Be 'Open Windows Backup'
        Assert-MockCalled Start-Process -Times 0 -Exactly -Scope It
        Assert-MockCalled Invoke-GuardianTrigger -Times 0 -Exactly -Scope It
        Assert-MockCalled Invoke-Fix -Times 0 -Exactly -Scope It
    }
    It 'no licence or tier logic in the actions (that is stage 4)' {
        $code = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\guardian\Guardian.Actions.ps1') -Raw
        $code | Should Not Match 'QuickToolsTiers|\.Tier\b|licen[cs]e\w*\s*[-=(]|Test-Licen'
    }
}
