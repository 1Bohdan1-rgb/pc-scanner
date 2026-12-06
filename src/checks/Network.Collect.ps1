<#
    Data collection for the Network check and the header Network tile.
    Read-only. Runs in a BACKGROUND runspace, so it may only use built-in cmdlets and .NET -
    nothing from PCScanner.ps1. It returns plain facts; the OK / Warning / Critical rules are
    applied on the UI thread in Network.ps1.

    Time budget (the scan stops waiting after network.checkTimeoutMs, 20 s, anyway):
      adapters + IP settings  ~0.7 s
      pings                   1 s timeout each, all targets in parallel
      DNS                     at most 4 s, runs at the same time as the pings
      only when needed        a second DNS lookup and the HTTP connectivity test, together at most 4 s
#>

function Get-AdapterType {
    param([string]$PhysicalMediaType)
    if ($PhysicalMediaType -match '802\.11') { return 'wifi' }
    if ($PhysicalMediaType -eq '802.3') { return 'ethernet' }
    return 'other'
}

# Wi-Fi name and signal from netsh. The output is translated on non-English Windows ("Signal" /
# "Сигнал"), so the signal is found as the only "<number>%" value and the SSID by its fixed label.
function Get-WifiFacts {
    $lines = @(netsh wlan show interfaces 2>&1 | ForEach-Object { [string]$_ })
    if ($LASTEXITCODE -ne 0) { throw ($lines -join ' ').Trim() }
    $ssid = $null
    $signal = $null
    foreach ($line in $lines) {
        if (-not $ssid -and $line -match '^\s*SSID\s*:\s*(.+?)\s*$') { $ssid = $Matches[1] }
        if ($null -eq $signal -and $line -match ':\s*(\d{1,3})\s*%\s*$') { $signal = [int]$Matches[1] }
    }
    [pscustomobject]@{ Ssid = $ssid; SignalPercent = $signal }
}

# Sends $Count pings to every target at the same time, each with $TimeoutMs.
# Must run on a thread without a UI SynchronizationContext (it does: background runspace).
function Test-PingTargets {
    param([string[]]$Targets, [int]$Count = 2, [int]$TimeoutMs = 1000)
    $pending = foreach ($target in $Targets) {
        for ($i = 0; $i -lt $Count; $i++) {
            $task = $null
            $err = $null
            try { $task = (New-Object System.Net.NetworkInformation.Ping).SendPingAsync($target, $TimeoutMs) }
            catch { $err = $_.Exception.GetBaseException().Message }
            [pscustomobject]@{ Target = $target; Task = $task; Error = $err }
        }
    }
    $tasks = [System.Threading.Tasks.Task[]]@($pending | Where-Object { $_.Task } | ForEach-Object { $_.Task })
    if ($tasks.Count) {
        try { [void][System.Threading.Tasks.Task]::WaitAll($tasks, $TimeoutMs + 1500) } catch { }   # faults are read per task below
    }

    foreach ($target in $Targets) {
        $mine = @($pending | Where-Object { $_.Target -eq $target })
        $replies = @($mine | Where-Object {
                $_.Task -and $_.Task.Status -eq 'RanToCompletion' -and [string]$_.Task.Result.Status -eq 'Success'
            } | ForEach-Object { [int]$_.Task.Result.RoundtripTime })
        $errors = @($mine | ForEach-Object {
                if ($_.Error) { $_.Error }
                elseif ($_.Task -and $_.Task.IsFaulted) { $_.Task.Exception.GetBaseException().Message }
            } | Select-Object -Unique)
        [pscustomobject]@{
            Target   = $target
            Sent     = $mine.Count
            Received = $replies.Count
            AvgMs    = $(if ($replies.Count) { [int][math]::Round(($replies | Measure-Object -Average).Average) } else { $null })
            Error    = ($errors -join '; ')
        }
    }
}

