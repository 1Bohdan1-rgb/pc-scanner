. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Stability.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Hardware.Collect.ps1')

# hw-2 "Disk errors in the log": a USB stick / external disk is not this PC's own disk, and one log entry alone is
# not a confirmed fault. Real, confirmed errors of the PC's internal disk stay serious.

function New-DFacts {
    param([object[]]$Events, $Smart)
    [pscustomobject]@{
        Days = 30; Now = $script:FixedNow; Whea = @(); DiskEvents = $Events; DiskSmart = $Smart; MemoryTest = $null; Throttle = @()
        Clock = [pscustomobject]@{ BaseMHz = 2400; MHz = 2400; LoadPercent = 10; OnBattery = $false }
        Bios = [pscustomobject]@{ ReleaseDate = $script:FixedNow.AddDays(-365); Version = '1.23'; Maker = 'Contoso' }
        Display = [pscustomobject]@{ Adapters = @(); Monitors = @() }
        Usb = @(); Errors = @{}; Wakes = @($script:FixedNow.AddDays(-20))
    }
}
function New-DEv { param([int]$Id, [double]$DaysAgo, [string]$Target = 'disk 1', [string]$Source = 'disk')
    [pscustomobject]@{ Time = $script:FixedNow.AddDays(-$DaysAgo); Id = $Id; Source = $Source; Target = $Target } }
function Get-D { param($Facts) Get-Card @(ConvertTo-HardwareResults -Facts $Facts) 'hw-2-disk' }

# disk 0 = the internal system disk (C:), disk 1 = a USB stick (E:)
$internal = [pscustomobject]@{ Target = 'disk 0'; Drives = @('C:'); Health = 'Healthy'; ReadErrors = 0; WriteErrors = 0; External = $false }
$usb = [pscustomobject]@{ Target = 'disk 1'; Drives = @('E:'); Health = 'Healthy'; ReadErrors = 0; WriteErrors = 0; External = $true }
$usbFailing = [pscustomobject]@{ Target = 'disk 1'; Drives = @('E:'); Health = 'Unhealthy'; ReadErrors = 40; WriteErrors = 0; External = $true }

