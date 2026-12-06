. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Stability.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Hardware.Collect.ps1')

# ---------- fake facts (same shape as Get-HardwareHealthFacts) ----------
function New-HwEvent { param([int]$Id, [double]$DaysAgo, [string]$Source = 'disk', [string]$Target = 'disk 0')
    [pscustomobject]@{ Time = $script:FixedNow.AddDays(-$DaysAgo); Id = $Id; Source = $Source; Target = $Target } }
function New-HwClock { param([int]$MHz = 2400, [int]$Base = 2400, [int]$Load = 10, [bool]$OnBattery = $false)
    [pscustomobject]@{ BaseMHz = $Base; MHz = $MHz; LoadPercent = $Load; OnBattery = $OnBattery } }
function New-HwDevice { param([string]$Name, [int]$Code = 0, [bool]$Basic = $false)
    [pscustomobject]@{ Name = $Name; Code = $Code; Basic = $Basic; Class = 'USB' } }

function New-HardwareFacts {
    param(
        [object[]]$Whea = @(), [object[]]$DiskEvents = @(), $MemoryTest = $null,
        [double[]]$ThrottleSeconds = @(), $Clock = (New-HwClock),
        [object]$BiosYears = 1, [object[]]$Adapters = @((New-HwDevice 'Intel(R) UHD Graphics')), [object[]]$Monitors = @((New-HwDevice 'Generic PnP Monitor')),
        [object[]]$Usb = @(), [hashtable]$Errors = @{},
        [object[]]$Wakes = @($script:FixedNow.AddDays(-20))      # one start long before the reports: their seconds all count
    )
    [pscustomobject]@{
        Days = 30; Now = $script:FixedNow
        Whea = $Whea; DiskEvents = $DiskEvents; MemoryTest = $MemoryTest
        Throttle = @($ThrottleSeconds | ForEach-Object { [pscustomobject]@{ Time = $script:FixedNow.AddDays(-2); Seconds = $_ } })
        Clock = $Clock
        Bios = [pscustomobject]@{ ReleaseDate = $(if ($null -ne $BiosYears) { $script:FixedNow.AddDays(-365.25 * $BiosYears) }); Version = '1.23'; Maker = 'Contoso' }
        Display = [pscustomobject]@{ Adapters = $Adapters; Monitors = $Monitors }
        Usb = $Usb; Errors = $Errors; Wakes = $Wakes
    }
}

function Get-Hw { param($Facts, $Id) Get-Card (ConvertTo-HardwareResults -Facts $Facts) $Id }
function Get-AllText { param($Card) @('title', 'summary', 'details', 'why', 'steps' | ForEach-Object { Get-ResultText $Card $_ }) -join ' ' }

Describe 'Hardware: WHEA hardware errors (Critical: fatal or a steady stream; burst / repeat = Warning; a few corrected = Info)' {
    $cases = @(
        @{ Name = 'none = OK';                                 Events = @();                                        Expected = 'OK' }
        @{ Name = 'corrected PCIe error 2 days ago = Info';    Events = @((New-HwEvent 17 2));                      Expected = 'Info' }
        @{ Name = 'corrected CPU error 6 days ago = Info';     Events = @((New-HwEvent 19 6));                      Expected = 'Info' }
        @{ Name = 'corrected errors 8+ days ago = Info';       Events = @((New-HwEvent 17 8), (New-HwEvent 47 20)); Expected = 'Info' }
        @{ Name = 'fatal error (18) 25 days ago = Critical';   Events = @((New-HwEvent 18 25));                     Expected = 'Critical' }
    )
    foreach ($c in $cases) {
        It $c.Name { (Get-Hw (New-HardwareFacts -Whea $c.Events) 'hw-1-whea').Severity | Should Be $c.Expected }
    }
    It 'the card counts each kind and names the latest date' {
        $card = Get-Hw (New-HardwareFacts -Whea @((New-HwEvent 17 3), (New-HwEvent 17 10), (New-HwEvent 47 12))) 'hw-1-whea'
        $card.TextArgs.count | Should Be 3
        $card.TextArgs.pcie | Should Be 2
        $card.TextArgs.memory | Should Be 1
        $card.TextArgs.fatal | Should Be 0
        Get-ResultText $card 'summary' | Should Match '2026-10-25'
    }
}

Describe 'Hardware: disk errors in the event log' {
    $cases = @(
        @{ Name = 'none = OK';                                   Events = @();                                                    Expected = 'OK' }
        @{ Name = 'one retried request (153) 2 days ago = Warning'; Events = @((New-HwEvent 153 2));                              Expected = 'Warning' }
        @{ Name = 'one bad block (7) 3 days ago, not confirmed = Warning'; Events = @((New-HwEvent 7 3));                         Expected = 'Warning' }
        @{ Name = 'bad blocks (7) in two separate incidents this week = Critical'; Events = @((New-HwEvent 7 3), (New-HwEvent 7 1)); Expected = 'Critical' }
        @{ Name = 'bad block (7) 20 days ago = Warning';         Events = @((New-HwEvent 7 20));                                  Expected = 'Warning' }
        @{ Name = 'file system damaged (Ntfs 55) once 1 day ago = Warning'; Events = @((New-HwEvent 55 1 'ntfs' 'C:'));            Expected = 'Warning' }
        @{ Name = '9 old retried requests = Warning';            Events = @(1..9 | ForEach-Object { New-HwEvent 153 (10 + $_) }); Expected = 'Warning' }
        @{ Name = '10 old retried requests = Warning (153 is never Critical alone)'; Events = @(1..10 | ForEach-Object { New-HwEvent 153 (10 + $_) }); Expected = 'Warning' }
        @{ Name = '10 old bad-block incidents = Critical (count)'; Events = @(1..10 | ForEach-Object { New-HwEvent 7 (10 + $_) }); Expected = 'Critical' }
    )
    foreach ($c in $cases) {
        It $c.Name { (Get-Hw (New-HardwareFacts -DiskEvents $c.Events) 'hw-2-disk').Severity | Should Be $c.Expected }
    }
    It 'counts per kind and the affected disks / drives (numbers and letters only)' {
        $card = Get-Hw (New-HardwareFacts -DiskEvents @((New-HwEvent 7 3 'disk' 'disk 1'), (New-HwEvent 153 4 'disk' 'disk 1'), (New-HwEvent 98 5 'ntfs' 'C:'))) 'hw-2-disk'
        $card.TextArgs.badBlock | Should Be 1
        $card.TextArgs.retried | Should Be 1
        $card.TextArgs.chkdsk | Should Be 1
        $card.TextArgs.targets | Should Be 'C:, disk 1'
    }
    It 'collector: keeps the disk number / drive letter, drops volume GUIDs and device paths' {
        Get-DiskEventTarget -Values @('\Device\Harddisk1\DR1') | Should Be 'disk 1'
        Get-DiskEventTarget -Values @('c:', '\Device\HarddiskVolume3') | Should Be 'C:'
        Get-DiskEventTarget -Values @('\\?\Volume{057d9f9e-d701-47ef-be19-e978d7e3570c}', '\Device\HarddiskVolume4') | Should Be $null
    }
    It 'collector: Ntfs 98 "volume is healthy" (information) is not read - only errors and warnings' {
        Mock Read-SystemEvents { @() } -Verifiable -ParameterFilter { @($Filter.Level) -join ',' -eq '1,2,3' }
        @(Get-DiskEventFacts -Since $script:FixedNow.AddDays(-30)).Count | Should Be 0
        Assert-VerifiableMocks
    }
}