# The same address Windows uses for "Internet access" in the taskbar (NCSI). Read-only. Started without
# waiting, so it runs at the same time as the DNS retry. Goes through the system proxy with the signed-in
# user's credentials, like the browser does (company proxies often need them).
function Start-HttpConnectivity {
    try {
        $request = [Net.WebRequest]::Create('http://www.msftconnecttest.com/connecttest.txt')
        $request.Proxy = [Net.WebRequest]::GetSystemWebProxy()
        $request.Proxy.Credentials = [Net.CredentialCache]::DefaultCredentials
        [pscustomobject]@{ Request = $request; Task = $request.GetResponseAsync(); Clock = [Diagnostics.Stopwatch]::StartNew() }
    }
    catch { $null }
}

# $true only when the real NCSI text came back within $TimeoutMs; anything else (error, proxy page, timeout) = $false.
function Receive-HttpConnectivity {
    param($Pending, [int]$TimeoutMs = 4000)
    if (-not $Pending) { return $false }
    try {
        $remaining = [math]::Max(0, $TimeoutMs - [int]$Pending.Clock.ElapsedMilliseconds)
        if (-not $Pending.Task.Wait($remaining)) { $Pending.Request.Abort(); return $false }
        $response = $Pending.Task.Result
        try { return ((New-Object IO.StreamReader $response.GetResponseStream()).ReadToEnd() -match 'Microsoft Connect Test') }
        finally { $response.Close() }
    }
    catch { return $false }
}

# Airplane mode: the radio switch Windows itself keeps (0 = radios on, 1 = airplane mode). $null = not readable.
function Get-AirplaneMode {
    try {
        $value = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\RadioManagement\SystemRadioState' -ErrorAction Stop).'(default)'
        if ($null -eq $value) { return $null }
        return [int]$value -eq 1
    }
    catch { return $null }
}

function Start-DnsLookup {
    param([string]$Name)
    $ps = [PowerShell]::Create()
    $ps.Runspace = [RunspaceFactory]::CreateRunspace()
    $ps.Runspace.Open()
    [void]$ps.AddCommand('Resolve-DnsName').AddParameter('Name', $Name).AddParameter('Type', 'A').
        AddParameter('DnsOnly').AddParameter('QuickTimeout')
    [pscustomobject]@{ PowerShell = $ps; Handle = $ps.BeginInvoke(); Clock = [Diagnostics.Stopwatch]::StartNew() }
}

function Receive-DnsLookup {
    param($Lookup, [string]$Name, [int]$TimeoutMs)
    $ps = $Lookup.PowerShell
    $remaining = [math]::Max(0, $TimeoutMs - [int]$Lookup.Clock.ElapsedMilliseconds)
    if (-not $Lookup.Handle.AsyncWaitHandle.WaitOne($remaining)) {
        [void]$ps.BeginStop($null, $null)    # do not wait for it; the runspace is dropped
        return [pscustomobject]@{ Name = $Name; Ok = $false; Ms = $TimeoutMs; Addresses = @(); Error = "No answer within $([int]($TimeoutMs / 1000)) s" }
    }
    try {
        $answer = @($ps.EndInvoke($Lookup.Handle))
        $addresses = @($answer | Where-Object { [string]$_.Type -eq 'A' } | ForEach-Object { [string]$_.IPAddress })
        $failure = if ($addresses.Count) { $null }
        elseif ($ps.Streams.Error.Count) { $ps.Streams.Error[0].Exception.Message }
        else { 'No A record returned' }
        [pscustomobject]@{
            Name      = $Name
            Ok        = $addresses.Count -gt 0
            Ms        = [int]$Lookup.Clock.ElapsedMilliseconds
            Addresses = $addresses
            Error     = $failure
        }
    }
    catch {
        [pscustomobject]@{ Name = $Name; Ok = $false; Ms = [int]$Lookup.Clock.ElapsedMilliseconds; Addresses = @(); Error = $_.Exception.GetBaseException().Message }
    }
    finally {
        $ps.Runspace.Dispose()
        $ps.Dispose()
    }
}

