<#
    REAL check: Network (+ DNS). Read-only - it only asks Windows and sends a few pings.

    The facts are collected in the background by Get-NetworkFacts (Network.Collect.ps1); this file
    turns them into results on the UI thread, layer by layer like a support engineer would:

      net-1-adapter   is any Wi-Fi / Ethernet adapter connected?          Critical if none
      net-2-ip        did it get a real address and a gateway?           Critical on 169.254.x.x or no gateway
      net-3-gateway   does the router answer?                            Warning if not but internet works
      net-4-internet  do 1.1.1.1 and 8.8.8.8 answer, how fast?          Warning on loss > 0% or > 150 ms
      net-5-dns       can names be turned into addresses?                Critical if internet works but DNS not
      net-6-wifi      Wi-Fi signal strength (Wi-Fi only)                 Warning below 40%

    When 1 or 2 is Critical, 3-5 are not tested: nothing above a broken layer can work.
    Texts: src\lang\*.json under result.net*.
#>

# From src\config\thresholds.json (section "network").
$script:NetLimits = @{
    LatencyMs     = Get-Threshold 'network.latencyWarningMs'          # average internet ping above this = Warning
    LossPercent   = Get-Threshold 'network.packetLossWarningPercent'  # packet loss above this = Warning
    SignalPercent = Get-Threshold 'network.wifiSignalWarningPercent'  # Wi-Fi signal below this = Warning
    PingCount     = Get-Threshold 'network.pingsPerTarget'
    PingTimeoutMs = Get-Threshold 'network.pingTimeoutMs'
    DnsTimeoutMs  = Get-Threshold 'network.dnsTimeoutMs'
    TimeoutMs     = Get-Threshold 'network.checkTimeoutMs'            # the whole network check must finish within this
}

