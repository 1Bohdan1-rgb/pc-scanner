<#
    REAL check: Network and access (extends the Network card). Read-only. Facts: Get-AccessFacts (Access.Collect.ps1).
    Per-user settings (proxy, mapped drives) are read for the user signed in at the screen. The cards sit next to
    the Network cards (SortGroup 'network'); fixes re-check this category ('access').
      nac-1-proxy     WinHTTP proxy + the user's proxy / setup script (PAC). None = OK; a proxy that does not
                      answer = Warning; set by group policy = Info (no fix); set and answering = Info on a Work PC
                      (usually the company's proxy), Warning on a Home PC (leftover or malware)
      nac-2-drives    saved mapped drives: a file server that does not answer, or a letter now used by a local
                      drive = Warning; all fine = OK; none = Info
      nac-3-profile   a Public network (shares / printers hidden, firewall closed) = Warning on a Work PC, Info at home
      nac-4-hosts     hosts file: moved (DataBasePath changed) or entries for Microsoft / sign-in / security sites
                      = Warning; other entries = Info; none = OK. Counts only
      nac-5-dns       DNS set by hand to an unknown public server = Warning; a domain PC with public DNS set by hand
                      = Warning on a Work PC; other DNS set by hand = Info; from DHCP = OK. Counts only
      nac-6-vpn       VPN adapter connected without an address = Warning; otherwise Info (connected / installed / none)
    Away from the office (a domain PC with no network that Windows recognises as the domain network - NLA category
    DomainAuthenticated): a proxy or file server that only answers inside the company network is expected not to
    answer. Then a dead proxy (nac-1) and unreachable mapped drives (nac-2) are Info "away from the office network";
    a letter taken by a local drive stays a Warning. Elsewhere both are Warnings that may be accepted as "my setting".
    Every fix offered here needs your decision; none is in "Fix all safe issues" ('access' is on the batch never-list).
    PRIVACY: no SID or user name, share paths, hosts entries or DNS server addresses - counts, flags and letters.
#>

$script:AccessCommands = @{
    Proxy   = "netsh winhttp show proxy; Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' | Select-Object ProxyEnable, ProxyServer, AutoConfigURL"
    Drives  = 'Get-SmbMapping | Select-Object LocalPath, Status'
    Profile = 'Get-NetConnectionProfile | Select-Object InterfaceAlias, NetworkCategory'
    Hosts   = "(Get-Content `"`$env:SystemRoot\System32\drivers\etc\hosts`" | Where-Object { `$_ -notmatch '^\s*(#|$)' }).Count; (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters').DataBasePath"
    Dns     = 'Get-DnsClientServerAddress -AddressFamily IPv4 | Select-Object InterfaceAlias, ServerAddresses'
    Vpn     = 'Get-NetAdapter | Select-Object Name, InterfaceDescription, Status; Get-VpnConnection -AllUserConnection | Select-Object ConnectionStatus'
}

# Which account the per-user cards were read for (text key, follows a language switch).
function Get-UserSourceArg {
    param($User)
    $source = if ($User -and $User.Source) { [string]$User.Source } else { 'process' }
    "@usr.who.$source"
}

function Join-OrNone {
    param([object[]]$Items, [string]$None = '@nac.none')
    $list = @($Items | Where-Object { $_ })
    if ($list.Count) { $list -join ', ' } else { $None }
}

function ConvertTo-AccessResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:AccessCommands
    $homeProfile = $script:Profile -eq 'home'
    $who = Get-UserSourceArg -User $Facts.User
    $new = {
        param($Id, $Severity, $Key, $Command, $TextArgs = @{})
        New-ScanResult -Id $Id -CheckId 'access' -SortGroup 'network' -Severity $Severity -TextKey $Key -Command $Command -TextArgs $TextArgs
    }
    $failed = {
        param($Part, $Id, $Command)
        New-CheckFailedResult -CheckId 'access' -Id "$Id-error" -PartKey "nac.part.$Part" -Message $Facts.Errors[$Part] -Command $Command
    }

    # away from the office: a domain PC on no network Windows recognises as the domain's (unknown = not away)
    $connected = @($Facts.NetProfiles | Where-Object { $_ })
    $away = [bool]$Facts.Domain -and -not $Facts.Errors['profile'] -and $connected.Count -and -not @($connected | Where-Object { $_.Category -eq 'DomainAuthenticated' }).Count

    # 1. proxy
    if ($Facts.Errors['proxy']) { & $failed 'proxy' 'nac-1' $cmd.Proxy }
    else {
        $p = $Facts.Proxy
        $id = { param($e) '{0}:{1}' -f $e.Host, $e.Port }
        $all = @(@($p.WinHttp.Endpoints) + @($p.User.Endpoints) + @($p.User.PacEndpoint) | Where-Object { $_ })
        $dead = @($all | Where-Object { $p.Reachable[(& $id $_)] -eq $false } | ForEach-Object { & $id $_ } | Select-Object -Unique)
        $proxyArgs = @{
            winhttp    = Join-OrNone @($p.WinHttp.Endpoints | ForEach-Object { & $id $_ })
            user       = Join-OrNone @($p.User.Endpoints | ForEach-Object { & $id $_ })
            pac        = $(if ($p.User.Pac) { if ($p.User.PacEndpoint) { $p.User.PacEndpoint.Host } else { '@nac.pacLocal' } } else { '@nac.none' })
            dead       = Join-OrNone $dead
            who        = $who
            policy     = [bool]$p.Policy
            winhttpSet = [bool]$p.WinHttp.Set
            userSet    = [bool]$p.User.Set
        }
        if (-not $p.WinHttp.Set -and -not $p.User.Set) { & $new 'nac-1-proxy' 'OK' 'nacProxyNone' $cmd.Proxy $proxyArgs }
        elseif ($dead.Count -and $away) { & $new 'nac-1-proxy' 'Info' 'nacProxyAway' $cmd.Proxy $proxyArgs }
        elseif ($dead.Count) { & $new 'nac-1-proxy' 'Warning' 'nacProxyDead' $cmd.Proxy $proxyArgs }
        elseif ($p.Policy -and -not $p.WinHttp.Set) { & $new 'nac-1-proxy' 'Info' 'nacProxyPolicy' $cmd.Proxy $proxyArgs }
        else { & $new 'nac-1-proxy' $(if ($homeProfile) { 'Warning' } else { 'Info' }) 'nacProxySet' $cmd.Proxy $proxyArgs }
    }

    # 2. mapped drives
    if ($Facts.Errors['drives']) { & $failed 'drives' 'nac-2' $cmd.Drives }
    else {
        $drives = @($Facts.Drives | Sort-Object Letter)
        $down = @($drives | Where-Object { $_.HasServer -and $_.Reachable -ne $true } | ForEach-Object { "$($_.Letter):" })
        $unknownName = @($drives | Where-Object { $_.HasServer -and $_.Resolved -eq $false } | ForEach-Object { "$($_.Letter):" })
        $taken = @($drives | Where-Object { $_.LetterTaken } | ForEach-Object { "$($_.Letter):" })
        $driveArgs = @{
            count   = $drives.Count
            letters = Join-OrNone @($drives | ForEach-Object { "$($_.Letter):" })
            down    = Join-OrNone $down
            unknown = Join-OrNone $unknownName
            taken   = Join-OrNone $taken
            who     = $who
        }
        if (-not $drives.Count) { & $new 'nac-2-drives' 'Info' 'nacDrivesNone' $cmd.Drives $driveArgs }
        elseif ($down.Count -and -not $taken.Count -and $away) { & $new 'nac-2-drives' 'Info' 'nacDrivesAway' $cmd.Drives $driveArgs }
        elseif ($down.Count -or $taken.Count) { & $new 'nac-2-drives' 'Warning' 'nacDrivesDown' $cmd.Drives $driveArgs }
        else { & $new 'nac-2-drives' 'OK' 'nacDrivesOK' $cmd.Drives $driveArgs }
    }

    # 3. network profile (no card without any connected network: the Network card says so)
    if ($Facts.Errors['profile']) { & $failed 'profile' 'nac-3' $cmd.Profile }
    elseif (@($Facts.NetProfiles).Count) {
        $profiles = @($Facts.NetProfiles)
        $byCategory = { param($Category) Join-OrNone @($profiles | Where-Object { $_.Category -eq $Category } | ForEach-Object { $_.Alias } | Select-Object -Unique) }
        $profileArgs = @{ public = & $byCategory 'Public'; private = & $byCategory 'Private'; domain = & $byCategory 'DomainAuthenticated' }
        if (@($profiles | Where-Object { $_.Category -eq 'Public' }).Count) {
            & $new 'nac-3-profile' $(if ($homeProfile) { 'Info' } else { 'Warning' }) 'nacNetPublic' $cmd.Profile $profileArgs
        }
        else { & $new 'nac-3-profile' 'OK' 'nacNetPrivate' $cmd.Profile $profileArgs }
    }

    # 4. hosts file
    if ($Facts.Errors['hosts']) { & $failed 'hosts' 'nac-4' $cmd.Hosts }
    else {
        $h = $Facts.Hosts
        $hostsArgs = @{ entries = [int]$h.Entries; block = [int]$h.Block; redirect = [int]$h.Redirect; sensitive = [int]$h.Sensitive; sensitiveRedirect = [int]$h.SensitiveRedirect }
        if ($h.Moved) { & $new 'nac-4-hosts' 'Warning' 'nacHostsMoved' $cmd.Hosts $hostsArgs }
        elseif ($h.Sensitive) { & $new 'nac-4-hosts' 'Warning' 'nacHostsSensitive' $cmd.Hosts $hostsArgs }
        elseif ($h.Entries) { & $new 'nac-4-hosts' 'Info' 'nacHostsEntries' $cmd.Hosts $hostsArgs }
        else { & $new 'nac-4-hosts' 'OK' 'nacHostsClean' $cmd.Hosts $hostsArgs }
    }

    # 5. DNS servers (no card without any connected adapter)
    if ($Facts.Errors['dns']) { & $failed 'dns' 'nac-5' $cmd.Dns }
    elseif (@($Facts.Dns).Count) {
        $adapters = @($Facts.Dns)
        $manual = @($adapters | Where-Object { $_.Manual })
        $sum = { param($List, $Field) [int](@($List | ForEach-Object { [int]$_.$Field }) | Measure-Object -Sum).Sum }
        $dnsArgs = @{
            manual   = $manual.Count
            adapters = Join-OrNone @($manual | ForEach-Object { $_.Alias })
            private  = & $sum $manual 'Private'
            known    = & $sum $manual 'Known'
            other    = & $sum $manual 'Other'
        }
        if (@($manual | Where-Object { $_.Other }).Count) { & $new 'nac-5-dns' 'Warning' 'nacDnsUnusual' $cmd.Dns $dnsArgs }
        elseif ($Facts.Domain -and @($manual | Where-Object { $_.Known }).Count) {
            & $new 'nac-5-dns' $(if ($homeProfile) { 'Info' } else { 'Warning' }) 'nacDnsDomainPublic' $cmd.Dns $dnsArgs
        }
        elseif ($manual.Count) { & $new 'nac-5-dns' 'Info' 'nacDnsManual' $cmd.Dns $dnsArgs }
        else { & $new 'nac-5-dns' 'OK' 'nacDnsAuto' $cmd.Dns $dnsArgs }
    }

    # 6. VPN
    if ($Facts.Errors['vpn']) { & $failed 'vpn' 'nac-6' $cmd.Vpn }
    else {
        $v = $Facts.Vpn
        $adapters = @($v.Adapters)
        $connected = @($adapters | Where-Object { $_.Up -and $_.HasIp })
        $broken = @($adapters | Where-Object { $_.Up -and -not $_.HasIp })
        $vpnArgs = @{
            list      = Join-OrNone @($adapters | ForEach-Object { $_.Product } | Select-Object -Unique)
            connected = Join-OrNone @($connected | ForEach-Object { $_.Product } | Select-Object -Unique)
            broken    = Join-OrNone @($broken | ForEach-Object { $_.Product } | Select-Object -Unique)
            builtin   = [int]$v.Builtin
            tunnel    = $(if (@($connected | Where-Object { $_.DefaultRoute }).Count) { '@nac.vpnFull' } else { '@nac.vpnSplit' })
        }
        if ($broken.Count) { & $new 'nac-6-vpn' 'Warning' 'nacVpnBroken' $cmd.Vpn $vpnArgs }
        elseif ($connected.Count -or [int]$v.BuiltinConnected) { & $new 'nac-6-vpn' 'Info' 'nacVpnConnected' $cmd.Vpn $vpnArgs }
        elseif ($adapters.Count -or [int]$v.Builtin) { & $new 'nac-6-vpn' 'Info' 'nacVpnInstalled' $cmd.Vpn $vpnArgs }
        else { & $new 'nac-6-vpn' 'Info' 'nacVpnNone' $cmd.Vpn $vpnArgs }
    }
}

# Public networks of the last scan (or re-check), for "Set network to Private".
function Get-LastPublicNetworks {
    $facts = if ($script:CheckFacts) { $script:CheckFacts['access'] } else { $null }
    if (-not $facts) { return @() }
    @($facts.NetProfiles | Where-Object { $_.Category -eq 'Public' })
}
