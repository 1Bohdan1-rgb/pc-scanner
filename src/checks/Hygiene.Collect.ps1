<#
    Data collection for the "System hygiene" check. Read-only, BACKGROUND worker.
    Uses src\engine (Hide-UserText) and checks\Stability.Collect.ps1 (Read-SystemEvents).

      Services      automatic services that are stopped, without trigger-start and delayed ones
      Group policy  GroupPolicy 1129 / 1055 / 1058 in the System log: counts per event id
      MDM           dsregcmd /status: joined to Entra? an MDM address set? (yes / no)
      Certificates  computer certificates (LocalMachine\My) used to sign in to a network or VPN: when they expire

    PRIVACY: service names, counts, event ids, days. Event messages (they name domain controllers and accounts), the
    account a service runs as and its path are never read. Certificate subjects and issuers are compared in memory
    only and never returned; thumbprints and private keys are never read (HasPrivateKey is a yes / no property).
    The MDM address is reduced to yes / no; device and tenant IDs in dsregcmd's output are not parsed.
#>

# Automatic services that do their job at start-up and stop by themselves (exit code 0): stopped is their normal state.
# Same reason as delayed and trigger-start services. Seen on the development PC; add a name here when it is proven.
$script:SelfStoppingServices = @('^GoogleUpdater(Internal)?Service', '^Intel\(R\) TPM Provisioning Service$')

# Which of the stopped automatic services count. Pure: the input has Name, DisplayName, Delayed, Trigger, ExitCode.
function Test-ServiceNormallyStopped {
    param([Parameter(Mandatory)]$Service)
    $Service.Delayed -or $Service.Trigger -or @($script:SelfStoppingServices | Where-Object { [string]$Service.Name -match $_ }).Count -gt 0
}

function Select-StoppedServices {
    param([object[]]$Services)
    $counted = @(); $normal = 0
    foreach ($service in @($Services | Where-Object { $_ })) {
        if (Test-ServiceNormallyStopped -Service $service) { $normal++; continue }
        $counted += [pscustomobject]@{ Name = [string]$service.Name; DisplayName = [string]$service.DisplayName; ExitCode = [int]$service.ExitCode }
    }
    [pscustomobject]@{ Stopped = @($counted | Sort-Object DisplayName); NormalCount = $normal }
}

# The full list for "Show stopped services": all of them, with the start type and whether stopped is normal. Pure.
function ConvertTo-ServiceDetails {
    param([object[]]$Services)
    foreach ($service in @($Services | Where-Object { $_ })) {
        [pscustomobject]@{
            Name        = [string]$service.Name
            DisplayName = [string]$service.DisplayName
            StartType   = $(if ($service.Delayed) { 'delayed' } elseif ($service.Trigger) { 'trigger' } else { 'auto' })
            Normal      = [bool](Test-ServiceNormallyStopped -Service $service)
        }
    }
}

function Get-StoppedAutoServices {
    $services = @(Get-CimInstance -ClassName Win32_Service -Filter "StartMode='Auto' AND State='Stopped'" -Property Name, DisplayName, DelayedAutoStart, ExitCode -ErrorAction Stop)
    @($services | ForEach-Object {
            [pscustomobject]@{
                Name = [string]$_.Name; DisplayName = [string]$_.DisplayName; Delayed = [bool]$_.DelayedAutoStart; ExitCode = [int]$_.ExitCode
                Trigger = Test-Path -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$($_.Name)\TriggerInfo"
            }
        })
}

function Get-StoppedServiceFacts {
    Select-StoppedServices -Services @(Get-StoppedAutoServices)
}

# Counts per event id and the newest time: the messages are never read.
function Get-GroupPolicyFacts {
    param([int]$Days = 7)
    $events = @(Read-SystemEvents -Filter @{ ProviderName = 'Microsoft-Windows-GroupPolicy'; Id = 1129, 1055, 1058; StartTime = (Get-Date).AddDays(-$Days) })
    [pscustomobject]@{
        PartOfDomain = [bool](Get-CimInstance -ClassName Win32_ComputerSystem -Property PartOfDomain -ErrorAction Stop).PartOfDomain
        Days         = $Days
        Count        = $events.Count
        Newest       = Get-ValueOrNull $(if ($events.Count) { ($events | Sort-Object TimeCreated -Descending | Select-Object -First 1).TimeCreated })
        Ids          = @($events | Group-Object Id | Sort-Object Count -Descending | ForEach-Object { [pscustomobject]@{ Id = [int]$_.Name; Count = $_.Count } })
    }
}

