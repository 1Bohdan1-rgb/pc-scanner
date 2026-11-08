. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'Blue screens (Critical: any in 7 days or 2+ in 30 days; one older = Warning)' {
    $cases = @(
        @{ Name = 'none = OK';                          Days = @();       Expected = 'OK' }
        @{ Name = '1 BSOD 3 days ago = Critical';       Days = @(3);      Expected = 'Critical' }
        @{ Name = '1 BSOD 6 days ago = Critical';       Days = @(6);      Expected = 'Critical' }
        @{ Name = '1 BSOD 8 days ago = Warning';        Days = @(8);      Expected = 'Warning' }
        @{ Name = '1 BSOD 20 days ago = Warning';       Days = @(20);     Expected = 'Warning' }
        @{ Name = '2 BSODs in 30 days = Critical';      Days = @(12, 25); Expected = 'Critical' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            (Get-Card (ConvertTo-StabilityResults -Facts (New-StabilityFacts -BsodDaysAgo $c.Days)) 'stab-1-bsod').Severity | Should Be $c.Expected
        }
    }
}

Describe 'Unexpected shutdowns (3+ = Warning, 1-2 = Info)' {
    $cases = @(
        @{ Count = 0; Expected = 'OK' }
        @{ Count = 1; Expected = 'Info' }
        @{ Count = 2; Expected = 'Info' }
        @{ Count = 3; Expected = 'Warning' }
    )
    foreach ($c in $cases) {
        It "$($c.Count) shutdown(s) = $($c.Expected)" {
            $days = @(1..$c.Count | Where-Object { $c.Count } | ForEach-Object { $_ * 5 })
            (Get-Card (ConvertTo-StabilityResults -Facts (New-StabilityFacts -ShutdownDaysAgo $days)) 'stab-2-shutdown').Severity | Should Be $c.Expected
        }
    }
    It 'card text says holding the power button also counts' {
        $card = Get-Card (ConvertTo-StabilityResults -Facts (New-StabilityFacts -ShutdownDaysAgo @(3))) 'stab-2-shutdown'
        Get-ResultText $card 'details' | Should Match 'power button'
    }
}

Describe 'Stability period' {
    It '30 days, the same in Quick and Full scan' {
        $check = $script:CheckRegistry | Where-Object Id -eq 'stability'
        (Get-BackgroundParameters -Background $check.Background).Days | Should Be 30
    }
}

Describe 'Drivers: at most 10 device cards' {
    It '12 problem devices = 10 cards' {
        $devices = @(1..12 | ForEach-Object { [pscustomobject]@{ Name = "Device $_"; Class = 'USB'; Code = 43; DeviceId = "TEST\DEVICE\$_" } })
        @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = $devices })).Count | Should Be 10
    }
    It 'display adapter with an error = Critical, other device = Warning' {
        $devices = @(
            [pscustomobject]@{ Name = 'GPU'; Class = 'Display'; Code = 43; DeviceId = 'TEST\GPU' }
            [pscustomobject]@{ Name = 'Cam'; Class = 'Camera'; Code = 28; DeviceId = 'TEST\CAM' }
        )
        $results = @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = $devices }))
        ($results | Where-Object { $_.TextArgs.name -eq 'GPU' }).Severity | Should Be 'Critical'
        ($results | Where-Object { $_.TextArgs.name -eq 'Cam' }).Severity | Should Be 'Warning'
    }
}
