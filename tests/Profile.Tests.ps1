. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'PC profile: encryption' {
    $cases = @(
        @{ Name = 'Home: BitLocker off on a laptop = Info';       Profile = 'home'; Status = 'FullyDecrypted'; Protected = $false; Laptop = $true;  Expected = 'Info' }
        @{ Name = 'Work: BitLocker off on a laptop = Warning';    Profile = 'work'; Status = 'FullyDecrypted'; Protected = $false; Laptop = $true;  Expected = 'Warning' }
        @{ Name = 'Work: BitLocker off on a desktop = OK (info)'; Profile = 'work'; Status = 'FullyDecrypted'; Protected = $false; Laptop = $false; Expected = 'OK' }
        @{ Name = 'Work: encryption suspended = Info (routine)';  Profile = 'work'; Status = 'FullyEncrypted'; Protected = $false; Laptop = $true;  Expected = 'Info' }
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

Describe 'PC profile switch: re-rated once, the window stays responsive' {
    $script:ProfileEvalCalls = @{}
    $makeCheck = {
        param($Id, [bool]$Aware)
        [pscustomobject]@{
            Id = $Id; ProfileAware = $Aware
            Evaluate = [scriptblock]::Create("`$script:ProfileEvalCalls['$Id'] = 1 + [int]`$script:ProfileEvalCalls['$Id']; New-ScanResult -Id '$Id-new' -CheckId '$Id' -Severity Warning -TextKey secSmb1Server")
        }
    }
    $old = {
        param($Id, $Check)
        $r = New-ScanResult -Id $Id -CheckId $Check -Severity OK -TextKey secSmb1Server
        $r | Add-Member -NotePropertyName ProducedBy -NotePropertyValue $Check -Force
        $r
    }
    $checks = @((& $makeCheck 'a' $true), (& $makeCheck 'b' $true), (& $makeCheck 'c' $false), (& $makeCheck 'd' $true))
    $scan = [pscustomobject]@{ Context = $null; Results = @((& $old 'a-old' 'a'), (& $old 'b-old' 'b'), (& $old 'c-old' 'c'), (& $old 'd-old' 'd')); Profile = 'work' }

    It 'every profile-aware check with kept facts is evaluated once; its cards are replaced, all others stay' {
        $script:ProfileEvalCalls = @{}
        $results = Get-ProfileReratedResults -Scan $scan -Store @{ a = 'facts'; b = 'facts'; c = 'facts' } -Checks $checks
        (@($results | ForEach-Object Id | Sort-Object) -join ',') | Should Be 'a-new,b-new,c-old,d-old'
        $script:ProfileEvalCalls['a'] | Should Be 1
        $script:ProfileEvalCalls['b'] | Should Be 1
        $script:ProfileEvalCalls.ContainsKey('c') | Should Be $false      # not profile-aware
        $script:ProfileEvalCalls.ContainsKey('d') | Should Be $false      # no facts kept
        @($results | Where-Object Id -eq 'a-new')[0].ProducedBy | Should Be 'a'
    }
    It 'nothing to re-rate = $null (the list on screen stays)' {
        Get-ProfileReratedResults -Scan $scan -Store @{} -Checks $checks | Should BeNullOrEmpty
    }

    Context 'on the real window' {
        Add-Type -AssemblyName PresentationFramework
        $saved = @{ UI = $script:UI; LastScan = $script:LastScan; Profile = $script:Profile; Status = $script:ScanStatus; Scanning = $script:IsScanning; Facts = $script:CheckFacts }
        $script:CheckFacts = @{ security = 'facts' }
        $script:UI = Import-Xaml -Path $script:Paths.MainXaml
        Update-UiStrings
        Mock Save-Settings { }
        Mock Initialize-ToolsPanel { }
        Mock Show-ScanResults { }
        Mock Get-ProfileReratedResults { , @((New-ScanResult -Id 'x' -CheckId 'x' -Severity OK -TextKey secSmb1Server)) }
        try {
            $script:IsScanning = $false
            $script:Profile = 'work'
            $script:LastScan = [pscustomobject]@{ Context = $null; Results = @(); Profile = 'work' }
            Set-ScanStatus -Key 'scan.done' -Arguments @{ checks = 3; findings = 5; seconds = 1 }
            $script:UI.ProfileHome.IsEnabled = $true; $script:UI.ProfileWork.IsEnabled = $true

            It 'the switch only shows "Re-rating..." and turns the profile buttons off - no card is rebuilt yet' {
                Switch-Profile -Name 'home'
                $script:UI.ScanStepText.Text | Should Be 'Re-rating the findings for Home PC...'
                $script:UI.ProfileHome.IsEnabled | Should Be $false
                $script:UI.ProfileWork.IsEnabled | Should Be $false
                $script:ProfileRerating | Should Be $true
                Assert-MockCalled Show-ScanResults -Exactly 0 -Scope It
                Assert-MockCalled Get-ProfileReratedResults -Exactly 0 -Scope It
            }
            It 'a scan cannot start while the cards are re-rated' {
                $script:ProfileRerating | Should Be $true
                Start-Scan
                $script:IsScanning | Should Be $false
            }
            It 'then the cards are rebuilt exactly once and the window is back to normal' {
                Complete-ProfileRerating -Name 'home' -PreviousStatus @{ Key = 'scan.done'; Arguments = @{ checks = 3; findings = 5; seconds = 1 } }
                Assert-MockCalled Get-ProfileReratedResults -Exactly 1 -Scope It
                Assert-MockCalled Show-ScanResults -Exactly 1 -Scope It
                $script:LastScan.Profile | Should Be 'home'
                @($script:LastScan.Results)[0].Id | Should Be 'x'
                $script:ProfileRerating | Should Be $false
                $script:UI.ProfileHome.IsEnabled | Should Be $true
                $script:UI.ProfileWork.IsEnabled | Should Be $true
                $script:ScanStatus.Key | Should Be 'scan.done'
            }
            It 'the text exists in both languages' {
                Set-Language -Code 'uk'
                try { Get-Text -Key 'profile.rerating' -Arguments @{ profile = '@profile.work' } | Should Be 'Перераховую знахідки для профілю «Робочий ПК»...' }
                finally { Set-Language -Code 'en' }
            }
        }
        finally {
            $script:UI = $saved.UI; $script:LastScan = $saved.LastScan; $script:Profile = $saved.Profile
            $script:ScanStatus = $saved.Status; $script:IsScanning = $saved.Scanning; $script:ProfileRerating = $false; $script:CheckFacts = $saved.Facts
        }
    }
}
