. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Network.Collect.ps1')

# Ping (ICMP) is blocked on many networks on purpose. A missing ping reply alone must never sink the score
# in a cascade - but a really broken network stays Critical.

function Get-NetCard { param($Facts, [string]$Id) Get-Card @(ConvertTo-NetworkResults -Facts $Facts) $Id }
function New-DnsFact { param([string]$Name, [bool]$Ok) [pscustomobject]@{ Name = $Name; Ok = $Ok; Ms = 30; Addresses = $(if ($Ok) { @('1.2.3.4') } else { @() }); Error = $(if ($Ok) { $null } else { 'DNS name does not exist' }) } }
function Set-Fact { param($Facts, [string]$Name, $Value) $Facts | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force; $Facts }

Describe 'Network cascade: ping blocked, but the internet works (HTTP test OK)' {
    $facts = New-NetworkFacts -Lost 8
    $facts.Gateway.Received = 0
    $facts = Set-Fact $facts 'HttpOk' $true
    $results = @(ConvertTo-NetworkResults -Facts $facts)

    It 'internet = OK "ping blocked", not Critical' {
        (Get-Card $results 'net-4-internet').Severity | Should Be 'OK'
        (Get-Card $results 'net-4-internet').TextKey | Should Be 'netInternetPingBlocked'
    }
    It 'router that ignores ping = Info (costs nothing), not Critical and not Warning' {
        (Get-Card $results 'net-3-gateway').TextKey | Should Be 'netGatewayNoPing'
        (Get-Card $results 'net-3-gateway').Severity | Should Be 'Info'
    }
    It 'no card is Critical or Warning, the network costs no points' {
        @($results | Where-Object { $_.Severity -in 'Critical', 'Warning' }).Count | Should Be 0
        Get-HealthScore -Results $results | Should Be 100
    }
    It 'router silent but internet pings answered = Info as well' {
        $f = New-NetworkFacts
        $f.Gateway.Received = 0
        (Get-NetCard $f 'net-3-gateway').Severity | Should Be 'Info'
    }
}

Describe 'Network cascade: one DNS query alone does not decide Critical' {
    It 'first lookup failed, no second lookup made = Warning "not confirmed"' {
        $f = New-NetworkFacts
        $f.Dns = New-DnsFact 'microsoft.com' $false
        $card = Get-NetCard $f 'net-5-dns'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'netDnsUnconfirmed'
    }
    It 'both lookups failed, but Windows'' HTTP test worked (it needs DNS too) = Warning, not Critical' {
        $f = New-NetworkFacts
        $f.Dns = New-DnsFact 'microsoft.com' $false
        $f = Set-Fact (Set-Fact $f 'DnsRetry' (New-DnsFact 'www.msftconnecttest.com' $false)) 'HttpOk' $true
        (Get-NetCard $f 'net-5-dns').Severity | Should Be 'Warning'
    }
    It 'first failed, second name found = DNS works (OK), the card shows the second lookup' {
        $f = New-NetworkFacts
        $f.Dns = New-DnsFact 'microsoft.com' $false
        $f = Set-Fact $f 'DnsRetry' (New-DnsFact 'www.msftconnecttest.com' $true)
        $card = Get-NetCard $f 'net-5-dns'
        $card.Severity | Should Be 'OK'
        $card.TextArgs.name | Should Be 'www.msftconnecttest.com'
    }
    It 'REAL broken DNS: internet pings work, two names failed, HTTP test failed = still Critical' {
        $f = New-NetworkFacts
        $f.Dns = New-DnsFact 'microsoft.com' $false
        $f = Set-Fact (Set-Fact $f 'DnsRetry' (New-DnsFact 'www.msftconnecttest.com' $false)) 'HttpOk' $false
        $card = Get-NetCard $f 'net-5-dns'
        $card.Severity | Should Be 'Critical'
        $card.TextKey | Should Be 'netDnsBroken'
        $card.TextArgs.name2 | Should Be 'www.msftconnecttest.com'
    }
    It 'the DNS flush is offered on the "not confirmed" card too' {
        $script:FixRegistry['flushDns'].OfferedFor -contains 'netDnsUnconfirmed' | Should Be $true
    }
}

Describe 'Network cascade: one address blocking ping is not packet loss' {
    It '1.1.1.1 silent (0 of 4), 8.8.8.8 answers 4 of 4 = OK, 0% loss, the blocked address is named' {
        $card = Get-NetCard (New-NetworkFacts -Lost 4) 'net-4-internet'
        $card.Severity | Should Be 'OK'
        $card.TextKey | Should Be 'netInternetHostBlocked'
        $card.TextArgs.loss | Should Be 0
        $card.TextArgs.blocked | Should Be '1.1.1.1'
        $card.TextArgs.answered | Should Be '8.8.8.8'
        (Get-ResultText $card 'summary') | Should Match '1\.1\.1\.1 does not answer ping'
    }
    It 'one address silent, the other loses 1 of 4 (25%) = real loss, measured once: Info' {
        $card = Get-NetCard (New-NetworkFacts -Lost 5) 'net-4-internet'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'netInternetSlow'
        $card.TextArgs.loss | Should Be 25
    }
    It 'one address silent, the other slow (200 ms) = slow, measured once: Info' {
        (Get-NetCard (New-NetworkFacts -Lost 4 -AvgMs 200) 'net-4-internet').TextKey | Should Be 'netInternetSlow'
    }
    It 'loss spread over both addresses is still measured: 1 + 1 of 8 lost = 25%, slow (Info: one measurement)' {
        $f = New-NetworkFacts
        $f.Internet[0].Received = 3; $f.Internet[1].Received = 3
        (Get-NetCard $f 'net-4-internet').TextKey | Should Be 'netInternetSlow'
    }
}

