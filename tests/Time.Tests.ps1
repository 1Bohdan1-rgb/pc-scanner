. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'Clock offset (Warning > 60 s, Critical > 300 s, either direction)' {
    $cases = @(
        @{ Offset = 0.4;  Expected = 'OK' }
        @{ Offset = 60;   Expected = 'OK' }        # boundary
        @{ Offset = 61;   Expected = 'Warning' }
        @{ Offset = -61;  Expected = 'Warning' }   # PC ahead
        @{ Offset = 300;  Expected = 'Warning' }   # boundary
        @{ Offset = 301;  Expected = 'Critical' }
        @{ Offset = -400; Expected = 'Critical' }
    )
    foreach ($c in $cases) {
        It "offset $($c.Offset) s = $($c.Expected)" {
            (Get-Card (ConvertTo-TimeResults -Facts (New-TimeFacts -OffsetSec $c.Offset)) 'time-1-offset').Severity | Should Be $c.Expected
        }
    }
}
