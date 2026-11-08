<#
    Data collection for the "Hardware health" check. Read-only, BACKGROUND worker, built-in only.
    Loaded after Stability.Collect.ps1: the event log is read with its Read-SystemEvents.

      whea      WHEA-Logger 17 / 18 / 19 / 47 (hardware errors Windows reports), last -Days
      disk      disk 7 / 11 / 51 / 153 and Ntfs 55 / 98, errors and warnings only (Ntfs 98 "volume is healthy"
                is information and does not count), last -Days
      memory    the newest Windows Memory Diagnostic result (any age)
      throttle  Kernel-Processor-Power 37 (firmware limited the CPU, with the seconds), last -Days, plus the CPU
                clock measured now for -SampleSeconds against its base clock. Temperatures are NOT read: the WMI
                thermal zones are missing or wrong on most PCs.
      bios      release date, maker and version (never the serial number)
      display   graphics adapters (driver service, so "Microsoft Basic Display Adapter" is found in any language)
                and monitors
      usb       USB devices and monitors with a Device Manager error code

    PRIVACY: device names, counts, disk numbers and drive letters only. Never serial numbers, device IDs or
    volume GUIDs (they are matched in memory and dropped).
#>

$WheaProvider = 'Microsoft-Windows-WHEA-Logger'
$WheaIds = @(17, 18, 19, 47)
$DiskEventIds = @(7, 11, 51, 153, 55, 98)
$DiskProviders = @('disk', 'Ntfs', 'Microsoft-Windows-Ntfs')
$MemoryProvider = 'Microsoft-Windows-MemoryDiagnostics-Results'
$ProcessorPowerProvider = 'Microsoft-Windows-Kernel-Processor-Power'

# ---------- event log ----------

function Get-WheaFacts {
    param([datetime]$Since)
    @(Read-SystemEvents -Filter @{ ProviderName = $WheaProvider; Id = $WheaIds; StartTime = $Since } -MaxEvents 500 | ForEach-Object {
            [pscustomobject]@{ Time = $_.TimeCreated; Id = [int]$_.Id }
        })
}

# "disk 1" / "C:" from the event's own values; volume GUIDs and device paths are not kept.
function Get-DiskEventTarget {
    param([string[]]$Values)
    foreach ($value in $Values) {
        if ($value -match '^[A-Za-z]:$') { return $value.ToUpperInvariant() }
        if ($value -match '\\Harddisk(\d+)\\') { return "disk $($Matches[1])" }
    }
    return $null
}

function Get-DiskEventFacts {
    param([datetime]$Since)
    # by id and level, then by provider: an id filter on a provider that is not registered would fail the query
    @(Read-SystemEvents -Filter @{ Id = $DiskEventIds; Level = 1, 2, 3; StartTime = $Since } -MaxEvents 500 |
            Where-Object { $DiskProviders -contains $_.ProviderName } | ForEach-Object {
                [pscustomobject]@{
                    Time   = $_.TimeCreated
                    Id     = [int]$_.Id
                    Source = $(if ($_.ProviderName -eq 'disk') { 'disk' } else { 'ntfs' })
                    Target = Get-DiskEventTarget -Values @($_.Properties | ForEach-Object { [string]$_.Value })
                }
            })
}

# Errors = the result was logged as an error / warning (the event ids differ between Windows versions).
function Get-MemoryTestFacts {
    $last = @(Read-SystemEvents -Filter @{ ProviderName = $MemoryProvider } -MaxEvents 1)[0]
    if (-not $last) { return $null }
    [pscustomobject]@{ Time = $last.TimeCreated; Id = [int]$last.Id; Errors = [int]$last.Level -in 1, 2, 3 }
}

# One event per logical processor per report: one report = the longest time of the events written together.
function Get-ThrottleReports {
    param([datetime]$Since)
    $events = @(Read-SystemEvents -Filter @{ ProviderName = $ProcessorPowerProvider; Id = 37; StartTime = $Since } -MaxEvents 1000)
    @($events | Group-Object { $_.TimeCreated.ToString('yyyyMMddHHmm', [Globalization.CultureInfo]::InvariantCulture) } | ForEach-Object {
            $seconds = @($_.Group | ForEach-Object { if ($_.Properties.Count -ge 3) { [double]$_.Properties[2].Value } else { 0 } } | Measure-Object -Maximum).Maximum
            [pscustomobject]@{ Time = @($_.Group | Sort-Object TimeCreated)[0].TimeCreated; Seconds = [double]$seconds }
        })
}

# ---------- CPU clock now ----------

