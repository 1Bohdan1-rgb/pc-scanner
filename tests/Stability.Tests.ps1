. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'Blue screens (Critical: any in 7 days or 2+ in 30 days; one older = Warning)' {
    $cases = @(
        @{ Name = 'none = OK';                          Days = @();       Expected = 'OK' }
        @{ Name = '1 BSOD 3 days ago = Critical';       Days = @(3);      Expected = 'Critical' }
        @{ Name = '1 BSOD 6 days ago = Critical';       Days = @(6);      Expected = 'Critical' }
        @{ Name = '1 BSOD 8 days ago = Warning';        Days = @(8);      Expected = 'Warning' }
        @{ Name = '1 BSOD 20 days ago = Warning';       Days = @(20);     Expected = 'Warning' }
        @{ Name = '2 BSODs in 30 days = Critical';      Days = @(12, 25); Expected = 'Critical' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            (Get-Card (ConvertTo-StabilityResults -Facts (New-StabilityFacts -BsodDaysAgo $c.Days)) 'stab-1-bsod').Severity | Should Be $c.Expected
        }
    }
}

Describe 'Unexpected shutdowns (3+ = Warning, 1-2 = Info)' {
    $cases = @(
        @{ Count = 0; Expected = 'OK' }
        @{ Count = 1; Expected = 'Info' }
        @{ Count = 2; Expected = 'Info' }
        @{ Count = 3; Expected = 'Warning' }
    )
    foreach ($c in $cases) {
        It "$($c.Count) shutdown(s) = $($c.Expected)" {
            $days = @(1..$c.Count | Where-Object { $c.Count } | ForEach-Object { $_ * 5 })
            (Get-Card (ConvertTo-StabilityResults -Facts (New-StabilityFacts -ShutdownDaysAgo $days)) 'stab-2-shutdown').Severity | Should Be $c.Expected
        }
    }
    It 'card text says holding the power button also counts' {
        $card = Get-Card (ConvertTo-StabilityResults -Facts (New-StabilityFacts -ShutdownDaysAgo @(3))) 'stab-2-shutdown'
        Get-ResultText $card 'details' | Should Match 'power button'
    }
}

Describe 'Stability period' {
    It '30 days, the same in Quick and Full scan' {
        $check = $script:CheckRegistry | Where-Object Id -eq 'stability'
        (Get-BackgroundParameters -Background $check.Background).Days | Should Be 30
    }
}

Describe 'Drivers: at most 10 device cards' {
    It '12 problem devices = 10 cards' {
        $devices = @(1..12 | ForEach-Object { [pscustomobject]@{ Name = "Device $_"; Class = 'USB'; Code = 43; DeviceId = "TEST\DEVICE\$_" } })
        @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = $devices })).Count | Should Be 10
    }
    It 'display adapter with an error = Critical, other device = Warning' {
        $devices = @(
            [pscustomobject]@{ Name = 'GPU'; Class = 'Display'; Code = 43; DeviceId = 'TEST\GPU' }
            [pscustomobject]@{ Name = 'Cam'; Class = 'Camera'; Code = 28; DeviceId = 'TEST\CAM' }
        )
        $results = @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = $devices }))
        ($results | Where-Object { $_.TextArgs.name -eq 'GPU' }).Severity | Should Be 'Critical'
        ($results | Where-Object { $_.TextArgs.name -eq 'Cam' }).Severity | Should Be 'Warning'
    }
}