Describe 'Hardware: disk errors are counted as incidents and weighed against SMART' {
    # 219 paging errors (disk 51) within 9 seconds, 2 days ago - the case from the user report
    function New-PagingBurst { param([int]$Count = 219, [double]$DaysAgo = 2)
        $start = $script:FixedNow.AddDays(-$DaysAgo)
        @(0..($Count - 1) | ForEach-Object { [pscustomobject]@{ Time = $start.AddSeconds(9.0 * $_ / ($Count - 1)); Id = 51; Source = 'disk'; Target = 'disk 0' } })
    }
    function New-SmartFacts { param([object[]]$Events, $Smart)
        $facts = New-HardwareFacts -DiskEvents $Events
        $facts | Add-Member -NotePropertyName DiskSmart -NotePropertyValue $Smart -Force
        $facts
    }
    $healthy = @([pscustomobject]@{ Target = 'disk 0'; Health = 'Healthy' })
    $failing = @([pscustomobject]@{ Target = 'disk 0'; Health = 'Warning' })

    It 'the reported case: 219 paging errors in 9 s, SMART healthy, no bad blocks = 1 incident, only Info' {
        $card = Get-Hw (New-SmartFacts (New-PagingBurst) $healthy) 'hw-2-disk'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'hwDiskErrorsInfo'
        $card.TextArgs.incidents | Should Be 1
        $card.TextArgs.count | Should Be 219
        $card.TextArgs.burst | Should Be 219
        $card.TextArgs.burstSeconds | Should Be 9
        $card.TextArgs.paging | Should Be 219
        $card.TextArgs.badBlock | Should Be 0
        Get-ResultText $card 'title' | Should Be 'Disk log entries: 1 incident(s) in the last 30 days (219 events)'
        Get-ResultText $card 'whyLine' | Should Match 'known noise'
        Get-ResultText $card 'summary' | Should Match '^Disk health \(SMART\): healthy'
        Get-ResultText $card 'details' | Should Match '219 events in 9 s'
    }
    It 'the same burst while SMART is unknown = Warning, never Critical (paging errors alone)' {
        (Get-Hw (New-SmartFacts (New-PagingBurst) $null) 'hw-2-disk').Severity | Should Be 'Warning'
        (Get-Hw (New-HardwareFacts -DiskEvents (New-PagingBurst)) 'hw-2-disk').Severity | Should Be 'Warning'
    }
    It 'SMART reporting a problem = Critical, even for one old retried request' {
        $card = Get-Hw (New-SmartFacts @((New-HwEvent 153 20)) $failing) 'hw-2-disk'
        $card.Severity | Should Be 'Critical'
        $card.TextKey | Should Be 'hwDiskErrors'
    }
    It 'ONE recent bad block while SMART says healthy = Warning (one log entry is not confirmed)' {
        (Get-Hw (New-SmartFacts @((New-HwEvent 7 3)) $healthy) 'hw-2-disk').Severity | Should Be 'Warning'
        (Get-Hw (New-SmartFacts @((New-HwEvent 55 1 'ntfs' 'C:')) $healthy) 'hw-2-disk').Severity | Should Be 'Warning'
    }
    It 'bad blocks repeating (two separate incidents this week) = Critical even when SMART says healthy' {
        (Get-Hw (New-SmartFacts @((New-HwEvent 7 3), (New-HwEvent 55 1 'ntfs' 'C:')) $healthy) 'hw-2-disk').Severity | Should Be 'Critical'
    }
    It 'many separate incidents of retried requests only: Warning while SMART is unknown, Info when healthy' {
        $events = @(1..10 | ForEach-Object { New-HwEvent 153 (10 + $_) })
        (Get-Hw (New-SmartFacts $events $null) 'hw-2-disk').Severity | Should Be 'Warning'
        (Get-Hw (New-SmartFacts $events $healthy) 'hw-2-disk').Severity | Should Be 'Info'
    }
    It 'a burst never counts as many incidents: 500 retried requests in one minute, SMART unknown = Warning' {
        $start = $script:FixedNow.AddDays(-20)
        $events = @(0..499 | ForEach-Object { [pscustomobject]@{ Time = $start.AddMilliseconds(100 * $_); Id = 153; Source = 'disk'; Target = 'disk 0' } })
        $card = Get-Hw (New-SmartFacts $events $null) 'hw-2-disk'
        $card.Severity | Should Be 'Warning'
        $card.TextArgs.incidents | Should Be 1
    }
    It 'incidents: events up to diskIncidentGapMinutes apart are one, a longer gap starts a new one' {
        Get-Threshold 'hardware.diskIncidentGapMinutes' | Should Be 10
        $t = $script:FixedNow
        $ev = { param($Minutes) [pscustomobject]@{ Time = $t.AddMinutes($Minutes); Id = 51; Source = 'disk'; Target = 'disk 0' } }
        # 0, 5, 15 (10 after 5) -> one; 26 (11 after 15) -> second; given out of order
        $incidents = @(Group-DiskIncidents -Events @((& $ev 26), (& $ev 0), (& $ev 15), (& $ev 5)) -GapMinutes 10)
        $incidents.Count | Should Be 2
        $incidents[0].Count | Should Be 3
        $incidents[1].Count | Should Be 1
        @(Group-DiskIncidents -Events @() -GapMinutes 10).Count | Should Be 0
    }
    It 'SMART state of the disks the events name' {
        $smart = @([pscustomobject]@{ Target = 'disk 0'; Health = 'Healthy' }, [pscustomobject]@{ Target = 'disk 1'; Health = 'Unhealthy' })
        Get-DiskSmartState -Smart $smart -Targets @('disk 0') | Should Be 'Healthy'
        Get-DiskSmartState -Smart $smart -Targets @('disk 1') | Should Be 'Unhealthy'
        Get-DiskSmartState -Smart $smart -Targets @('C:') | Should Be 'Unhealthy'      # no disk number: any disk counts
        Get-DiskSmartState -Smart @([pscustomobject]@{ Target = 'disk 0'; Health = 'Unknown' }) -Targets @('disk 0') | Should Be 'Unknown'
        Get-DiskSmartState -Smart $null -Targets @('disk 0') | Should Be 'Unknown'
    }
    It 'both disk error texts exist in both languages' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($key in 'hw.smart.Healthy', 'hw.smart.Unhealthy', 'hw.smart.Unknown') { $script:Strings.ContainsKey($key) | Should Be $true }
                $card = Get-Hw (New-SmartFacts (New-PagingBurst) $healthy) 'hw-2-disk'
                Get-ResultText $card 'title' | Should Match '219'
            }
            finally { Set-Language -Code 'en' }
        }
    }
}

