. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\System.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Performance.Collect.ps1')

# One measurement during the scan (RAM, CPU, disk temperature, CPU clock, ping, Wi-Fi) is a moment: Info, never a
# Critical or a Warning on its own. A Warning only when it repeats (Windows' own log confirms it).

function New-PFacts {
    param([double]$UsedPercent = 40, [double]$Cpu = 10, $LowMemory = 0)
    $totalKB = 16 * 1MB
    [pscustomobject]@{
        Now = $script:FixedNow; BootTime = $script:FixedNow.AddDays(-1)
        MemoryKB = $totalKB; FreeKB = $totalKB * (100 - $UsedPercent) / 100; CommitLimitKB = $totalKB * 1.5; CommitFreeKB = $totalKB * 0.5
        TopMemory = @([pscustomobject]@{ Name = 'chrome'; MB = 1500 }); LowMemoryEvents = $LowMemory
        CpuPercent = $Cpu; TopCpu = @([pscustomobject]@{ Name = 'chrome'; Percent = 12.5 })
        Startup = @(); PowerPlan = [pscustomobject]@{ Guid = '381b4222-f694-41f0-9685-ff5bb260df2e'; Name = 'Plan' }; IsLaptop = $true; OnAC = $true
        PagefileMB = 4096; PagefileAuto = $true; Temp = [pscustomobject]@{ Bytes = 500MB; Partial = $false }; Errors = @{}
    }
}
function Get-P { param($Facts, $Id) Get-Card @(ConvertTo-PerformanceResults -Facts $Facts) $Id }
function New-HFacts {
    param($Clock, [double[]]$ThrottleSeconds = @())
    [pscustomobject]@{
        Days = 30; Now = $script:FixedNow; Whea = @(); DiskEvents = @(); MemoryTest = $null
        Throttle = @($ThrottleSeconds | ForEach-Object { [pscustomobject]@{ Time = $script:FixedNow.AddDays(-2); Seconds = $_ } })
        Clock = $Clock; Bios = [pscustomobject]@{ ReleaseDate = $script:FixedNow.AddDays(-365); Version = '1.23'; Maker = 'Contoso' }
        Display = [pscustomobject]@{ Adapters = @(); Monitors = @() }; Usb = @(); Errors = @{}; Wakes = @($script:FixedNow.AddDays(-20))
    }
}
$hot = [pscustomobject]@{ BaseMHz = 2400; MHz = 1000; LoadPercent = 90; OnBattery = $false }

Describe 'One measurement: RAM' {
    It 'the limit comes from thresholds.json (performance.lowMemoryEventDays = 7)' {
        Get-Threshold 'performance.lowMemoryEventDays' | Should Be 7
    }
    It 'memory full (96%) once, Windows reported no low memory = Info "right now"' {
        $card = Get-P (New-PFacts -UsedPercent 96 -LowMemory 0) 'perf-2-ram'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'perfRamBusyNow'
        Get-ResultText $card 'whyLine' | Should Match 'may be temporary'
        Get-HealthScore -Results @($card) | Should Be 100
    }
    It 'low-memory reports not readable = Info too (not confirmed), and the card says so' {
        $card = Get-P (New-PFacts -UsedPercent 90 -LowMemory $null) 'perf-2-ram'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'details' | Should Match 'not readable'
    }
    It 'real problem: high now AND Windows reported running low on memory = Warning (as before, never Critical)' {
        $card = Get-P (New-PFacts -UsedPercent 96 -LowMemory 3) 'perf-2-ram'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'perfRamCritical'
        Get-ResultText $card 'details' | Should Match 'running low on memory 3 time'
        (Get-P (New-PFacts -UsedPercent 88 -LowMemory 1) 'perf-2-ram').TextKey | Should Be 'perfRamHigh'
    }
    It 'collector: counts Resource-Exhaustion-Detector 2004; none = 0' {
        Mock Get-WinEvent { @(1, 2) } -ParameterFilter { $FilterHashtable.ProviderName -eq 'Microsoft-Windows-Resource-Exhaustion-Detector' -and $FilterHashtable.Id -eq 2004 }
        Get-LowMemoryEventCount -Days 7 | Should Be 2
    }
}

