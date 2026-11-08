. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Access.Collect.ps1')

# ---------- fake facts (same shape as Get-AccessFacts) ----------
function New-Endpoint { param([string]$Name, [int]$Port = 8080) [pscustomobject]@{ Host = $Name; Port = $Port } }
function New-Drive { param([string]$Letter, [object]$Reachable = $true, [object]$Resolved = $true, [bool]$Taken = $false)
    [pscustomobject]@{ Letter = $Letter; HasServer = $true; LetterTaken = $Taken; Reachable = $Reachable; Resolved = $Resolved } }
function New-Dns { param([string]$Alias = 'Wi-Fi', [bool]$Manual = $false, [int]$Private = 0, [int]$Known = 0, [int]$Other = 0)
    [pscustomobject]@{ Alias = $Alias; Manual = $Manual; Private = $Private; Known = $Known; Other = $Other } }
function New-Hosts { param([int]$Entries = 0, [int]$Block = 0, [int]$Redirect = 0, [int]$Sensitive = 0, [int]$SensitiveRedirect = 0, [bool]$Moved = $false)
    [pscustomobject]@{ Entries = $Entries; Block = $Block; Redirect = $Redirect; Sensitive = $Sensitive; SensitiveRedirect = $SensitiveRedirect; Moved = $Moved; Exists = $true } }
function New-Vpn { param([string]$Product, [bool]$Up = $false, [bool]$HasIp = $false, [bool]$DefaultRoute = $false)
    [pscustomobject]@{ Product = $Product; Up = $Up; HasIp = $HasIp; DefaultRoute = $DefaultRoute } }

function New-AccessFacts {
    param(
        [object[]]$WinHttp = @(), [object[]]$UserProxy = @(), [bool]$Pac = $false, $PacEndpoint = $null, [string]$Policy, [string[]]$Dead = @(),
        [object[]]$Drives = @(),
        [object[]]$NetProfiles = @([pscustomobject]@{ Alias = 'Wi-Fi'; Index = 9; Category = 'Private' }),
        $Hosts = (New-Hosts),
        [object[]]$Dns = @(New-Dns),
        [object[]]$VpnAdapters = @(), [int]$Builtin = 0, [int]$BuiltinConnected = 0,
        [bool]$Domain = $false, [string]$Source = 'explorer'
    )
    $reachable = @{}
    foreach ($e in @(@($WinHttp) + @($UserProxy) + @($PacEndpoint) | Where-Object { $_ })) { $id = '{0}:{1}' -f $e.Host, $e.Port; $reachable[$id] = $Dead -notcontains $id }
    [pscustomobject]@{
        User        = [pscustomobject]@{ Source = $Source; OtherUser = $Source -ne 'process' }
        Domain      = $Domain
        Proxy       = [pscustomobject]@{
            WinHttp   = [pscustomobject]@{ Set = [bool]@($WinHttp).Count; Endpoints = $WinHttp }
            User      = [pscustomobject]@{ Set = [bool](@($UserProxy).Count -or $Pac); Endpoints = $UserProxy; Pac = $Pac; PacEndpoint = $PacEndpoint }
            Policy    = $(if ($Policy) { $Policy } else { $null })
            Reachable = $reachable
        }
        Drives      = $Drives
        NetProfiles = $NetProfiles
        Hosts       = $Hosts
        Dns         = $Dns
        Vpn         = [pscustomobject]@{ Adapters = $VpnAdapters; Builtin = $Builtin; BuiltinConnected = $BuiltinConnected }
        Errors      = @{}
    }
}

# Cards of a scan, plus the fixes offered on one card - like the app after a scan.
function Get-Acc { param($Facts, $Id) Get-Card (ConvertTo-AccessResults -Facts $Facts) $Id }
function Get-AccFixes {
    param($Facts, $Id)
    $results = @(ConvertTo-AccessResults -Facts $Facts)
    $script:LastScan = [pscustomobject]@{ Results = $results }
    $script:CheckFacts = @{ access = $Facts }
    try { @(Get-OfferedFixes -Result (Get-Card $results $Id) | ForEach-Object { $_.Id } | Sort-Object) -join ',' }
    finally { $script:LastScan = $null; $script:CheckFacts = @{} }
}
function Get-AllText { param($Card) @('title', 'summary', 'details', 'why', 'steps' | ForEach-Object { Get-ResultText $Card $_ }) -join ' ' }
function Use-HomeProfile { param([scriptblock]$Body) $script:Profile = 'home'; try { & $Body } finally { $script:Profile = 'work' } }

