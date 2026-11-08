<#
    Where the app meets the remote module (src\remote: scanning another PC, the operator console, fixes through an
    agent). That module is private and is not in the public edition: PCScanner.ps1 loads it only when the folder is
    there ($script:Edition), and it then redefines every function below.

    Without it, these stand in, and each one fails closed: another PC's scan is refused, no fix goes anywhere but
    this PC, and nothing is written about other PCs. A scan of THIS PC never comes here.
#>

# Factor A and factor B of a scan of another PC (Start-Scan asks both for anything not local). Without the module: no.
function Assert-OperatorAuthorized {
    param([Parameter(Mandatory)]$Context)
    throw '@scan.otherPcUnavailable'
}

function Assert-TargetConsent {
    param([Parameter(Mandatory)]$Context)
    throw '@scan.otherPcUnavailable'
}

# The overview of another PC, for the header and the report: never this PC's values in its place.
function Get-TargetSystemInfo {
    [pscustomobject]@{ Computer = $null; ComputerError = 'not read'; Windows = $null; WindowsError = 'not read'; Battery = $null; BatteryError = 'not read'; Network = $null; disks = @(); diskError = 'not read' }
}

# Fixes on another PC, through its agent.
function Test-AgentFixContext {
    param($Context)
    $false
}

function Get-AgentOfferedFixes {
    param([Parameter(Mandatory)]$Result)
}

function Invoke-AgentFix {
    param([Parameter(Mandatory)][string]$FixId, [string]$ResultId)
    throw "Fix '$FixId' cannot run on another PC: this edition has no remote module."
}

function Start-AgentFixRun {
    param([Parameter(Mandatory)]$Context, [switch]$EnableProtection)
    throw "Fix '$($Context.Fix.Id)' cannot run on another PC: this edition has no remote module."
}

# A scan of another PC has ended (its audit line). Nothing to do here.
function Complete-RemoteScan {
    param([Parameter(Mandatory)]$State, [object[]]$Results)
}

# PC Scanner is closing: end any connection to another PC.
function Stop-RemoteWork { }

# At start-up, after the window is built: the module adds its buttons (Add-ScanPanelButton) and reads its settings.
function Initialize-RemoteModule {
    param([Parameter(Mandatory)][hashtable]$Settings)
}

# Its values for settings.json, saved next to language and profile.
function Get-RemoteSettings {
    @{}
}
