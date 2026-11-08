<#
    Data collection for the Drivers / devices check. Read-only, BACKGROUND worker, built-in only.
    Lists only devices that Windows reports with a Device Manager error code (not 0).
#>

function Get-DeviceFacts {
    $devices = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' -ErrorAction Stop)
    [pscustomobject]@{
        Devices = @($devices | ForEach-Object {
                [pscustomobject]@{
                    Name     = $(if ($_.Name) { [string]$_.Name } else { [string]$_.DeviceID })
                    Class    = [string]$_.PNPClass
                    Code     = [int]$_.ConfigManagerErrorCode
                    DeviceId = [string]$_.DeviceID
                }
            })
    }
}
