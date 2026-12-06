. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'Network: IP address' {
    It 'IP 169.254.x.x (no DHCP) = Critical' {
        (Get-Card (ConvertTo-NetworkResults -Facts (New-NetworkFacts -IPv4 '169.254.12.7')) 'net-2-ip').Severity | Should Be 'Critical'
    }
    It 'normal IP = OK' {
        (Get-Card (ConvertTo-NetworkResults -Facts (New-NetworkFacts)) 'net-2-ip').Severity | Should Be 'OK'
    }
}

Describe 'Network: packet loss (> 15% of 8 pings) and latency (> 150 ms)' {
    $cases = @(
        @{ Name = '0 lost of 8 = OK';                    Lost = 0; Ms = 20;  Expected = 'OK' }
        @{ Name = '1 lost of 8 (12.5%) = OK';            Lost = 1; Ms = 20;  Expected = 'OK' }
        @{ Name = '2 lost of 8 (25%) = Info (one measurement)'; Lost = 2; Ms = 20;  Expected = 'Info' }
        @{ Name = 'all 8 lost = Critical (no internet)'; Lost = 8; Ms = 20;  Expected = 'Critical' }
        @{ Name = '150 ms average = OK';                 Lost = 0; Ms = 150; Expected = 'OK' }
        @{ Name = '151 ms average = Info (one measurement)'; Lost = 0; Ms = 151; Expected = 'Info' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            (Get-Card (ConvertTo-NetworkResults -Facts (New-NetworkFacts -Lost $c.Lost -AvgMs $c.Ms)) 'net-4-internet').Severity | Should Be $c.Expected
        }
    }
}

Describe 'Network: Wi-Fi signal (Info < 40%: one measurement)' {
    $cases = @(
        @{ Signal = 80; Expected = 'OK' }
        @{ Signal = 40; Expected = 'OK' }          # boundary
        @{ Signal = 39; Expected = 'Info' }
    )
    foreach ($c in $cases) {
        It "signal $($c.Signal)% = $($c.Expected)" {
            (Get-Card (ConvertTo-NetworkResults -Facts (New-NetworkFacts -Signal $c.Signal)) 'net-6-wifi').Severity | Should Be $c.Expected
        }
    }
    It 'Ethernet = no Wi-Fi card' {
        Get-Card (ConvertTo-NetworkResults -Facts (New-NetworkFacts -Type 'ethernet')) 'net-6-wifi' | Should BeNullOrEmpty
    }
}

Describe 'Network: technical limits reach the collector' {
    $check = $script:CheckRegistry | Where-Object Id -eq 'network'
    $parameters = Get-BackgroundParameters -Background $check.Background
    It '4 pings per target (8 internet pings)' { $parameters.PingCount | Should Be 4 }
    It 'ping timeout 1000 ms' { $parameters.PingTimeoutMs | Should Be 1000 }
    It 'DNS timeout 4000 ms' { $parameters.DnsTimeoutMs | Should Be 4000 }
    It 'whole check stopped after 20000 ms (slow DNS is not "Not checked")' { $check.TimeoutMs | Should Be 20000 }
    It 'the limit comes from thresholds.json, built-in default the same' {
        Get-Threshold 'network.checkTimeoutMs' | Should Be 20000
        $script:ThresholdDefaults['network.checkTimeoutMs'] | Should Be 20000
    }
}
