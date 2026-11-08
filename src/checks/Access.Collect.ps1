<#
    Data collection for the "Network and access" check. Read-only, BACKGROUND worker.
    Uses src\engine: the signed-in user (Get-SignedInUser), the mapped drives and the
    proxy policy are read by exactly the same functions the fixes use again right before they change anything.

    Per-user settings (proxy, mapped drives) are read for the user signed in at the screen (HKU\<SID>), not
    for the administrator PC Scanner may be elevated as.

    PRIVACY: what leaves this file are counts, yes / no flags, drive letters, adapter names, VPN product names
    and proxy host:port (credentials dropped). Never the SID or user name, share paths, the hosts file's
    entries or the DNS server addresses.

    Time budget: every TCP test (proxies, file servers) runs at the same time, at most connectTimeoutMs.
#>

$AccessTcpipKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters'

# ---------- proxy ----------

# "http=proxy:8080;https=proxy2:3128" / "user:pw@proxy:8080" / "proxy" -> unique @{ Host; Port } (default port 80).
function ConvertTo-ProxyEndpoints {
    param([string]$Server)
    $seen = @{}
    @(foreach ($part in @([string]$Server -split '[;\s]+' | Where-Object { $_ })) {
            $value = (($part -replace '^[a-z]+=', '') -replace '^[a-z]+://', '').Split('@')[-1].Split('/')[0]
            if ($value -match '^\[([0-9a-fA-F:]+)\](?::(\d{1,5}))?$' -or $value -match '^([^:]+)(?::(\d{1,5}))?$') {
                $endpoint = [pscustomobject]@{ Host = $Matches[1]; Port = $(if ($Matches[2]) { [int]$Matches[2] } else { 80 }) }
                $id = '{0}:{1}' -f $endpoint.Host, $endpoint.Port
                if (-not $seen.ContainsKey($id)) { $seen[$id] = $true; $endpoint }
            }
        })
}

# Setup script (PAC) URL -> @{ Host; Port }, or $null for a local file / not a URL.
function ConvertTo-PacEndpoint {
    param([string]$Url)
    $uri = $null
    if (-not [Uri]::TryCreate([string]$Url, 'Absolute', [ref]$uri) -or $uri.Scheme -notin 'http', 'https' -or -not $uri.Host) { return $null }
    [pscustomobject]@{ Host = $uri.Host; Port = $uri.Port }
}

# WinHTTP proxy (Windows services: Windows Update, Defender, Office updates) from its binary setting:
# offset 8 = flags (1 direct, 2 proxy), 12 = length of the proxy string, 16 = the string.
function ConvertFrom-WinHttpSettings {
    param([byte[]]$Bytes)
    $none = [pscustomobject]@{ Set = $false; Server = $null }
    if (-not $Bytes -or $Bytes.Length -lt 16) { return $none }
    $flags = [BitConverter]::ToInt32($Bytes, 8)
    $length = [BitConverter]::ToInt32($Bytes, 12)
    if (-not ($flags -band 2) -or $length -le 0 -or 16 + $length -gt $Bytes.Length) { return $none }
    [pscustomobject]@{ Set = $true; Server = [Text.Encoding]::ASCII.GetString($Bytes, 16, $length) }
}

