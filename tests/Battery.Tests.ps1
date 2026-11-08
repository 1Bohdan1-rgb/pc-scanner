. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'Battery health (Warning < 70%, Critical < 50%)' {
    It 'no battery (desktop) = OK "No battery"' {
        $card = Get-Card (ConvertTo-BatteryResults -Facts (New-BatteryFacts -NoBattery))
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'title' | Should Be 'No battery'
    }
    $cases = @(
        @{ Health = 85; Expected = 'OK' }
        @{ Health = 70; Expected = 'OK' }          # boundary: "below 70" is a warning
        @{ Health = 69; Expected = 'Warning' }
        @{ Health = 65; Expected = 'Warning' }
        @{ Health = 50; Expected = 'Warning' }     # boundary: "below 50" is critical
        @{ Health = 49; Expected = 'Critical' }
        @{ Health = 45; Expected = 'Critical' }
    )
    foreach ($c in $cases) {
        It "$($c.Health)% health = $($c.Expected)" {
            (Get-Card (ConvertTo-BatteryResults -Facts (New-BatteryFacts -Health $c.Health))).Severity | Should Be $c.Expected
        }
    }
}
