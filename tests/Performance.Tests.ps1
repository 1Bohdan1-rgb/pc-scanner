. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\System.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Performance.Collect.ps1')

function New-PerfFacts {
    param([double]$UptimeDays = 1, [double]$UsedPercent = 40, [double]$RamGB = 16, [double]$Cpu = 10, [object[]]$Startup = @(),
        [string]$PlanGuid = '381b4222-f694-41f0-9685-ff5bb260df2e', [bool]$Laptop = $true, [object]$OnAC = $true,
        [object]$PagefileMB = 4096, [bool]$PagefileAuto = $true, [long]$TempBytes = 500MB)
    $totalKB = $RamGB * 1MB
    [pscustomobject]@{
        Now = $script:FixedNow; BootTime = $script:FixedNow.AddDays(-$UptimeDays)
        MemoryKB = $totalKB; FreeKB = $totalKB * (100 - $UsedPercent) / 100; CommitLimitKB = $totalKB * 1.5; CommitFreeKB = $totalKB * 0.5
        TopMemory = @([pscustomobject]@{ Name = 'chrome'; MB = 1500 }, [pscustomobject]@{ Name = 'Teams'; MB = 800 })
        CpuPercent = $Cpu; TopCpu = @([pscustomobject]@{ Name = 'chrome'; Percent = 12.5 })
        Startup = $Startup; PowerPlan = [pscustomobject]@{ Guid = $PlanGuid; Name = 'Plan' }; IsLaptop = $Laptop; OnAC = $OnAC
        PagefileMB = $PagefileMB; PagefileAuto = $PagefileAuto; Temp = [pscustomobject]@{ Bytes = $TempBytes; Partial = $false }; Errors = @{}
    }
}
function New-StartupItem { param($Name, [bool]$Enabled = $true, $Kind = 'app', $Location = 'HKCU-Run') [pscustomobject]@{ Name = $Name; Location = $Location; Enabled = $Enabled; Kind = $Kind; Company = 'Contoso' } }
function Get-Perf { param($Facts, $Id) Get-Card (ConvertTo-PerformanceResults -Facts $Facts) $Id }

