. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The Work PC limit (14 days after the release) has its own tests in Hygiene.Tests.ps1.
Describe 'Last Windows update (Warning > 40 days, Critical > 70 days)' {
    $script:Profile = 'home'
    $cases = @(
        @{ Days = 4;  Expected = 'OK' }
        @{ Days = 40; Expected = 'OK' }            # boundary
        @{ Days = 41; Expected = 'Warning' }
        @{ Days = 70; Expected = 'Warning' }       # boundary
        @{ Days = 71; Expected = 'Critical' }
        @{ Days = 169; Expected = 'Critical' }     # a reported case: months without security updates stays Critical
    )
    foreach ($c in $cases) {
        It "last update $($c.Days) days ago = $($c.Expected)" {
            (Get-Card (ConvertTo-UpdateResults -Facts (New-UpdateFacts -DaysSinceUpdate $c.Days)) 'wu-1-last').Severity | Should Be $c.Expected
        }
    }
    $script:Profile = 'work'
}