# dsregcmd /status lines -> joined to Entra? an MDM address set? Pure. No other line is looked at.
function ConvertFrom-DsregStatus {
    param([string[]]$Lines)
    $entra = $false; $mdm = $false
    foreach ($line in @($Lines)) {
        if ($line -match '^\s*AzureAdJoined\s*:\s*(\S+)') { $entra = $Matches[1] -eq 'YES' }
        elseif ($line -match '^\s*MdmUrl\s*:\s*\S') { $mdm = $true }
    }
    [pscustomobject]@{ EntraJoined = $entra; MdmUrlSet = $mdm }
}

function Get-MdmFacts {
    ConvertFrom-DsregStatus -Lines @(& "$env:SystemRoot\System32\dsregcmd.exe" /status 2>$null)
}

<#
    Pure. A certificate counts when it can sign this PC in to a network or VPN: it has a private key, is issued by a CA
    (not self-signed), allows client authentication (or has no purpose list at all), and is not one of Entra's
    MS-Organization certificates, which Windows renews by itself every day.
    Expiring: within -WarningDays, or expired less than -IgnoreDays ago (older ones are leftovers), and no certificate
    for the same subject lasts longer than that (Windows renewed it and keeps the old one).
    Input: Subject, Issuer, NotAfter, HasPrivateKey, Purposes. Output: numbers only.
#>
function Select-ExpiringCertificates {
    param([object[]]$Certificates, [datetime]$Now, [int]$WarningDays = 30, [int]$IgnoreDays = 90)
    $clientAuth = '1.3.6.1.5.5.7.3.2'
    $counted = @($Certificates | Where-Object {
            $_ -and $_.HasPrivateKey -and $_.Subject -ne $_.Issuer -and [string]$_.Issuer -notmatch 'MS-Organization-' -and
            (-not @($_.Purposes).Count -or @($_.Purposes) -contains $clientAuth)
        })
    $limit = $Now.AddDays($WarningDays)
    $expiring = @(foreach ($cert in $counted) {
            if ($cert.NotAfter -gt $limit -or $cert.NotAfter -lt $Now.AddDays(-$IgnoreDays)) { continue }
            $subject = [string]$cert.Subject
            $renewed = $subject -and @($counted | Where-Object { [string]$_.Subject -eq $subject -and $_.NotAfter -gt $limit }).Count -gt 0
            if (-not $renewed) { [int][math]::Floor(($cert.NotAfter - $Now).TotalDays) }
        })
    [pscustomobject]@{
        Total       = $counted.Count
        Expiring    = @($expiring | Where-Object { $_ -ge 0 }).Count
        Expired     = @($expiring | Where-Object { $_ -lt 0 }).Count
        SoonestDays = Get-ValueOrNull $(if (@($expiring | Where-Object { $_ -ge 0 }).Count) { [int](@($expiring | Where-Object { $_ -ge 0 }) | Measure-Object -Minimum).Minimum })
    }
}

function Get-MachineCertificateFacts {
    param([int]$WarningDays = 30, [int]$IgnoreDays = 90)
    $store = New-Object Security.Cryptography.X509Certificates.X509Store 'My', 'LocalMachine'
    $store.Open('ReadOnly,OpenExistingOnly')
    try {
        $certificates = @(foreach ($cert in $store.Certificates) {
                [pscustomobject]@{
                    Subject = [string]$cert.Subject; Issuer = [string]$cert.Issuer; NotAfter = $cert.NotAfter; HasPrivateKey = [bool]$cert.HasPrivateKey
                    Purposes = @($cert.Extensions | Where-Object { $_ -is [Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension] } |
                            ForEach-Object { $_.EnhancedKeyUsages | ForEach-Object { $_.Value } })
                }
            })
    }
    finally { $store.Close() }
    Select-ExpiringCertificates -Certificates $certificates -Now (Get-Date) -WarningDays $WarningDays -IgnoreDays $IgnoreDays
}

function Get-HygieneFacts {
    param([int]$EventDays = 7, [int]$CertWarningDays = 30, [int]$CertIgnoreDays = 90)
    $facts = [pscustomobject]@{ Services = $null; GroupPolicy = $null; Mdm = $null; Certificates = $null; Errors = @{} }
    $parts = [ordered]@{
        services     = { $facts.Services = Get-StoppedServiceFacts }
        grouppolicy  = { $facts.GroupPolicy = Get-GroupPolicyFacts -Days $EventDays }
        mdm          = { $facts.Mdm = Get-MdmFacts }
        certificates = { $facts.Certificates = Get-MachineCertificateFacts -WarningDays $CertWarningDays -IgnoreDays $CertIgnoreDays }
    }
    foreach ($name in $parts.Keys) {
        try { & $parts[$name] } catch { $facts.Errors[$name] = Hide-UserText $_.Exception.Message }
    }
    $facts
}
