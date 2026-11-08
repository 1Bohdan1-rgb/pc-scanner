<#
    REAL check: System hygiene. Read-only. Facts: Get-HygieneFacts (Hygiene.Collect.ps1). The same in both profiles.
      hyg-1-services  automatic services that are stopped (not trigger-start, delayed or self-stopping ones) = Warning
      hyg-2-gpo       GroupPolicy 1129 / 1055 / 1058 in hygiene.eventDays = Info; none on a domain PC = OK; no card otherwise
      hyg-3-mdm       only on Entra-joined PCs: an MDM address set or not = Info
      hyg-4-certs     a computer certificate expires within hygiene.certWarningDays, or has just expired = Warning
    "Start a stopped automatic service" needs your decision, per service; nothing here is in "Fix all safe issues".
    PRIVACY: service names, counts, event ids and days only.
#>

$script:HygieneLimits = @{
    EventDays       = [int](Get-Threshold 'hygiene.eventDays')
    CertWarningDays = [int](Get-Threshold 'hygiene.certWarningDays')
    CertIgnoreDays  = [int](Get-Threshold 'hygiene.certExpiredIgnoreDays')
}

$script:HygieneCommands = @{
    Services = "Get-CimInstance Win32_Service -Filter ""StartMode='Auto' AND State='Stopped'"" | Where-Object { -not `$_.DelayedAutoStart -and -not (Test-Path ""HKLM:\SYSTEM\CurrentControlSet\Services\`$(`$_.Name)\TriggerInfo"") } | Select-Object Name, DisplayName, ExitCode"
    Gpo      = "Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-GroupPolicy'; Id = 1129, 1055, 1058; StartTime = (Get-Date).AddDays(-DAYS) } | Group-Object Id | Select-Object Name, Count"
    Mdm      = "dsregcmd /status | Select-String 'AzureAdJoined'; (dsregcmd /status | Select-String 'MdmUrl') -ne `$null"
    Certs    = 'Get-ChildItem Cert:\LocalMachine\My | Where-Object HasPrivateKey | Sort-Object NotAfter | Select-Object NotAfter, EnhancedKeyUsageList'
}

# "Print Spooler, Contoso VPN Agent (exit 1067)"
function Format-StoppedServices {
    param([object[]]$Services)
    (@($Services | ForEach-Object { if ($_.ExitCode) { '{0} (exit {1})' -f $_.DisplayName, $_.ExitCode } else { $_.DisplayName } }) -join ', ')
}

function ConvertTo-HygieneResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:HygieneCommands
    $gpoCommand = $cmd.Gpo.Replace('DAYS', [string]$script:HygieneLimits.EventDays)
    $new = { param($Id, $Severity, $Key, $Command, $TextArgs = @{}) New-ScanResult -Id $Id -CheckId 'hygiene' -Severity $Severity -TextKey $Key -Command $Command -TextArgs $TextArgs }
    $failed = { param($Part, $Id, $Command) New-CheckFailedResult -CheckId 'hygiene' -Id "$Id-error" -PartKey "hyg.part.$Part" -Message $Facts.Errors[$Part] -Command $Command }

    # 1. automatic services that are stopped
    if ($Facts.Errors['services']) { & $failed 'services' 'hyg-1' $cmd.Services }
    else {
        $stopped = @($Facts.Services.Stopped)
        $serviceArgs = @{ count = $stopped.Count; normal = [int]$Facts.Services.NormalCount; list = (Format-StoppedServices -Services $stopped) }
        if ($stopped.Count) { & $new 'hyg-1-services' 'Warning' 'hygServicesStopped' $cmd.Services $serviceArgs }
        else { & $new 'hyg-1-services' 'OK' 'hygServicesOK' $cmd.Services $serviceArgs }
    }

    # 2. group policy errors (away from the office they are normal, so never more than Info)
    if ($Facts.Errors['grouppolicy']) { & $failed 'grouppolicy' 'hyg-2' $gpoCommand }
    else {
        $gpo = $Facts.GroupPolicy
        if ($gpo.Count) {
            & $new 'hyg-2-gpo' 'Info' 'hygGpoErrors' $gpoCommand @{
                count = [int]$gpo.Count; days = [int]$gpo.Days
                last  = $gpo.Newest.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
                ids   = (@($gpo.Ids | ForEach-Object { '{0} x{1}' -f $_.Id, $_.Count }) -join ', ')
            }
        }
        elseif ($gpo.PartOfDomain) { & $new 'hyg-2-gpo' 'OK' 'hygGpoNone' $gpoCommand @{ days = [int]$gpo.Days } }
    }

    # 3. Intune / MDM: only says something on a PC joined to Entra
    if ($Facts.Errors['mdm']) { & $failed 'mdm' 'hyg-3' $cmd.Mdm }
    elseif ($Facts.Mdm.EntraJoined) {
        & $new 'hyg-3-mdm' 'Info' $(if ($Facts.Mdm.MdmUrlSet) { 'hygMdmSet' } else { 'hygMdmNone' }) $cmd.Mdm
    }

    # 4. computer certificates
    if ($Facts.Errors['certificates']) { & $failed 'certificates' 'hyg-4' $cmd.Certs }
    else {
        $certs = $Facts.Certificates
        $certArgs = @{ total = [int]$certs.Total; expiring = [int]$certs.Expiring; expired = [int]$certs.Expired }
        if ([int]$certs.Expiring -gt 0) {
            $certArgs.days = [int]$certs.SoonestDays
            & $new 'hyg-4-certs' 'Warning' 'hygCertsExpiring' $cmd.Certs $certArgs
        }
        elseif ([int]$certs.Expired -gt 0) { & $new 'hyg-4-certs' 'Warning' 'hygCertsExpired' $cmd.Certs $certArgs }
        else { & $new 'hyg-4-certs' 'OK' 'hygCertsOK' $cmd.Certs $certArgs }
    }
}

# Services the last scan listed (for "Start a stopped automatic service"): @{ Name; DisplayName; ExitCode }.
function Get-LastStoppedServices {
    $facts = if ($script:CheckFacts) { $script:CheckFacts['hygiene'] } else { $null }
    if (-not $facts -or -not $facts.Services) { return @() }
    @($facts.Services.Stopped)
}
