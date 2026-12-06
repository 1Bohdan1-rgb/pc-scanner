<#
    REAL check: Drivers / devices. Read-only. Facts: Get-DeviceFacts (Drivers.Collect.ps1).
      drv-<device>     one card per device with a Device Manager error code
                       Critical for real display / storage / network devices, Warning for others (also for virtual /
                       Bluetooth / WAN Miniport network devices, USB sticks / SD cards, and USB network / display
                       adapters: docks, a phone as modem, DisplayLink). At most drivers.maxCriticalCards Critical and
                       drivers.maxWarningCards Warning cards: the rest one level lower (drvProblemMore)
                       code 45 / not present = not connected right now (dock, USB, Bluetooth): left out, not a fault
      drv-disabled     code 22 = disabled by the user: info only (OK)
      drv-all          no problems: OK
    Texts: src\lang\*.json under result.drv*; error code meanings under drv.code.<n>.
    PRIVACY: the Device ID is shown without its instance part (for a USB stick, phone or adapter: its serial number).
#>

# Device classes whose failure stops the PC from being usable: screen, disks / controllers, network.
$script:CriticalDeviceClasses = @('Display', 'DiskDrive', 'HDC', 'SCSIAdapter', 'Net', 'Volume')
# Error codes with a plain-language meaning in the language files (others: drv.code.other).
$script:KnownDeviceCodes = @(1, 3, 10, 12, 14, 18, 19, 21, 22, 24, 28, 29, 31, 32, 37, 39, 43, 45, 47, 48, 52)
$script:MaxDeviceCards = [int](Get-Threshold 'drivers.maxDeviceCards')     # thresholds.json "drivers"
$script:DriverLimits = @{
    MaxCritical = [int](Get-Threshold 'drivers.maxCriticalCards')         # at most this many Critical device cards
    MaxWarning  = [int](Get-Threshold 'drivers.maxWarningCards')          # at most this many Warning device cards
}

$script:DriverCommands = @{
    All    = "Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' | Select-Object Name, PNPClass, ConfigManagerErrorCode, DeviceID"
    Device = "Get-CimInstance Win32_PnPEntity | Where-Object DeviceID -like 'PATTERN' | Select-Object Name, PNPClass, ConfigManagerErrorCode, Status, DeviceID"
}

# The Device ID as it is shown on the card, in its command and in the report: without the instance part after the
# second "\" - for a USB stick, phone or USB adapter that part is its serial number. "USB\VID_0781&PID_5567\4C530001"
# -> "USB\VID_0781&PID_5567\*" (also a pattern for the card's command). The card id still uses the whole Device ID.
function Get-ShownDeviceId {
    param([string]$DeviceId)
    $parts = @($DeviceId -split '\\')
    if ($parts.Count -le 2) { return $DeviceId }
    ($parts[0..1] -join '\') + '\*'
}

# The name a device is shown by - on its card, in the "disabled" list, in the guardian's notification and state file:
# its own name; a device without one (Windows then names it by its Device ID) by the Device ID WITHOUT the instance
# part, never the full ID (for a USB stick, phone or adapter that part is its serial number).
function Get-DeviceShownName {
    param([Parameter(Mandatory)]$Device)
    $name = [string]$Device.Name
    $id = [string]$Device.DeviceId
    if (-not $name.Trim() -or ($id -and $name -eq $id)) { return $(if ($id) { Get-ShownDeviceId -DeviceId $id } else { '' }) }
    $name
}

# Stable card id per device (a re-check after a fix must find the same card again).
function Get-DeviceCardId {
    param([string]$DeviceId)
    $md5 = [Security.Cryptography.MD5]::Create()
    $hash = ($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($DeviceId)) | Select-Object -First 5 | ForEach-Object { $_.ToString('x2') }) -join ''
    return "drv-$hash"
}

# Virtual / pseudo devices: software-enumerated (WAN Miniport, VPN TAP, Wi-Fi Direct: ROOT\ / SWD\ / SW\ / {GUID}\),
# Bluetooth (PAN, RFCOMM: BTH*\), Hyper-V (VMBUS\), and network pseudo-adapters by name (on almost every PC).
function Test-VirtualDevice {
    param([Parameter(Mandatory)]$Device)
    if ([string]$Device.DeviceId -match '^(ROOT|SWD|SW|BTH[A-Z]*|VMBUS|COMPOSITEBUS|\{[0-9A-Fa-f-]+\})\\') { return $true }
    [string]$Device.Name -match 'Bluetooth|WAN Miniport|Virtual|Pseudo|Teredo|ISATAP|6to4|IP-HTTPS|Kernel Debug|Wi-Fi Direct|TAP-|Hyper-V'
}

# A USB stick / disk or an SD card (or its volume): storage that is plugged in, not this PC's own disk.
function Test-RemovableStorageDevice {
    param([Parameter(Mandatory)]$Device)
    [string]$Device.Class -in 'DiskDrive', 'Volume' -and [string]$Device.DeviceId -match '^(USBSTOR|SD)\\|USBSTOR#|\\SD#'
}