Describe 'Memory dumps at a blue screen (CrashDumpEnabled: 0 = Warning, 1/2/3/7 = OK)' {
    . (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')            # Set-CrashDumpAuto, $AllowedActions (nothing runs on load)
    . (Join-Path $script:RepoRoot 'src\checks\Stability.Collect.ps1')  # Get-CrashDumpConfig

    function New-DumpFacts { param([object]$Enabled, [bool]$FolderExists = $false, [string]$ConfigError)
        $facts = New-StabilityFacts
        $config = if ($ConfigError) { $null } else { [pscustomobject]@{ Enabled = $Enabled; Folder = 'C:\Windows\Minidump'; FolderExists = $FolderExists } }
        $facts | Add-Member -NotePropertyName DumpConfig -NotePropertyValue $config -Force
        $facts | Add-Member -NotePropertyName DumpConfigError -NotePropertyValue $(if ($ConfigError) { $ConfigError } else { $null }) -Force
        $facts
    }
    function Get-DumpCard { param($Facts) Get-Card (ConvertTo-StabilityResults -Facts $Facts) 'stab-5-dumpconfig' }

    It 'dumps off (0) = Warning, never Critical, with the plain-language texts' {
        $card = Get-DumpCard (New-DumpFacts -Enabled 0)
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'stabDumpsOff'
        Get-ResultText $card 'summary' | Should Be 'The next blue screen will not be saved for diagnosis'
        Get-ResultText $card 'whyLine' | Should Match 'almost impossible to find'
        Get-ResultText $card 'details' | Should Match 'CrashDumpEnabled = 0'
        Get-ResultText $card 'details' | Should Match 'not created yet'
    }
    foreach ($c in @(@{ Value = 1; Mode = 'complete memory dump' }, @{ Value = 2; Mode = 'kernel memory dump' }, @{ Value = 3; Mode = 'small memory dump \(minidump\)' }, @{ Value = 7; Mode = 'automatic memory dump' })) {
        It "dumps on ($($c.Value)) = a quiet OK, no fix offered" {
            $card = Get-DumpCard (New-DumpFacts -Enabled $c.Value -FolderExists $true)
            $card.Severity | Should Be 'OK'
            $card.TextKey | Should Be 'stabDumpsOn'
            Get-ResultText $card 'summary' | Should Match "^$($c.Mode)$"
            Get-ResultText $card 'details' | Should Match '\(exists\)'
            @(Get-OfferedFixes -Result $card | Where-Object { $_.Id -eq 'enableCrashDumps' }).Count | Should Be 0
        }
    }
    It 'value missing or unknown = Info, not a problem' {
        (Get-DumpCard (New-DumpFacts -Enabled $null)).Severity | Should Be 'Info'
        (Get-DumpCard (New-DumpFacts -Enabled 5)).TextKey | Should Be 'stabDumpsUnknown'
    }
    It 'the setting cannot be read = grey "not checked" card' {
        $results = ConvertTo-StabilityResults -Facts (New-DumpFacts -ConfigError 'Access denied')
        (Get-Card $results 'stab-5-error').Severity | Should Be 'Unknown'
        Get-Card $results 'stab-5-dumpconfig' | Should BeNullOrEmpty
    }
    It 'facts without the dump setting (older agent) = no card' {
        Get-Card (ConvertTo-StabilityResults -Facts (New-StabilityFacts)) 'stab-5-dumpconfig' | Should BeNullOrEmpty
    }
    It 'the fix: offered on "dumps off", own button (restart), never in "Fix all safe issues"' {
        $fix = $script:FixRegistry['enableCrashDumps']
        $fix.Kind | Should Be 'Fix'            # restore point before, re-check after, "Undo changes" covers it
        $fix.Risk | Should Be 'low'
        $fix.NeedsReboot | Should Be $true
        $fix.NeedsAdmin | Should Be $true
        $fix.Steps[0].Action | Should Be 'Set-CrashDumpAuto'
        $AllowedActions -contains 'Set-CrashDumpAuto' | Should Be $true
        Test-FixBatchSafe -Fix $fix | Should Be $false
        $card = Get-DumpCard (New-DumpFacts -Enabled 0)
        $savedScan = $script:LastScan
        $script:LastScan = [pscustomobject]@{ Context = $null; Results = @($card); Profile = 'work' }      # offered only from the last scan
        try {
            @(Get-OfferedFixes -Result $card | ForEach-Object Id) -contains 'enableCrashDumps' | Should Be $true
            $plan = Get-FixPlan -Results @($card)
            @($plan.Safe).Count | Should Be 0
            @($plan.Decide | ForEach-Object { $_.Fix.Id }) -contains 'enableCrashDumps' | Should Be $true
        }
        finally { $script:LastScan = $savedScan }
    }
    It 'texts of the card and the fix exist in both languages' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($key in 'stab.dumpMode.m0', 'stab.dumpMode.m7', 'stab.dumpFolder.no', 'stab.part.dumpConfig', 'fixes.enableCrashDumps.title', 'fixes.enableCrashDumps.note') {
                    $script:Strings.ContainsKey($key) | Should Be $true
                }
            }
            finally { Set-Language -Code 'en' }
        }
        Set-Language -Code 'uk'
        try { Get-ResultText (Get-DumpCard (New-DumpFacts -Enabled 0)) 'title' | Should Match '^Запис дампів .+ вимкнено$' }
        finally { Set-Language -Code 'en' }
    }

    Context 'registry (a scratch key under HKCU, never CrashControl itself)' {
        $key = 'HKCU:\Software\PCScannerTests\CrashControl'
        It 'the collector reads the value, the minidump folder and whether it exists' {
            New-Item -Path $key -Force | Out-Null
            try {
                New-ItemProperty -Path $key -Name CrashDumpEnabled -PropertyType DWord -Value 0 -Force | Out-Null
                New-ItemProperty -Path $key -Name MinidumpDir -PropertyType String -Value 'C:\NoSuchFolder\Minidump' -Force | Out-Null
                $config = Get-CrashDumpConfig -KeyPath $key
                $config.Enabled | Should Be 0
                $config.Folder | Should Be 'C:\NoSuchFolder\Minidump'
                $config.FolderExists | Should Be $false
                Remove-ItemProperty -Path $key -Name CrashDumpEnabled, MinidumpDir
                $config = Get-CrashDumpConfig -KeyPath $key
                $config.Enabled | Should Be $null
                $config.Folder | Should Be (Join-Path $env:SystemRoot 'Minidump')
            }
            finally { Remove-Item -Path 'HKCU:\Software\PCScannerTests' -Recurse -Force -ErrorAction SilentlyContinue }
            { Get-CrashDumpConfig -KeyPath $key } | Should Throw
        }
        It 'the action sets CrashDumpEnabled = 7 and touches nothing else' {
            New-Item -Path $key -Force | Out-Null
            try {
                New-ItemProperty -Path $key -Name CrashDumpEnabled -PropertyType DWord -Value 0 -Force | Out-Null
                New-ItemProperty -Path $key -Name AutoReboot -PropertyType DWord -Value 0 -Force | Out-Null
                Set-CrashDumpAuto -KeyPath $key | Should Match 'CrashDumpEnabled=7'
                (Get-ItemProperty -Path $key).CrashDumpEnabled | Should Be 7
                (Get-ItemProperty -Path $key).AutoReboot | Should Be 0
                @((Get-Item -Path $key).GetValueNames()).Count | Should Be 2
            }
            finally { Remove-Item -Path 'HKCU:\Software\PCScannerTests' -Recurse -Force -ErrorAction SilentlyContinue }
            { Set-CrashDumpAuto -KeyPath $key } | Should Throw
        }
    }
}

