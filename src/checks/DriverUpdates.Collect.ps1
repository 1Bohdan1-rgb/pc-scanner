<#
    Data collection for the Driver updates check. Read-only, BACKGROUND worker, built-in only.
    The ONLY source of "an update is available" is the official Windows Update Agent (COM Microsoft.Update.Session):
    it is asked which driver updates it offers for this PC ("IsInstalled=0 and Type='Driver'"). Nothing is downloaded,
    installed or hidden; no driver pack or vendor updater is asked. The source is the one Windows is set to use (Windows
    Update, or the organisation's WSUS on a managed PC).
    The installed drivers (CIM Win32_PnPSignedDriver) are read ONLY when an update is offered, and only to show
    "current -> offered" on its card - never to call a driver old on their own.
    The devices with an error (CIM Win32_PnPEntity, code not 0) are read too, ONLY when an update is offered, and only to
    tie an offer to the device it is for (Find-DeviceDriverOffers): their Hardware / Compatible IDs stay in this job, the
    facts get the device card's id (a hash) and the kind of match.
#>

$script:DriverUpdateCriteria = "IsInstalled=0 and Type='Driver'"

# The searcher of the Windows Update Agent. -Online $false = only what Windows already knows (no network).
function New-DriverUpdateSearcher {
    param([bool]$Online = $true)
    $session = New-Object -ComObject Microsoft.Update.Session
    $session.ClientApplicationID = 'PC Scanner (read-only)'
    $searcher = $session.CreateUpdateSearcher()
    $searcher.Online = $Online
    $searcher
}

# The installed signed drivers, for "current" only: device, hardware ID, version and date.
function Get-InstalledDriverList {
    @(Get-CimInstance -ClassName Win32_PnPSignedDriver -Property DeviceID, DeviceName, HardWareID, DriverVersion, DriverDate -ErrorAction Stop |
            Where-Object { $_.HardWareID } | ForEach-Object {
                [pscustomobject]@{
                    DeviceId   = [string]$_.DeviceID
                    Name       = [string]$_.DeviceName
                    HardwareId = [string]$_.HardWareID
                    Version    = [string]$_.DriverVersion
                    Date       = Get-ValueOrNull $(if ($_.DriverDate -is [datetime]) { $_.DriverDate } else { $null })
                }
            })
}

# "NVIDIA - Display - 31.0.15.3623" -> "31.0.15.3623": the version the title of a driver update ends with, if any.
# Pure. Nothing is guessed: a title without a version at its end gives $null.
function Get-DriverTitleVersion {
    param([string]$Title)
    if ($Title -match '(?:^|\s-\s|\s)v?(\d+(?:\.\d+){1,3})\s*$') { return $Matches[1] }
    $null
}

<#
    The installed driver an offered update is for, by hardware ID. Pure. The two IDs are the same, or one is the other
    with more detail after a "&" (PCI\VEN_10DE&DEV_2484 and PCI\VEN_10DE&DEV_2484&SUBSYS_...). One device only: no match
    or several different devices = $null (the card then says "not known" instead of guessing).
#>
function Find-InstalledDriver {
    param([string]$HardwareId, [object[]]$Installed)
    if (-not $HardwareId) { return $null }
    $id = $HardwareId.ToUpperInvariant()
    $matched = @($Installed | Where-Object {
            $_ -and $_.HardwareId -and $(
                $own = ([string]$_.HardwareId).ToUpperInvariant()
                $own -eq $id -or $own.StartsWith($id + '&') -or $id.StartsWith($own + '&')
            )
        })
    $devices = @($matched | Group-Object { [string]$_.DeviceId })
    if ($devices.Count -ne 1) { return $null }
    $matched[0]
}

# The id of a device's card - the same as the Drivers check's Get-DeviceCardId (a test holds the two the same): a hash
# of the Device ID, never the ID itself. Kept here because the Drivers step's job loads only this file.
function Get-DriverDeviceCardKey {
    param([string]$DeviceId)
    if (-not $DeviceId) { return $null }
    $md5 = [Security.Cryptography.MD5]::Create()
    'drv-' + (($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($DeviceId)) | Select-Object -First 5 | ForEach-Object { $_.ToString('x2') }) -join '')
}

<#
    The devices with an error (Device Manager code not 0), as Find-DeviceDriverOffers needs them: the card id, the
    Hardware and Compatible IDs, the code and whether it is connected. The Device ID only makes the card id and is
    dropped; the IDs are used for the match in this job and never leave it.
#>
function Get-ErrorDeviceIds {
    @(Get-CimInstance -ClassName Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' -Property DeviceID, HardwareID, CompatibleID, ConfigManagerErrorCode, Present -ErrorAction Stop |
            ForEach-Object {
                [pscustomobject]@{
                    CardId        = Get-DriverDeviceCardKey -DeviceId ([string]$_.DeviceID)
                    HardwareIds   = @($_.HardwareID | Where-Object { $_ } | ForEach-Object { [string]$_ })
                    CompatibleIds = @($_.CompatibleID | Where-Object { $_ } | ForEach-Object { [string]$_ })
                    Code          = [int]$_.ConfigManagerErrorCode
                    Present       = $(if ($null -ne $_.Present) { [bool]$_.Present } else { $null })
                }
            })
}