# Read-only commands shown on the cards. IDX / TARGET / T1 / T2 / NAME are filled in per result.
# The pings use .NET Ping with a 1 s timeout: Test-Connection in PowerShell 5.1 has no timeout
# option and needs ~9 s for an unreachable address.
$script:NetCommands = @{
    Adapter  = 'Get-NetAdapter | Where-Object { -not $_.Virtual } | Select-Object Name, InterfaceDescription, Status, PhysicalMediaType, LinkSpeed'
    Ip       = 'Get-NetIPConfiguration -InterfaceIndex IDX'
    IpAll    = 'Get-NetIPConfiguration'
    Gateway  = '1..2 | ForEach-Object { (New-Object System.Net.NetworkInformation.Ping).Send(''TARGET'', 1000) } | Select-Object Address, Status, RoundtripTime'
    Internet = '''T1'', ''T2'' | ForEach-Object { $t = $_; 1..2 | ForEach-Object { (New-Object System.Net.NetworkInformation.Ping).Send($t, 1000) } } | Select-Object Address, Status, RoundtripTime'
    Dns      = 'Resolve-DnsName NAME -Type A -DnsOnly -QuickTimeout'
    Wifi     = 'netsh wlan show interfaces'
}

# Keeps the header's Network tile in step with what the scan found.
function Update-HeaderNetwork {
    param([Parameter(Mandatory)]$Facts)
    if (-not (Test-ScanIsThisPc)) { return }      # another PC's scan: the header shows this one
    $info = Get-SystemInfo
    $info.Network = $Facts
}

function ConvertTo-NetworkResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:NetCommands
    $none = '@net.none'

    # a) adapter
    if ($Facts.Errors['adapter']) {
        New-CheckFailedResult -CheckId 'network' -Id 'net-1-adapter-error' -PartKey 'net.part.adapter' -Message $Facts.Errors['adapter'] -Command $cmd.Adapter
        return
    }
    $p = $Facts.Primary
    if (-not $p) {
        New-ScanResult -Id 'net-1-adapter' -CheckId 'network' -Severity Critical -TextKey 'netAdapterNone' -Command $cmd.Adapter
        return
    }
    New-ScanResult -Id 'net-1-adapter' -CheckId 'network' -Severity OK -TextKey 'netAdapterOK' -Command $cmd.Adapter `
        -TextArgs @{ name = $p.Name; desc = $p.Description; type = "@net.type.$($p.Type)"; speed = $p.LinkSpeed }

    # f) Wi-Fi signal - independent of the layers below, so reported even when they fail
    if ($p.Type -eq 'wifi') { Get-WifiResult -Facts $Facts }

    # b) IP address and gateway
    $ipCommand = $cmd.Ip.Replace('IDX', [string]$p.Index)
    if ($Facts.Errors['ip']) {
        New-CheckFailedResult -CheckId 'network' -Id 'net-2-ip-error' -PartKey 'net.part.ip' -Message $Facts.Errors['ip'] -Command $ipCommand
        return
    }
    $ipArgs = @{
        name    = $p.Name
        ip      = $(if ($p.IPv4) { $p.IPv4 } else { $none })
        gateway = $(if ($p.Gateway) { $p.Gateway } else { $none })
        dns     = $(if (@($p.Dns).Count) { @($p.Dns) -join ', ' } else { $none })
    }
    $ipKey = if (-not $p.IPv4 -or ([string]$p.IPv4).StartsWith('169.254.')) { 'netIpApipa' }
    elseif (-not $p.Gateway) { 'netIpNoGateway' }
    else { 'netIpOK' }
    New-ScanResult -Id 'net-2-ip' -CheckId 'network' -Severity $(if ($ipKey -eq 'netIpOK') { 'OK' } else { 'Critical' }) `
        -TextKey $ipKey -TextArgs $ipArgs -Command $ipCommand
    if ($Facts.RemoteSkipped) { return }

    # d) internet first: the gateway verdict depends on it
    $inet = @($Facts.Internet)
    $sent = ($inet | Measure-Object -Property Sent -Sum).Sum
    $received = ($inet | Measure-Object -Property Received -Sum).Sum
    $loss = if ($sent) { [int][math]::Round(100 * ($sent - $received) / $sent) } else { 100 }
    $latencies = @($inet | Where-Object { $null -ne $_.AvgMs } | ForEach-Object { $_.AvgMs })
    $avg = if ($latencies.Count) { [int][math]::Round(($latencies | Measure-Object -Average).Average) } else { $null }
    # ping blocked (common on company networks) but Windows' HTTP connectivity test works = internet is up
    $pingBlocked = $received -eq 0 -and $Facts.HttpOk -eq $true
    $internetUp = $received -gt 0 -or $pingBlocked
    $inetArgs = @{ ms = $avg; loss = $loss }
    for ($i = 0; $i -lt $inet.Count; $i++) {
        $n = $i + 1
        $inetArgs["t$n"] = $inet[$i].Target
        $inetArgs["r$n"] = $inet[$i].Received
        $inetArgs["s$n"] = $inet[$i].Sent
    }
    $inetKey = if ($pingBlocked) { 'netInternetPingBlocked' }
    elseif (-not $internetUp) { 'netInternetDown' }
    elseif ($loss -gt $script:NetLimits.LossPercent -or $avg -gt $script:NetLimits.LatencyMs) { 'netInternetSlow' }
    else { 'netInternetOK' }
    $inetSeverity = @{ netInternetDown = 'Critical'; netInternetSlow = 'Warning'; netInternetOK = 'OK'; netInternetPingBlocked = 'OK' }[$inetKey]
    $inetCommand = $cmd.Internet.Replace('T1', [string]$inetArgs['t1']).Replace('T2', [string]$inetArgs['t2'])

    # c) gateway / router
    $g = $Facts.Gateway
    $gwKey = if ($g.Received -gt 0) { 'netGatewayOK' } elseif ($internetUp) { 'netGatewayNoPing' } else { 'netGatewayDown' }
    $gwSeverity = @{ netGatewayOK = 'OK'; netGatewayNoPing = 'Warning'; netGatewayDown = 'Critical' }[$gwKey]
    New-ScanResult -Id 'net-3-gateway' -CheckId 'network' -Severity $gwSeverity -TextKey $gwKey `
        -Command $cmd.Gateway.Replace('TARGET', [string]$g.Target) `
        -TextArgs @{ gateway = $g.Target; sent = $g.Sent; received = $g.Received; ms = $g.AvgMs }

    New-ScanResult -Id 'net-4-internet' -CheckId 'network' -Severity $inetSeverity -TextKey $inetKey -TextArgs $inetArgs -Command $inetCommand

    # e) DNS
    $d = $Facts.Dns
    $dnsKey = if ($d.Ok) { 'netDnsOK' } elseif ($internetUp) { 'netDnsBroken' } else { 'netDnsNoInternet' }
    $dnsSeverity = @{ netDnsOK = 'OK'; netDnsBroken = 'Critical'; netDnsNoInternet = 'Warning' }[$dnsKey]
    New-ScanResult -Id 'net-5-dns' -CheckId 'dns' -SortGroup 'network' -Severity $dnsSeverity -TextKey $dnsKey `
        -Command $cmd.Dns.Replace('NAME', [string]$d.Name) `
        -TextArgs @{
            name  = $d.Name
            ip    = $(if (@($d.Addresses).Count) { @($d.Addresses)[0] } else { $none })
            ms    = $d.Ms
            dns   = $ipArgs.dns
            error = $(if ($d.Error) { $d.Error } else { $none })
        }
}

function Get-WifiResult {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:NetCommands.Wifi
    if ($Facts.Errors['wifi']) {
        New-CheckFailedResult -CheckId 'network' -Id 'net-6-wifi-error' -PartKey 'net.part.wifi' -Message $Facts.Errors['wifi'] -Command $cmd
        return
    }
    $wifi = $Facts.Wifi
    if (-not $wifi -or $null -eq $wifi.SignalPercent) {
        New-CheckFailedResult -CheckId 'network' -Id 'net-6-wifi-error' -PartKey 'net.part.wifi' -Message '@net.wifiNoSignal' -Command $cmd
        return
    }
    $weak = $wifi.SignalPercent -lt $script:NetLimits.SignalPercent
    New-ScanResult -Id 'net-6-wifi' -CheckId 'network' -Severity $(if ($weak) { 'Warning' } else { 'OK' }) `
        -TextKey $(if ($weak) { 'netWifiWeak' } else { 'netWifiOK' }) -Command $cmd `
        -TextArgs @{ ssid = $(if ($wifi.Ssid) { $wifi.Ssid } else { '@net.none' }); signal = $wifi.SignalPercent }
}