Describe 'Unexpected shutdowns: 41 + 6008 of one shutdown counted once; blue screens not counted twice' {
    $base = $script:FixedNow.AddDays(-3).Date.AddHours(13).AddMinutes(5)
    function New-Down { param([datetime]$Time, [int]$Id, [object]$Bugcheck = $null)
        [pscustomobject]@{ Time = $Time; Id = $Id; Bugcheck = $(if ($Id -eq 41) { $Bugcheck } else { $null }) } }
    function New-Pair { param([datetime]$Time, [object]$Bugcheck = 0)
        @((New-Down $Time 6008), (New-Down $Time.AddSeconds(1) 41 $Bugcheck)) }
    function Get-Shutdown { param([object[]]$Shutdowns, [object[]]$BugChecks = @())
        $facts = New-StabilityFacts
        $facts.Shutdowns = @($Shutdowns)
        $facts.BugChecks = @($BugChecks)
        Get-Card (ConvertTo-StabilityResults -Facts $facts) 'stab-2-shutdown' }

    It 'a pair 41 + 6008 at the same time = ONE shutdown' {
        $card = Get-Shutdown (New-Pair $base)
        $card.TextArgs.count | Should Be 1
        $card.Severity | Should Be 'Info'
        $card.TextArgs.list | Should Match '13:05 \(41 \+ 6008\)$'
    }
    It 'the reported case: 4 pairs = 4 shutdowns, not 8 (and 4 is still a Warning)' {
        $events = @(0..3 | ForEach-Object { New-Pair $base.AddDays(-$_ * 2) })
        $events.Count | Should Be 8
        $card = Get-Shutdown $events
        $card.TextArgs.count | Should Be 4
        $card.Severity | Should Be 'Warning'
        Get-ResultText $card 'title' | Should Be '4 unexpected shutdown(s) in the last 30 days'
    }
    It 'separate shutdowns at different times = N' {
        $events = @((New-Down $base 41 0), (New-Down $base.AddHours(5) 6008), (New-Down $base.AddDays(-4) 41 0))
        (Get-Shutdown $events).TextArgs.count | Should Be 3
    }
    It 'the merge window: 2 min apart is one, 3 min apart is two' {
        Get-Threshold 'stability.shutdownMergeMinutes' | Should Be 2
        @(Group-ShutdownEvents -Events @((New-Down $base 6008), (New-Down $base.AddMinutes(2) 41 0)) -MergeMinutes 2).Count | Should Be 1
        @(Group-ShutdownEvents -Events @((New-Down $base 6008), (New-Down $base.AddMinutes(3) 41 0)) -MergeMinutes 2).Count | Should Be 2
    }
    It '"3+ = Warning" counts merged shutdowns: 2 pairs = 2 = Info' {
        (Get-Shutdown @((New-Pair $base) + (New-Pair $base.AddDays(-5)))).Severity | Should Be 'Info'
    }
    It 'a shutdown whose event 41 carries a stop code is a blue screen: not counted, only mentioned' {
        $events = @((New-Pair $base 0x9F) + (New-Pair $base.AddDays(-2)) + (New-Pair $base.AddDays(-4)) + (New-Pair $base.AddDays(-6)))
        $card = Get-Shutdown $events
        $card.TextArgs.count | Should Be 3
        $card.TextArgs.list | Should Not Match ([regex]::Escape($base.ToString('yyyy-MM-dd')))
        Get-ResultText $card 'details' | Should Match '1 more shutdown\(s\) were blue screens'
    }
    It 'no stop code in event 41: a blue screen (1001) at the same start marks it as that blue screen' {
        $bsod = [pscustomobject]@{ Time = $base.AddMinutes(1); Code = '0x0000009f' }
        $events = @((New-Down $base 6008), (New-Down $base 41 $null), (New-Down $base.AddDays(-2) 6008))
        $card = Get-Shutdown $events @($bsod)
        $card.TextArgs.count | Should Be 1
        Get-ResultText $card 'details' | Should Match 'were blue screens'
    }
    It 'all shutdowns were blue screens: OK, with the explanation' {
        $card = Get-Shutdown (New-Pair $base 0x9F)
        $card.Severity | Should Be 'OK'
        $card.TextKey | Should Be 'stabShutdownsBsodOnly'
        Get-ResultText $card 'details' | Should Match 'Blue screens'
    }
    It 'no shutdown at all: as before' {
        (Get-Shutdown @()).TextKey | Should Be 'stabShutdownsNone'
    }
    It 'the stability section summary counts merged shutdowns too' {
        $facts = New-StabilityFacts
        $facts.Shutdowns = @(0..3 | ForEach-Object { New-Pair $base.AddDays(-$_ * 2) })
        (Get-StabilitySummary -Results @(ConvertTo-StabilityResults -Facts $facts)).Shutdowns | Should Be 4
    }
    It 'the texts exist in both languages' {
        Set-Language -Code 'uk'
        try {
            $card = Get-Shutdown ((New-Pair $base 0x9F) + (New-Pair $base.AddDays(-2)))
            Get-ResultText $card 'details' | Should Match 'Ще вимкнень, спричинених синіми екранами: 1'
            Get-ResultText (Get-Shutdown (New-Pair $base 0x9F)) 'title' | Should Match '^Інших раптових вимкнень'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Blue screens: event 41 and a late 1001 (slow disk) are ONE blue screen (stability.bsodMatchMinutes)' {
    $base = $script:FixedNow.AddDays(-12).Date.AddHours(9)
    function New-Down41 { param([datetime]$Time, [object]$Bugcheck = $null) [pscustomobject]@{ Time = $Time; Id = 41; Bugcheck = $Bugcheck } }
    function New-1001 { param([datetime]$Time, [string]$Code = '0x0000009f') [pscustomobject]@{ Time = $Time; Code = $Code } }
    function Get-StabCards { param([object[]]$Shutdowns, [object[]]$BugChecks)
        $facts = New-StabilityFacts
        $facts.Shutdowns = @($Shutdowns); $facts.BugChecks = @($BugChecks)
        @(ConvertTo-StabilityResults -Facts $facts) }

    It 'the window is 30 minutes, from thresholds.json (built-in default the same)' {
        Get-Threshold 'stability.bsodMatchMinutes' | Should Be 30
        $script:ThresholdDefaults['stability.bsodMatchMinutes'] | Should Be 30
        $script:ShutdownBsodMatchMinutes | Should Be 30
    }
    It '41 with a stop code + its 1001 written 20 minutes later = 1 blue screen: Warning (old, once), not Critical' {
        $cards = Get-StabCards @(New-Down41 $base 0x9F) @(New-1001 $base.AddMinutes(20))
        $card = Get-Card $cards 'stab-1-bsod'
        $card.TextArgs.count | Should Be 1
        $card.Severity | Should Be 'Warning'
    }
    It '41 without a stop code + a 1001 20 minutes later: the shutdown is that blue screen, not an unexpected shutdown too' {
        $cards = Get-StabCards @(New-Down41 $base) @(New-1001 $base.AddMinutes(20))
        (Get-Card $cards 'stab-1-bsod').TextArgs.count | Should Be 1
        (Get-Card $cards 'stab-2-shutdown').TextKey | Should Be 'stabShutdownsBsodOnly'
    }
    It 'real problem: two blue screens of a restart loop, 10 minutes apart, stay two = Critical' {
        $downs = @((New-Down41 $base 0x9F), (New-Down41 $base.AddMinutes(10) 0x9F))
        $cards = Get-StabCards $downs @(New-1001 $base.AddMinutes(1))
        $card = Get-Card $cards 'stab-1-bsod'
        $card.TextArgs.count | Should Be 2
        $card.Severity | Should Be 'Critical'
    }
    It 'real problem: two 1001s minutes apart are two blue screens = Critical' {
        $card = Get-Card (Get-StabCards @() @((New-1001 $base), (New-1001 $base.AddMinutes(8)))) 'stab-1-bsod'
        $card.TextArgs.count | Should Be 2
        $card.Severity | Should Be 'Critical'
    }
    It 'real problem: a power-off minutes after a blue screen is still an unexpected shutdown' {
        $downs = @((New-Down41 $base), (New-Down41 $base.AddMinutes(15)))
        $card = Get-Card (Get-StabCards $downs @(New-1001 $base.AddMinutes(2))) 'stab-2-shutdown'
        $card.TextArgs.count | Should Be 1
    }
    It 'a 1001 more than 30 minutes away is another event: 41 with a stop code + 1001 an hour later = 2' {
        $card = Get-Card (Get-StabCards @(New-Down41 $base 0x9F) @(New-1001 $base.AddMinutes(60))) 'stab-1-bsod'
        $card.TextArgs.count | Should Be 2
    }
}
