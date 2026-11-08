<#
    Shared set-up for all tests: loads PC Scanner WITHOUT starting the window (dot-sourcing only
    defines the functions) and builds fake "facts" - the same shape the background collectors return,
    so the decision functions (ConvertTo-*Results) can be tested without touching this PC.

    Logs, settings and reports of the test run go to a temporary folder, never to logs\ / reports\.
#>

$script:RepoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $script:RepoRoot 'src\PCScanner.ps1')
$ErrorActionPreference = 'Continue'      # PCScanner.ps1 sets Stop for the app; Pester reports errors itself

$script:TestTemp = Join-Path $env:TEMP 'PCScanner-tests'
if (-not (Test-Path $script:TestTemp)) { New-Item -ItemType Directory -Path $script:TestTemp | Out-Null }
$script:Paths.Logs = Join-Path $script:TestTemp 'logs'
$script:Paths.Reports = Join-Path $script:TestTemp 'reports'
$script:Paths.Settings = Join-Path $script:TestTemp 'settings.json'
$script:Paths.Audit = Join-Path $script:TestTemp 'audit'
Set-Language -Code 'en'
$script:Profile = 'work'
$script:FixedNow = Get-Date '2026-10-28 12:00'

# Only the result cards of one id (or all) - most tests look at a single card.
function Get-Card {
    param([object[]]$Results, [string]$Id)
    @($Results | Where-Object { -not $Id -or $_.Id -eq $Id })[0]
}

# ---------- fake facts, one builder per check ----------

function New-DiskFacts {
    param([double]$FreeGB, [double]$SizeGB, [object]$Temperature = 40, [object]$Wear = 5)
    [pscustomobject]@{
        Warnings = @(); Errors = @{}
        Volumes  = @([pscustomobject]@{ drive = 'C:'; label = 'OS'; sizeGB = $SizeGB; freeGB = $FreeGB; freePercent = 100 * $FreeGB / $SizeGB })
        Physical = @([pscustomobject]@{
                Id = '0'; Name = 'Test SSD'; MediaType = 'SSD'; BusType = 'NVMe'; Health = 'Healthy'; Status = 'OK'; SizeGB = $SizeGB; Drives = 'C:'
                Reliability = [pscustomobject]@{ Temperature = $Temperature; TemperatureMax = 55; Wear = $Wear; PowerOnHours = 1000 }
            })
    }
}

function New-BatteryFacts {
    param([object]$Health, [switch]$NoBattery)
    if ($NoBattery) { return [pscustomobject]@{ Present = $false; Note = $null } }
    [pscustomobject]@{ Present = $true; Health = $Health; FullWh = 50 * $Health / 100; DesignWh = 50; Cycles = 300; Name = 'Test battery'; Source = 'wmi'; Error = $null; Note = $null; ReportFile = $null }
}

function New-DefenderFacts {
    param([int]$SignatureDays = 0, [object]$QuickScanDays = 1, [string[]]$OtherAv = @(), [bool]$RealTime = $true)
    [pscustomobject]@{
        OtherAv = $OtherAv; OtherAvError = $null; StatusError = $null; ThreatsError = $null; Threats = @()
        Policy  = [pscustomobject]@{ DefenderOff = $false; RealtimeOff = $false }
        Now     = $script:FixedNow
        Status  = [pscustomobject]@{
            Mode = 'Normal'; Antivirus = $true; RealTime = $RealTime; Tamper = $true; SigVersion = '1.0'
            SigUpdated   = $script:FixedNow.AddDays(-$SignatureDays)
            QuickScanEnd = $(if ($null -ne $QuickScanDays) { $script:FixedNow.AddDays(-$QuickScanDays) })
        }
    }
}