<#
    Facts, in the order an engineer checks them:
      Adapters / Primary   active physical adapters (Up, not virtual, not Bluetooth); Primary = the one
                           with a default gateway (the way to the internet), otherwise the first one
      Wifi                 SSID + signal, only when Primary is Wi-Fi
      Gateway / Internet   ping results          (skipped when there is no usable address or gateway)
      Dns                  Resolve-DnsName result (skipped likewise)
      DnsRetry             a second lookup of another name, only when the first one failed: one failed query
                           alone is never proof that DNS is broken
      HttpOk               Windows' own connectivity test over HTTP, only when no internet ping was answered or
                           DNS failed ($null = not run)
      AirplaneMode / AdaptersDisabled   only when no adapter is connected: was the PC taken offline on purpose?
      Errors               step -> message for steps that could not run (adapter, ip, wifi)
#>
function Get-NetworkFacts {
    param(
        [switch]$BasicsOnly,
        [string[]]$InternetTargets = @('1.1.1.1', '8.8.8.8'),
        [string]$DnsName = 'microsoft.com',
        [string]$DnsRetryName = 'www.msftconnecttest.com',
        [int]$PingCount = 2,
        [int]$PingTimeoutMs = 1000,
        [int]$DnsTimeoutMs = 4000
    )
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $facts = [pscustomobject]@{
        Adapters = @(); Primary = $null; Wifi = $null
        Gateway = $null; Internet = @(); Dns = $null; RemoteSkipped = $false; HttpOk = $null
        DnsRetry = $null; AirplaneMode = $null; AdaptersDisabled = $false
        InternetTargets = $InternetTargets; DnsName = $DnsName
        Errors = @{}; DurationMs = 0
    }

    # a) adapters (physical ones; a virtual one is added below only when it carries the default route
    #    and no physical adapter has a gateway - e.g. a Hyper-V host whose IP lives on "vEthernet")
    try {
        $all = @(Get-NetAdapter -ErrorAction Stop | Where-Object { [string]$_.PhysicalMediaType -ne 'BlueTooth' })
        $allUp = @($all | Where-Object { $_.Status -eq 'Up' })
        $up = @($allUp | Where-Object { -not $_.Virtual })
        # every physical adapter turned off by hand (Disabled, not just unplugged) = offline on purpose
        $physical = @($all | Where-Object { -not $_.Virtual })
        $facts.AdaptersDisabled = $physical.Count -gt 0 -and -not @($physical | Where-Object { [string]$_.Status -ne 'Disabled' }).Count
    }
    catch {
        $facts.Errors['adapter'] = $_.Exception.Message
        $facts.DurationMs = $clock.ElapsedMilliseconds
        return $facts
    }
    # default IPv4 routes, best first (route metric + interface metric = what Windows really uses)
    $routes = @()
    try {
        $metrics = @{}
        foreach ($i in @(Get-NetIPInterface -AddressFamily IPv4 -ErrorAction Stop)) { $metrics[[int]$i.ifIndex] = [int]$i.InterfaceMetric }
        $routes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Sort-Object { [int]$_.RouteMetric + [int]$metrics[[int]$_.ifIndex] } | ForEach-Object { [int]$_.ifIndex })
    }
    catch { }

    # b) IP settings per active adapter (an error is kept per adapter; only the primary one's is reported)
    $readAdapter = {
        param($adapter)
            $info = [pscustomobject]@{
                Name        = [string]$adapter.Name
                Description = [string]$adapter.InterfaceDescription
                Type        = Get-AdapterType -PhysicalMediaType ([string]$adapter.PhysicalMediaType)
                LinkSpeed   = [string]$adapter.LinkSpeed
                Index       = [int]$adapter.ifIndex
                IPv4        = $null; Gateway = $null; Dns = @(); IpError = $null
            }
            try {
                $config = Get-NetIPConfiguration -InterfaceIndex $adapter.ifIndex -ErrorAction Stop
                $info.IPv4 = @($config.IPv4Address | ForEach-Object { [string]$_.IPAddress }) | Select-Object -First 1
                $info.Gateway = @($config.IPv4DefaultGateway | ForEach-Object { [string]$_.NextHop }) | Select-Object -First 1
                $info.Dns = @($config.DNSServer | Where-Object { $_.AddressFamily -eq 2 } | ForEach-Object { $_.ServerAddresses })
            }
            catch {
                $info.IpError = $_.Exception.Message
            }
            $info
    }
    $facts.Adapters = @(foreach ($adapter in $up) { & $readAdapter $adapter })
    if (-not @($facts.Adapters | Where-Object { $_.Gateway }).Count -and $routes.Count) {
        $routed = @($allUp | Where-Object { $_.Virtual -and [int]$_.ifIndex -eq $routes[0] })[0]
        if ($routed) { $facts.Adapters = @(& $readAdapter $routed) + $facts.Adapters }
    }
    # primary: the adapter Windows really uses (best default route), else the first with a gateway, else the first
    $byRoute = foreach ($index in $routes) { @($facts.Adapters | Where-Object { $_.Index -eq $index -and $_.Gateway })[0] }
    $facts.Primary = @(@($byRoute | Where-Object { $_ }) + @($facts.Adapters | Where-Object { $_.Gateway }) + @($facts.Adapters)) | Select-Object -First 1
    if ($facts.Primary -and $facts.Primary.IpError) { $facts.Errors['ip'] = $facts.Primary.IpError }

    # f) Wi-Fi details (needed for the header too, so collected early)
    if ($facts.Primary -and $facts.Primary.Type -eq 'wifi') {
        try { $facts.Wifi = Get-WifiFacts } catch { $facts.Errors['wifi'] = $_.Exception.Message }
    }

    if (-not $facts.Primary) { $facts.AirplaneMode = Get-AirplaneMode }
    if ($BasicsOnly -or -not $facts.Primary) {
        $facts.DurationMs = $clock.ElapsedMilliseconds
        return $facts
    }

    # c-e) only when there is a usable address and a gateway; otherwise they cannot work anyway
    $ip = [string]$facts.Primary.IPv4
    if (-not $ip -or $ip.StartsWith('169.254.') -or -not $facts.Primary.Gateway) {
        $facts.RemoteSkipped = $true
        $facts.DurationMs = $clock.ElapsedMilliseconds
        return $facts
    }

    $dns = Start-DnsLookup -Name $DnsName                    # runs while we ping
    $pings = @(Test-PingTargets -Targets (@($facts.Primary.Gateway) + $InternetTargets) -Count $PingCount -TimeoutMs $PingTimeoutMs)
    $facts.Gateway = $pings[0]
    $facts.Internet = @($pings | Select-Object -Skip 1)
    $facts.Dns = Receive-DnsLookup -Lookup $dns -Name $DnsName -TimeoutMs $DnsTimeoutMs
    # many company networks block ping, and one DNS query can fail by chance: then ask Windows' own
    # connectivity test address over HTTP and look up a second name - both at the same time
    $noPingReply = -not ($facts.Internet | Measure-Object -Property Received -Sum).Sum
    $http = if ($noPingReply -or -not $facts.Dns.Ok) { Start-HttpConnectivity }
    if (-not $facts.Dns.Ok) {
        $retry = Start-DnsLookup -Name $DnsRetryName
        $facts.DnsRetry = Receive-DnsLookup -Lookup $retry -Name $DnsRetryName -TimeoutMs $DnsTimeoutMs
    }
    if ($noPingReply -or -not $facts.Dns.Ok) { $facts.HttpOk = Receive-HttpConnectivity -Pending $http -TimeoutMs $DnsTimeoutMs }

    $facts.DurationMs = $clock.ElapsedMilliseconds
    return $facts
}