Describe 'Performance: limits from thresholds.json' {
    $cases = @(
        @{ Name = 'uptime 6.9 days = OK';        Facts = { New-PerfFacts -UptimeDays 6.9 };   Id = 'perf-1-uptime'; Expected = 'OK' }
        @{ Name = 'uptime 7.1 days = Warning';   Facts = { New-PerfFacts -UptimeDays 7.1 };   Id = 'perf-1-uptime'; Expected = 'Warning' }
        @{ Name = 'RAM 84% = OK';                Facts = { New-PerfFacts -UsedPercent 84 };   Id = 'perf-2-ram'; Expected = 'OK' }
        @{ Name = 'RAM 86% once = Info (one measurement)'; Facts = { New-PerfFacts -UsedPercent 86 }; Id = 'perf-2-ram'; Expected = 'Info' }
        @{ Name = 'RAM 96% once = Info (one measurement, never Critical)'; Facts = { New-PerfFacts -UsedPercent 96 }; Id = 'perf-2-ram'; Expected = 'Info' }
        @{ Name = 'CPU 84% = OK';                Facts = { New-PerfFacts -Cpu 84 };           Id = 'perf-3-cpu'; Expected = 'OK' }
        @{ Name = 'CPU 86% = Info (a few seconds, may be temporary)'; Facts = { New-PerfFacts -Cpu 86 }; Id = 'perf-3-cpu'; Expected = 'Info' }
        @{ Name = '25 enabled startup items = OK';      Facts = { New-PerfFacts -Startup @(1..25 | ForEach-Object { New-StartupItem "App$_" }) }; Id = 'perf-4-startup'; Expected = 'OK' }
        @{ Name = '26 enabled startup items = Warning'; Facts = { New-PerfFacts -Startup @(1..26 | ForEach-Object { New-StartupItem "App$_" }) }; Id = 'perf-4-startup'; Expected = 'Warning' }
        @{ Name = 'Store apps count: 20 + 6 = Warning'; Facts = { New-PerfFacts -Startup @((1..20 | ForEach-Object { New-StartupItem "App$_" }) + (1..6 | ForEach-Object { New-StartupItem "Store$_" -Location 'Store-App' })) }; Id = 'perf-4-startup'; Expected = 'Warning' }
        @{ Name = '30 items, 5 switched off = 25 = OK'; Facts = { New-PerfFacts -Startup @((1..25 | ForEach-Object { New-StartupItem "On$_" }) + (1..5 | ForEach-Object { New-StartupItem "Off$_" -Enabled $false })) }; Id = 'perf-4-startup'; Expected = 'OK' }
        @{ Name = 'Power saver on a plugged-in laptop = Info'; Facts = { New-PerfFacts -PlanGuid 'a1841308-3541-4fab-bc81-f71556f20b4a' }; Id = 'perf-5-power'; Expected = 'Info' }
        @{ Name = 'Power saver on battery = OK';        Facts = { New-PerfFacts -PlanGuid 'a1841308-3541-4fab-bc81-f71556f20b4a' -OnAC $false }; Id = 'perf-5-power'; Expected = 'OK' }
        @{ Name = 'Power saver on a desktop = OK';      Facts = { New-PerfFacts -PlanGuid 'a1841308-3541-4fab-bc81-f71556f20b4a' -Laptop $false -OnAC $null }; Id = 'perf-5-power'; Expected = 'OK' }
        @{ Name = 'page file off, 8 GB RAM = Warning';  Facts = { New-PerfFacts -RamGB 7.8 -PagefileMB 0 -PagefileAuto $false }; Id = 'perf-6-pagefile'; Expected = 'Warning' }
        @{ Name = 'page file off, 32 GB RAM = Info';    Facts = { New-PerfFacts -RamGB 32 -PagefileMB 0 -PagefileAuto $false }; Id = 'perf-6-pagefile'; Expected = 'Info' }
        @{ Name = 'page file 1 GB set by hand, 8 GB RAM = Warning'; Facts = { New-PerfFacts -RamGB 8 -PagefileMB 1024 -PagefileAuto $false }; Id = 'perf-6-pagefile'; Expected = 'Warning' }
        @{ Name = 'page file managed by Windows = OK';  Facts = { New-PerfFacts -RamGB 4 -PagefileMB 1024 -PagefileAuto $true }; Id = 'perf-6-pagefile'; Expected = 'OK' }
        @{ Name = 'temp folders = Info';                Facts = { New-PerfFacts -TempBytes 3GB }; Id = 'perf-7-temp'; Expected = 'Info' }
    )
    foreach ($c in $cases) {
        It $c.Name { (Get-Perf (& $c.Facts) $c.Id).Severity | Should Be $c.Expected }
    }
    It 'the startup limit is 25 in the file and in the built-in copy, with the reason' {
        Get-Threshold 'performance.startupWarningCount' | Should Be 25
        $script:ThresholdDefaults['performance.startupWarningCount'] | Should Be 25
        $json = Get-Content -LiteralPath $script:Paths.Thresholds -Raw -Encoding UTF8 | ConvertFrom-Json
        $json.performance.startupWarningCount.source | Should Match 'Store apps'
    }
    It 'every limit is in thresholds.json' {
        foreach ($k in 'uptimeWarningDays', 'ramWarningPercent', 'ramCriticalPercent', 'cpuWarningPercent', 'cpuSampleSeconds', 'startupWarningCount', 'smallRamGB', 'minPagefileMB') {
            Get-Threshold "performance.$k" | Should Not BeNullOrEmpty
        }
    }
}

Describe 'Performance: texts and privacy' {
    It 'top lists show names and MB / % only, in the current language' {
        $card = Get-Perf (New-PerfFacts) 'perf-2-ram'
        Get-ResultText $card 'details' | Should Match 'chrome 1,500 MB, Teams 800 MB'
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'details' | Should Match 'chrome 1\D?500 МБ, Teams 800 МБ' } finally { Set-Language -Code 'en' }      # any group separator
    }
    It 'temp size reads in MB or GB' {
        Get-ResultText (Get-Perf (New-PerfFacts -TempBytes 39MB) 'perf-7-temp') 'title' | Should Be 'Temporary files: 39 MB'
        Get-ResultText (Get-Perf (New-PerfFacts -TempBytes 2.5GB) 'perf-7-temp') 'title' | Should Be 'Temporary files: 2.5 GB'
    }
    It 'startup list: names only, system items marked' {
        $card = Get-Perf (New-PerfFacts -Startup @((New-StartupItem 'Steam'), (New-StartupItem 'RtkAudUService' -Kind 'system'))) 'perf-4-startup'
        Get-ResultText $card 'details' | Should Be 'Programs that start with Windows: Steam, RtkAudUService (system).'
    }
    It 'startup items carry no command line or path (only name, place, state, kind, company)' {
        $names = @(Get-StartupItems | Select-Object -First 1 | ForEach-Object { $_.PSObject.Properties.Name })
        if ($names.Count) { ($names | Sort-Object) -join ',' | Should Be 'Company,Enabled,Kind,Location,Name' }
    }
}

