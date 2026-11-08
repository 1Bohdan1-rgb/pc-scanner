<#
    REAL check: Drivers / devices. Read-only. Facts: Get-DeviceFacts (Drivers.Collect.ps1).
      drv-<device>     one card per device with a Device Manager error code
                       Critical for display / storage / network devices, Warning for others
      drv-disabled     code 22 = disabled by the user: info only (OK)
      drv-all          no problems: OK
    Texts: src\lang\*.json under result.drv*; error code meanings under drv.code.<n>.
#>

# Device classes whose failure stops the PC from being usable: screen, disks / controllers, network.
$script:CriticalDeviceClasses = @('Display', 'DiskDrive', 'HDC', 'SCSIAdapter', 'Net', 'Volume')
# Error codes with a plain-language meaning in the language files (others: drv.code.other).
$script:KnownDeviceCodes = @(1, 3, 10, 12, 14, 18, 19, 21, 22, 24, 28, 29, 31, 32, 37, 39, 43, 45, 47, 48, 52)
$script:MaxDeviceCards = [int](Get-Threshold 'drivers.maxDeviceCards')     # thresholds.json "drivers"

$script:DriverCommands = @{
    All    = "Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' | Select-Object Name, PNPClass, ConfigManagerErrorCode, DeviceID"
    Device = "Get-CimInstance Win32_PnPEntity | Where-Object DeviceID -eq 'ID' | Select-Object Name, PNPClass, ConfigManagerErrorCode, Status, DeviceID"
}

# Stable card id per device (a re-check after a fix must find the same card again).
function Get-DeviceCardId {
    param([string]$DeviceId)
    $md5 = [Security.Cryptography.MD5]::Create()
    $hash = ($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($DeviceId)) | Select-Object -First 5 | ForEach-Object { $_.ToString('x2') }) -join ''
    return "drv-$hash"
}

function ConvertTo-DriverResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:DriverCommands
    $disabled = @($Facts.Devices | Where-Object { $_.Code -eq 22 })
    $problems = @($Facts.Devices | Where-Object { $_.Code -ne 22 } |
            Sort-Object @{ Expression = { if ($script:CriticalDeviceClasses -contains $_.Class) { 0 } else { 1 } } }, Name)

    foreach ($device in @($problems | Select-Object -First $script:MaxDeviceCards)) {
        # software devices (WAN Miniport, VPN TAP, Wi-Fi Direct virtual adapter: ROOT\ / SWD\ / SW\) are never Critical
        $software = $device.DeviceId -match '^(ROOT|SWD|SW)\\'
        $critical = $script:CriticalDeviceClasses -contains $device.Class -and -not $software
        New-ScanResult -Id (Get-DeviceCardId -DeviceId $device.DeviceId) -CheckId 'drivers' -Severity $(if ($critical) { 'Critical' } else { 'Warning' }) `
            -TextKey 'drvProblem' -Command $cmd.Device.Replace('ID', $device.DeviceId.Replace("'", "''")) `
            -TextArgs @{
                name    = $device.Name
                class   = $(if ($device.Class) { Get-TextRef -Prefix 'drv.class' -Value $device.Class } else { '@drv.classUnknown' })
                code    = $device.Code
                meaning = $(if ($script:KnownDeviceCodes -contains $device.Code) { "@drv.code.$($device.Code)" } else { '@drv.code.other' })
                id      = $device.DeviceId
            }
    }
    if ($problems.Count -gt $script:MaxDeviceCards) {
        Write-Log "Drivers: $($problems.Count) problem devices, showing the first $($script:MaxDeviceCards)."
    }
    if ($disabled.Count) {
        New-ScanResult -Id 'drv-disabled' -CheckId 'drivers' -Severity OK -TextKey 'drvDisabled' -Command $cmd.All `
            -TextArgs @{ count = $disabled.Count; list = (@($disabled | Select-Object -First 8 | ForEach-Object { $_.Name }) -join '; ') }
    }
    if (-not $problems.Count) {
        New-ScanResult -Id 'drv-all' -CheckId 'drivers' -Severity OK -TextKey 'drvAllOK' -Command $cmd.All
    }
}
