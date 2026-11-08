<#
    REAL check: Domain / Entra join. Read-only. Facts: Get-JoinFacts (Join.Collect.ps1).
    Shows only the join state and the tenant / domain name (no device IDs, no account names).
      join-1   Entra joined / Hybrid joined / Domain joined / Workplace registered (BYOD) / Workgroup
               domain member whose secure channel to the domain fails: Critical
    Profile "home": one Info card only (no secure channel verdict, no grey card), group policy tool hidden.
#>

$script:JoinCommands = @{
    State   = "dsregcmd /status | Select-String 'AzureAdJoined|DomainJoined|WorkplaceJoined|TenantName|DomainName'"
    Channel = 'Test-ComputerSecureChannel'
}

function ConvertTo-JoinResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:JoinCommands
    if ($Facts.DsregError) { Write-Log "dsregcmd /status unavailable: $($Facts.DsregError)" }
    $textArgs = @{
        domain    = $Facts.Domain
        workgroup = $Facts.Workgroup
        tenant    = $(if ($Facts.Tenant) { $Facts.Tenant } else { '@disk.unknown' })
    }
    $new = { param($Severity, $Key, $Command) New-ScanResult -Id 'join-1' -CheckId 'identity' -Severity $Severity -TextKey $Key -Command $Command -TextArgs $textArgs }

    if ($script:Profile -eq 'home') {
        $key = if ($Facts.PartOfDomain -and $Facts.EntraJoined) { 'joinHybrid' }
        elseif ($Facts.PartOfDomain) { 'joinDomain' }
        elseif ($Facts.EntraJoined) { 'joinEntra' }
        elseif ($Facts.Registered) { 'joinRegistered' }
        else { 'joinWorkgroup' }
        return (& $new 'Info' $key $cmd.State)
    }

    if ($Facts.PartOfDomain) {
        $key = if ($Facts.EntraJoined) { 'joinHybrid' } else { 'joinDomain' }
        if ($Facts.ChannelError) {
            & $new 'OK' $key $cmd.State
            New-CheckFailedResult -CheckId 'identity' -Id 'join-2-error' -PartKey 'join.part.channel' -Message $Facts.ChannelError -Command $cmd.Channel
        }
        elseif ($Facts.ChannelOk -eq $false) { & $new 'Critical' 'joinChannelBroken' $cmd.Channel }
        else { & $new 'OK' $key "$($cmd.State); $($cmd.Channel)" }
        return
    }
    if ($Facts.EntraJoined) { return (& $new 'OK' 'joinEntra' $cmd.State) }
    if ($Facts.Registered) { return (& $new 'OK' 'joinRegistered' $cmd.State) }
    & $new 'OK' 'joinWorkgroup' $cmd.State
}

# Group policy only exists for domain members (domain or hybrid joined); hidden in the Home profile.
function Test-PolicyAvailable {
    if ($script:Profile -eq 'home') { return $false }
    $c = (Get-SystemInfo).Computer
    return [bool]($c -and $c.Domain)
}