function New-UpdateFacts {
    param([int]$DaysSinceUpdate)
    [pscustomobject]@{
        Now = $script:FixedNow; HotFix = [pscustomobject]@{ Date = $script:FixedNow.AddDays(-$DaysSinceUpdate); Id = 'KB0000001' }; History = $null
        HotFixError = $null; HistoryError = $null; RebootWu = $false; RebootCbs = $false; RebootError = $null
        Service = [pscustomobject]@{ Status = 'Running'; StartType = 'Manual' }; ServiceError = $null
    }
}

# 4 pings per internet target (8 in total), like the real check.
function New-NetworkFacts {
    param([string]$IPv4 = '192.168.1.20', [int]$Lost = 0, [int]$AvgMs = 20, [object]$Signal = 80, [string]$Type = 'wifi')
    $lost1 = [math]::Min($Lost, 4); $lost2 = $Lost - $lost1
    [pscustomobject]@{
        Errors  = @{}; RemoteSkipped = $false
        Primary = [pscustomobject]@{ Name = 'Wi-Fi'; Description = 'Test adapter'; Type = $Type; LinkSpeed = '1 Gbps'; Index = 9; IPv4 = $IPv4; Gateway = '192.168.1.1'; Dns = @('192.168.1.1') }
        Wifi    = [pscustomobject]@{ Ssid = 'TestNet'; SignalPercent = $Signal }
        Gateway = [pscustomobject]@{ Target = '192.168.1.1'; Sent = 4; Received = 4; AvgMs = 2 }
        Internet = @(
            [pscustomobject]@{ Target = '1.1.1.1'; Sent = 4; Received = 4 - $lost1; AvgMs = $AvgMs; Error = '' }
            [pscustomobject]@{ Target = '8.8.8.8'; Sent = 4; Received = 4 - $lost2; AvgMs = $AvgMs; Error = '' }
        )
        Dns = [pscustomobject]@{ Ok = $true; Name = 'microsoft.com'; Addresses = @('1.2.3.4'); Ms = 20; Error = $null }
    }
}

function New-TimeFacts {
    param([double]$OffsetSec)
    [pscustomobject]@{
        Server = 'time.windows.com'; OffsetSec = $OffsetSec; OffsetError = $null; Source = 'time.windows.com'; LastSync = 'today'
        Service = [pscustomobject]@{ Status = 'Running'; StartType = 'Manual' }; ServiceError = $null
    }
}

function New-StabilityFacts {
    param([int[]]$BsodDaysAgo = @(), [int[]]$ShutdownDaysAgo = @())
    [pscustomobject]@{
        Days = 30; Since = $script:FixedNow.AddDays(-30); Now = $script:FixedNow; EventsError = $null
        BugChecks = @($BsodDaysAgo | ForEach-Object { [pscustomobject]@{ Time = $script:FixedNow.AddDays(-$_); Code = '0x0000009f' } })
        Shutdowns = @($ShutdownDaysAgo | ForEach-Object { [pscustomobject]@{ Time = $script:FixedNow.AddDays(-$_); Id = 41 } })
        DumpCount = 0; DumpNewest = $null; DumpFolder = 'C:\Windows\Minidump'; DumpsError = $null
    }
}

function New-EncryptionFacts {
    param([string]$Status, [bool]$Protected, [bool]$IsHome = $false, [bool]$IsLaptop = $true)
    [pscustomobject]@{ Drive = 'C:'; Edition = $(if ($IsHome) { 'Core' } else { 'Professional' }); IsHome = $IsHome; IsLaptop = $IsLaptop; Source = 'cmdlet'; Status = $Status; Protected = $Protected; Percent = 100; Error = $null }
}

function New-JoinFacts {
    param([string]$Domain, [bool]$Entra, [bool]$Registered, [object]$ChannelOk = $null)
    [pscustomobject]@{ Domain = $Domain; Workgroup = $(if ($Domain) { $null } else { 'WORKGROUP' }); PartOfDomain = [bool]$Domain; EntraJoined = $Entra; Registered = $Registered; Tenant = 'Contoso'; DsregError = $null; ChannelOk = $ChannelOk; ChannelError = $null }
}
