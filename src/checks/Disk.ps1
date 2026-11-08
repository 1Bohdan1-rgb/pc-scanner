<#
    REAL check: Disk. Read-only - it only queries Windows and changes nothing.

    The facts are collected in the background by Get-DiskFacts (Disk.Collect.ps1); this file
    turns them into results on the UI thread:

      disk-space-<letter>   free space per local drive (Win32_LogicalDisk, DriveType=3, USB disks skipped)
      disk-health-<id>      physical disk health (Get-PhysicalDisk)
      disk-wear-<id>        temperature and wear (Get-StorageReliabilityCounter) - only when Windows
                            allows it (usually needs Administrator); otherwise skipped silently.

    Every result carries the exact read-only command it is based on, so it can be re-run by hand.
    Texts live in src\lang\*.json under result.diskSpace*, result.diskHealth*, result.diskWear*.
#>

# From src\config\thresholds.json (section "disk").
$script:DiskLimits = @{
    CriticalGB     = Get-Threshold 'disk.criticalFreeGB'       # free GB below this = Critical
    WarningGB      = Get-Threshold 'disk.warningFreeGB'        # free GB below this = Warning
    WarningPercent = Get-Threshold 'disk.warningFreePercent'   # free % below this = Warning (never Critical alone)
    WearPercent    = Get-Threshold 'disk.wearWarningPercent'
    TemperatureC   = Get-Threshold 'disk.temperatureWarningC'
}

# Read-only commands shown on the cards. DRIVE / ID are replaced per disk.
$script:DiskCommands = @{
    Space       = 'Get-CimInstance Win32_LogicalDisk -Filter "DeviceID=''DRIVE''" | Select-Object DeviceID, VolumeName, @{n=''SizeGB'';e={[math]::Round($_.Size/1GB,1)}}, @{n=''FreeGB'';e={[math]::Round($_.FreeSpace/1GB,1)}}'
    SpaceAll    = 'Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | Select-Object DeviceID, VolumeName, Size, FreeSpace'
    Health      = 'Get-PhysicalDisk | Where-Object DeviceId -eq ''ID'' | Select-Object DeviceId, FriendlyName, MediaType, BusType, HealthStatus, OperationalStatus'
    HealthAll   = 'Get-PhysicalDisk | Select-Object DeviceId, FriendlyName, MediaType, BusType, HealthStatus, OperationalStatus'
    Reliability = 'Get-PhysicalDisk | Where-Object DeviceId -eq ''ID'' | Get-StorageReliabilityCounter | Select-Object Temperature, TemperatureMax, Wear, PowerOnHours, ReadErrorsTotal, WriteErrorsTotal'
}

function Get-FreeSpaceSeverity {
    param([double]$FreeGB, [double]$FreePercent)
    # Critical only on absolute GB: on big disks a low % can still be plenty of space (35 GB of 476 GB = 7%).
    $limits = $script:DiskLimits
    if ($FreeGB -lt $limits.CriticalGB) { return 'Critical' }
    if ($FreeGB -lt $limits.WarningGB -or $FreePercent -lt $limits.WarningPercent) { return 'Warning' }
    return 'OK'
}

# A text argument that follows the language when Windows returns a known value (SSD, Healthy, ...),
# and shows the raw value otherwise.
function Get-TextRef {
    param([string]$Prefix, [string]$Value)
    if ($Value -and $script:Strings.ContainsKey("$Prefix.$Value")) { return "@$Prefix.$Value" }
    if ($Value) { return $Value }
    return '@disk.unknown'
}

# Keeps the header disk bars in step with what the scan found.
function Update-HeaderDisks {
    param([Parameter(Mandatory)]$Facts)
    if (-not (Test-ScanIsThisPc)) { return }      # another PC's scan: the header shows this one
    $info = Get-SystemInfo
    $info.disks = @($Facts.Volumes)
    $info.diskError = $Facts.Errors['space']
}

