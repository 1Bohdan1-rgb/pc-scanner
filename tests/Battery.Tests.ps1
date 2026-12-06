. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'Battery health (Warning < 70%, badly worn < 50% - still Warning, never Critical)' {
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
        @{ Health = 50; Expected = 'Warning' }     # boundary: "below 50" is badly worn (text), still Warning
        @{ Health = 49; Expected = 'Warning' }
        @{ Health = 45; Expected = 'Warning' }
    )
    It 'below 50% keeps the stronger "badly worn" text, but not Critical' {
        $card = Get-Card (ConvertTo-BatteryResults -Facts (New-BatteryFacts -Health 49))
        $card.TextKey | Should Be 'batHealthBad'
        $card.Severity | Should Be 'Warning'
        (Get-Card (ConvertTo-BatteryResults -Facts (New-BatteryFacts -Health 50))).TextKey | Should Be 'batHealthWorn'
    }
    foreach ($c in $cases) {
        It "$($c.Health)% health = $($c.Expected)" {
            (Get-Card (ConvertTo-BatteryResults -Facts (New-BatteryFacts -Health $c.Health))).Severity | Should Be $c.Expected
        }
    }
}