$script:AccessFixIds = @('resetWinHttpProxy', 'resetUserProxy', 'reconnectDrives', 'setNetworkPrivate')

Describe 'Signed-in user: the person at the screen, not the elevated administrator' {
    $me = 'S-1-5-21-1-2-3-500'
    It 'the owner of explorer.exe wins: their hive under HKEY_USERS' {
        $u = Resolve-SignedInUser -ExplorerSid 'S-1-5-21-1-2-3-1001' -ConsoleSid 'S-1-5-21-1-2-3-1002' -ProcessSid $me
        $u.Source | Should Be 'explorer'
        $u.Hive | Should Be 'Registry::HKEY_USERS\S-1-5-21-1-2-3-1001'
        $u.IsProcessUser | Should Be $false
    }
    It 'no explorer: the console user; their hive not loaded: the account PC Scanner runs as (HKCU)' {
        (Resolve-SignedInUser -ConsoleSid 'S-1-5-21-1-2-3-1002' -ProcessSid $me).Source | Should Be 'console'
        $u = Resolve-SignedInUser -ExplorerSid 'S-1-5-21-1-2-3-1001' -ProcessSid $me -HiveExists { $false }
        $u.Source | Should Be 'process'
        $u.Hive | Should Be 'HKCU:'
    }
    It 'elevated as the same person: it is the process user' {
        (Resolve-SignedInUser -ExplorerSid $me -ProcessSid $me).IsProcessUser | Should Be $true
    }
    It 'anything that is not a SID is never used as a registry path' {
        (Resolve-SignedInUser -ExplorerSid 'S-1-5-21\..\..\SOFTWARE' -ProcessSid $me).Source | Should Be 'process'
    }
}

Describe 'Signed-in user: the SID never reaches a card, a log, the report or the ticket' {
    $sid = 'S-1-5-21-3623811015-3361044348-30300820-1013'
    It 'Hide-UserSid / Hide-SidText remove domain, local and Entra ID SIDs, keep well-known group SIDs' {
        Hide-UserSid "Cannot find path 'HKEY_USERS\$sid\Network'" | Should Be "Cannot find path 'HKEY_USERS\<user>\Network'"
        Hide-SidText 'S-1-12-1-1234567890-1234567890-1234567890-1234567890' | Should Be '<user>'
        Hide-SidText 'Administrators = S-1-5-32-544' | Should Be 'Administrators = S-1-5-32-544'
    }
    It 'a grey "could not check" card never shows a SID (and its log line neither)' {
        $card = New-CheckFailedResult -CheckId 'access' -Id 'nac-2-error' -PartKey 'nac.part.drives' -Message "Access to HKEY_USERS\$sid\Network denied"
        Get-ResultText $card 'summary' | Should Not Match 'S-1-5-21'
        $log = Join-Path $script:Paths.Logs ([string]::Format([Globalization.CultureInfo]::InvariantCulture, 'pcscanner-{0:yyyy-MM-dd}.log', (Get-Date)))
        Get-Content -LiteralPath $log -Raw | Should Not Match ([regex]::Escape($sid))
    }
    It 'the HTML report / "Copy for ticket" filter removes SIDs' {
        $script:ReportNames = @()
        Protect-ReportText -Text "user $sid" | Should Not Match 'S-1-5-21'
    }
}