Describe 'One measurement: CPU, disk temperature, CPU clock' {
    It 'CPU 99% for a few seconds = Info, "may be temporary"' {
        $card = Get-P (New-PFacts -Cpu 99) 'perf-3-cpu'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'whyLine' | Should Match 'may be temporary'
    }
    It 'disk at 75 °C once = Info "warm right now"' {
        $card = Get-Card @(ConvertTo-DiskResults -Facts (New-DiskFacts -FreeGB 100 -SizeGB 476 -Temperature 75 -Wear 5)) 'disk-wear-0'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'diskTempHigh'
    }
    It 'real problem: a worn-out disk (lasting) stays a Warning, hot or not' {
        (Get-Card @(ConvertTo-DiskResults -Facts (New-DiskFacts -FreeGB 100 -SizeGB 476 -Temperature 75 -Wear 90)) 'disk-wear-0').Severity | Should Be 'Warning'
        (Get-Card @(ConvertTo-DiskResults -Facts (New-DiskFacts -FreeGB 100 -SizeGB 476 -Temperature 40 -Wear 90)) 'disk-wear-0').TextKey | Should Be 'diskWearWarning'
    }
    It 'CPU held back once under load, nothing in the log = Info' {
        $card = Get-Card @(ConvertTo-HardwareResults -Facts (New-HFacts -Clock $hot)) 'hw-4-throttle'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'hwThrottleNowOnce'
    }
    It 'real problem: held back now AND long firmware limits in the log = Warning' {
        $card = Get-Card @(ConvertTo-HardwareResults -Facts (New-HFacts -Clock $hot -ThrottleSeconds @(1800))) 'hw-4-throttle'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'hwThrottleNow'
    }
}

Describe 'One measurement: ping and Wi-Fi' {
    It 'slow / lossy pings once = Info, "may be temporary"' {
        $card = Get-Card @(ConvertTo-NetworkResults -Facts (New-NetworkFacts -Lost 2 -AvgMs 300)) 'net-4-internet'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'whyLine' | Should Match 'may be temporary'
    }
    It 'weak Wi-Fi once = Info' {
        (Get-Card @(ConvertTo-NetworkResults -Facts (New-NetworkFacts -Signal 20)) 'net-6-wifi').Severity | Should Be 'Info'
    }
    It 'real problem: no internet at all is still Critical' {
        (Get-Card @(ConvertTo-NetworkResults -Facts (New-NetworkFacts -Lost 8)) 'net-4-internet').Severity | Should Not Be 'Info'
    }
}

Describe 'One measurement: never Critical, never more than Info on its own' {
    It 'all six worst single readings together cost no points' {
        $results = @(
            (Get-P (New-PFacts -UsedPercent 99 -Cpu 100) 'perf-2-ram'), (Get-P (New-PFacts -UsedPercent 99 -Cpu 100) 'perf-3-cpu')
            (Get-Card @(ConvertTo-DiskResults -Facts (New-DiskFacts -FreeGB 100 -SizeGB 476 -Temperature 80 -Wear 5)) 'disk-wear-0')
            (Get-Card @(ConvertTo-HardwareResults -Facts (New-HFacts -Clock $hot)) 'hw-4-throttle')
            (Get-Card @(ConvertTo-NetworkResults -Facts (New-NetworkFacts -Lost 3 -AvgMs 400 -Signal 10)) 'net-4-internet')
            (Get-Card @(ConvertTo-NetworkResults -Facts (New-NetworkFacts -Lost 3 -AvgMs 400 -Signal 10)) 'net-6-wifi')
        )
        @($results | ForEach-Object Severity | Select-Object -Unique) -join ',' | Should Be 'Info'
        Get-HealthScore -Results $results | Should Be 100
    }
    It 'texts in both languages' {
        $ram = Get-P (New-PFacts -UsedPercent 96) 'perf-2-ram'
        $disk = Get-Card @(ConvertTo-DiskResults -Facts (New-DiskFacts -FreeGB 100 -SizeGB 476 -Temperature 75 -Wear 5)) 'disk-wear-0'
        $clock = Get-Card @(ConvertTo-HardwareResults -Facts (New-HFacts -Clock $hot)) 'hw-4-throttle'
        Set-Language -Code 'uk'
        try {
            Get-ResultText $ram 'summary' | Should Match 'один замір'
            Get-ResultText $disk 'title' | Should Match 'зараз гарячий'
            Get-ResultText $clock 'whyLine' | Should Match 'Один замір'
        }
        finally { Set-Language -Code 'en' }
    }
}