Describe 'Network cascade: offline on purpose is a state, not a fault' {
    function New-OfflineFacts { param($Airplane, [bool]$Disabled) [pscustomobject]@{ Errors = @{}; Primary = $null; AirplaneMode = $Airplane; AdaptersDisabled = $Disabled } }

    It 'Airplane mode on = one Info card, nothing else, no points lost' {
        $results = @(ConvertTo-NetworkResults -Facts (New-OfflineFacts $true $false))
        $results.Count | Should Be 1
        $results[0].Severity | Should Be 'Info'
        $results[0].TextKey | Should Be 'netOfflineByChoice'
        Get-ResultText $results[0] 'summary' | Should Be 'Airplane mode is on'
        Get-HealthScore -Results $results | Should Be 100
    }
    It 'every adapter turned off by hand = Info' {
        $card = Get-NetCard (New-OfflineFacts $false $true) 'net-1-adapter'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'summary' | Should Be 'every network adapter is turned off'
    }
    It 'no adapter connected and no sign of a choice = still Critical' {
        $card = Get-NetCard (New-OfflineFacts $false $false) 'net-1-adapter'
        $card.Severity | Should Be 'Critical'
        $card.TextKey | Should Be 'netAdapterNone'
    }
    It 'Airplane mode not readable = Critical as before (a choice is never guessed)' {
        (Get-NetCard (New-OfflineFacts $null $false) 'net-1-adapter').Severity | Should Be 'Critical'
    }
}

Describe 'Network cascade: a really broken network stays Critical' {
    It 'no active adapter = Critical' {
        (Get-NetCard ([pscustomobject]@{ Errors = @{}; Primary = $null }) 'net-1-adapter').Severity | Should Be 'Critical'
    }
    It 'address 169.254.x.x = Critical' {
        (Get-NetCard (New-NetworkFacts -IPv4 '169.254.3.4') 'net-2-ip').Severity | Should Be 'Critical'
    }
    It 'no gateway = Critical' {
        $f = New-NetworkFacts
        $f.Primary.Gateway = $null
        $f.RemoteSkipped = $true
        $card = Get-NetCard $f 'net-2-ip'
        $card.Severity | Should Be 'Critical'
        $card.TextKey | Should Be 'netIpNoGateway'
    }
    It 'router AND internet silent, HTTP test failed = both Critical' {
        $f = New-NetworkFacts -Lost 8
        $f.Gateway.Received = 0
        $f = Set-Fact $f 'HttpOk' $false
        $results = @(ConvertTo-NetworkResults -Facts $f)
        (Get-Card $results 'net-3-gateway').Severity | Should Be 'Critical'
        (Get-Card $results 'net-4-internet').Severity | Should Be 'Critical'
        (Get-Card $results 'net-4-internet').TextKey | Should Be 'netInternetDown'
    }
}

