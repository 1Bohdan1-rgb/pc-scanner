. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'PC profile: encryption' {
    $cases = @(
        @{ Name = 'Home: BitLocker off on a laptop = Info';       Profile = 'home'; Status = 'FullyDecrypted'; Protected = $false; Laptop = $true;  Expected = 'Info' }
        @{ Name = 'Work: BitLocker off on a laptop = Warning';    Profile = 'work'; Status = 'FullyDecrypted'; Protected = $false; Laptop = $true;  Expected = 'Warning' }
        @{ Name = 'Work: BitLocker off on a desktop = OK (info)'; Profile = 'work'; Status = 'FullyDecrypted'; Protected = $false; Laptop = $false; Expected = 'OK' }
        @{ Name = 'Work: encryption suspended = Critical';        Profile = 'work'; Status = 'FullyEncrypted'; Protected = $false; Laptop = $true;  Expected = 'Critical' }
        @{ Name = 'Home: encryption suspended = Info';            Profile = 'home'; Status = 'FullyEncrypted'; Protected = $false; Laptop = $true;  Expected = 'Info' }
        @{ Name = 'Home: encrypted and protected = OK';           Profile = 'home'; Status = 'FullyEncrypted'; Protected = $true;  Laptop = $true;  Expected = 'OK' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            $script:Profile = $c.Profile
            try {
                $facts = New-EncryptionFacts -Status $c.Status -Protected $c.Protected -IsLaptop $c.Laptop
                (Get-Card (ConvertTo-EncryptionResults -Facts $facts)).Severity | Should Be $c.Expected
            }
            finally { $script:Profile = 'work' }
        }
    }
}

Describe 'PC profile: domain / Entra and group policy' {
    $script:SystemInfo = [pscustomobject]@{ Computer = [pscustomobject]@{ Domain = 'contoso.local' } }
    It 'Work: broken secure channel = Critical' {
        (Get-Card (ConvertTo-JoinResults -Facts (New-JoinFacts -Domain 'contoso.local' -ChannelOk $false))).Severity | Should Be 'Critical'
    }
    It 'Home: the same PC = one Info card' {
        $script:Profile = 'home'
        try {
            $results = @(ConvertTo-JoinResults -Facts (New-JoinFacts -Domain 'contoso.local' -ChannelOk $false))
            $results.Count | Should Be 1
            $results[0].Severity | Should Be 'Info'
        }
        finally { $script:Profile = 'work' }
    }
    It 'Work: "Refresh group policy" offered on a domain PC' {
        Test-FixAvailable -Fix $script:FixRegistry['refreshPolicy'] | Should Be $true
    }
    It 'Home: "Refresh group policy" hidden' {
        $script:Profile = 'home'
        try { Test-FixAvailable -Fix $script:FixRegistry['refreshPolicy'] | Should Be $false }
        finally { $script:Profile = 'work' }
    }
    It 'Antivirus, disks, updates, network do not depend on the profile' {
        $script:Profile = 'home'
        try {
            (Get-Card (ConvertTo-DiskResults -Facts (New-DiskFacts -FreeGB 8 -SizeGB 476)) 'disk-space-C').Severity | Should Be 'Critical'
            (Get-Card (ConvertTo-DefenderResults -Facts (New-DefenderFacts -SignatureDays 20)) 'def-2-signatures').Severity | Should Be 'Critical'
            (Get-Card (ConvertTo-UpdateResults -Facts (New-UpdateFacts -DaysSinceUpdate 80)) 'wu-1-last').Severity | Should Be 'Critical'
            (Get-Card (ConvertTo-NetworkResults -Facts (New-NetworkFacts -IPv4 '169.254.1.1')) 'net-2-ip').Severity | Should Be 'Critical'
        }
        finally { $script:Profile = 'work' }
    }
    $script:SystemInfo = $null
}