Describe 'Performance: startup item rules' {
    It 'on / off as Task Manager stores it (no value or even first byte = on, odd = off)' {
        Test-StartupApproved -Bytes $null | Should Be $true
        Test-StartupApproved -Bytes ([byte[]](2, 0, 0, 0)) | Should Be $true
        Test-StartupApproved -Bytes ([byte[]](6, 0)) | Should Be $true
        Test-StartupApproved -Bytes ([byte[]](3, 0, 0, 0)) | Should Be $false
        Test-StartupApproved -Bytes ([byte[]](7, 0)) | Should Be $false
    }
    It 'Windows security, driver vendors and Microsoft programs in the Windows folder = system; apps = app' {
        Get-StartupItemKind -Name 'SecurityHealth' -Company 'Microsoft Corporation' -Path 'C:\Windows\System32\SecurityHealthSystray.exe' | Should Be 'system'
        Get-StartupItemKind -Name 'RtkAudUService' -Company 'Realtek Semiconductor' -Path 'C:\Windows\System32\RtkAudUService64.exe' | Should Be 'system'
        Get-StartupItemKind -Name 'IgfxTray' -Company 'Intel Corporation' -Path 'C:\Program Files\Intel\igfx.exe' | Should Be 'system'
        Get-StartupItemKind -Name 'OneDrive' -Company 'Microsoft Corporation' -Path 'C:\Users\x\AppData\Local\Microsoft\OneDrive\OneDrive.exe' -WindowsDir 'C:\Windows' | Should Be 'app'
        Get-StartupItemKind -Name 'Steam' -Company 'Valve Corporation' -Path 'C:\Program Files (x86)\Steam\steam.exe' | Should Be 'app'
    }
    It 'the program is found in the startup command (for its company only)' {
        Get-CommandExecutable -Command '"C:\Program Files\App\app.exe" --minimized' | Should Be 'C:\Program Files\App\app.exe'
        Get-CommandExecutable -Command 'C:\Tools\tool.exe /background' | Should Be 'C:\Tools\tool.exe'
        Get-CommandExecutable -Command '%windir%\system32\x.exe' | Should Be (Join-Path $env:windir 'system32\x.exe')
    }
    It 'only enabled, non-system items are offered for switching off' {
        $items = @((New-StartupItem 'Steam'), (New-StartupItem 'Off' -Enabled $false), (New-StartupItem 'RtkAudUService' -Kind 'system'), (New-StartupItem 'SecurityHealth'))
        (@(Get-DisableableStartupItems -Items $items | ForEach-Object Name) -join ',') | Should Be 'Steam'
    }
}

