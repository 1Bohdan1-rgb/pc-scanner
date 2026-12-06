<#
    Data collection for the Drivers / devices check. Read-only, BACKGROUND worker, built-in only.
    Lists only devices that Windows reports with a Device Manager error code (not 0), with Present (Windows 10+:
    is the device connected right now; $null when Windows does not report it).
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
                    Present  = $(if ($null -ne $_.Present) { [bool]$_.Present } else { $null })      # $false = not connected right now
                }
            })
    }
}
