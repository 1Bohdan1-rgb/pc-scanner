. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'Disk: free space (Critical < 10 GB; Warning < 25 GB or < 10%)' {
    $cases = @(
        @{ Name = '35 GB free of 476 GB (7%) = Warning, not Critical'; Free = 35;    Size = 476;  Expected = 'Warning' }
        @{ Name = '8 GB free = Critical';                              Free = 8;     Size = 476;  Expected = 'Critical' }
        @{ Name = '200 GB free of 2 TB (10%) = OK';                    Free = 200;   Size = 2000; Expected = 'OK' }
        @{ Name = 'exactly 10 GB free = Warning (Critical is below 10)'; Free = 10;  Size = 476;  Expected = 'Warning' }
        @{ Name = '9.9 GB free = Critical';                            Free = 9.9;   Size = 476;  Expected = 'Critical' }
        @{ Name = 'exactly 25 GB free of 200 GB (12.5%) = OK';         Free = 25;    Size = 200;  Expected = 'OK' }
        @{ Name = '24.9 GB free of 200 GB = Warning (GB rule)';        Free = 24.9;  Size = 200;  Expected = 'Warning' }
        @{ Name = '199 GB free of 2 TB (9.95%) = Warning (% rule)';    Free = 199;   Size = 2000; Expected = 'Warning' }
        @{ Name = '9 GB free of 20 GB (45%) = Critical: GB wins';      Free = 9;     Size = 20;   Expected = 'Critical' }
        @{ Name = '9.96 GB free = Critical (not rounded up to 10)';    Free = 9.96;  Size = 476;  Expected = 'Critical' }
        @{ Name = '199.9 GB free of 2 TB (9.995%) = Warning';          Free = 199.9; Size = 2000; Expected = 'Warning' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            $card = Get-Card (ConvertTo-DiskResults -Facts (New-DiskFacts -FreeGB $c.Free -SizeGB $c.Size)) 'disk-space-C'
            $card.Severity | Should Be $c.Expected
        }
    }
    It 'card text shows both GB and %' {
        $card = Get-Card (ConvertTo-DiskResults -Facts (New-DiskFacts -FreeGB 35 -SizeGB 476)) 'disk-space-C'
        Get-ResultText $card 'summary' | Should Be '35 GB free of 476 GB (7.4% free)'
    }
}

Describe 'Disk: temperature (> 70 °C) and SSD wear (> 80%)' {
    $cases = @(
        @{ Name = '70 °C = OK';   Temp = 70; Wear = 5;  Expected = 'OK' }
        @{ Name = '71 °C = Warning'; Temp = 71; Wear = 5;  Expected = 'Warning' }
        @{ Name = 'wear 80% = OK'; Temp = 40; Wear = 80; Expected = 'OK' }
        @{ Name = 'wear 81% = Warning'; Temp = 40; Wear = 81; Expected = 'Warning' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            $card = Get-Card (ConvertTo-DiskResults -Facts (New-DiskFacts -FreeGB 100 -SizeGB 476 -Temperature $c.Temp -Wear $c.Wear)) 'disk-wear-0'
            $card.Severity | Should Be $c.Expected
        }
    }
    It 'no temperature and no wear reported = no wear card' {
        $results = ConvertTo-DiskResults -Facts (New-DiskFacts -FreeGB 100 -SizeGB 476 -Temperature 0 -Wear $null)
        Get-Card $results 'disk-wear-0' | Should BeNullOrEmpty
    }
}
