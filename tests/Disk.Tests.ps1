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
        @{ Name = '71 °C once = Info (one measurement)'; Temp = 71; Wear = 5;  Expected = 'Info' }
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

Describe 'Disk: service partitions and secondary drives are not false alarms' {
    . (Join-Path $script:RepoRoot 'src\checks\Disk.Collect.ps1')

    function New-VolumeFacts {
        param([string]$Drive, [double]$FreeGB, [double]$SizeGB, [object]$System, [string]$Kind = 'data', [string]$Label = 'Data')
        $volume = [pscustomobject]@{ drive = $Drive; label = $Label; sizeGB = $SizeGB; freeGB = $FreeGB; freePercent = 100 * $FreeGB / $SizeGB; kind = $Kind }
        if ($null -ne $System) { $volume | Add-Member -NotePropertyName system -NotePropertyValue ([bool]$System) }
        [pscustomobject]@{ Warnings = @(); Errors = @{}; Volumes = @($volume); Physical = @() }
    }

    It 'the reported case: an empty 10 GB image partition (9.96 GB free, 99.6%) is not Critical' {
        $card = Get-Card (ConvertTo-DiskResults -Facts (New-VolumeFacts -Drive 'R:' -FreeGB 9.96 -SizeGB 10 -System $false)) 'disk-space-R'
        $card.Severity | Should Be 'OK'
    }
    It 'free and used are not swapped: the card shows free space, the header bar shows the used share' {
        $card = Get-Card (ConvertTo-DiskResults -Facts (New-VolumeFacts -Drive 'R:' -FreeGB 9.96 -SizeGB 10 -System $false)) 'disk-space-R'
        Get-ResultText $card 'summary' | Should Be '10 GB free of 10 GB (99.6% free)'      # the text from the report: free, not used
        $row = New-DiskRow -Disk ([pscustomobject]@{ drive = 'R:'; label = 'Image'; sizeGB = 10; freeGB = 9.96; kind = 'data'; system = $false })
        $row.Children[1].Value | Should Be 0
        $row.Children[1].ReadLocalValue([Windows.Controls.Control]::ForegroundProperty).ResourceKey | Should Be 'AccentBrush'
    }
    It 'a full secondary drive is a Warning, never Critical' {
        (Get-Card (ConvertTo-DiskResults -Facts (New-VolumeFacts -Drive 'D:' -FreeGB 0.5 -SizeGB 500 -System $false)) 'disk-space-D').Severity | Should Be 'Warning'
        (Get-Card (ConvertTo-DiskResults -Facts (New-VolumeFacts -Drive 'D:' -FreeGB 5 -SizeGB 100 -System $false)) 'disk-space-D').Severity | Should Be 'Warning'
    }
    It 'a secondary drive is judged by % only (GB limits are for Windows updates)' {
        (Get-Card (ConvertTo-DiskResults -Facts (New-VolumeFacts -Drive 'D:' -FreeGB 15 -SizeGB 100 -System $false)) 'disk-space-D').Severity | Should Be 'OK'
        (Get-Card (ConvertTo-DiskResults -Facts (New-VolumeFacts -Drive 'D:' -FreeGB 9.9 -SizeGB 100 -System $false)) 'disk-space-D').Severity | Should Be 'Warning'
    }
    It 'the Windows drive keeps the strict rules: same numbers, Critical' {
        (Get-Card (ConvertTo-DiskResults -Facts (New-VolumeFacts -Drive 'C:' -FreeGB 5 -SizeGB 100 -System $true)) 'disk-space-C').Severity | Should Be 'Critical'
        (Get-Card (ConvertTo-DiskResults -Facts (New-VolumeFacts -Drive 'C:' -FreeGB 15 -SizeGB 100 -System $true)) 'disk-space-C').Severity | Should Be 'Warning'
    }
    It 'a secondary drive has its own texts (no "Windows may not start")' {
        $card = Get-Card (ConvertTo-DiskResults -Facts (New-VolumeFacts -Drive 'D:' -FreeGB 5 -SizeGB 100 -System $false)) 'disk-space-D'
        $card.TextKey | Should Be 'diskSpaceWarningData'
        Get-ResultText $card 'details' | Should Match 'not the Windows drive'
        (Get-Card (ConvertTo-DiskResults -Facts (New-VolumeFacts -Drive 'D:' -FreeGB 50 -SizeGB 100 -System $false)) 'disk-space-D').TextKey | Should Be 'diskSpaceOKData'
    }
    It 'facts without the system flag fall back to the drive letter' {
        Test-SystemVolume -Volume ([pscustomobject]@{ drive = 'C:' }) -SystemDrive 'C:' | Should Be $true
        Test-SystemVolume -Volume ([pscustomobject]@{ drive = 'D:' }) -SystemDrive 'C:' | Should Be $false
        Test-SystemVolume -Volume ([pscustomobject]@{ drive = 'C:'; system = $false }) -SystemDrive 'C:' | Should Be $false
    }

    $basic = [pscustomobject]@{ GptType = '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'; Type = 'Basic'; IsSystem = $false; IsHidden = $false; DiskNumber = 0; MbrType = $null; NoDefaultDriveLetter = $false }
    $noLetter = [pscustomobject]@{ GptType = '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'; Type = 'Basic'; IsSystem = $false; IsHidden = $false; DiskNumber = 0; MbrType = $null; NoDefaultDriveLetter = $true }
    $mbrWinRe = [pscustomobject]@{ GptType = $null; Type = 'Unknown'; IsSystem = $false; IsHidden = $false; DiskNumber = 0; MbrType = 0x27; NoDefaultDriveLetter = $false }
    $cases = @(
        @{ Name = 'partition marked "no default drive letter" = system'; Size = 10;  Label = 'Image';          Part = $noLetter; Expected = 'system' }
        @{ Name = 'MBR WinRE partition (0x27) = system';                  Size = 10;  Label = '';               Part = $mbrWinRe; Expected = 'system' }
        @{ Name = 'label "Recovery Image" = system';                      Size = 20;  Label = 'Recovery Image'; Part = $basic;    Expected = 'system' }
        @{ Name = 'label "Images", 10 GB = system (OEM image)';           Size = 10;  Label = 'Images';         Part = $basic;    Expected = 'system' }
        @{ Name = 'label "Images", 1 TB = data (photos)';                 Size = 1000; Label = 'Images';        Part = $basic;    Expected = 'data' }
        @{ Name = 'label "Data", 10 GB = data';                           Size = 10;  Label = 'Data';           Part = $basic;    Expected = 'data' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            Get-VolumeKind -Drive 'R:' -SizeGB $c.Size -Label $c.Label -Partition $c.Part -PartitionsKnown $true -BusType 'NVMe' -SystemDrive 'C:' -MinDataGB 8 | Should Be $c.Expected
        }
    }
}