# A network or display adapter plugged in over USB (Device ID "USB\..."): a dock's Ethernet or DisplayLink screen, a USB
# Wi-Fi stick, a phone as modem (RNDIS). The PC's own adapters sit on PCI.
function Test-UsbAdapterDevice {
    param([Parameter(Mandatory)]$Device)
    [string]$Device.Class -in 'Net', 'Display' -and [string]$Device.DeviceId -match '^USB\\'
}

# Critical: a real (not virtual) display / storage / network device - the PC is hardly usable without it. Not a USB
# stick or SD card, and not a USB network / display adapter, with a problem: Warning, as for any other device (what is
# plugged in never makes Critical; the PC's own adapter still does).
function Test-CriticalDevice {
    param([Parameter(Mandatory)]$Device)
    $script:CriticalDeviceClasses -contains $Device.Class -and -not (Test-VirtualDevice -Device $Device) -and
        -not (Test-RemovableStorageDevice -Device $Device) -and -not (Test-UsbAdapterDevice -Device $Device)
}

function ConvertTo-DriverResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:DriverCommands
    # not connected right now (code 45, or Windows reports it not present): a docked / USB / Bluetooth device used
    # before - normal, not a fault. Left out completely, like the Hardware check does.
    $absent = @($Facts.Devices | Where-Object { $_.Code -eq 45 -or $_.Present -eq $false })
    $present = @($Facts.Devices | Where-Object { $_.Code -ne 45 -and $_.Present -ne $false })
    if ($absent.Count) { Write-Log "Drivers: $($absent.Count) device(s) not connected right now (code 45) - not counted." }
    $disabled = @($present | Where-Object { $_.Code -eq 22 })
    $problems = @($present | Where-Object { $_.Code -ne 22 } |
            Sort-Object @{ Expression = { if (Test-CriticalDevice -Device $_) { 0 } else { 1 } } }, Name)

    # the drivers' share of the score is limited (thresholds.json "drivers"): a PC with many dead devices must not
    # drop to the bottom. Cards over the limit are still shown, one level lower, and say why.
    $criticalLeft = $script:DriverLimits.MaxCritical
    $warningLeft = $script:DriverLimits.MaxWarning
    foreach ($device in @($problems | Select-Object -First $script:MaxDeviceCards)) {
        $natural = if (Test-CriticalDevice -Device $device) { 'Critical' } else { 'Warning' }
        $severity = $natural
        if ($severity -eq 'Critical') { if ($criticalLeft -gt 0) { $criticalLeft-- } else { $severity = 'Warning' } }
        if ($severity -eq 'Warning') { if ($warningLeft -gt 0) { $warningLeft-- } else { $severity = 'Info' } }
        $shownId = Get-ShownDeviceId -DeviceId $device.DeviceId
        $pattern = $(if ($shownId.EndsWith('\*')) { [WildcardPattern]::Escape($shownId.Substring(0, $shownId.Length - 2)) + '\*' } else { [WildcardPattern]::Escape($shownId) })
        New-ScanResult -Id (Get-DeviceCardId -DeviceId $device.DeviceId) -CheckId 'drivers' -Severity $severity `
            -TextKey $(if ($severity -ne $natural) { 'drvProblemMore' } else { 'drvProblem' }) -Command $cmd.Device.Replace('PATTERN', $pattern.Replace("'", "''")) `
            -Evidence @([pscustomobject]@{ Type = 'device'; Key = (Get-DeviceCardId -DeviceId $device.DeviceId) }) `
            -TextArgs @{
                name    = Get-DeviceShownName -Device $device    # a device without a name: its ID without the instance part
                class   = $(if ($device.Class) { Get-TextRef -Prefix 'drv.class' -Value $device.Class } else { '@drv.classUnknown' })
                code    = $device.Code
                meaning = $(if ($script:KnownDeviceCodes -contains $device.Code) { "@drv.code.$($device.Code)" } else { '@drv.code.other' })
                id      = $shownId
                # a driver from Windows Update for this device (DriverStep.ps1): computed when the card is drawn, so it
                # follows the Drivers step; nothing where that is not loaded (the card id is a hex hash, safe in code)
                driverOffer = [scriptblock]::Create("if (Get-Command Get-DeviceDriverOfferText -ErrorAction SilentlyContinue) { Get-DeviceDriverOfferText -CardId '$(Get-DeviceCardId -DeviceId $device.DeviceId)' } else { '' }")
            }
    }
    if ($problems.Count -gt $script:MaxDeviceCards) {
        Write-Log "Drivers: $($problems.Count) problem devices, showing the first $($script:MaxDeviceCards)."
    }
    if ($disabled.Count) {
        New-ScanResult -Id 'drv-disabled' -CheckId 'drivers' -Severity OK -TextKey 'drvDisabled' -Command $cmd.All `
            -TextArgs @{ count = $disabled.Count; list = (@($disabled | Select-Object -First 8 | ForEach-Object { Get-DeviceShownName -Device $_ }) -join '; ') }
    }
    if (-not $problems.Count) {
        New-ScanResult -Id 'drv-all' -CheckId 'drivers' -Severity OK -TextKey 'drvAllOK' -Command $cmd.All
    }
}