Describe 'Network and access: proxy' {
    $proxy = New-Endpoint 'proxy.corp.local' 8080
    It 'no proxy = OK' { (Get-Acc (New-AccessFacts) 'nac-1-proxy').TextKey | Should Be 'nacProxyNone' }
    It 'a proxy that answers = Info on a Work PC (company proxy), nothing offered on the card' {
        $facts = New-AccessFacts -UserProxy @($proxy)
        $card = Get-Acc $facts 'nac-1-proxy'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'summary' | Should Be 'WinHTTP: none; user: proxy.corp.local:8080'
        Get-AccFixes $facts 'nac-1-proxy' | Should Be ''
    }
    It 'the same proxy = Warning on a Home PC, "Switch off the user''s proxy" offered' {
        Use-HomeProfile {
            $facts = New-AccessFacts -UserProxy @($proxy)
            (Get-Acc $facts 'nac-1-proxy').Severity | Should Be 'Warning'
            Get-AccFixes $facts 'nac-1-proxy' | Should Be 'resetUserProxy'
        }
    }
    It 'a proxy that does not answer = Warning on both profiles; each fix only for the proxy that is set' {
        $facts = New-AccessFacts -WinHttp @($proxy) -Dead @('proxy.corp.local:8080')
        $card = Get-Acc $facts 'nac-1-proxy'
        $card.TextKey | Should Be 'nacProxyDead'
        Get-ResultText $card 'summary' | Should Be 'Not answering: proxy.corp.local:8080'
        Get-AccFixes $facts 'nac-1-proxy' | Should Be 'resetWinHttpProxy'
        Use-HomeProfile { (Get-Acc $facts 'nac-1-proxy').Severity | Should Be 'Warning' }
        Get-AccFixes (New-AccessFacts -UserProxy @($proxy) -WinHttp @($proxy) -Dead @('proxy.corp.local:8080')) 'nac-1-proxy' | Should Be 'resetUserProxy,resetWinHttpProxy'
    }
    It 'a setup script (PAC) whose server does not answer counts as a dead proxy' {
        $facts = New-AccessFacts -Pac $true -PacEndpoint (New-Endpoint 'wpad.corp.local' 80) -Dead @('wpad.corp.local:80')
        (Get-Acc $facts 'nac-1-proxy').TextKey | Should Be 'nacProxyDead'
    }
    It 'set by group policy = Info, and never offered for the user (the policy would set it again)' {
        (Get-Acc (New-AccessFacts -UserProxy @($proxy) -Policy 'locked') 'nac-1-proxy').TextKey | Should Be 'nacProxyPolicy'
        Get-AccFixes (New-AccessFacts -UserProxy @($proxy) -Policy 'machine' -Dead @('proxy.corp.local:8080')) 'nac-1-proxy' | Should Be ''
    }
    It 'proxy strings: one endpoint per host:port, default port 80, credentials and paths dropped' {
        @(ConvertTo-ProxyEndpoints 'http=p1:8080;https=p1:8080;ftp=p2:21').Count | Should Be 2
        $e = @(ConvertTo-ProxyEndpoints 'bob:Secret1@proxy.example:3128')[0]
        '{0}:{1}' -f $e.Host, $e.Port | Should Be 'proxy.example:3128'
        @(ConvertTo-ProxyEndpoints 'proxy')[0].Port | Should Be 80
        @(ConvertTo-ProxyEndpoints 'http://[::1]:8888/')[0].Host | Should Be '::1'
        ConvertTo-SafeProxyText 'http=bob:Secret1@p1:8080;https://bob:pw@pac.example/x.pac?token=1' | Should Be 'http=p1:8080;https://pac.example'
    }
    It 'a card never shows proxy credentials' {
        $facts = New-AccessFacts -UserProxy @(ConvertTo-ProxyEndpoints 'bob:Secret1@proxy.example:3128')
        Get-AllText (Get-Acc $facts 'nac-1-proxy') | Should Not Match 'bob|Secret1'
    }
    It 'WinHTTP binary setting: direct = not set; proxy = its server' {
        $direct = [byte[]](@(0x18, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        (ConvertFrom-WinHttpSettings -Bytes $direct).Set | Should Be $false
        $name = [Text.Encoding]::ASCII.GetBytes('p1:8080')
        $set = [byte[]](@(0x18, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, $name.Length, 0, 0, 0) + $name + @(0, 0, 0, 0))
        (ConvertFrom-WinHttpSettings -Bytes $set).Server | Should Be 'p1:8080'
        (ConvertFrom-WinHttpSettings -Bytes $null).Set | Should Be $false
    }
    It 'setup script URL: http(s) server and port; a local file is not tested' {
        $pac = ConvertTo-PacEndpoint 'https://pac.example/proxy.pac'
        '{0}:{1}' -f $pac.Host, $pac.Port | Should Be 'pac.example:443'
        ConvertTo-PacEndpoint 'file://C:/proxy.pac' | Should Be $null
    }
    It 'the WinHTTP reset first records the old setting, and runs only after it' {
        $steps = @(Resolve-FixSteps -Fix $script:FixRegistry['resetWinHttpProxy'])
        Get-FixCommandText -Steps $steps | Should Be 'netsh winhttp show proxy; netsh winhttp reset proxy'
        $steps[1].RequiresPrevious | Should Be $true
    }
}

Describe 'Network and access: mapped drives (signed-in user, letters only)' {
    It 'none saved = Info' { (Get-Acc (New-AccessFacts) 'nac-2-drives').TextKey | Should Be 'nacDrivesNone' }
    It 'every server answers = OK; "Reconnect" still offered (a drive can show a red cross)' {
        $facts = New-AccessFacts -Drives @((New-Drive 'S'), (New-Drive 'T'))
        $card = Get-Acc $facts 'nac-2-drives'
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'summary' | Should Be 'S:, T:'
        Get-AccFixes $facts 'nac-2-drives' | Should Be 'reconnectDrives'
    }
    It 'a server that does not answer = Warning, with the letters' {
        $facts = New-AccessFacts -Drives @((New-Drive 'T'), (New-Drive 'S' -Reachable $false -Resolved $false))
        $card = Get-Acc $facts 'nac-2-drives'
        $card.TextKey | Should Be 'nacDrivesDown'
        Get-ResultText $card 'summary' | Should Be 'Server not answering: S:; letter taken: none'
        Get-ResultText $card 'details' | Should Match 'server name not found: S:'
        Get-AccFixes $facts 'nac-2-drives' | Should Be 'reconnectDrives'
    }
    It 'a letter taken by a local drive (USB stick) = Warning' {
        (Get-Acc (New-AccessFacts -Drives @(New-Drive 'E' -Taken $true)) 'nac-2-drives').Severity | Should Be 'Warning'
    }
    It 'share paths: only the server is taken, the share (often the user name) never' {
        $s = ConvertTo-ShareServer '\\files01\home$\jdoe'
        '{0}:{1}' -f $s.Server, $s.Port | Should Be 'files01:445'
        (ConvertTo-ShareServer '\\sp.example@SSL\DavWWWRoot\x').Port | Should Be 443
        (ConvertTo-ShareServer '\\nas@SSL@8443\share').Port | Should Be 8443
        ConvertTo-ShareServer 'C:\data' | Should Be $null
        @((ConvertTo-ShareServer '\\files01\home$\jdoe').PSObject.Properties.Name) -join ',' | Should Be 'Server,Port'
    }
    It 'the reconnect action opens drives only; it never maps or deletes one' {
        $body = (Get-Command Connect-MappedDrives).Definition
        $body | Should Not Match 'net(\.exe)?\s+use|New-PSDrive|New-SmbMapping|Remove-SmbMapping|Remove-Item'
        $body | Should Match 'Start-Unelevated'
    }
}

Describe 'Network and access: network profile (Public / Private)' {
    $public = @([pscustomobject]@{ Alias = 'Wi-Fi'; Index = 9; Category = 'Public' }, [pscustomobject]@{ Alias = 'Ethernet'; Index = 4; Category = 'DomainAuthenticated' })
    It 'Private / domain = OK' {
        $card = Get-Acc (New-AccessFacts) 'nac-3-profile'
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'summary' | Should Be 'Private: Wi-Fi; domain: none'
    }
    It 'Public on a Work PC = Warning, "Set network to Private" offered' {
        $facts = New-AccessFacts -NetProfiles $public
        $card = Get-Acc $facts 'nac-3-profile'
        $card.Severity | Should Be 'Warning'
        Get-ResultText $card 'summary' | Should Be 'Public: Wi-Fi'
        Get-AccFixes $facts 'nac-3-profile' | Should Be 'setNetworkPrivate'
    }
    It 'Public on a Home PC = Info (right for a cafe), the tool stays in Quick tools' {
        Use-HomeProfile {
            $facts = New-AccessFacts -NetProfiles $public
            (Get-Acc $facts 'nac-3-profile').Severity | Should Be 'Info'
            Get-AccFixes $facts 'nac-3-profile' | Should Be ''
            $script:CheckFacts = @{ access = $facts }
            try { Test-FixAvailable -Fix $script:FixRegistry['setNetworkPrivate'] | Should Be $true } finally { $script:CheckFacts = @{} }
        }
    }
    It 'you tick the network yourself (nothing ticked first); only Public networks are listed' {
        $script:CheckFacts = @{ access = (New-AccessFacts -NetProfiles $public) }
        try {
            $items = @(& $script:FixRegistry['setNetworkPrivate'].DynamicItems)
            $items.Count | Should Be 1
            $items[0].Value | Should Be '9'
            $items[0].IsChecked | Should Be $false
            $items[0].Text | Should Be 'Wi-Fi (now Public)'
        }
        finally { $script:CheckFacts = @{} }
    }
    It 'the ticked index becomes one allowlisted step; anything else is dropped' {
        $steps = @(& $script:FixRegistry['setNetworkPrivate'].StepsForItems @('9', 'x; Remove-Item C:\'))
        $steps.Count | Should Be 1
        Get-FixCommandText -Steps $steps | Should Be "Set-NetworkCategoryPrivate -InterfaceIndex '9'"
        $AllowedActions -contains 'Set-NetworkCategoryPrivate' | Should Be $true
    }
}

Describe 'Network and access: hosts file (counts only, never the content)' {
    It 'the Windows default file (comments only) has no entries' {
        $default = @('# Copyright (c) 1993-2009 Microsoft Corp.', '#', '#      102.54.94.97     rhino.acme.com          # source server', '# localhost name resolution is handled within DNS itself.', '#	127.0.0.1       localhost', '#	::1             localhost', '')
        (Measure-HostsLines -Lines $default).Entries | Should Be 0
        (Measure-HostsLines -Lines @('127.0.0.1 localhost', '::1 localhost')).Entries | Should Be 0
    }
    It 'blocked and redirected names, several names per line, comments after an entry' {
        $m = Measure-HostsLines -Lines @('0.0.0.0 ads.example tracker.example  # ad block', '10.0.0.5 intranet.corp', '   ', '# 1.2.3.4 old.example')
        '{0}/{1}/{2}' -f $m.Entries, $m.Block, $m.Redirect | Should Be '3/2/1'
        $m.Sensitive | Should Be 0
    }
    It 'Microsoft / update / security / sign-in names are flagged, case-insensitive, redirected ones separately' {
        $m = Measure-HostsLines -Lines @('0.0.0.0 WWW.Microsoft.com', '127.0.0.1 update.eset.com', '203.0.113.9 login.microsoftonline.com', '203.0.113.9 www.paypal.com', '0.0.0.0 microsoft.com.evil.example')
        $m.Sensitive | Should Be 4
        $m.SensitiveRedirect | Should Be 2
    }
    It 'cards: clean = OK, entries = Info, Microsoft / security sites = Warning, moved file = Warning' {
        (Get-Acc (New-AccessFacts) 'nac-4-hosts').Severity | Should Be 'OK'
        $entries = Get-Acc (New-AccessFacts -Hosts (New-Hosts -Entries 3 -Block 2 -Redirect 1)) 'nac-4-hosts'
        $entries.Severity | Should Be 'Info'
        Get-ResultText $entries 'summary' | Should Be '2 blocked, 1 redirected'
        (Get-Acc (New-AccessFacts -Hosts (New-Hosts -Entries 3 -Sensitive 1 -Block 3)) 'nac-4-hosts').TextKey | Should Be 'nacHostsSensitive'
        (Get-Acc (New-AccessFacts -Hosts (New-Hosts -Moved $true)) 'nac-4-hosts').TextKey | Should Be 'nacHostsMoved'
    }
    It 'nothing but numbers reaches the card' {
        $card = Get-Acc (New-AccessFacts -Hosts (New-Hosts -Entries 3 -Sensitive 1 -Redirect 3)) 'nac-4-hosts'
        @($card.TextArgs.Values | Where-Object { $_ -isnot [int] }).Count | Should Be 0
    }
    It 'PC Scanner never changes the hosts file (no fix offers it)' {
        @($script:FixRegistry.Values | Where-Object { @($_.OfferedFor | Where-Object { $_ -like 'nacHosts*' }).Count }).Count | Should Be 0
    }
}

Describe 'Network and access: DNS servers (counts only, never the addresses)' {
    It 'server classes: local / well-known public / other' {
        foreach ($a in '192.168.1.1', '10.1.2.3', '172.20.0.1', '100.64.0.1', '127.0.0.1', '169.254.1.1') { Get-DnsServerClass $a | Should Be 'private' }
        foreach ($a in '8.8.8.8', '1.1.1.1', '9.9.9.9', '208.67.222.222', '45.90.28.10', '94.140.14.14') { Get-DnsServerClass $a | Should Be 'known' }
        foreach ($a in '203.0.113.5', '172.32.0.1', 'not-an-ip') { Get-DnsServerClass $a | Should Be 'other' }
    }
    It 'from DHCP = OK, whatever the servers are (ISP DNS is public too)' {
        (Get-Acc (New-AccessFacts -Dns @(New-Dns -Other 2)) 'nac-5-dns').TextKey | Should Be 'nacDnsAuto'
    }
    It 'set by hand to a known or local server = Info' {
        $card = Get-Acc (New-AccessFacts -Dns @(New-Dns -Manual $true -Known 2)) 'nac-5-dns'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'summary' | Should Be 'On: Wi-Fi'
    }
    It 'set by hand to an unknown public server = Warning on both profiles' {
        $facts = New-AccessFacts -Dns @(New-Dns -Manual $true -Other 1 -Known 1)
        (Get-Acc $facts 'nac-5-dns').TextKey | Should Be 'nacDnsUnusual'
        Use-HomeProfile { (Get-Acc $facts 'nac-5-dns').Severity | Should Be 'Warning' }
    }
    It 'a domain PC with public DNS set by hand = Warning on a Work PC, Info at home' {
        $facts = New-AccessFacts -Domain $true -Dns @(New-Dns -Manual $true -Known 1)
        $card = Get-Acc $facts 'nac-5-dns'
        $card.TextKey | Should Be 'nacDnsDomainPublic'
        $card.Severity | Should Be 'Warning'
        Use-HomeProfile { (Get-Acc $facts 'nac-5-dns').Severity | Should Be 'Info' }
    }
    It 'no card without a connected adapter (the Network card says so)' {
        Get-Acc (New-AccessFacts -Dns @()) 'nac-5-dns' | Should Be $null
    }
}

Describe 'Network and access: VPN' {
    It 'none = Info; installed but not connected = Info' {
        (Get-Acc (New-AccessFacts) 'nac-6-vpn').TextKey | Should Be 'nacVpnNone'
        $card = Get-Acc (New-AccessFacts -VpnAdapters @(New-Vpn 'FortiClient')) 'nac-6-vpn'
        $card.TextKey | Should Be 'nacVpnInstalled'
        $card.Severity | Should Be 'Info'
    }
    It 'connected: says whether all traffic goes through the VPN' {
        $card = Get-Acc (New-AccessFacts -VpnAdapters @(New-Vpn 'WireGuard' -Up $true -HasIp $true -DefaultRoute $true)) 'nac-6-vpn'
        $card.TextKey | Should Be 'nacVpnConnected'
        Get-ResultText $card 'details' | Should Match 'all traffic goes through the VPN'
    }
    It 'connected without an address = Warning' {
        (Get-Acc (New-AccessFacts -VpnAdapters @(New-Vpn 'GlobalProtect' -Up $true)) 'nac-6-vpn').Severity | Should Be 'Warning'
    }
    It 'product names from the adapter description' {
        Get-VpnProductName 'PANGP Virtual Ethernet Adapter Secure' | Should Be 'GlobalProtect'
        Get-VpnProductName 'Cisco AnyConnect Secure Mobility Client Virtual Miniport Adapter for Windows x64' | Should Be 'Cisco Secure Client / AnyConnect'
        Get-VpnProductName 'TAP-Windows Adapter V9' | Should Be 'OpenVPN'
        Get-VpnProductName 'Intel(R) Wi-Fi 6 AX201 160MHz' | Should Be $null
    }
}

Describe 'Network and access: every fix needs a decision' {
    foreach ($id in @($script:AccessFixIds) + 'resetNetworkStack') {
        It "$id is never in ""Fix all safe issues"", even if it were flagged safe" {
            $fix = $script:FixRegistry[$id]
            $fix | Should Not BeNullOrEmpty
            $fix.BatchSafe | Should Be $false
            $copy = $fix.PSObject.Copy(); $copy.BatchSafe = $true; $copy.Risk = 'low'; $copy.NeedsReboot = $false; $copy.MayDropNetwork = $false
            Test-FixBatchSafe -Fix $copy | Should Be $false
            Get-Text -Key "fixes.$id.note" | Should Not BeNullOrEmpty
        }
    }
    It 'Winsock / TCP-IP reset warns that the network drops and a restart is needed' {
        $fix = $script:FixRegistry['resetNetworkStack']
        $fix.NeedsReboot | Should Be $true
        $fix.MayDropNetwork | Should Be $true
        Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $fix) | Should Be 'netsh winsock reset; netsh int ip reset'
        Get-Text -Key 'fixes.resetNetworkStack.note' | Should Match 'drops NOW.*restart'
    }
    It 'Quick tools: proxy / drive fixes only when the last scan offers them' {
        $script:LastScan = $null
        foreach ($id in 'resetWinHttpProxy', 'resetUserProxy', 'reconnectDrives') { Test-FixAvailable -Fix $script:FixRegistry[$id] | Should Be $false }
        Test-FixAvailable -Fix $script:FixRegistry['resetNetworkStack'] | Should Be $true
    }
    It 'the actions are allowlisted, and netsh is the only new program' {
        foreach ($a in 'Reset-UserProxy', 'Connect-MappedDrives', 'Set-NetworkCategoryPrivate') { $AllowedActions -contains $a | Should Be $true }
        $AllowedExecutables -contains 'netsh.exe' | Should Be $true
    }
    It 'a binary registry value comes back as byte[] (the proxy copy in DefaultConnectionSettings is really updated)' {
        Mock Get-Item { [pscustomobject]@{} | Add-Member -MemberType ScriptMethod -Name GetValue -Value { param($Name) , ([byte[]](0x46, 0, 0, 0, 5)) } -PassThru }
        $value = Get-RegistryValue -Path 'HKCU:\Software\Example' -Name 'DefaultConnectionSettings'
        $value -is [byte[]] | Should Be $true
        $value.Length | Should Be 5
    }
    It 'Reset-UserProxy refuses when a group policy sets the proxy, and keeps "Automatically detect settings"' {
        $body = (Get-Command Reset-UserProxy).Definition
        $body | Should Match 'Get-ProxyPolicy'
        $body | Should Match '-band 0x08'
    }
}

Describe 'Network and access: privacy' {
    It 'no card text in either language shows a SID, a share path or an IP address of a DNS server' {
        $facts = New-AccessFacts -UserProxy @(New-Endpoint 'p1' 8080) -Dead @('p1:8080') -Drives @(New-Drive 'S' -Reachable $false) `
            -NetProfiles @([pscustomobject]@{ Alias = 'Wi-Fi'; Index = 9; Category = 'Public' }) -Hosts (New-Hosts -Entries 2 -Sensitive 1 -Block 2) `
            -Dns @(New-Dns -Manual $true -Other 1) -VpnAdapters @(New-Vpn 'FortiClient' -Up $true)
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($card in @(ConvertTo-AccessResults -Facts $facts)) {
                    # the texts explain 0.0.0.0 / 127.0.0.1 (hosts blocking) - any other address would come from the PC
                    $text = (Get-AllText $card) -replace '0\.0\.0\.0|127\.0\.0\.1', ''
                    $text | Should Not Match 'S-1-5-21|\\\\[A-Za-z]|\b\d{1,3}(\.\d{1,3}){3}\b'
                }
            }
            finally { Set-Language -Code 'en' }
        }
    }
    It 'every card is in the Network group, made by the access check' {
        $cards = @(ConvertTo-AccessResults -Facts (New-AccessFacts))
        @($cards | Where-Object { $_.CheckId -ne 'access' -or $_.SortGroup -ne 'network' }).Count | Should Be 0
    }
}
