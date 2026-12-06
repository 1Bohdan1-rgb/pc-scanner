<#
    ScanContext: where a scan's results come from and who asked for it. It travels with the results, so the report and
    the fix gate never have to guess from the PC they happen to run on.

      Source        Local, Remote or Agent
      TargetHost    the scanned PC's name
      TargetIP      its address; $null for Local
      OperatorUser  the account that started the scan
      OperatorHost  the PC it was started from
      StartedAt     when
      Elevated      whether the scan ran with Administrator rights
      Consent       the answer of the person at the target (Request-TargetConsent); $null for Local
#>

function New-ScanContext {
    param(
        [ValidateSet('Local', 'Remote', 'Agent')][string]$Source = 'Local',
        [string]$TargetHost,
        [string]$TargetIP,
        [string]$OperatorUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name,
        [string]$OperatorHost = $env:COMPUTERNAME,
        [datetime]$StartedAt = (Get-Date),
        [object]$Elevated,
        [string]$Consent
    )
    if ($Source -ne 'Local' -and -not $TargetHost) { throw 'A remote scan needs the name of its target.' }
    if ($Source -eq 'Local' -and $TargetIP) { throw 'A local scan has no target address.' }
    [pscustomobject]@{
        Source       = $Source
        TargetHost   = $(if ($Source -eq 'Local' -and -not $TargetHost) { $OperatorHost } else { $TargetHost })
        TargetIP     = $(if ($TargetIP) { $TargetIP } else { $null })
        OperatorUser = $OperatorUser
        OperatorHost = $OperatorHost
        StartedAt    = $StartedAt
        Elevated     = $(if ($null -ne $Elevated) { [bool]$Elevated } else { [bool](Test-IsAdmin) })
        ScanId       = [guid]::NewGuid().ToString()
        Consent      = $(if ($Consent) { $Consent } else { $null })
    }
}

# The context of what is on screen: the running scan, else the last one. $null before the first scan.
function Get-ActiveScanContext {
    if ($script:IsScanning -and $script:ScanState) { return $script:ScanState.Context }
    if ($script:LastScan) { return $script:LastScan.Context }
    $null
}

# Do the results on screen describe the PC PC Scanner runs on? Before the first scan there is nothing else on screen.
function Test-ScanIsThisPc {
    param($Context = (Get-ActiveScanContext))
    if ($null -eq $Context) { return $true }
    $Context.Source -eq 'Local'
}

# The gate for fixes: they change the PC PC Scanner runs on, so they are allowed only for results of that same PC.
# Anything but Local is blocked, also a source not known yet. Agent stays blocked until v3 builds its protections.
function Test-FixesAllowed {
    param($Context = (Get-ActiveScanContext))
    Test-ScanIsThisPc -Context $Context
}

# Did the scan these cards come from run with Administrator rights? (No scan: this process.)
function Test-ScanHadRights {
    $context = Get-ActiveScanContext
    if ($context -and $context.PSObject.Properties['Elevated'] -and $null -ne $context.Elevated) { return [bool]$context.Elevated }
    [bool](Test-IsAdmin)
}

# A text that blames missing rights has a twin "<key>Elevated" that does not: with the rights there they were not the reason.
function Get-RightsTextKey {
    param([Parameter(Mandatory)][string]$Key, [bool]$HadRights = (Test-ScanHadRights))
    if ($HadRights) { "${Key}Elevated" } else { $Key }
}
