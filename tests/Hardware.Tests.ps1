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
        [object[]]$Usb = @(), [hashtable]$Errors = @{}
    )
    [pscustomobject]@{
        Days = 30; Now = $script:FixedNow
        Whea = $Whea; DiskEvents = $DiskEvents; MemoryTest = $MemoryTest
        Throttle = @($ThrottleSeconds | ForEach-Object { [pscustomobject]@{ Time = $script:FixedNow.AddDays(-2); Seconds = $_ } })
        Clock = $Clock
        Bios = [pscustomobject]@{ ReleaseDate = $(if ($null -ne $BiosYears) { $script:FixedNow.AddDays(-365.25 * $BiosYears) }); Version = '1.23'; Maker = 'Contoso' }
        Display = [pscustomobject]@{ Adapters = $Adapters; Monitors = $Monitors }
        Usb = $Usb; Errors = $Errors
    }
}

function Get-Hw { param($Facts, $Id) Get-Card (ConvertTo-HardwareResults -Facts $Facts) $Id }
function Get-AllText { param($Card) @('title', 'summary', 'details', 'why', 'steps' | ForEach-Object { Get-ResultText $Card $_ }) -join ' ' }

Describe 'Hardware: WHEA hardware errors (Critical: fatal or in the last 7 days; older corrected = Warning)' {
    $cases = @(
        @{ Name = 'none = OK';                                 Events = @();                                        Expected = 'OK' }
        @{ Name = 'corrected PCIe error 2 days ago = Critical'; Events = @((New-HwEvent 17 2));                     Expected = 'Critical' }
        @{ Name = 'corrected CPU error 6 days ago = Critical';  Events = @((New-HwEvent 19 6));                     Expected = 'Critical' }
        @{ Name = 'corrected errors 8+ days ago = Warning';    Events = @((New-HwEvent 17 8), (New-HwEvent 47 20)); Expected = 'Warning' }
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
        @{ Name = 'bad block (7) 3 days ago = Critical';         Events = @((New-HwEvent 7 3));                                   Expected = 'Critical' }
        @{ Name = 'bad block (7) 20 days ago = Warning';         Events = @((New-HwEvent 7 20));                                  Expected = 'Warning' }
        @{ Name = 'file system damaged (Ntfs 55) 1 day ago = Critical'; Events = @((New-HwEvent 55 1 'ntfs' 'C:'));               Expected = 'Critical' }
        @{ Name = '9 old retried requests = Warning';            Events = @(1..9 | ForEach-Object { New-HwEvent 153 (10 + $_) }); Expected = 'Warning' }
        @{ Name = '10 old retried requests = Critical (count)';  Events = @(1..10 | ForEach-Object { New-HwEvent 153 (10 + $_) }); Expected = 'Critical' }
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
        $card = Get-Hw (New-HardwareFacts -MemoryTest $test -Whea @((New-HwEvent 47 2))) 'hw-3-memory'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'hwMemAdvised'
        (Get-Hw (New-HardwareFacts -MemoryTest $test -Whea @((New-HwEvent 47 15))) 'hw-3-memory').Severity | Should Be 'OK'
        (Get-Hw (New-HardwareFacts -Whea @((New-HwEvent 47 15))) 'hw-3-memory').TextKey | Should Be 'hwMemAdvised'
    }
}

Describe 'Hardware: overheating / thermal throttling (no temperatures)' {
    It 'start-up reports only (15 x 71 s, like the dev PC) with an idle CPU = OK' {
        $card = Get-Hw (New-HardwareFacts -ThrottleSeconds @(1..15 | ForEach-Object { 71 }) -Clock (New-HwClock -MHz 800 -Load 5)) 'hw-4-throttle'
        $card.Severity | Should Be 'OK'
        $card.TextArgs.reports | Should Be 15
    }
    It 'a report of 10 minutes or longer = Warning, with the hours' {
        $card = Get-Hw (New-HardwareFacts -ThrottleSeconds @(71, 600, 7200)) 'hw-4-throttle'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'hwThrottleEvents'
        $card.TextArgs.long | Should Be 2
        $card.TextArgs.hours | Should Be 2.2
        $card.TextArgs.longest | Should Be 2
    }
    $clockCases = @(
        @{ Name = 'under load below 80 % of base on mains power = Warning'; Clock = (New-HwClock -MHz 1000 -Load 90);                  Severity = 'Warning'; Key = 'hwThrottleNow' }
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
    It 'the clock could not be measured: the event log still decides, and the card says so' {
        $card = Get-Hw (New-HardwareFacts -ThrottleSeconds @(900) -Clock $null -Errors @{ clock = 'WMI error' }) 'hw-4-throttle'
        $card.TextKey | Should Be 'hwThrottleEvents'
        Get-ResultText $card 'details' | Should Match 'could not be measured'
    }
    It 'both parts failed = grey "could not check" card' {
        (Get-Hw (New-HardwareFacts -Clock $null -Errors @{ clock = 'x'; throttle = 'y' }) 'hw-4-error').Severity | Should Be 'Unknown'
    }
    It 'never shows or reads a temperature' {
        foreach ($key in 'hwThrottleOK', 'hwThrottleEvents', 'hwThrottleNow', 'hwThrottleBattery') {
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

Describe 'Hardware: read-only, privacy and "Fix all safe issues"' {
    It 'nothing on a hardware card can run in "Fix all safe issues"' {
        $keys = @('hwWhea', 'hwDiskErrors', 'hwMemNone', 'hwMemOK', 'hwMemErrors', 'hwMemAdvised', 'hwThrottleEvents', 'hwThrottleNow',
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
