. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Drivers.Collect.ps1')

# Drivers: no false Critical for devices that are simply not connected or virtual, and a limited share of the score.
# A real broken display / storage / network device still is Critical.

function New-Dev { param([string]$Name, [string]$Class, [int]$Code = 43, [string]$Id = "PCI\VEN_TEST&DEV_$Name", $Present = $true)
    [pscustomobject]@{ Name = $Name; Class = $Class; Code = $Code; DeviceId = $Id; Present = $Present } }
function Get-DrvResults { param([object[]]$Devices) @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = $Devices })) }
function Get-DevCard { param([object[]]$Results, [string]$Name) @($Results | Where-Object { $_.TextArgs.name -eq $Name })[0] }

Describe 'Drivers: a device that is not connected right now is not a fault' {
    It 'code 45 (USB / Bluetooth / dock device not connected) = no card, all OK' {
        $results = Get-DrvResults @((New-Dev 'Dock Ethernet' 'Net' 45), (New-Dev 'USB stick' 'DiskDrive' 45), (New-Dev 'Headset' 'Bluetooth' 45))
        @($results).Count | Should Be 1
        $results[0].TextKey | Should Be 'drvAllOK'
        $results[0].Severity | Should Be 'OK'
    }
    It 'Windows reports the device not present (any code) = no card' {
        $results = Get-DrvResults @((New-Dev 'Old monitor' 'Display' 43 -Present $false))
        @($results | Where-Object { $_.Severity -ne 'OK' }).Count | Should Be 0
    }
    It 'Present not reported ($null, older Windows) = judged as before' {
        (Get-DevCard (Get-DrvResults @((New-Dev 'GPU' 'Display' 43 -Present $null))) 'GPU').Severity | Should Be 'Critical'
    }
    It 'code 22 (turned off by the user) = information card (OK), never Critical' {
        $results = Get-DrvResults @((New-Dev 'Ethernet' 'Net' 22))
        (Get-Card $results 'drv-disabled').Severity | Should Be 'OK'
        @($results | Where-Object { $_.Severity -in 'Critical', 'Warning' }).Count | Should Be 0
    }
    It 'the collector keeps Present ($false / $true / not reported)' {
        Mock Get-CimInstance {
            [pscustomobject]@{ Name = 'A'; PNPClass = 'Net'; ConfigManagerErrorCode = 43; DeviceID = 'PCI\A'; Present = $false }
            [pscustomobject]@{ Name = 'B'; PNPClass = 'Net'; ConfigManagerErrorCode = 43; DeviceID = 'PCI\B'; Present = $true }
            [pscustomobject]@{ Name = 'C'; PNPClass = 'Net'; ConfigManagerErrorCode = 43; DeviceID = 'PCI\C' }
        }
        $devices = @((Get-DeviceFacts).Devices)
        $devices[0].Present | Should Be $false
        $devices[1].Present | Should Be $true
        $devices[2].Present | Should BeNullOrEmpty
    }
}

Describe 'Drivers: virtual / Bluetooth / pseudo network devices are not a critical network' {
    $cases = @(
        @{ Name = 'Bluetooth Device (Personal Area Network)'; Id = 'BTH\MS_BTHPAN\7&1A2B3C&0&2' }
        @{ Name = 'Bluetooth Device (RFCOMM Protocol TDI)';   Id = 'BTH\MS_RFCOMM\7&1A2B3C&0&0' }
        @{ Name = 'WAN Miniport (IP)';                        Id = 'SWD\MSRRAS\MS_NDISWANIP' }
        @{ Name = 'Hyper-V Virtual Ethernet Adapter';         Id = 'VMBUS\{1234}\5678' }
        @{ Name = 'Microsoft Wi-Fi Direct Virtual Adapter';   Id = '{5D624F94-8850-40C3-A3FA-A4FD2080BAF3}\VWIFIMP_WFD\5&ABC&0&11' }
        @{ Name = 'Microsoft Kernel Debug Network Adapter';   Id = 'ROOT\KDNIC\0000' }
        @{ Name = 'TAP-Windows Adapter V9';                   Id = 'TAP0901\0000' }
    )
    foreach ($c in $cases) {
        It "$($c.Name) with an error = Warning, not Critical" {
            (Get-DevCard (Get-DrvResults @((New-Dev $c.Name 'Net' 10 $c.Id))) $c.Name).Severity | Should Be 'Warning'
        }
    }
    It 'a real network adapter (PCI) with an error = still Critical' {
        (Get-DevCard (Get-DrvResults @((New-Dev 'Intel Wi-Fi 6 AX201' 'Net' 43))) 'Intel Wi-Fi 6 AX201').Severity | Should Be 'Critical'
    }
}