Describe 'Network collector: second DNS lookup and HTTP test only when needed' {
    Mock Get-NetAdapter { [pscustomobject]@{ Name = 'Wi-Fi'; InterfaceDescription = 'Test'; Status = 'Up'; PhysicalMediaType = 'Native 802.11'; Virtual = $false; LinkSpeed = '1 Gbps'; ifIndex = 9 } }
    Mock Get-NetIPInterface { throw 'not needed' }
    Mock Get-NetIPConfiguration { [pscustomobject]@{ IPv4Address = @([pscustomobject]@{ IPAddress = '192.168.1.20' }); IPv4DefaultGateway = @([pscustomobject]@{ NextHop = '192.168.1.1' }); DNSServer = @() } }
    Mock Get-WifiFacts { [pscustomobject]@{ Ssid = 'TestNet'; SignalPercent = 80 } }
    Mock Start-DnsLookup { [pscustomobject]@{ Name = $Name } }
    Mock Start-HttpConnectivity { 'pending' }
    Mock Receive-HttpConnectivity { $true }

    Context 'pings answered, first lookup works' {
        Mock Test-PingTargets { foreach ($t in $Targets) { [pscustomobject]@{ Target = $t; Sent = 4; Received = 4; AvgMs = 10; Error = '' } } }
        Mock Receive-DnsLookup { New-DnsFact $Name $true }
        $facts = Get-NetworkFacts -PingCount 4
        It 'no second lookup, no HTTP test' {
            $facts.DnsRetry | Should BeNullOrEmpty
            $facts.HttpOk | Should BeNullOrEmpty
            Assert-MockCalled Start-DnsLookup -Times 1 -Exactly -Scope Context
            Assert-MockCalled Start-HttpConnectivity -Times 0 -Exactly -Scope Context
        }
    }
    Context 'pings answered, first lookup fails' {
        Mock Test-PingTargets { foreach ($t in $Targets) { [pscustomobject]@{ Target = $t; Sent = 4; Received = 4; AvgMs = 10; Error = '' } } }
        Mock Receive-DnsLookup { New-DnsFact $Name ($Name -ne 'microsoft.com') }
        $facts = Get-NetworkFacts -PingCount 4
        It 'a second name is looked up and the HTTP test runs' {
            $facts.DnsRetry.Name | Should Be 'www.msftconnecttest.com'
            $facts.DnsRetry.Ok | Should Be $true
            $facts.HttpOk | Should Be $true
            Assert-MockCalled Start-DnsLookup -Times 1 -Exactly -Scope Context -ParameterFilter { $Name -eq 'www.msftconnecttest.com' }
        }
        It 'the card is OK (the retry found it)' {
            (Get-NetCard $facts 'net-5-dns').Severity | Should Be 'OK'
        }
    }
    Context 'no ping answered at all' {
        Mock Test-PingTargets { foreach ($t in $Targets) { [pscustomobject]@{ Target = $t; Sent = 4; Received = 0; AvgMs = $null; Error = '' } } }
        Mock Receive-DnsLookup { New-DnsFact $Name $true }
        $facts = Get-NetworkFacts -PingCount 4
        It 'the HTTP test runs, and with it the verdict is "internet works, ping blocked"' {
            $facts.HttpOk | Should Be $true
            (Get-NetCard $facts 'net-4-internet').TextKey | Should Be 'netInternetPingBlocked'
            (Get-NetCard $facts 'net-3-gateway').Severity | Should Be 'Info'
        }
    }
}

Describe 'Network collector: offline on purpose is read, never guessed' {
    Mock Get-NetIPInterface { throw 'not needed' }
    Mock Get-NetIPConfiguration { throw 'not needed' }

    Context 'every physical adapter Disabled' {
        Mock Get-NetAdapter {
            [pscustomobject]@{ Name = 'Wi-Fi'; Status = 'Disabled'; PhysicalMediaType = 'Native 802.11'; Virtual = $false; ifIndex = 9 }
            [pscustomobject]@{ Name = 'Ethernet'; Status = 'Disabled'; PhysicalMediaType = '802.3'; Virtual = $false; ifIndex = 7 }
        }
        Mock Get-ItemProperty { [pscustomobject]@{ '(default)' = 0 } }
        $facts = Get-NetworkFacts
        It 'AdaptersDisabled, no primary adapter, Airplane mode off' {
            $facts.AdaptersDisabled | Should Be $true
            $facts.Primary | Should BeNullOrEmpty
            $facts.AirplaneMode | Should Be $false
        }
    }
    Context 'one adapter only unplugged (Disconnected)' {
        Mock Get-NetAdapter {
            [pscustomobject]@{ Name = 'Wi-Fi'; Status = 'Disabled'; PhysicalMediaType = 'Native 802.11'; Virtual = $false; ifIndex = 9 }
            [pscustomobject]@{ Name = 'Ethernet'; Status = 'Disconnected'; PhysicalMediaType = '802.3'; Virtual = $false; ifIndex = 7 }
        }
        Mock Get-ItemProperty { [pscustomobject]@{ '(default)' = 0 } }
        $facts = Get-NetworkFacts
        It 'not "turned off on purpose" = the card stays Critical' {
            $facts.AdaptersDisabled | Should Be $false
            (Get-NetCard $facts 'net-1-adapter').Severity | Should Be 'Critical'
        }
    }
    Context 'Airplane mode switch' {
        It '1 = on' {
            Mock Get-ItemProperty { [pscustomobject]@{ '(default)' = 1 } }
            Get-AirplaneMode | Should Be $true
        }
        It '0 = off' {
            Mock Get-ItemProperty { [pscustomobject]@{ '(default)' = 0 } }
            Get-AirplaneMode | Should Be $false
        }
        It 'not readable = unknown ($null), never "on"' {
            Mock Get-ItemProperty { throw 'access denied' }
            Get-AirplaneMode | Should BeNullOrEmpty
        }
    }
}

Describe 'Network cascade: texts in both languages' {
    $keys = 'result.netOfflineByChoice.title', 'result.netInternetHostBlocked.title', 'result.netDnsUnconfirmed.title', 'net.offline.airplane', 'net.offline.disabled'
    It 'English' { foreach ($k in $keys) { Get-Text -Key $k | Should Not BeNullOrEmpty } }
    It 'Ukrainian' {
        Set-Language -Code 'uk'
        try {
            Get-Text -Key 'result.netOfflineByChoice.title' | Should Be 'Офлайн навмисно'
            Get-Text -Key 'net.offline.airplane' | Should Be 'увімкнено режим «У літаку»'
            foreach ($k in $keys) { Get-Text -Key $k | Should Not BeNullOrEmpty }
        }
        finally { Set-Language -Code 'en' }
    }
}
