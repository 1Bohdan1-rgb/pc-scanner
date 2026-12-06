<#
    The guardian's emergency facts (stage 1: read only, never changes anything). Light enough for a loop every few
    minutes: no usage scan, no network. Reuses the scan's collectors - load them first, as a background job does:
      Stability.Collect.ps1 (Read-SystemEvents), Hardware.Collect.ps1 (Get-WheaFacts), Disk.Collect.ps1 (Get-LocalVolumes),
      Drivers.Collect.ps1 (Get-DeviceFacts)
    Its own reads are only what those do not give:
      Disks   each physical disk once: Windows' health verdict (HealthStatus - SMART / NVMe critical warning behind it),
              its operational status ("Predictive Failure"), SSD / HDD, wear (NVMe "Percentage Used"), temperature and
              the disk's own temperature limit (Get-StorageReliabilityCounter, usually Administrator only: $null when
              not readable), and whether it is a USB / external disk
      Smart   ATA SMART where the driver gives it (root\wmi MSStorageDriver_FailurePredict*): predictive failure and the
              reallocated (5), pending (197) and offline uncorrectable (198) sector counts. NVMe has none: then the list
              is empty and nothing is claimed.
    Every part that cannot be read leaves its error, never a guessed value. PRIVACY: no serial numbers; the SMART instance
    name is only used for a hashed key (Guardian.ps1).
#>

function Get-GuardianDiskHealth {
    @(Get-PhysicalDisk -ErrorAction Stop | ForEach-Object {
            $wear = $null; $temperature = $null; $limit = $null; $counters = $false
            try {
                $counter = $_ | Get-StorageReliabilityCounter -ErrorAction Stop
                if ($counter) { $counters = $true; $wear = Get-ValueOrNull $counter.Wear; $temperature = Get-ValueOrNull $counter.Temperature; $limit = Get-ValueOrNull $counter.TemperatureMax }
            }
            catch { }
            [pscustomobject]@{
                Id          = [string]$_.DeviceId
                Name        = [string]$_.FriendlyName
                Health      = [string]$_.HealthStatus
                Status      = (@($_.OperationalStatus) -join ', ')
                MediaType   = [string]$_.MediaType
                External    = [string]$_.BusType -in 'USB', 'SD', 'MMC', '1394'
                Wear        = $wear
                Temperature = $temperature
                TemperatureMax = $limit
                Counters    = $counters          # $false = its reliability counters could not be read (wear / temperature not checked)
            }
        })
}

<#
    The raw value of SMART attributes in the 512-byte vendor data: from byte 2, entries of 12 bytes
    (id, 2 flag bytes, current, worst, 6 raw bytes little-endian, 1 reserved). Pure. Only the ids asked for.
#>
function Read-SmartAttributes {
    param([byte[]]$Data, [int[]]$Ids = @(5, 197, 198))
    $values = @{}
    if (-not $Data -or $Data.Count -lt 14) { return $values }
    for ($offset = 2; $offset + 12 -le $Data.Count; $offset += 12) {
        $id = [int]$Data[$offset]
        if ($id -eq 0 -or $Ids -notcontains $id -or $values.ContainsKey($id)) { continue }
        $raw = [long]0
        for ($i = 5; $i -ge 0; $i--) { $raw = ($raw -shl 8) -bor [long]$Data[$offset + 5 + $i] }
        $values[$id] = $raw
    }
    $values
}

function Get-GuardianSmartFacts {
    $status = @(Get-CimInstance -Namespace 'root\wmi' -ClassName MSStorageDriver_FailurePredictStatus -ErrorAction Stop)
    $data = @{}
    try { foreach ($d in @(Get-CimInstance -Namespace 'root\wmi' -ClassName MSStorageDriver_FailurePredictData -ErrorAction Stop)) { $data[[string]$d.InstanceName] = $d.VendorSpecific } }
    catch { }
    foreach ($entry in $status) {
        $attributes = Read-SmartAttributes -Data ([byte[]]@($data[[string]$entry.InstanceName]))
        [pscustomobject]@{
            Instance       = [string]$entry.InstanceName
            PredictFailure = [bool]$entry.PredictFailure
            Reallocated    = Get-ValueOrNull $attributes[5]
            Pending        = Get-ValueOrNull $attributes[197]
            Offline        = Get-ValueOrNull $attributes[198]
        }
    }
}

function Get-GuardianEmergencyFacts {
    param([int]$WheaHours = 24, [double]$MinDataGB = 8)
    $facts = [pscustomobject]@{
        ReadAt = Get-Date
        Volumes = $null; VolumesError = $null; Disks = $null; DisksError = $null; Smart = @(); SmartError = $null
        Devices = $null; DevicesError = $null; Whea = $null; WheaError = $null
    }
    try { $facts.Volumes = @(Get-LocalVolumes -MinDataGB $MinDataGB) } catch { $facts.VolumesError = $_.Exception.Message }
    try { $facts.Disks = @(Get-GuardianDiskHealth) } catch { $facts.DisksError = $_.Exception.Message }
    try { $facts.Smart = @(Get-GuardianSmartFacts) } catch { $facts.SmartError = $_.Exception.Message }
    try { $facts.Devices = @((Get-DeviceFacts).Devices) } catch { $facts.DevicesError = $_.Exception.Message }
    try { $facts.Whea = @(Get-WheaFacts -Since $facts.ReadAt.AddHours(-$WheaHours)) } catch { $facts.WheaError = $_.Exception.Message }
    $facts
}

# The daily level (slow, network): the facts of the checks driverupdates and integrity, read by their own collectors
# (load DriverUpdates.Collect.ps1, and Stability / Updates / Integrity.Collect.ps1, first), and the battery's health
# (System / Battery.Collect.ps1: the scan's own reading - its powercfg fallback writes a temporary file under
# -ReportDir and deletes it at once). A part that fails stays $null: the engine then sees it as not read.
function Get-GuardianDailyFacts {
    param([int]$DeadEndDays = 30, [string[]]$DeadEndCodes = @('0x800F0915'), [string[]]$CoreServices = @(), [string]$ReportDir)
    $facts = [pscustomobject]@{ DriverUpdates = $null; Integrity = $null; Battery = $null }
    try { $facts.DriverUpdates = Get-DriverUpdateFacts } catch { }
    try { $facts.Integrity = Get-IntegrityFacts -DeadEndDays $DeadEndDays -DeadEndCodes $DeadEndCodes -CoreServices $CoreServices } catch { }
    try { $facts.Battery = Get-BatteryHealthFacts -ReportDir $ReportDir } catch { }
    $facts
}
