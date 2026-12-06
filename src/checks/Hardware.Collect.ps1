<#
    Data collection for the "Hardware health" check. Read-only, BACKGROUND worker, built-in only.
    Loaded after Stability.Collect.ps1: the event log is read with its Read-SystemEvents.

      whea      WHEA-Logger 17 / 18 / 19 / 47 (hardware errors Windows reports), last -Days
      disk      disk 7 / 11 / 51 / 153 and Ntfs 55 / 98, errors and warnings only (Ntfs 98 "volume is healthy"
                is information and does not count), last -Days
      smart     each physical disk's own health (Get-PhysicalDisk HealthStatus, the SMART verdict) by disk number,
                whether it is a USB / external disk (BusType USB / SD / MMC / 1394),
                plus its uncorrected read / write errors (Get-StorageReliabilityCounter, usually Administrator only;
                $null when not readable), so disk events can be weighed against it
      memory    the newest Windows Memory Diagnostic result (any age)
      throttle  Kernel-Processor-Power 37 (firmware limited the CPU, with the seconds and how often the limit changed
                in them), last -Days, plus the CPU clock measured now for -SampleSeconds against its base clock.
      wakes     when Windows started (Kernel-General 12) or woke from sleep (Power-Troubleshooter 1): a 37 report
                counts its seconds since the previous report, sleep and power-off included, so only the time since
                the last start / wake can have been awake. Temperatures are NOT read: the WMI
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
$KernelGeneralProvider = 'Microsoft-Windows-Kernel-General'
$PowerTroubleshooterProvider = 'Microsoft-Windows-Power-Troubleshooter'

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

