. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

Describe 'Defender signatures (Warning > 7 days, Critical > 14 days)' {
    $cases = @(
        @{ Days = 5;  Expected = 'OK' }
        @{ Days = 7;  Expected = 'OK' }            # boundary
        @{ Days = 8;  Expected = 'Warning' }
        @{ Days = 10; Expected = 'Warning' }
        @{ Days = 14; Expected = 'Warning' }       # boundary
        @{ Days = 15; Expected = 'Critical' }
        @{ Days = 20; Expected = 'Critical' }
    )
    foreach ($c in $cases) {
        It "signatures $($c.Days) days old = $($c.Expected)" {
            (Get-Card (ConvertTo-DefenderResults -Facts (New-DefenderFacts -SignatureDays $c.Days)) 'def-2-signatures').Severity | Should Be $c.Expected
        }
    }
}

Describe 'Defender quick scan (Warning > 30 days or never)' {
    $cases = @(
        @{ Name = '30 days ago = OK';      Days = 30;    Expected = 'OK' }
        @{ Name = '31 days ago = Warning'; Days = 31;    Expected = 'Warning' }
        @{ Name = 'never = Warning';       Days = $null; Expected = 'Warning' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            (Get-Card (ConvertTo-DefenderResults -Facts (New-DefenderFacts -QuickScanDays $c.Days)) 'def-3-scan').Severity | Should Be $c.Expected
        }
    }
}

Describe 'Defender protection and other antivirus' {
    It 'third-party antivirus active = one OK card, Defender not marked as a problem' {
        $results = @(ConvertTo-DefenderResults -Facts (New-DefenderFacts -SignatureDays 60 -RealTime $false -OtherAv @('Contoso AV')))
        $results.Count | Should Be 1
        $results[0].Severity | Should Be 'OK'
        $results[0].TextKey | Should Be 'defOtherAv'
    }
    It 'real-time protection off (no other antivirus) = Critical' {
        (Get-Card (ConvertTo-DefenderResults -Facts (New-DefenderFacts -RealTime $false)) 'def-1-protection').Severity | Should Be 'Critical'
    }
    It 'threat history period (30 days) is passed to the collector' {
        $check = $script:CheckRegistry | Where-Object Id -eq 'defender'
        (Get-BackgroundParameters -Background $check.Background).ThreatDays | Should Be 30
    }
}

Describe 'Defender: threats found in the last 30 days are history, not something to fix' {
    . (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')      # $AllowedActions, Open-WindowsSecurityPage (nothing runs on load)
    $facts = New-DefenderFacts
    $facts.Threats = @(
        [pscustomobject]@{ Name = 'Trojan:Win32/Test'; Time = (Get-Date).AddDays(-3); Removed = $true }
        [pscustomobject]@{ Name = 'PUA:Win32/Test'; Time = (Get-Date).AddDays(-9); Removed = $false }
    )
    $card = Get-Card (ConvertTo-DefenderResults -Facts $facts) 'def-4-threats'
    $card.Source = 'Live'

    It 'the card is still there, with the same advice (it is not hidden)' {
        $card.TextKey | Should Be 'defThreats'
        $card.Severity | Should Be 'Critical'      # one was not removed
        Get-ResultText $card 'next' | Should Be 'Check Protection history in Windows Security and find where it came from.'
    }
    It 'its only action is opening the protection history' {
        (@(Get-OfferedFixes -Result $card | ForEach-Object Id) -join ',') | Should Be 'openProtectionHistory'
    }
    It 'no quick scan for it: a scan does not change the history' {
        $script:FixRegistry['defenderQuickScan'].OfferedFor -contains 'defThreats' | Should Be $false
        @(Get-OfferedFixes -Result $card | Where-Object { $_.Kind -ne 'Open' }).Count | Should Be 0
    }
    It 'never in "Fix all safe issues", in either of its plans' {
        $plan = Get-FixPlan -Results @($card)
        @($plan.Safe).Count | Should Be 0
        @($plan.Decide).Count | Should Be 0
        Test-FixBatchSafe -Fix $script:FixRegistry['openProtectionHistory'] | Should Be $false
    }
    It 'the quick scan still serves the cards it can fix' {
        $script:FixRegistry['defenderQuickScan'].OfferedFor -join ',' | Should Be 'defScanOld,defScanNever'
    }
    It 'the action only opens Windows Security > Protection history: Open kind, no admin, no restore point, no re-check' {
        $fix = $script:FixRegistry['openProtectionHistory']
        $fix.Kind | Should Be 'Open'
        $fix.NeedsAdmin | Should Be $false
        $fix.BatchSafe | Should Be $false
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $fix)) | Should Be "Open-WindowsSecurityPage -Page 'threathistory'"
        $AllowedActions -contains 'Open-WindowsSecurityPage' | Should Be $true
    }
    It 'it opens exactly that page and nothing else' {
        Mock Start-Process { }
        Open-WindowsSecurityPage -Page 'threathistory' | Should Match 'windowsdefender://threathistory'
        Assert-MockCalled Start-Process -Times 1 -Exactly -Scope It -ParameterFilter { $FilePath -eq 'windowsdefender://threathistory' }
        { Open-WindowsSecurityPage -Page 'firewall' } | Should Throw 'not allowed'
        { Open-WindowsSecurityPage -Page 'threathistory; calc' } | Should Throw 'not allowed'
    }
    $removedFacts = New-DefenderFacts
    $removedFacts.Threats = @(
        [pscustomobject]@{ Name = 'Trojan:Win32/Test'; Time = (Get-Date).AddDays(-3); Removed = $true }
        [pscustomobject]@{ Name = 'PUA:Win32/Test'; Time = (Get-Date).AddDays(-9); Removed = $true }
    )
    $removed = Get-Card (ConvertTo-DefenderResults -Facts $removedFacts) 'def-4-threats'
    $removed.Source = 'Live'
    It 'every threat removed = Info: counted with OK and costs no health points' {
        $removed.TextKey | Should Be 'defThreats'
        $removed.Severity | Should Be 'Info'
        Get-CounterSeverity $removed.Severity | Should Be 'OK'
        Get-HealthScore -Results @($removed) | Should Be 100
    }
    It 'one threat not removed = still Critical' {
        $card.Severity | Should Be 'Critical'
        Get-HealthScore -Results @($card) | Should Be 85
    }
    It 'the Info card keeps the protection history button, and is not in "Fix all safe issues"' {
        (@(Get-OfferedFixes -Result $removed | ForEach-Object Id) -join ',') | Should Be 'openProtectionHistory'
        $plan = Get-FixPlan -Results @($removed)
        @($plan.Safe).Count + @($plan.Decide).Count | Should Be 0
    }
    It 'texts in both languages' {
        Get-Text -Key 'fixes.openProtectionHistory.title' | Should Be 'Open Windows protection history'
        Set-Language -Code 'uk'
        try { Get-Text -Key 'fixes.openProtectionHistory.title' | Should Be 'Відкрити журнал захисту Windows' } finally { Set-Language -Code 'en' }
    }
}