Describe 'Hardware: disk log versus the disk itself (hezerlight 11.11: 111 x disk 51 + 1 x 153, both SSDs healthy)' {
    function New-Ev { param([int]$Id, [double]$DaysAgo, [string]$Source = 'disk', [string]$Target = 'disk 2', [int]$Seconds = 0)
        [pscustomobject]@{ Time = $script:FixedNow.AddDays(-$DaysAgo).AddSeconds($Seconds); Id = $Id; Source = $Source; Target = $Target } }
    function New-Facts { param([object[]]$Events, $Smart)
        $facts = New-HardwareFacts -DiskEvents $Events
        $facts | Add-Member -NotePropertyName DiskSmart -NotePropertyValue $Smart -Force
        $facts }
    $twoHealthy = @(
        [pscustomobject]@{ Target = 'disk 0'; Health = 'Healthy'; ReadErrors = 0; WriteErrors = 0 }
        [pscustomobject]@{ Target = 'disk 1'; Health = 'Healthy'; ReadErrors = 0; WriteErrors = 0 }
    )
    # 111 paging errors on a phantom "disk 2" over three days, one retried request
    $reported = @(@(0..110 | ForEach-Object { New-Ev 51 (1 + ($_ % 3)) -Seconds $_ }) + @(New-Ev 153 2 -Target 'disk 0'))

    It 'the reported case: healthy disks, no read / write errors = Info, never Critical' {
        $card = Get-Hw (New-Facts $reported $twoHealthy) 'hw-2-disk'
        $card.Severity | Should Be 'Info'
        $card.TextArgs.paging | Should Be 111
        $card.TextArgs.retried | Should Be 1
        $card.TextArgs.rwErrors | Should Be 0
        Get-ResultText $card 'details' | Should Match 'uncorrected read / write errors: 0'
    }
    It 'a disk number the events name that is not here is explained, and never makes it Critical' {
        $card = Get-Hw (New-Facts $reported $twoHealthy) 'hw-2-disk'
        Get-ResultText $card 'details' | Should Match "disk 2: not among this PC's disks"
        (Get-Hw (New-Facts @(New-Ev 51 1) $twoHealthy) 'hw-2-disk').Severity | Should Be 'Info'
        Get-ResultText (Get-Hw (New-Facts @(New-Ev 51 1 -Target 'disk 0') $twoHealthy) 'hw-2-disk') 'details' | Should Not Match 'not among'
    }
    It 'the same log while the disk state is unknown = Warning, not Critical' {
        (Get-Hw (New-Facts $reported $null) 'hw-2-disk').Severity | Should Be 'Warning'
    }
    It 'one bad block (7) or file system damage (Ntfs 55 / 98) on healthy disks = Warning; repeated = Critical' {
        (Get-Hw (New-Facts @(New-Ev 7 2 -Target 'disk 0') $twoHealthy) 'hw-2-disk').Severity | Should Be 'Warning'
        (Get-Hw (New-Facts @(New-Ev 55 1 'ntfs' 'C:') $twoHealthy) 'hw-2-disk').Severity | Should Be 'Warning'
        (Get-Hw (New-Facts @(New-Ev 98 1 'ntfs' 'C:') $twoHealthy) 'hw-2-disk').Severity | Should Be 'Warning'
        (Get-Hw (New-Facts @((New-Ev 7 2 -Target 'disk 0'), (New-Ev 98 1 'ntfs' 'C:')) $twoHealthy) 'hw-2-disk').Severity | Should Be 'Critical'
    }
    It 'mixed: the paging noise plus one recent bad block = Warning; plus a second one = Critical' {
        (Get-Hw (New-Facts ($reported + @(New-Ev 7 1 -Target 'disk 0')) $twoHealthy) 'hw-2-disk').Severity | Should Be 'Warning'
        (Get-Hw (New-Facts ($reported + @((New-Ev 7 1 -Target 'disk 0'), (New-Ev 7 4 -Target 'disk 0'))) $twoHealthy) 'hw-2-disk').Severity | Should Be 'Critical'
    }
    It 'a controller error (11) alone is a Warning on healthy disks; Critical only when the disk reports a problem' {
        $card = Get-Hw (New-Facts @(New-Ev 11 1 -Target 'disk 0') $twoHealthy) 'hw-2-disk'
        $card.Severity | Should Be 'Warning'
        Get-ResultText $card 'details' | Should Match 'cable or the power supply'
        # twelve separate incidents of controller errors only: still not Critical on healthy disks
        (Get-Hw (New-Facts @(1..12 | ForEach-Object { New-Ev 11 (2 + $_) -Target 'disk 0' }) $twoHealthy) 'hw-2-disk').Severity | Should Be 'Warning'
        $failing = @([pscustomobject]@{ Target = 'disk 0'; Health = 'Unhealthy'; ReadErrors = 0; WriteErrors = 0 })
        (Get-Hw (New-Facts @(New-Ev 11 1 -Target 'disk 0') $failing) 'hw-2-disk').Severity | Should Be 'Critical'
    }
    It 'SMART "Healthy" but uncorrected read / write errors = the disk reports a problem = Critical' {
        $errors = @([pscustomobject]@{ Target = 'disk 0'; Health = 'Healthy'; ReadErrors = 3; WriteErrors = 0 })
        $card = Get-Hw (New-Facts @(New-Ev 51 1 -Target 'disk 0') $errors) 'hw-2-disk'
        $card.Severity | Should Be 'Critical'
        $card.TextArgs.rwErrors | Should Be 3
    }
    It 'read / write errors not readable (no Administrator): judged by the health alone, and the card says so' {
        Mock Test-ScanHadRights { $false }      # the case under test, also when the tests run as Administrator
        $noCounter = @([pscustomobject]@{ Target = 'disk 0'; Health = 'Healthy'; ReadErrors = $null; WriteErrors = $null })
        $card = Get-Hw (New-Facts @(New-Ev 51 1 -Target 'disk 0') $noCounter) 'hw-2-disk'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'details' | Should Match 'not readable'
    }
    It 'the disk report: state, errors and phantom disks' {
        $r = Get-DiskSmartReport -Smart $twoHealthy -Targets @('disk 2', 'C:')
        $r.State | Should Be 'Healthy'
        $r.Errors | Should Be 0
        @($r.Phantom) -join ',' | Should Be 'disk 2'
        (Get-DiskSmartReport -Smart $null -Targets @('disk 2')).State | Should Be 'Unknown'
        @((Get-DiskSmartReport -Smart $null -Targets @('disk 2')).Phantom).Count | Should Be 0      # nothing known: nothing called phantom
    }
    It 'the new texts exist in both languages' {
        Set-Language -Code 'uk'
        try {
            $card = Get-Hw (New-Facts $reported $twoHealthy) 'hw-2-disk'
            Get-ResultText $card 'title' | Should Match '^Записи про диск у журналі'
            Get-ResultText $card 'details' | Should Match 'disk 2: такого диска немає серед дисків цього ПК'
            Get-ResultText (Get-Hw (New-Facts @(New-Ev 51 1 -Target 'disk 0') @([pscustomobject]@{ Target = 'disk 0'; Health = 'Healthy'; ReadErrors = $null; WriteErrors = $null })) 'hw-2-disk') 'details' | Should Match 'не прочитано'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Hardware: memory test result' {
    It 'no result = Info, and "Schedule memory test" is offered' {
        $card = Get-Hw (New-HardwareFacts) 'hw-3-memory'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'hwMemNone'
        @(Get-OfferedFixes -Result $card | ForEach-Object Id) -contains 'memoryTest' | Should Be $true
    }
    It 'last test without errors = OK, with the date (the test is still offered)' {
        $card = Get-Hw (New-HardwareFacts -MemoryTest ([pscustomobject]@{ Time = $script:FixedNow.AddDays(-10); Id = 1201; Errors = $false })) 'hw-3-memory'
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'summary' | Should Match '2026-10-18.*10 days ago'
        @(Get-OfferedFixes -Result $card | ForEach-Object Id) -contains 'memoryTest' | Should Be $true
    }
    It 'last test found errors = Critical' {
        (Get-Hw (New-HardwareFacts -MemoryTest ([pscustomobject]@{ Time = $script:FixedNow.AddDays(-3); Id = 1202; Errors = $true })) 'hw-3-memory').Severity | Should Be 'Critical'
    }
    It 'WHEA memory errors after the last test = Warning (test advised); before it = OK' {
        $test = [pscustomobject]@{ Time = $script:FixedNow.AddDays(-10); Id = 1201; Errors = $false }
        $card = Get-Hw (New-HardwareFacts -MemoryTest $test -Whea @((New-HwEvent 47 2), (New-HwEvent 47 5))) 'hw-3-memory'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'hwMemAdvised'
        (Get-Hw (New-HardwareFacts -MemoryTest $test -Whea @((New-HwEvent 47 15))) 'hw-3-memory').Severity | Should Be 'OK'
        (Get-Hw (New-HardwareFacts -Whea @((New-HwEvent 47 15))) 'hw-3-memory').TextKey | Should Be 'hwMemAdvised'
    }
    It 'ONE corrected memory error (WHEA 47) = Info, and the card still suggests the memory test (both languages)' {
        $card = Get-Hw (New-HardwareFacts -Whea @((New-HwEvent 47 2))) 'hw-3-memory'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'hwMemAdvised'
        Get-ResultText $card 'title' | Should Match 'test the memory'
        Get-ResultText $card 'next' | Should Match 'Memory'
        @(Get-OfferedFixes -Result $card | ForEach-Object Id) -contains 'memoryTest' | Should Be $true
        Get-HealthScore -Results @($card) | Should Be 100
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'title' | Should Match 'перевірте пам' } finally { Set-Language -Code 'en' }
    }
    It 'real problem: two or more corrected memory errors stay a Warning' {
        $card = Get-Hw (New-HardwareFacts -Whea @((New-HwEvent 47 2), (New-HwEvent 47 6))) 'hw-3-memory'
        $card.Severity | Should Be 'Warning'
        $card.TextArgs.whea | Should Be 2
    }
    It 'real problem: a recent failed memory test is still Critical, also with one WHEA 47' {
        $test = [pscustomobject]@{ Time = $script:FixedNow.AddDays(-5); Id = 1202; Errors = $true }
        (Get-Hw (New-HardwareFacts -MemoryTest $test -Whea @((New-HwEvent 47 2))) 'hw-3-memory').Severity | Should Be 'Critical'
    }
}

Describe 'Hardware: overheating / thermal throttling (no temperatures)' {
    It 'start-up reports only (15 x 71 s, like the dev PC) with an idle CPU = OK' {
        $card = Get-Hw (New-HardwareFacts -ThrottleSeconds @(1..15 | ForEach-Object { 71 }) -Clock (New-HwClock -MHz 800 -Load 5)) 'hw-4-throttle'
        $card.Severity | Should Be 'OK'
        $card.TextArgs.reports | Should Be 15
    }
    It 'awake reports of 10 minutes or longer = only Info (the event says nothing about load), with the hours' {
        $card = Get-Hw (New-HardwareFacts -ThrottleSeconds @(71, 600, 7200)) 'hw-4-throttle'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'hwThrottleEvents'
        $card.TextArgs.long | Should Be 2
        $card.TextArgs.hours | Should Be 2.2
        $card.TextArgs.longest | Should Be 2
    }
    $clockCases = @(
        @{ Name = 'under load below 80 % of base on mains power, once = Info'; Clock = (New-HwClock -MHz 1000 -Load 90);               Severity = 'Info';    Key = 'hwThrottleNowOnce' }
        @{ Name = 'the same on battery = Info (power plan)';               Clock = (New-HwClock -MHz 1000 -Load 90 -OnBattery $true); Severity = 'Info';    Key = 'hwThrottleBattery' }
        @{ Name = 'a low clock at low load = OK (idle CPUs slow down)';    Clock = (New-HwClock -MHz 800 -Load 20);                   Severity = 'OK';      Key = 'hwThrottleOK' }
        @{ Name = 'turbo under load = OK';                                 Clock = (New-HwClock -MHz 3900 -Load 95);                  Severity = 'OK';      Key = 'hwThrottleOK' }
        @{ Name = 'exactly 80 % of base under load = OK';                  Clock = (New-HwClock -MHz 1920 -Load 60);                  Severity = 'OK';      Key = 'hwThrottleOK' }
    )
    foreach ($c in $clockCases) {
        It $c.Name {
            $card = Get-Hw (New-HardwareFacts -Clock $c.Clock) 'hw-4-throttle'
            $card.Severity | Should Be $c.Severity
            $card.TextKey | Should Be $c.Key
        }
    }
    It 'the clock could not be measured: the event log is shown (Info), and the card says so' {
        $card = Get-Hw (New-HardwareFacts -ThrottleSeconds @(900) -Clock $null -Errors @{ clock = 'WMI error' }) 'hw-4-throttle'
        $card.TextKey | Should Be 'hwThrottleEvents'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'details' | Should Match 'could not be measured'
    }
    It 'both parts failed = grey "could not check" card' {
        (Get-Hw (New-HardwareFacts -Clock $null -Errors @{ clock = 'x'; throttle = 'y' }) 'hw-4-error').Severity | Should Be 'Unknown'
    }
    It 'never shows or reads a temperature' {
        foreach ($key in 'hwThrottleOK', 'hwThrottleEvents', 'hwThrottleHeld', 'hwThrottleNow', 'hwThrottleNowOnce', 'hwThrottleBattery') {
            Get-Text -Key "result.$key.details" | Should Not Match '°C|\{temp'
        }
        Get-Content (Join-Path $script:RepoRoot 'src\checks\Hardware.Collect.ps1') -Raw | Should Not Match 'ThermalZone|Temperature\b'
    }
    It 'collector: one report per start-up = the longest of the per-processor events written together' {
        $value = { param($s) [pscustomobject]@{ Value = $s } }
        Mock Read-SystemEvents {
            $t1 = Get-Date '2026-10-30 05:02:19'; $t2 = Get-Date '2026-10-23 22:17:17'
            @(0..7 | ForEach-Object { [pscustomobject]@{ TimeCreated = $t1; Properties = @((& $value 0), (& $value $_), (& $value 71)) } }) +
            @(0..7 | ForEach-Object { [pscustomobject]@{ TimeCreated = $t2; Properties = @((& $value 0), (& $value $_), (& $value (477793 - $_))) } })
        }
        $reports = @(Get-ThrottleReports -Since (Get-Date '2026-10-01') | Sort-Object Time)
        $reports.Count | Should Be 2
        $reports[0].Seconds | Should Be 477793
        $reports[1].Seconds | Should Be 71
    }
}

Describe 'Hardware: BIOS / UEFI age (3 years: Warning on a Work PC, Info on a Home PC)' {
    AfterEach { $script:Profile = 'work' }
    It '1 year = OK' { (Get-Hw (New-HardwareFacts -BiosYears 1) 'hw-5-bios').Severity | Should Be 'OK' }
    It '4 years on a Work PC = Warning, with the date and version' {
        $card = Get-Hw (New-HardwareFacts -BiosYears 4) 'hw-5-bios'
        $card.Severity | Should Be 'Warning'
        Get-ResultText $card 'summary' | Should Match '2022-10-28 · Contoso 1.23'
    }
    It '4 years on a Home PC = Info' {
        $script:Profile = 'home'
        (Get-Hw (New-HardwareFacts -BiosYears 4) 'hw-5-bios').Severity | Should Be 'Info'
    }
    It 'no release date = Info' { (Get-Hw (New-HardwareFacts -BiosYears $null) 'hw-5-bios').TextKey | Should Be 'hwBiosUnknown' }
    It 'a placeholder date from 1980 (virtual machines) = unknown (Info), not "46.8 years old"' {
        $facts = New-HardwareFacts
        $facts.Bios.ReleaseDate = Get-Date '1980-01-01'
        $card = Get-Hw $facts 'hw-5-bios'
        $card.TextKey | Should Be 'hwBiosUnknown'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'title' | Should Not Match 'years'
        $facts.Bios.ReleaseDate = Get-Date '1994-12-31'
        (Get-Hw $facts 'hw-5-bios').TextKey | Should Be 'hwBiosUnknown'
    }
    It 'real problem: a really old BIOS (1995 and later) is still old = Warning on a Work PC' {
        $facts = New-HardwareFacts
        $facts.Bios.ReleaseDate = Get-Date '1995-01-01'
        $card = Get-Hw $facts 'hw-5-bios'
        $card.TextKey | Should Be 'hwBiosOld'
        $card.Severity | Should Be 'Warning'
        $facts.Bios.ReleaseDate = Get-Date '2015-06-01'
        (Get-Hw $facts 'hw-5-bios').Severity | Should Be 'Warning'
    }
    It 'the hardware check is re-rated on a profile switch' {
        (@($script:CheckRegistry | Where-Object Id -eq 'hardware')[0]).ProfileAware | Should Be $true
    }
}

Describe 'Hardware: display and USB devices' {
    It 'Microsoft Basic Display Adapter (no graphics driver) = Warning, Device Manager offered' {
        $card = Get-Hw (New-HardwareFacts -Adapters @((New-HwDevice 'Microsoft Basic Display Adapter' -Basic $true))) 'hw-6-display'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'hwDisplayBasic'
        @(Get-OfferedFixes -Result $card | ForEach-Object Id) -join ',' | Should Be 'openDeviceManager'
    }
    It 'a monitor with a Device Manager error = Warning, named with its code' {
        $card = Get-Hw (New-HardwareFacts -Monitors @((New-HwDevice 'Dell P2419H' -Code 10))) 'hw-6-display'
        $card.TextKey | Should Be 'hwDisplayError'
        Get-ResultText $card 'summary' | Should Be 'Dell P2419H (code 10)'
    }
    It 'a disabled adapter (code 22) is not an error; drivers present = OK' {
        (Get-Hw (New-HardwareFacts -Adapters @((New-HwDevice 'NVIDIA'), (New-HwDevice 'Intel' -Code 22))) 'hw-6-display').Severity | Should Be 'OK'
    }
    It 'no adapter at all = Info (servers, virtual machines)' { (Get-Hw (New-HardwareFacts -Adapters @()) 'hw-6-display').Severity | Should Be 'Info' }
    It 'USB device not recognised = Warning with name and code; none = OK' {
        $card = Get-Hw (New-HardwareFacts -Usb @((New-HwDevice 'Unknown USB Device (Device Descriptor Request Failed)' -Code 43))) 'hw-7-usb'
        $card.Severity | Should Be 'Warning'
        $card.TextArgs.list | Should Match 'Request Failed\) \(code 43\)'
        (Get-Hw (New-HardwareFacts) 'hw-7-usb').Severity | Should Be 'OK'
    }
}

Describe 'Hardware: throttling - sleep is not throttling, only a measurement under load is a Warning (hezerlight 11.11)' {
    $t = $script:FixedNow.AddDays(-2)
    function New-Report { param([datetime]$Time, [double]$Seconds) [pscustomobject]@{ Time = $Time; Seconds = $Seconds } }
    function New-Facts { param([object[]]$Reports, [object[]]$Wakes, $Clock = (New-HwClock -MHz 1891 -Base 2400 -Load 6), [hashtable]$Errors = @{})
        $facts = New-HardwareFacts -Clock $Clock -Errors $Errors -Wakes $Wakes
        $facts.Throttle = @($Reports)
        $facts }

    It 'the reported case: "144 h" written 2 min after a wake counts 2 min; 6 % load = OK, power saving explained' {
        $reports = @((New-Report $t 518400), (New-Report $t.AddDays(-4) 280800))       # 144 h + 78 h = 222 h raw
        $wakes = @($t.AddMinutes(-2), $t.AddDays(-4).AddMinutes(-1))
        $card = Get-Hw (New-Facts $reports $wakes) 'hw-4-throttle'
        $card.Severity | Should Be 'OK'
        $card.TextKey | Should Be 'hwThrottleOK'
        Get-ResultText $card 'details' | Should Match 'almost idle \(6 % load\), so its lower clock \(1891 of 2400 MHz\) is power saving'
    }
    It 'the same log with an older wake: long awake limit = Info, never Warning' {
        $card = Get-Hw (New-Facts @(New-Report $t 518400) @($t.AddHours(-3))) 'hw-4-throttle'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'hwThrottleEvents'
        $card.TextArgs.hours | Should Be 3
        Get-ResultText $card 'next' | Should Match 'scan again while it runs'
    }
    It 'a limit under load on mains power: once = Info; confirmed by long limits in the log = Warning' {
        $card = Get-Hw (New-Facts @() @($t) (New-HwClock -MHz 1000 -Base 2400 -Load 90)) 'hw-4-throttle'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'hwThrottleNowOnce'
        $card = Get-Hw (New-Facts @(New-Report $t 518400) @($t.AddHours(-3)) (New-HwClock -MHz 1000 -Base 2400 -Load 90)) 'hw-4-throttle'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'hwThrottleNow'
    }
    It 'the same on battery = Info (the power plan does it on purpose)' {
        (Get-Hw (New-Facts @() @($t) (New-HwClock -MHz 1000 -Base 2400 -Load 90 -OnBattery $true)) 'hw-4-throttle').Severity | Should Be 'Info'
    }
    It 'start / wake times not readable: the reports cannot be told from sleep and are not counted' {
        $card = Get-Hw (New-Facts @(New-Report $t 518400) @() -Errors @{ wakes = 'x' }) 'hw-4-throttle'
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'details' | Should Match 'could not be told apart from sleep'
    }
    It 'awake seconds: cut at the last start / wake; a wake written just after the report counts 0' {
        Get-AwakeThrottleSeconds -Report (New-Report $t 518400) -Wakes @($t.AddMinutes(-10), $t.AddDays(-9)) | Should Be 600
        Get-AwakeThrottleSeconds -Report (New-Report $t 300) -Wakes @($t.AddHours(-1)) | Should Be 300
        Get-AwakeThrottleSeconds -Report (New-Report $t 518400) -Wakes @($t.AddSeconds(40)) | Should Be 0
        Get-AwakeThrottleSeconds -Report (New-Report $t 518400) -Wakes @() | Should Be $null
    }
    It 'collector: starts (Kernel-General 12) and wakes (Power-Troubleshooter 1), times only, sorted' {
        Mock Read-SystemEvents {
            if ($Filter.ProviderName -eq 'Microsoft-Windows-Kernel-General') { @([pscustomobject]@{ TimeCreated = (Get-Date '2026-11-05 08:00') }) }
            else { @([pscustomobject]@{ TimeCreated = (Get-Date '2026-11-06 09:00') }, [pscustomobject]@{ TimeCreated = (Get-Date '2026-11-04 07:00') }) }
        }
        $times = @(Get-WakeTimes -Since (Get-Date '2026-10-10'))
        ($times | ForEach-Object { $_.ToString('MM-dd HH:mm') }) -join ',' | Should Be '11-04 07:00,11-05 08:00,11-06 09:00'
    }
    It 'the texts exist in both languages' {
        Set-Language -Code 'uk'
        try {
            $card = Get-Hw (New-Facts @(New-Report $t 518400) @($t.AddMinutes(-2))) 'hw-4-throttle'
            Get-ResultText $card 'details' | Should Match 'майже не навантажений \(6 %\)'
            Get-ResultText (Get-Hw (New-Facts @(New-Report $t 518400) @($t.AddHours(-3))) 'hw-4-throttle') 'title' | Should Match '^Прошивка обмежувала процесор, поки ПК працював$'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Hardware: throttling - a limit that never changed is a firmware / power setting, not heat (dev PC 11.2026)' {
    function New-Report { param([datetime]$Time, [double]$Seconds, $Changes) [pscustomobject]@{ Time = $Time; Seconds = $Seconds; Changes = $Changes } }
    function New-Facts { param([object[]]$Reports, [object[]]$Wakes, $Clock = (New-HwClock -MHz 1891 -Base 2400 -Load 6))
        $facts = New-HardwareFacts -Clock $Clock -Wakes $Wakes
        $facts.Throttle = @($Reports)
        $facts }
    # the dev PC, one session (11-12 .. 11-20): a start-up report (71 s, the limit changed once), then a report a day
    # while the limit stayed - awake all the time between them, and not one change
    $start = $script:FixedNow.AddDays(-8)
    $wake1 = $start.AddDays(2); $wake2 = $start.AddDays(5.5); $wake3 = $start.AddDays(8).AddHours(-10)
    $devReports = @(
        (New-Report $start 71 1)
        (New-Report $wake1.AddMinutes(9) 187867 0)          # 9 min after a wake: 536 s awake, short
        (New-Report $wake1.AddDays(1).AddMinutes(9) 86399 0)
        (New-Report $wake2.AddHours(14) 267699 0)
        (New-Report $wake2.AddHours(38) 86399 0)
        (New-Report $wake3.AddHours(2.8) 110551 0)
    )
    $devWakes = @($start.AddMinutes(-1), $wake1, $wake2, $wake3)

    It 'the dev PC''s log: Info hwThrottleHeld with the held hours, never hwThrottleEvents' {
        $card = Get-Hw (New-Facts $devReports $devWakes) 'hw-4-throttle'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'hwThrottleHeld'
        $card.TextArgs.held | Should Be 4
        $card.TextArgs.long | Should Be 0
        $card.TextArgs.heldLast | Should Be (Format-HardwareTime $wake3.AddHours(2.8))
        Get-ResultText $card 'details' | Should Match 'did not change once'
        Get-ResultText $card 'whyLine' | Should Match 'not heat'
    }
    It 'with a limit under load on mains power it stays Info (hwThrottleNowOnce) and names the held limit' {
        $card = Get-Hw (New-Facts $devReports $devWakes (New-HwClock -MHz 1000 -Base 2400 -Load 90)) 'hw-4-throttle'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'hwThrottleNowOnce'
        Get-ResultText $card 'details' | Should Match 'fixed limit for about [\d.]+ h'
        # without held reports the note is not there
        Get-ResultText (Get-Hw (New-Facts @() $devWakes (New-HwClock -MHz 1000 -Base 2400 -Load 90)) 'hw-4-throttle') 'details' | Should Not Match 'fixed limit'
    }
    It 'a long limit that came and went still confirms a measurement (Warning) and wins over a held one' {
        $t = $script:FixedNow.AddDays(-1)
        $reports = @($devReports) + @(New-Report $t 7200 14)
        $card = Get-Hw (New-Facts $reports $devWakes) 'hw-4-throttle'
        $card.TextKey | Should Be 'hwThrottleEvents'
        $card.TextArgs.long | Should Be 1
        $card.TextArgs.hours | Should Be 2
        $card = Get-Hw (New-Facts $reports $devWakes (New-HwClock -MHz 1000 -Base 2400 -Load 90)) 'hw-4-throttle'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'hwThrottleNow'
    }
    It 'a report without the change counts (older Windows) is counted as before' {
        $t = $script:FixedNow.AddDays(-1)
        $card = Get-Hw (New-Facts @(New-Report $t 7200 $null) @($t.AddHours(-3))) 'hw-4-throttle'
        $card.TextKey | Should Be 'hwThrottleEvents'
        (Get-Hw (New-Facts @(New-Report $t 7200 $null) @($t.AddHours(-3)) (New-HwClock -MHz 1000 -Base 2400 -Load 90)) 'hw-4-throttle').Severity | Should Be 'Warning'
    }
    It 'short held reports (start-up, or just after a wake) still = OK' {
        $card = Get-Hw (New-Facts @($devReports[0], $devReports[1]) $devWakes) 'hw-4-throttle'
        $card.TextKey | Should Be 'hwThrottleOK'
    }
    It 'collector: the changes are the most of any processor (PpcChanges + TpcChanges + PccChanges); missing fields = not known' {
        function New-Ev { param([datetime]$Time, [int]$Cpu, [object[]]$Values)
            [pscustomobject]@{ TimeCreated = $Time; Properties = @($Values | ForEach-Object { [pscustomobject]@{ Value = $_ } }) } }
        $a = Get-Date '2026-11-19 08:06:35'; $b = Get-Date '2026-11-27 05:13:17'; $c = Get-Date '2026-11-25 10:00:00'
        Mock Read-SystemEvents {
            @(
                (New-Ev $a 0 @(0, 0, 86399, 0, 0, 0)), (New-Ev $a 1 @(0, 1, 86399, 0, 0, 0))
                (New-Ev $b 0 @(0, 0, 71, 1, 0, 0)), (New-Ev $b 1 @(0, 1, 71, 0, 2, 1))
                (New-Ev $c 0 @(0, 0, 900))
            )
        }
        $reports = @(Get-ThrottleReports -Since (Get-Date '2026-10-28'))
        $byTime = @{}; foreach ($r in $reports) { $byTime[$r.Time] = $r }
        $byTime[$a].Seconds | Should Be 86399
        $byTime[$a].Changes | Should Be 0
        $byTime[$b].Changes | Should Be 3
        $byTime[$c].Seconds | Should Be 900
        $byTime[$c].Changes | Should Be $null
    }
    It 'the texts exist in both languages' {
        Set-Language -Code 'uk'
        try {
            $card = Get-Hw (New-Facts $devReports $devWakes) 'hw-4-throttle'
            Get-ResultText $card 'title' | Should Match '^Прошивка тримала процесор на сталому обмеженні$'
            Get-ResultText $card 'details' | Should Match 'не змінилося жодного разу'
            Get-ResultText (Get-Hw (New-Facts $devReports $devWakes (New-HwClock -MHz 1000 -Base 2400 -Load 90)) 'hw-4-throttle') 'details' | Should Match 'сталому обмеженні близько [\d,.]+ год'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Hardware: read-only, privacy and "Fix all safe issues"' {
    It 'nothing on a hardware card can run in "Fix all safe issues"' {
        $keys = @('hwWhea', 'hwWheaStream', 'hwWheaBurst', 'hwWheaCorrected', 'hwDiskErrors', 'hwMemNone', 'hwMemOK', 'hwMemErrors', 'hwMemErrorsOld', 'hwMemAdvised', 'hwThrottleEvents', 'hwThrottleHeld', 'hwThrottleNow', 'hwThrottleNowOnce',
            'hwThrottleBattery', 'hwBiosOld', 'hwDisplayBasic', 'hwDisplayError', 'hwUsbErrors')
        $offered = @($script:FixRegistry.Values | Where-Object { $f = $_; @($keys | Where-Object { $f.OfferedFor -contains $_ }).Count })
        @($offered | ForEach-Object Id | Sort-Object) -join ',' | Should Be 'memoryTest,openDeviceManager,openReliability'
        @($offered | Where-Object { Test-FixBatchSafe -Fix $_ }).Count | Should Be 0
    }
    It 'the plan for problem hardware cards has no safe fix' {
        $results = @(ConvertTo-HardwareResults -Facts (New-HardwareFacts -Whea @((New-HwEvent 47 1)) -DiskEvents @((New-HwEvent 7 1)) -BiosYears 6 `
                    -Adapters @((New-HwDevice 'Microsoft Basic Display Adapter' -Basic $true)) -Usb @((New-HwDevice 'Hub' -Code 43))))
        @((Get-FixPlan -Results $results).Safe).Count | Should Be 0
    }
    It 'memory test: needs your decision (restart), never in the batch, Windows asks before restarting' {
        $fix = $script:FixRegistry['memoryTest']
        $fix.Kind | Should Be 'Open'
        $fix.NeedsReboot | Should Be $true
        $fix.NeedsAdmin | Should Be $true
        $fix.Steps[0].File | Should Be 'mdsched.exe'
        Test-FixBatchSafe -Fix $fix | Should Be $false
        $script:BatchNeverFixes -contains 'memoryTest' | Should Be $true
        $script:BatchNeverCategories -contains 'hardware' | Should Be $true
        $AllowedExecutables -contains 'mdsched.exe' | Should Be $true
        Get-Text -Key 'fix.note.openRestart' | Should Match 'Nothing restarts before you choose'
    }
    It 'the collector never reads serial numbers or device IDs out of the worker' {
        $collector = Get-Content (Join-Path $script:RepoRoot 'src\checks\Hardware.Collect.ps1') -Raw
        $collector | Should Not Match 'SerialNumber|WmiMonitorID'
        $facts = New-HardwareFacts -Usb @((New-HwDevice 'Hub' -Code 43))
        foreach ($card in @(ConvertTo-HardwareResults -Facts $facts)) {
            (@($card.TextArgs.Values) -join ' ') | Should Not Match 'USB\\VID|PCI\\VEN|\{[0-9a-f-]{36}\}'
        }
    }
    It 'Read-SystemEvents: "no events found" = empty list, other errors are thrown' {
        Mock Get-WinEvent { throw (New-Object Management.Automation.ErrorRecord (New-Object Exception 'No events were found'), 'NoMatchingEventsFound,Microsoft.PowerShell.Commands.GetWinEventCommand', 'ObjectNotFound', $null) }
        @(Read-SystemEvents -Filter @{ Id = 17 }).Count | Should Be 0
        Mock Get-WinEvent { throw 'The event log service is not running' }
        { Read-SystemEvents -Filter @{ Id = 17 } } | Should Throw
    }
    It 'one part failing gives its own grey card, the others still run' {
        $results = @(ConvertTo-HardwareResults -Facts (New-HardwareFacts -Errors @{ bios = 'Access denied' }))
        (Get-Card $results 'hw-5-error').Severity | Should Be 'Unknown'
        (Get-Card $results 'hw-1-whea').Severity | Should Be 'OK'
        $results.Count | Should Be 7
    }
    It 'same period as the Stability check, read with its event reader' {
        $check = @($script:CheckRegistry | Where-Object Id -eq 'hardware')[0]
        (Get-BackgroundParameters -Background $check.Background).Days | Should Be 30
        $check.Background.Files[0] | Should Be $script:Paths.StabilityCollect
    }
}