# Disk number -> health Windows reports for it (Healthy / Warning / Unhealthy / Unknown) and the errors the disk could
# not correct. Disk numbers only.
function Get-DiskSmartFacts {
    @(Get-PhysicalDisk -ErrorAction Stop | ForEach-Object {
            $read = $null; $write = $null
            try {
                $counter = $_ | Get-StorageReliabilityCounter -ErrorAction Stop
                if ($counter) { $read = $counter.ReadErrorsUncorrected; $write = $counter.WriteErrorsUncorrected }
            }
            catch { }
            # drive letters on this disk: lets an NTFS event about "C:" be matched to its disk (one fault, one penalty)
            $drives = @()
            try { $drives = @(Get-Partition -DiskNumber ([int]$_.DeviceId) -ErrorAction Stop | Where-Object { $_.DriveLetter -and [string]$_.DriveLetter -match '^[A-Za-z]$' } | ForEach-Object { "$($_.DriveLetter):".ToUpperInvariant() }) }
            catch { }
            [pscustomobject]@{
                Target      = "disk $([string]$_.DeviceId)"
                Drives      = $drives
                # USB stick / SD card / external drive: its errors (often from unplugging) are not this PC's own disk
                External    = [string]$_.BusType -in 'USB', 'SD', 'MMC', '1394'
                Health      = [string]$_.HealthStatus
                ReadErrors  = $(if ($null -ne $read) { [long]$read } else { $null })
                WriteErrors = $(if ($null -ne $write) { [long]$write } else { $null })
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
# Changes = how often the limit changed in that time (the event's PpcChanges + TpcChanges + PccChanges, the most of any
# processor): 0 = held the same the whole time (a firmware / power setting); heat makes it come and go. $null = the
# event has no such fields (an older Windows): not known.
function Get-ThrottleReports {
    param([datetime]$Since)
    $events = @(Read-SystemEvents -Filter @{ ProviderName = $ProcessorPowerProvider; Id = 37; StartTime = $Since } -MaxEvents 1000)
    @($events | Group-Object { $_.TimeCreated.ToString('yyyyMMddHHmm', [Globalization.CultureInfo]::InvariantCulture) } | ForEach-Object {
            $seconds = @($_.Group | ForEach-Object { if ($_.Properties.Count -ge 3) { [double]$_.Properties[2].Value } else { 0 } } | Measure-Object -Maximum).Maximum
            $counted = @($_.Group | Where-Object { $_.Properties.Count -ge 6 })
            $changes = if ($counted.Count) {
                [double](@($counted | ForEach-Object { [double]$_.Properties[3].Value + [double]$_.Properties[4].Value + [double]$_.Properties[5].Value }) | Measure-Object -Maximum).Maximum
            }
            else { $null }
            [pscustomobject]@{ Time = @($_.Group | Sort-Object TimeCreated)[0].TimeCreated; Seconds = [double]$seconds; Changes = $changes }
        })
}

# Every time Windows started or woke from sleep (times only). From a week before -Since: the first report of the
# period needs the start / wake before it.
function Get-WakeTimes {
    param([datetime]$Since)
    $from = $Since.AddDays(-7)
    $starts = @(Read-SystemEvents -Filter @{ ProviderName = $KernelGeneralProvider; Id = 12; StartTime = $from } -MaxEvents 500)
    $wakes = @(Read-SystemEvents -Filter @{ ProviderName = $PowerTroubleshooterProvider; Id = 1; StartTime = $from } -MaxEvents 2000)
    @(@($starts) + @($wakes) | ForEach-Object { $_.TimeCreated } | Sort-Object)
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

# The same short key the Drivers check gives a device (Get-DeviceCardId): a hash, never the device ID itself, so the
# same broken device on a Hardware and a Drivers card is counted once. Only the key leaves the worker.
function Get-DeviceKey {
    param([string]$DeviceId)
    if (-not $DeviceId) { return $null }
    $md5 = [Security.Cryptography.MD5]::Create()
    'drv-' + (($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($DeviceId)) | Select-Object -First 5 | ForEach-Object { $_.ToString('x2') }) -join '')
}

# Code 45 = not connected right now (a monitor or USB stick used before): not a problem.
function Get-DisplayFacts {
    $devices = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter "PNPClass='Display' OR PNPClass='Monitor'" `
            -Property Name, PNPClass, Service, ConfigManagerErrorCode, DeviceID -ErrorAction Stop | Where-Object { [int]$_.ConfigManagerErrorCode -ne 45 })
    [pscustomobject]@{
        Adapters = @($devices | Where-Object { $_.PNPClass -eq 'Display' } | ForEach-Object {
                [pscustomobject]@{ Name = [string]$_.Name; Basic = [string]$_.Service -eq 'BasicDisplay'; Code = [int]$_.ConfigManagerErrorCode; Key = Get-DeviceKey -DeviceId ([string]$_.DeviceID) }
            })
        Monitors = @($devices | Where-Object { $_.PNPClass -eq 'Monitor' } | ForEach-Object {
                [pscustomobject]@{ Name = [string]$_.Name; Code = [int]$_.ConfigManagerErrorCode; Key = Get-DeviceKey -DeviceId ([string]$_.DeviceID) }
            })
    }
}

function Get-UsbDeviceFacts {
    @(Get-CimInstance -ClassName Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' -Property Name, PNPClass, PNPDeviceID, DeviceID, ConfigManagerErrorCode -ErrorAction Stop |
            Where-Object { [int]$_.ConfigManagerErrorCode -notin 22, 45 -and ([string]$_.PNPDeviceID -like 'USB*' -or $_.PNPClass -in 'USB', 'USBDevice') } |
            ForEach-Object { [pscustomobject]@{ Name = $(if ($_.Name) { [string]$_.Name } else { [string]$_.PNPClass }); Class = [string]$_.PNPClass; Code = [int]$_.ConfigManagerErrorCode; Key = Get-DeviceKey -DeviceId ([string]$_.DeviceID) } })
}

# ---------- all of it ----------

function Get-HardwareHealthFacts {
    param([int]$Days = 30, [int]$SampleSeconds = 3)
    $since = (Get-Date).AddDays(-$Days)
    $facts = [pscustomobject]@{
        Days = $Days; Now = Get-Date
        Whea = @(); DiskEvents = @(); DiskSmart = $null; MemoryTest = $null; Throttle = @(); Wakes = $null; Clock = $null; Bios = $null; Display = $null; Usb = @()
        Errors = @{}
    }
    $parts = [ordered]@{
        whea     = { $facts.Whea = @(Get-WheaFacts -Since $since) }
        disk     = { $facts.DiskEvents = @(Get-DiskEventFacts -Since $since) }
        smart    = { $facts.DiskSmart = @(Get-DiskSmartFacts) }
        memory   = { $facts.MemoryTest = Get-MemoryTestFacts }
        throttle = { $facts.Throttle = @(Get-ThrottleReports -Since $since) }
        wakes    = { $facts.Wakes = @(Get-WakeTimes -Since $since) }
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