Describe 'hw-2: errors of a USB stick / external disk' {
    It 'the thresholds come from thresholds.json' {
        Get-Threshold 'hardware.diskSeriousRecentCount' | Should Be 2
        Get-Threshold 'hardware.externalDiskWarningIncidents' | Should Be 2
    }
    It 'one event from a USB stick (bad block when pulled out) = Info, never Critical' {
        $card = Get-D (New-DFacts @(New-DEv 7 1) @($internal, $usb))
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'hwDiskErrorsExternal'
        Get-HealthScore -Results @($card) | Should Be 100
    }
    It 'an NTFS event on the USB stick''s drive letter counts as the USB stick' {
        (Get-D (New-DFacts @(New-DEv 55 1 'E:' 'ntfs') @($internal, $usb))).TextKey | Should Be 'hwDiskErrorsExternal'
    }
    It 'repeated real errors on the USB stick = Warning at most, even when its own SMART is bad' {
        $events = @((New-DEv 7 1), (New-DEv 7 3), (New-DEv 55 5 'E:' 'ntfs'))
        (Get-D (New-DFacts $events @($internal, $usb))).Severity | Should Be 'Warning'
        (Get-D (New-DFacts $events @($internal, $usbFailing))).Severity | Should Be 'Warning'
    }
    It 'a failing USB stick''s SMART is not weighed for the PC''s own disk (an event on C: stays judged by disk 0)' {
        $card = Get-D (New-DFacts @(New-DEv 51 1 'disk 0') @($internal, $usbFailing))
        $card.Severity | Should Be 'Info'
        $card.TextArgs.smart | Should Be '@hw.smart.Healthy'
    }
    It 'USB events next to internal ones: only the internal ones decide, the card names the USB disk' {
        $card = Get-D (New-DFacts @((New-DEv 7 1), (New-DEv 7 3), (New-DEv 51 2 'disk 0')) @($internal, $usb))
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'details' | Should Match "disk 1: a USB / external disk"
    }
    It 'a disk that is no longer connected (removed USB disk) is treated like an external one' {
        (Get-D (New-DFacts @(New-DEv 7 1 'disk 3') @($internal))).Severity | Should Be 'Info'
    }
    It 'texts in both languages' {
        $card = Get-D (New-DFacts @(New-DEv 7 1) @($internal, $usb))
        Get-ResultText $card 'title' | Should Match 'USB / external disk'
        Set-Language -Code 'uk'
        try {
            Get-ResultText $card 'title' | Should Match 'USB / зовнішній диск'
            Get-Text -Key 'hw.diskExternalNote' -Arguments @{ disks = 'disk 1' } | Should Match 'не впливають'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'hw-2: one log entry alone is not a confirmed fault' {
    It 'one bad block on the internal disk, SMART healthy = Warning' {
        $card = Get-D (New-DFacts @(New-DEv 7 1 'disk 0') @($internal, $usb))
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'hwDiskErrorsMild'
    }
    It 'one bad block, SMART not readable = Warning (not confirmed either way)' {
        (Get-D (New-DFacts @(New-DEv 7 1 'disk 0') $null)).Severity | Should Be 'Warning'
    }
}

Describe 'hw-2: real, confirmed errors of the internal disk stay serious' {
    It 'the internal disk reports a problem (SMART) + one event = Critical' {
        $bad = [pscustomobject]@{ Target = 'disk 0'; Drives = @('C:'); Health = 'Unhealthy'; ReadErrors = 0; WriteErrors = 0; External = $false }
        (Get-D (New-DFacts @(New-DEv 153 1 'disk 0') @($bad, $usb))).Severity | Should Be 'Critical'
    }
    It 'uncorrected read errors on the internal disk + one event = Critical (the counter is unchanged)' {
        $errors = [pscustomobject]@{ Target = 'disk 0'; Drives = @('C:'); Health = 'Healthy'; ReadErrors = 5; WriteErrors = 0; External = $false }
        (Get-D (New-DFacts @(New-DEv 51 1 'disk 0') @($errors, $usb))).Severity | Should Be 'Critical'
    }
    It 'bad blocks / file system damage repeating on the internal disk this week = Critical' {
        $card = Get-D (New-DFacts @((New-DEv 7 4 'disk 0'), (New-DEv 55 1 'C:' 'ntfs')) @($internal, $usb))
        $card.Severity | Should Be 'Critical'
        $card.TextKey | Should Be 'hwDiskErrors'
    }
    It 'an old internal disk with ten bad-block incidents in the period = Critical' {
        (Get-D (New-DFacts @(1..10 | ForEach-Object { New-DEv 7 (10 + $_) 'disk 0' }) @($internal))).Severity | Should Be 'Critical'
    }
}

Describe 'Blue screen: a USB stick is never the system disk' {
    It 'a failing USB stick does not make the SMART verdict "bad"; the internal disk does' {
        $f = [pscustomobject]@{ DiskSmart = @($internal, $usbFailing) }
        Get-SmartVerdict -Facts $f | Should Be 'good'
        $bad = [pscustomobject]@{ Target = 'disk 0'; Health = 'Unhealthy'; ReadErrors = 0; WriteErrors = 0; External = $false }
        Get-SmartVerdict -Facts ([pscustomobject]@{ DiskSmart = @($bad, $usb) }) | Should Be 'bad'
    }
}

Describe 'Collector: USB / external disks are marked' {
    It 'BusType USB / SD = External, NVMe / SATA = not' {
        # the Storage cmdlets cannot be mocked by Pester 3 (their CDXML types): plain functions take precedence
        function Get-PhysicalDisk { @([pscustomobject]@{ DeviceId = '0'; HealthStatus = 'Healthy'; BusType = 'NVMe' }, [pscustomobject]@{ DeviceId = '1'; HealthStatus = 'Healthy'; BusType = 'USB' }, [pscustomobject]@{ DeviceId = '2'; HealthStatus = 'Healthy'; BusType = 'SD' }) }
        function Get-StorageReliabilityCounter { $null }
        function Get-Partition { @() }
        $disks = @(Get-DiskSmartFacts)
        @($disks | ForEach-Object { "$($_.Target)=$($_.External)" }) -join ',' | Should Be 'disk 0=False,disk 1=True,disk 2=True'
    }
}