function ConvertTo-DiskResults {
    param([Parameter(Mandatory)]$Facts)
    foreach ($warning in $Facts.Warnings) { Write-Log $warning }

    # 1. Free space per local drive
    if ($Facts.Errors['space']) {
        New-CheckFailedResult -CheckId 'disk' -Id 'disk-space-error' -PartKey 'disk.part.space' -Message $Facts.Errors['space'] -Command $script:DiskCommands.SpaceAll
    }
    foreach ($volume in $Facts.Volumes) {
        # recovery / EFI / virtual / small drives: shown for information, never judged by the free-space rules
        if ($volume.kind -and $volume.kind -ne 'data') {
            New-ScanResult -Id "disk-space-$($volume.drive.TrimEnd(':'))" -CheckId 'disk' -Severity Info -TextKey 'diskSpaceOther' `
                -Command $script:DiskCommands.Space.Replace('DRIVE', $volume.drive) `
                -TextArgs @{
                    drive   = $volume.drive
                    label   = $(if ($volume.label) { $volume.label } else { '@disk.noLabel' })
                    free    = [double]$volume.freeGB
                    size    = [double]$volume.sizeGB
                    freePct = [double]$volume.freePercent
                    kind    = "@disk.kind.$($volume.kind)"
                }
            continue
        }
        $severity = Get-FreeSpaceSeverity -FreeGB $volume.freeGB -FreePercent $volume.freePercent
        New-ScanResult -Id "disk-space-$($volume.drive.TrimEnd(':'))" -CheckId 'disk' -Severity $severity `
            -TextKey "diskSpace$severity" -Command $script:DiskCommands.Space.Replace('DRIVE', $volume.drive) `
            -TextArgs @{
                drive   = $volume.drive
                label   = $(if ($volume.label) { $volume.label } else { '@disk.noLabel' })
                free    = [double]$volume.freeGB
                size    = [double]$volume.sizeGB
                freePct = [double]$volume.freePercent
            }
    }

    # 2. Physical disk health (+ temperature / wear when available)
    if ($Facts.Errors['health']) {
        New-CheckFailedResult -CheckId 'disk' -Id 'disk-health-error' -PartKey 'disk.part.health' -Message $Facts.Errors['health'] -Command $script:DiskCommands.HealthAll
    }
    foreach ($pd in $Facts.Physical) {
        # Unhealthy = Critical; Warning = Warning; Unknown / empty (RAID controllers, Storage Spaces, VMs) = not checked
        if ($pd.Health -in '', 'Unknown') {
            New-CheckFailedResult -CheckId 'disk' -Id "disk-health-$($pd.Id)" -PartKey 'disk.part.health' -Message "Windows reports no health state for disk '$($pd.Name)'" `
                -Command $script:DiskCommands.Health.Replace('ID', $pd.Id)
            Get-DiskWearResult -PhysicalDisk $pd
            continue
        }
        $severity = if ($pd.Health -eq 'Healthy') { 'OK' } elseif ($pd.Health -eq 'Warning') { 'Warning' } else { 'Critical' }
        New-ScanResult -Id "disk-health-$($pd.Id)" -CheckId 'disk' -Severity $severity `
            -TextKey $(if ($severity -eq 'OK') { 'diskHealthOK' } else { 'diskHealthBad' }) `
            -Command $script:DiskCommands.Health.Replace('ID', $pd.Id) `
            -TextArgs @{
                name   = $pd.Name
                media  = Get-TextRef -Prefix 'disk.media' -Value $pd.MediaType
                bus    = $pd.BusType
                health = Get-TextRef -Prefix 'disk.health' -Value $pd.Health
                status = Get-TextRef -Prefix 'disk.status' -Value $pd.Status
                size   = [double]$pd.SizeGB
                drives = $(if ($pd.Drives) { $pd.Drives } else { '@disk.noDrives' })
            }
        Get-DiskWearResult -PhysicalDisk $pd
    }
}

# Temperature and wear. Windows usually only reports these to Administrators; if it does not,
# nothing is shown (the collector logged why).
function Get-DiskWearResult {
    param([Parameter(Mandatory)]$PhysicalDisk)
    $counter = $PhysicalDisk.Reliability
    $hasTemp = $counter -and $counter.Temperature -gt 0
    $hasWear = $counter -and $null -ne $counter.Wear
    if (-not $hasTemp -and -not $hasWear) {
        if ($counter) { Write-Log "Disk $($PhysicalDisk.Id) reports no temperature/wear (skipped)." }
        return
    }

    $limits = $script:DiskLimits
    $tooHot = $hasTemp -and $counter.Temperature -gt $limits.TemperatureC
    $worn = $hasWear -and $counter.Wear -gt $limits.WearPercent
    $severity = if ($tooHot -or $worn) { 'Warning' } else { 'OK' }

    New-ScanResult -Id "disk-wear-$($PhysicalDisk.Id)" -CheckId 'disk' -Severity $severity `
        -TextKey $(if ($severity -eq 'OK') { 'diskWearOK' } else { 'diskWearWarning' }) `
        -Command $script:DiskCommands.Reliability.Replace('ID', $PhysicalDisk.Id) `
        -TextArgs @{
            # Units travel with the value, so a missing value reads "unknown", not "unknown °C".
            name    = $PhysicalDisk.Name
            temp    = $(if ($hasTemp) { '{0} °C' -f [int]$counter.Temperature } else { '@disk.unknown' })
            tempMax = $(if ($counter.TemperatureMax -gt 0) { '{0} °C' -f [int]$counter.TemperatureMax } else { '@disk.unknown' })
            wear    = $(if ($hasWear) { '{0}%' -f [int]$counter.Wear } else { '@disk.unknown' })
            hours   = $(if ($null -ne $counter.PowerOnHours) { [int]$counter.PowerOnHours } else { '@disk.unknown' })
        }
}
