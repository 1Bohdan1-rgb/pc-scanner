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
# the files PC Scanner and the guardian keep next to Start.bat: never the real ones (a test run once overwrote the real
# guardian-state.json with test times); TestIsolation.Tests.ps1 checks that nothing writable points there
$script:Paths.StartupChanges = Join-Path $script:TestTemp 'startup-changes.json'
$script:Paths.Acknowledged = Join-Path $script:TestTemp 'acknowledged.json'
$script:Paths.GuardianState = Join-Path $script:TestTemp 'guardian-state.json'
$script:Paths.GuardianRequest = Join-Path $script:TestTemp 'guardian-open.json'
Set-Language -Code 'en'
# No test changes this PC through a step's own process (mocks do not reach into one): by default that process gets code
# that does nothing and ends before it is told "go". A test that needs one gives it harmless code of its own.
# The "a change is running" mark is a key of this test run's own in HKCU, never the real one.
$script:FixStepSource = 'function Start-StepCall { }'
# PRO is LOCKED in the tests, whatever this PC has (an owner key, PCSCANNER_DEMO_UNLOCK): ProUnlock.Tests.ps1 and the
# tests of a PRO action open it themselves
[Environment]::SetEnvironmentVariable('PCSCANNER_DEMO_UNLOCK', $null)
$script:ProUnlock = [pscustomobject]@{ Unlocked = $false; Source = $null; Detail = 'locked for the tests' }
# The live switches are ON in the release (Guardian's Task Scheduler start, the safe driver install): OFF in the tests,
# whatever src says - no test registers a task or installs a driver on this PC. A test of the switched-on path turns
# its switch on around its stand-ins (a file that loads Fix.Run.ps1 itself sets SafeDriverInstallLive again: those mock
# Test-SafeDriverInstallLive, SafeDriverUpdate.Tests.ps1 turns it off where it checks the "off" path).
$script:SchedulerRegisterLive = $false
$script:SafeDriverInstallEnabled = $false
$script:SafeDriverInstallLive = $false
# the Premium licence of the tests: in their own folder, never this PC's (src\premium\License.ps1)
$script:PremiumStorePath = Join-Path $script:TestTemp 'premium-licence.dat'
$script:FixGateName = "Software\PCScanner-tests-gate-$PID"
$script:FixGateMachine = $false
$script:Profile = 'work'
$script:FixedNow = Get-Date '2026-10-28 12:00'

# A developer file (tools\, installer\, src\remote, .gitignore, assets\pcscanner.svg): the public copy does not have it
# (tools\Export-Public.ps1 -RunTests runs the tests there), so what reads it is skipped there - "not in this edition".
function Test-DevFile {
    param([Parameter(Mandatory)][string]$Relative)
    Test-Path -LiteralPath (Join-Path $script:RepoRoot $Relative)
}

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
    # Protectors: the count the cmdlet reports (a suspended drive still has its protectors; 0 = waiting for activation)
    # SuspendCount: restarts left before a suspended drive resumes by itself (0 = until resumed by hand; $null = not read)
    param([string]$Status, [bool]$Protected, [bool]$IsHome = $false, [bool]$IsLaptop = $true, [object]$Protectors = 1, [object]$SuspendCount = $null)
    [pscustomobject]@{ Drive = 'C:'; Edition = $(if ($IsHome) { 'Core' } else { 'Professional' }); IsHome = $IsHome; IsLaptop = $IsLaptop; Source = 'cmdlet'; Status = $Status; Protected = $Protected; Protectors = $Protectors; SuspendCount = $SuspendCount; Percent = 100; Error = $null }
}

function New-JoinFacts {
    param([string]$Domain, [bool]$Entra, [bool]$Registered, [object]$ChannelOk = $null)
    [pscustomobject]@{ Domain = $Domain; Workgroup = $(if ($Domain) { $null } else { 'WORKGROUP' }); PartOfDomain = [bool]$Domain; EntraJoined = $Entra; Registered = $Registered; Tenant = 'Contoso'; DsregError = $null; ChannelOk = $ChannelOk; ChannelError = $null }
}