function Get-ProxyFacts {
    param([Parameter(Mandatory)]$User)
    $winHttp = ConvertFrom-WinHttpSettings -Bytes (Get-RegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\Connections' -Name 'WinHttpSettings')
    $policy = Get-ProxyPolicy -User $User
    $settings = if ($policy -eq 'machine') { 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings' } else { "$($User.Hive)\$InternetSettingsSubKey" }
    $enabled = [string](Get-RegistryValue -Path $settings -Name 'ProxyEnable') -eq '1'
    $server = [string](Get-RegistryValue -Path $settings -Name 'ProxyServer')
    $pac = [string](Get-RegistryValue -Path $settings -Name 'AutoConfigURL')
    $userEndpoints = @(if ($enabled -and $server) { ConvertTo-ProxyEndpoints -Server $server })
    $pacEndpoint = if ($pac) { ConvertTo-PacEndpoint -Url $pac } else { $null }
    [pscustomobject]@{
        WinHttp   = [pscustomobject]@{ Set = $winHttp.Set; Endpoints = @(if ($winHttp.Set) { ConvertTo-ProxyEndpoints -Server $winHttp.Server }) }
        User      = [pscustomobject]@{ Set = [bool]($userEndpoints.Count -or $pac); Endpoints = $userEndpoints; Pac = [bool]$pac; PacEndpoint = $pacEndpoint }
        Policy    = $policy
        Reachable = @{}         # 'host:port' -> $true / $false, filled in by Get-AccessFacts
    }
}

# ---------- network profile, DNS servers, VPN ----------

function Get-NetProfileFacts {
    try { $profiles = @(Get-NetConnectionProfile -ErrorAction Stop) }
    catch {
        if ($_.CategoryInfo.Category -eq 'ObjectNotFound') { return @() }      # no connected network at all
        throw
    }
    @($profiles | ForEach-Object { [pscustomobject]@{ Alias = [string]$_.InterfaceAlias; Index = [int]$_.InterfaceIndex; Category = [string]$_.NetworkCategory } })
}

# Public resolvers people set by hand (Google, Cloudflare, Quad9, OpenDNS, AdGuard, CleanBrowsing, Comodo, NextDNS).
$KnownPublicDnsPattern = '^(8\.8\.8\.8|8\.8\.4\.4|1\.1\.1\.[123]|1\.0\.0\.[123]|9\.9\.9\.(9|10|11)|149\.112\.112\.(112|10|11)|208\.67\.22[02]\.(220|222|123)|94\.140\.1[45]\.(14|15)|185\.228\.16[89]\.9|8\.26\.56\.26|8\.20\.247\.20|45\.90\.(28|30)\.\d{1,3})$'

# private (own network / router / VPN), known (a well-known public resolver), other (any other public address).
function Get-DnsServerClass {
    param([string]$Address)
    $ip = $null
    if (-not [Net.IPAddress]::TryParse($Address, [ref]$ip) -or $ip.AddressFamily -ne 'InterNetwork') { return 'other' }
    $b = $ip.GetAddressBytes()
    if ($b[0] -eq 10 -or $b[0] -eq 127 -or ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or ($b[0] -eq 192 -and $b[1] -eq 168) -or
        ($b[0] -eq 169 -and $b[1] -eq 254) -or ($b[0] -eq 100 -and $b[1] -ge 64 -and $b[1] -le 127)) { return 'private' }
    if ($Address -match $KnownPublicDnsPattern) { return 'known' }
    'other'
}

# Per connected adapter: DNS set by hand (NameServer) or from DHCP (DhcpNameServer), and how many servers of
# each class (IPv4). Both are read from the registry: the DnsClient module would add ~2 s on a cold start.
# The addresses themselves are only classified here and never returned.
function Get-DnsServerFacts {
    @(foreach ($adapter in @(Get-NetAdapter -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' -and [string]$_.PhysicalMediaType -ne 'BlueTooth' })) {
            $key = "$AccessTcpipKey\Interfaces\$($adapter.InterfaceGuid)"
            $manual = @([string](Get-RegistryValue -Path $key -Name 'NameServer') -split '[,\s]+' | Where-Object { $_ })
            $servers = if ($manual.Count) { $manual } else { @([string](Get-RegistryValue -Path $key -Name 'DhcpNameServer') -split '[,\s]+' | Where-Object { $_ }) }
            $classes = @($servers | ForEach-Object { Get-DnsServerClass -Address $_ })
            [pscustomobject]@{
                Alias   = [string]$adapter.Name
                Manual  = [bool]$manual.Count
                Private = @($classes | Where-Object { $_ -eq 'private' }).Count
                Known   = @($classes | Where-Object { $_ -eq 'known' }).Count
                Other   = @($classes | Where-Object { $_ -eq 'other' }).Count
            }
        })
}

# VPN client adapters by their driver description: product name shown -> pattern.
$VpnProductPatterns = [ordered]@{
    'Cisco Secure Client / AnyConnect' = 'AnyConnect|Cisco Secure Client'
    'FortiClient'                      = 'Fortinet|FortiClient'
    'GlobalProtect'                    = 'PANGP|GlobalProtect|Palo Alto'
    'WireGuard'                        = 'WireGuard'
    'OpenVPN'                          = 'TAP-Windows|OpenVPN|ovpn-dco'
    'SonicWall'                        = 'SonicWall|NetExtender'
    'Ivanti / Pulse Secure'            = 'Juniper|Pulse Secure|Ivanti'
    'Check Point'                      = 'Check Point'
    'Zscaler'                          = 'Zscaler'
    'F5 BIG-IP Edge'                   = 'BIG-IP|F5 Networks|F5 VPN'
    'WatchGuard'                       = 'WatchGuard'
    'Sophos Connect'                   = 'Sophos'
    'Tailscale'                        = 'Tailscale'
    'ZeroTier'                         = 'ZeroTier'
    'NordVPN'                          = 'NordVPN|NordLynx'
    'ExpressVPN'                       = 'ExpressVPN'
    'Proton VPN'                       = 'ProtonVPN|Proton VPN'
    'Surfshark'                        = 'Surfshark'
    'Cloudflare WARP'                  = 'Cloudflare WARP'
}

function Get-VpnProductName {
    param([string]$Description)
    foreach ($name in $VpnProductPatterns.Keys) { if ($Description -match $VpnProductPatterns[$name]) { return $name } }
    $null
}

# VPN adapters: connected (Up), with a usable IPv4 address, carrying the default route (= all traffic through
# the VPN). Windows' own VPN connections: counted only (their names can be company names).
function Get-VpnFacts {
    $routes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | ForEach-Object { [int]$_.ifIndex })
    $adapters = @(foreach ($adapter in @(Get-NetAdapter -ErrorAction Stop)) {
            $product = Get-VpnProductName -Description ('{0} {1}' -f $adapter.InterfaceDescription, $adapter.Name)
            if (-not $product) { continue }
            $up = [string]$adapter.Status -eq 'Up'
            $ip = if ($up) { @(Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { -not ([string]$_.IPAddress).StartsWith('169.254.') }).Count } else { 0 }
            [pscustomobject]@{ Product = $product; Up = $up; HasIp = [bool]$ip; DefaultRoute = $routes -contains [int]$adapter.ifIndex }
        })
    $builtin = @()
    try { $builtin = @(@(Get-VpnConnection -ErrorAction SilentlyContinue) + @(Get-VpnConnection -AllUserConnection -ErrorAction SilentlyContinue) | Where-Object { $_ }) } catch { }
    [pscustomobject]@{
        Adapters         = $adapters
        Builtin          = $builtin.Count
        BuiltinConnected = @($builtin | Where-Object { [string]$_.ConnectionStatus -eq 'Connected' }).Count
    }
}

# ---------- hosts file ----------

# Addresses that block a name instead of sending it elsewhere.
$HostsBlockPattern = '^(0\.0\.0\.0|127\.\d+\.\d+\.\d+|::1?|::)$'
# Names whose redirection breaks updates, sign-in or security software (or is used for phishing): the brand
# must be the registered name (microsoft.com, login.microsoftonline.com, eset.co.uk), not microsoft.com.evil.example.
$HostsSensitivePattern = '(^|\.)(microsoft|windowsupdate|windows|msftncsi|msftconnecttest|office|office365|microsoftonline|live|outlook|bing|skype|sharepoint|onedrive|azure|azureedge|msn|xbox|defender|google|googleapis|gstatic|youtube|apple|icloud|facebook|paypal|amazon|kaspersky|eset|avast|avg|norton|symantec|mcafee|malwarebytes|bitdefender|sophos|trendmicro|f-secure|avira)\.[a-z]{2,6}(\.[a-z]{2})?$'

# Pure: counts only. Lines are read and dropped - no name or address of an entry is returned.
#   Entries    names in active (non-comment) lines, except "localhost"
#   Block      of them sent to 0.0.0.0 / 127.x / ::1 (blocked)
#   Redirect   of them sent to any other address
#   Sensitive  Microsoft / Windows Update / sign-in / security vendor names among them (blocked or redirected)
function Measure-HostsLines {
    param([string[]]$Lines)
    $counts = [ordered]@{ Entries = 0; Block = 0; Redirect = 0; Sensitive = 0; SensitiveRedirect = 0 }
    foreach ($line in @($Lines)) {
        $active = ([string]$line -replace '#.*$', '').Trim()
        if (-not $active) { continue }
        $parts = @($active -split '\s+')
        if ($parts.Count -lt 2) { continue }
        $blocked = $parts[0] -match $HostsBlockPattern
        foreach ($name in @($parts | Select-Object -Skip 1)) {
            if ($name -match '^localhost(\.localdomain)?$') { continue }
            $counts.Entries++
            if ($blocked) { $counts.Block++ } else { $counts.Redirect++ }
            if ($name.ToLowerInvariant() -match $HostsSensitivePattern) {
                $counts.Sensitive++
                if (-not $blocked) { $counts.SensitiveRedirect++ }
            }
        }
    }
    [pscustomobject]$counts
}

# The hosts file Windows really uses: DataBasePath can be changed (malware does that to hide its own copy).
function Get-HostsFacts {
    $default = Join-Path $env:SystemRoot 'System32\drivers\etc'
    $raw = try { (Get-Item -LiteralPath $AccessTcpipKey -ErrorAction Stop).GetValue('DataBasePath', $null, 'DoNotExpandEnvironmentNames') } catch { $null }
    $folder = if ($raw) { [Environment]::ExpandEnvironmentVariables([string]$raw).TrimEnd('\') } else { $default }
    $moved = -not [string]::Equals($folder, $default.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)
    $file = Join-Path $folder 'hosts'
    $lines = if ([IO.File]::Exists($file)) { [IO.File]::ReadAllLines($file) } else { @() }
    $facts = Measure-HostsLines -Lines $lines
    $facts | Add-Member -NotePropertyName Moved -NotePropertyValue $moved -PassThru | Add-Member -NotePropertyName Exists -NotePropertyValue ([IO.File]::Exists($file)) -PassThru
}

# ---------- mapped drives ----------

# Saved mapped drives of the signed-in user: letter, whether the letter is now used by a local drive (a USB
# stick that took S:), and the server's state - filled in by Get-AccessFacts after the TCP tests.
function Get-DriveFacts {
    param([Parameter(Mandatory)]$User)
    $local = @([IO.DriveInfo]::GetDrives() | Where-Object { [string]$_.DriveType -ne 'Network' } | ForEach-Object { $_.Name.Substring(0, 1).ToUpperInvariant() })
    @(Get-MappedDriveEntries -User $User | ForEach-Object {
            [pscustomobject]@{ Letter = $_.Letter; Server = $_.Server; Port = $_.Port; LetterTaken = $local -contains $_.Letter; Reachable = $null; Resolved = $null }
        })
}

# ---------- all of it ----------

function Get-AccessFacts {
    param([int]$ConnectTimeoutMs = 1500)
    $user = Get-SignedInUser
    $facts = [pscustomobject]@{
        User     = [pscustomobject]@{ Source = $user.Source; OtherUser = -not $user.IsProcessUser }
        Domain   = $false
        Proxy    = $null; Drives = @(); NetProfiles = @(); Hosts = $null; Dns = @(); Vpn = $null
        Errors   = @{}
    }
    $parts = [ordered]@{
        domain   = { $facts.Domain = [bool](Get-CimInstance -ClassName Win32_ComputerSystem -Property PartOfDomain -ErrorAction Stop).PartOfDomain }
        proxy    = { $facts.Proxy = Get-ProxyFacts -User $user }
        drives   = { $facts.Drives = @(Get-DriveFacts -User $user) }
        profile  = { $facts.NetProfiles = @(Get-NetProfileFacts) }
        hosts    = { $facts.Hosts = Get-HostsFacts }
        dns      = { $facts.Dns = @(Get-DnsServerFacts) }
        vpn      = { $facts.Vpn = Get-VpnFacts }
    }
    foreach ($name in $parts.Keys) {
        try { & $parts[$name] } catch { $facts.Errors[$name] = Hide-UserSid $_.Exception.Message }
    }

    # every TCP test at once: proxies (do they answer?) and the mapped drives' file servers
    $proxyEndpoints = @(if ($facts.Proxy) { @($facts.Proxy.WinHttp.Endpoints) + @($facts.Proxy.User.Endpoints) + @($facts.Proxy.User.PacEndpoint) })
    $driveEndpoints = @($facts.Drives | Where-Object { $_.Server } | ForEach-Object { [pscustomobject]@{ Host = $_.Server; Port = $_.Port } })
    $unique = @(@($proxyEndpoints) + @($driveEndpoints) | Where-Object { $_ } | Group-Object { '{0}:{1}' -f $_.Host, $_.Port } | ForEach-Object { $_.Group[0] })
    $answers = @{}
    foreach ($answer in @(Test-TcpEndpoints -Endpoints $unique -TimeoutMs $ConnectTimeoutMs)) { $answers['{0}:{1}' -f $answer.Host, $answer.Port] = $answer }
    foreach ($endpoint in @($proxyEndpoints | Where-Object { $_ })) {
        $id = '{0}:{1}' -f $endpoint.Host, $endpoint.Port
        $facts.Proxy.Reachable[$id] = [bool]($answers[$id] -and $answers[$id].Reachable)
    }
    foreach ($drive in $facts.Drives) {
        $answer = if ($drive.Server) { $answers['{0}:{1}' -f $drive.Server, $drive.Port] } else { $null }
        if ($answer) { $drive.Reachable = $answer.Reachable; $drive.Resolved = $answer.Resolved }
    }
    # the server names were only needed for the tests: they do not leave the background worker
    $facts.Drives = @($facts.Drives | ForEach-Object { [pscustomobject]@{ Letter = $_.Letter; HasServer = [bool]$_.Server; LetterTaken = $_.LetterTaken; Reachable = $_.Reachable; Resolved = $_.Resolved } })
    $facts
}