# Average clock (MHz) and load of all processors over -Seconds, against the base clock. The performance class
# has the same names in every Windows language (Get-Counter paths are translated).
function Measure-CpuClock {
    param([int]$Seconds = 3)
    $cpu = @(Get-CimInstance -ClassName Win32_Processor -Property MaxClockSpeed -ErrorAction Stop)[0]
    $samples = @(for ($i = 0; $i -lt [math]::Max(1, $Seconds); $i++) {
            if ($i) { Start-Sleep -Seconds 1 }
            Get-CimInstance -ClassName Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'" `
                -Property ProcessorFrequency, PercentProcessorTime -ErrorAction Stop
        })
    $battery = @(Get-CimInstance -ClassName Win32_Battery -Property BatteryStatus -ErrorAction SilentlyContinue)[0]
    [pscustomobject]@{
        BaseMHz     = [int]$cpu.MaxClockSpeed
        MHz         = [int][math]::Round((@($samples | ForEach-Object { [double]$_.ProcessorFrequency }) | Measure-Object -Average).Average)
        LoadPercent = [int][math]::Round((@($samples | ForEach-Object { [double]$_.PercentProcessorTime }) | Measure-Object -Average).Average)
        # Win32_Battery.BatteryStatus 1, 4, 5 = running on battery; no battery = mains power
        OnBattery   = [bool]($battery -and [int]$battery.BatteryStatus -in 1, 4, 5)
    }
}

# ---------- BIOS, display, USB ----------

function Get-BiosFacts {
    $bios = @(Get-CimInstance -ClassName Win32_BIOS -Property ReleaseDate, SMBIOSBIOSVersion, Manufacturer -ErrorAction Stop)[0]
    [pscustomobject]@{ ReleaseDate = $bios.ReleaseDate; Version = [string]$bios.SMBIOSBIOSVersion; Maker = [string]$bios.Manufacturer }
}

# Code 45 = not connected right now (a monitor or USB stick used before): not a problem.
function Get-DisplayFacts {
    $devices = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter "PNPClass='Display' OR PNPClass='Monitor'" `
            -Property Name, PNPClass, Service, ConfigManagerErrorCode -ErrorAction Stop | Where-Object { [int]$_.ConfigManagerErrorCode -ne 45 })
    [pscustomobject]@{
        Adapters = @($devices | Where-Object { $_.PNPClass -eq 'Display' } | ForEach-Object {
                [pscustomobject]@{ Name = [string]$_.Name; Basic = [string]$_.Service -eq 'BasicDisplay'; Code = [int]$_.ConfigManagerErrorCode }
            })
        Monitors = @($devices | Where-Object { $_.PNPClass -eq 'Monitor' } | ForEach-Object {
                [pscustomobject]@{ Name = [string]$_.Name; Code = [int]$_.ConfigManagerErrorCode }
            })
    }
}

function Get-UsbDeviceFacts {
    @(Get-CimInstance -ClassName Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' -Property Name, PNPClass, PNPDeviceID, ConfigManagerErrorCode -ErrorAction Stop |
            Where-Object { [int]$_.ConfigManagerErrorCode -notin 22, 45 -and ([string]$_.PNPDeviceID -like 'USB*' -or $_.PNPClass -in 'USB', 'USBDevice') } |
            ForEach-Object { [pscustomobject]@{ Name = $(if ($_.Name) { [string]$_.Name } else { [string]$_.PNPClass }); Class = [string]$_.PNPClass; Code = [int]$_.ConfigManagerErrorCode } })
}

# ---------- all of it ----------

function Get-HardwareHealthFacts {
    param([int]$Days = 30, [int]$SampleSeconds = 3)
    $since = (Get-Date).AddDays(-$Days)
    $facts = [pscustomobject]@{
        Days = $Days; Now = Get-Date
        Whea = @(); DiskEvents = @(); MemoryTest = $null; Throttle = @(); Clock = $null; Bios = $null; Display = $null; Usb = @()
        Errors = @{}
    }
    $parts = [ordered]@{
        whea     = { $facts.Whea = @(Get-WheaFacts -Since $since) }
        disk     = { $facts.DiskEvents = @(Get-DiskEventFacts -Since $since) }
        memory   = { $facts.MemoryTest = Get-MemoryTestFacts }
        throttle = { $facts.Throttle = @(Get-ThrottleReports -Since $since) }
        clock    = { $facts.Clock = Measure-CpuClock -Seconds $SampleSeconds }
        bios     = { $facts.Bios = Get-BiosFacts }
        display  = { $facts.Display = Get-DisplayFacts }
        usb      = { $facts.Usb = @(Get-UsbDeviceFacts) }
    }
    foreach ($name in $parts.Keys) {
        try { & $parts[$name] } catch { $facts.Errors[$name] = $_.Exception.Message }
    }
    $facts
}