<#
    Which device with an error an offered update is for. Pure. -Devices: CardId (the device card's id, never the Device
    ID itself), HardwareIds, CompatibleIds, Code, Present - read in the Drivers step's job and dropped there: only the
    pairs below leave it, so no hardware ID of a device reaches the facts, the cards, the ticket or the report.
    The update's DriverHardwareID is the ID Windows Update matched the driver to, so it is compared EXACTLY (no case):
      exact       one of the device's own Hardware IDs (every level of detail is in that list already)
      compatible  only one of its Compatible IDs: a generic driver - a weaker match, told so on the card
    A device that is not connected now (code 45, or not present) has no card and is left out. An update without a
    DriverHardwareID is tied to nothing. Returns one pair per update and device: UpdateId, CardId, Match.
#>
function Find-DeviceDriverOffers {
    param([object[]]$Updates, [object[]]$Devices)
    $present = @($Devices | Where-Object { $_ -and $_.CardId -and [int]$_.Code -ne 45 -and $_.Present -ne $false })
    foreach ($update in @($Updates | Where-Object { $_ -and $_.Id -and $_.HardwareId })) {
        $id = ([string]$update.HardwareId).Trim()
        foreach ($device in $present) {
            # -contains compares strings without case, as Windows does with device IDs
            $match = if (@($device.HardwareIds | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() }) -contains $id) { 'exact' }
            elseif (@($device.CompatibleIds | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() }) -contains $id) { 'compatible' }
            else { $null }
            if ($match) { [pscustomobject]@{ UpdateId = [string]$update.Id; CardId = [string]$device.CardId; Match = $match } }
        }
    }
}

# One offered driver update (IUpdate + IWindowsDriverUpdate) as plain values.
function ConvertTo-DriverUpdateFact {
    param([Parameter(Mandatory)]$Update)
    $title = [string]$Update.Title
    [pscustomobject]@{
        Id           = [string]$Update.Identity.UpdateID
        Title        = $title
        Model        = [string]$Update.DriverModel
        Manufacturer = [string]$Update.DriverManufacturer
        Provider     = [string]$Update.DriverProvider
        Class        = [string]$Update.DriverClass
        HardwareId   = [string]$Update.DriverHardwareID
        Version      = Get-DriverTitleVersion -Title $title
        Date         = Get-ValueOrNull $(if ($Update.DriverVerDate -is [datetime]) { $Update.DriverVerDate } else { $null })
        Current      = $null
        ForDevices   = @()      # the devices with an error it is for: card id + match (Find-DeviceDriverOffers)
    }
}

<#
    Facts: Error = why Windows Update could not be asked (offline, service off, policy, failure) - then nothing else is
    known, and the card says "Not checked". ResultCode = the Agent's own (2 = succeeded, 3 = succeeded with errors).
    Updates = the driver updates Windows Update offers, each with Current = the installed driver it is for, or $null,
    and ForDevices = the devices with an error it is for (card id + exact / compatible; read only when something is
    offered). DevicesError = the devices could not be read: the offers stay, only the tie to the devices is not known.
#>
function Get-DriverUpdateFacts {
    param([bool]$Online = $true)
    $facts = [pscustomobject]@{ Online = $Online; Error = $null; ResultCode = $null; Updates = @(); InstalledError = $null; DevicesError = $null }
    try {
        $result = (New-DriverUpdateSearcher -Online $Online).Search($script:DriverUpdateCriteria)
        $facts.ResultCode = [int]$result.ResultCode
        if ($facts.ResultCode -notin 2, 3) {
            $facts.Error = "Windows Update search ended with result code $($facts.ResultCode)"
            return $facts
        }
        $facts.Updates = @(foreach ($update in @($result.Updates)) { if ($update) { ConvertTo-DriverUpdateFact -Update $update } })
    }
    catch {
        $code = $_.Exception.HResult
        $facts.Error = $(if ($code) { '0x{0:X8}: {1}' -f $code, $_.Exception.Message } else { $_.Exception.Message })
        $facts.Updates = @()
        return $facts
    }
    if (-not $facts.Updates.Count) { return $facts }
    try {
        $installed = @(Get-InstalledDriverList)
        foreach ($update in $facts.Updates) { $update.Current = Get-ValueOrNull (Find-InstalledDriver -HardwareId $update.HardwareId -Installed $installed) }
    }
    catch { $facts.InstalledError = $_.Exception.Message }      # only "current" is then not known; the offers stay
    try {
        $pairs = @(Find-DeviceDriverOffers -Updates $facts.Updates -Devices @(Get-ErrorDeviceIds))
        foreach ($update in $facts.Updates) {
            $update.ForDevices = @($pairs | Where-Object { $_.UpdateId -eq $update.Id } | ForEach-Object { [pscustomobject]@{ CardId = $_.CardId; Match = $_.Match } })
        }
    }
    catch { $facts.DevicesError = $_.Exception.Message }        # the offers stay; only which device they are for is not known
    $facts
}