Describe 'Drivers: limited share of the score' {
    $devices = @(
        (New-Dev 'GPU' 'Display'), (New-Dev 'NVMe' 'DiskDrive'), (New-Dev 'LAN' 'Net'), (New-Dev 'SATA' 'HDC'), (New-Dev 'RAID' 'SCSIAdapter')
    ) + @(1..7 | ForEach-Object { New-Dev "USB $_" 'USB' })
    $results = Get-DrvResults $devices

    It 'still at most 10 cards, every one shown' { $results.Count | Should Be 10 }
    It 'at most 2 Critical and 3 Warning cards from the drivers' {
        @($results | Where-Object Severity -eq 'Critical').Count | Should Be 2
        @($results | Where-Object Severity -eq 'Warning').Count | Should Be 3
        @($results | Where-Object Severity -eq 'Info').Count | Should Be 5
    }
    It 'the score does not drop to the minimum: drivers take at most 42 points' {
        Get-HealthScore -Results $results | Should Be 58
        Get-HealthScore -Results $results | Should BeGreaterThan 15
    }
    It 'the key devices come first: the 2 Critical ones are display / storage / network' {
        @($results | Where-Object Severity -eq 'Critical' | ForEach-Object { $_.TextArgs.class }) | ForEach-Object { $_ | Should Not Be '@drv.class.USB' }
    }
    It 'cards over the limit say so (drvProblemMore), the others are unchanged (drvProblem)' {
        @($results | Where-Object TextKey -eq 'drvProblem').Count | Should Be 2        # the 2 Critical ones
        @($results | Where-Object TextKey -eq 'drvProblemMore').Count | Should Be 8    # 3 key devices as Warning + 5 USB as Info
        $more = @($results | Where-Object TextKey -eq 'drvProblemMore')[0]
        Get-ResultText $more 'details' | Should Match "over the drivers' limit \(2 Critical, 3 Warning"
    }
    It 'the same fixes are offered on the lowered cards' {
        foreach ($id in 'scanHardware', 'openDeviceManager') { $script:FixRegistry[$id].OfferedFor -contains 'drvProblemMore' | Should Be $true }
    }
    It 'limits come from thresholds.json' {
        $script:DriverLimits.MaxCritical | Should Be 2
        $script:DriverLimits.MaxWarning | Should Be 3
    }
    It 'texts in both languages' {
        Set-Language -Code 'uk'
        try { Get-ResultText @($results | Where-Object TextKey -eq 'drvProblemMore')[0] 'summary' | Should Match 'рахується нижче' }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Drivers: a really broken key device stays Critical' {
    foreach ($class in 'DiskDrive', 'HDC', 'SCSIAdapter', 'Volume', 'Display', 'Net') {
        It "$class with a real error code = Critical" {
            (Get-DevCard (Get-DrvResults @((New-Dev "Dev-$class" $class 43))) "Dev-$class").Severity | Should Be 'Critical'
        }
    }
    It 'two broken key devices = both Critical' {
        $results = Get-DrvResults @((New-Dev 'GPU' 'Display' 43), (New-Dev 'NVMe' 'DiskDrive' 10))
        @($results | Where-Object Severity -eq 'Critical').Count | Should Be 2
    }
    It 'a broken disk next to devices that are not connected = still Critical' {
        $results = Get-DrvResults @((New-Dev 'NVMe' 'DiskDrive' 10), (New-Dev 'Dock LAN' 'Net' 45), (New-Dev 'BT PAN' 'Net' 45 'BTH\MS_BTHPAN\1'))
        (Get-DevCard $results 'NVMe').Severity | Should Be 'Critical'
        @($results).Count | Should Be 1
    }
}