Describe 'Performance fixes: need your decision, reversible, logged' {
    It 'none of them is in "Fix all safe issues"' {
        foreach ($id in 'disableStartup', 'enableStartup', 'restartPc') { Test-FixBatchSafe -Fix $script:FixRegistry[$id] | Should Be $false }
    }
    It 'switching off = one Set-StartupItemState step per ticked item, the exact command is logged' {
        $steps = @(& $script:FixRegistry['disableStartup'].StepsForItems @('HKCU-Run|Steam', 'HKLM-Run32|iTunesHelper'))
        $steps.Count | Should Be 2
        (Get-FixCommandText -Steps @($steps[0])) | Should Be "Set-StartupItemState -Enabled `$false -Location 'HKCU-Run' -Name 'Steam'"
    }
    It 'Task Manager format: on = 2 + zeros, off = 3 + the time it was switched off' {
        $on = Get-StartupApprovedBytes -Enabled $true
        $on.Count | Should Be 12; $on[0] | Should Be 2
        $off = Get-StartupApprovedBytes -Enabled $false -When $script:FixedNow
        $off.Count | Should Be 12; $off[0] | Should Be 3
        [DateTime]::FromFileTime([BitConverter]::ToInt64($off, 4)) | Should Be $script:FixedNow
    }
    It 'the runner refuses Windows security, unknown places and items that do not exist' {
        { Set-StartupItemState -Location 'HKLM-Run' -Name 'SecurityHealth' -Enabled $false } | Should Throw 'Protected'
        { Set-StartupItemState -Location 'HKLM-Services' -Name 'x' -Enabled $false } | Should Throw 'Unknown startup location'
        { Set-StartupItemState -Location 'HKCU-Run' -Name ('NoSuchItem-' + [guid]::NewGuid()) -Enabled $false } | Should Throw 'No startup item'
        { Set-StartupItemState -Location 'User-Startup' -Name '..\..\Desktop\x.lnk' -Enabled $false } | Should Throw 'No startup item'
    }
    It '"Enable again" lists only what PC Scanner switched off on THIS PC' {
        $saved = $script:Paths.StartupChanges
        $script:Paths.StartupChanges = Join-Path $TestDrive 'startup-changes.json'
        try {
            Save-StartupChanges -Changes @(
                [pscustomobject]@{ Pc = $env:COMPUTERNAME; Location = 'HKCU-Run'; Name = 'Steam'; Time = '2026-10-29 10:00' }
                [pscustomobject]@{ Pc = 'OTHER-PC'; Location = 'HKCU-Run'; Name = 'Spotify'; Time = '2026-10-28 10:00' }
            )
            (@(Get-MyStartupChanges | ForEach-Object Name) -join ',') | Should Be 'Steam'
            # after "Enable again" succeeded for Steam, its record is gone, the other PC's record stays
            $context = @{ Steps = @(ConvertTo-StartupStep -Value 'HKCU-Run|Steam' -Enabled $true); Run = [pscustomobject]@{ Steps = @([pscustomobject]@{ ExitCode = 0; Error = $null }) } }
            $summary = Update-StartupChangesAfterRun -Context $context -Enabled $true
            @(Get-MyStartupChanges).Count | Should Be 0
            @(Get-StartupChanges).Count | Should Be 1
            $summary.Log | Should Be 'enabled: Steam'
        }
        finally { $script:Paths.StartupChanges = $saved }
    }
    It 'a failed switch-off is not recorded (and is reported)' {
        $saved = $script:Paths.StartupChanges
        $script:Paths.StartupChanges = Join-Path $TestDrive 'changes2.json'
        try {
            $context = @{ Steps = @((ConvertTo-StartupStep -Value 'HKCU-Run|A' -Enabled $false), (ConvertTo-StartupStep -Value 'HKCU-Run|B' -Enabled $false))
                Run = [pscustomobject]@{ Steps = @([pscustomobject]@{ ExitCode = 0; Error = $null }, [pscustomobject]@{ ExitCode = $null; Error = 'denied' }) } }
            $summary = Update-StartupChangesAfterRun -Context $context -Enabled $false
            (@(Get-MyStartupChanges | ForEach-Object Name) -join ',') | Should Be 'A'
            $summary.Notes | Should Be 'fixes.disableStartup.resultFailed'
        }
        finally { $script:Paths.StartupChanges = $saved }
    }
    It 'restart: shutdown /r /t 60, a Restart kind (no restore point, countdown), offered only for a long uptime' {
        $fix = $script:FixRegistry['restartPc']
        $fix.Kind | Should Be 'Restart'
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $fix)) | Should Be 'shutdown /r /t 60 /c "PC Scanner"'
        @(Get-OfferedFixes -Result (New-ScanResult -CheckId performance -Severity Warning -TextKey 'perfUptimeLong') | ForEach-Object Id) -contains 'restartPc' | Should Be $true
        @(Get-OfferedFixes -Result (New-ScanResult -CheckId performance -Severity OK -TextKey 'perfUptimeOK') | ForEach-Object Id) -contains 'restartPc' | Should Be $false
    }
}
