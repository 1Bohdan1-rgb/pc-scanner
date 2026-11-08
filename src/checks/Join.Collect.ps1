<#
    Data collection for the Domain / Entra join check. Read-only, BACKGROUND, built-in only.
    PRIVACY: only the join state and the tenant / domain NAME are kept. dsregcmd also prints device
    IDs, tenant IDs and account names - those lines are never parsed, returned or logged.
#>

function Get-JoinFacts {
    $facts = [pscustomobject]@{
        Domain = $null; Workgroup = $null; PartOfDomain = $false
        EntraJoined = $false; DomainJoinedDsreg = $false; Registered = $false; Tenant = $null
        DsregError = $null
        ChannelOk = $null; ChannelError = $null
    }
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
    $facts.PartOfDomain = [bool]$cs.PartOfDomain
    if ($cs.PartOfDomain) { $facts.Domain = [string]$cs.Domain } else { $facts.Workgroup = [string]$cs.Workgroup }

    try {
        $wanted = 'AzureAdJoined', 'DomainJoined', 'WorkplaceJoined', 'TenantName', 'WorkplaceTenantName'
        $status = @{}
        foreach ($line in @(& "$env:SystemRoot\System32\dsregcmd.exe" /status 2>$null)) {
            if ([string]$line -match '^\s*([A-Za-z]+)\s*:\s*(.*?)\s*$' -and $wanted -contains $Matches[1] -and -not $status.ContainsKey($Matches[1])) {
                $status[$Matches[1]] = $Matches[2]
            }
        }
        $facts.EntraJoined = $status['AzureAdJoined'] -eq 'YES'
        $facts.DomainJoinedDsreg = $status['DomainJoined'] -eq 'YES'
        $facts.Registered = $status['WorkplaceJoined'] -eq 'YES'
        $facts.Tenant = @($status['TenantName'], $status['WorkplaceTenantName'] | Where-Object { $_ })[0]
    }
    catch { $facts.DsregError = $_.Exception.Message }

    # Secure channel to the domain controller: only meaningful (and only possible) on domain members
    # Away from the office (no VPN) no domain controller answers, and Test-ComputerSecureChannel would
    # report "broken" - so first check that one is reachable; otherwise the channel is "not checked".
    if ($facts.PartOfDomain) {
        $dcReachable = $false
        try { [void][System.DirectoryServices.ActiveDirectory.Domain]::GetComputerDomain(); $dcReachable = $true } catch { }
        if (-not $dcReachable) { $facts.ChannelError = 'No domain controller reachable (not on the company network or VPN) - the secure channel cannot be tested from here.' }
        else {
            try { $facts.ChannelOk = [bool](Test-ComputerSecureChannel -ErrorAction Stop) }
            catch { $facts.ChannelError = $_.Exception.Message }
        }
    }
    return $facts
}
