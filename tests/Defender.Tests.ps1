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

Describe 'Defender quick scan (Warning > 30 days; no date reported = not checked)' {
    $cases = @(
        @{ Name = '30 days ago = OK';      Days = 30;    Expected = 'OK' }
        @{ Name = '31 days ago = Warning'; Days = 31;    Expected = 'Warning' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            (Get-Card (ConvertTo-DefenderResults -Facts (New-DefenderFacts -QuickScanDays $c.Days)) 'def-3-scan').Severity | Should Be $c.Expected
        }
    }
    It 'no date reported = not checked (Unknown), not "never scanned"' {
        $results = @(ConvertTo-DefenderResults -Facts (New-DefenderFacts -QuickScanDays $null))
        Get-Card $results 'def-3-scan' | Should BeNullOrEmpty
        (Get-Card $results 'def-3-error').Severity | Should Be 'Unknown'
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

# From what Windows reports (SecurityCenter2, Get-MpComputerStatus, the service) to the score and the button.
# productState: bits 12-15 = 0 off, 1 on, 2 snoozed, 3 expired (WSC_SECURITY_PRODUCT_STATE: only "on" protects).
Describe 'Defender off: no penalty only with ANOTHER ACTIVE antivirus, and never "my setting"' {
    . (Join-Path $script:RepoRoot 'src\checks\Defender.Collect.ps1')
    $saved = @{ Ack = $script:Paths.Acknowledged; Last = $script:LastScan }
    $script:Paths.Acknowledged = Join-Path $TestDrive 'ack-defender.json'
    Mock Write-Log { }
    Mock Get-DefenderPolicy { [pscustomobject]@{ DefenderOff = $false; RealtimeOff = $false } }
    Mock Get-MpThreatDetection { }
    Mock Get-MpThreat { }
    Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'AntivirusProduct' } {
        $case = $global:DefCase
        if ($case.WscFails) { throw 'Invalid namespace' }
        [pscustomobject]@{ displayName = 'Windows Defender'; productState = $(if ($case.DefenderState) { $case.DefenderState } else { 0x060100 }); pathToSignedProductExe = 'windowsdefender://' }
        foreach ($state in @($case.Others | Where-Object { $null -ne $_ })) {
            [pscustomobject]@{ displayName = 'Contoso AV'; productState = $state; pathToSignedProductExe = 'C:\Contoso\av.exe' }
        }
    }
    Mock Get-MpComputerStatus {
        $case = $global:DefCase
        if ($case.MpFails) { throw '0x800106ba' }
        $mode = if ($case.Mode) { $case.Mode } else { 'Normal' }
        [pscustomobject]@{ AMRunningMode = $mode; AntivirusEnabled = $true; RealTimeProtectionEnabled = [bool]$case.RealTime; IsTamperProtected = $true
            AntivirusSignatureLastUpdated = (Get-Date).AddDays(-1); AntivirusSignatureVersion = '1.0'; QuickScanEndTime = (Get-Date).AddDays(-1) }
    }
    Mock Get-Service -ParameterFilter { $Name -eq 'WinDefend' } {
        $case = $global:DefCase
        if ($case.Service -eq 'absent') { Write-Error -Message 'no such service' -ErrorId 'NoServiceFoundForGivenName' -ErrorAction Stop }
        if ($case.Service -eq 'unreadable') { throw 'Access denied' }
        [pscustomobject]@{ Status = $(if ($case.Service) { $case.Service } else { 'Running' }) }
    }
    $cases = @(
        @{ Name = 'another antivirus on';                        Others = @(0x041000); Expect = 'other' }
        @{ Name = 'another antivirus on, variant 0x11';          Others = @(0x061100); Expect = 'other' }
        @{ Name = 'another antivirus on, definitions old';       Others = @(0x041010); Expect = 'other' }
        @{ Name = 'another antivirus on, Defender passive';      Others = @(0x041000); Mode = 'Passive Mode'; RealTime = $true; Expect = 'other' }
        @{ Name = 'another antivirus on, Defender stopped';      Others = @(0x041000); MpFails = $true; Service = 'Stopped'; Expect = 'other' }
        @{ Name = 'two others: one off, one on';                 Others = @(0x040000, 0x041000); Expect = 'other' }
        @{ Name = 'no antivirus at all';                         Expect = 'off' }
        @{ Name = 'Defender still registered "on", but it is off'; DefenderState = 0x061100; Expect = 'off' }
        @{ Name = 'the other antivirus is switched off';         Others = @(0x040000); Expect = 'off' }
        @{ Name = 'the other antivirus is snoozed';              Others = @(0x042000); Expect = 'off' }
        @{ Name = 'the other antivirus has EXPIRED';             Others = @(0x043000); Expect = 'off' }
        @{ Name = 'expired, variant 0x31';                       Others = @(0x063100); Expect = 'off' }
        @{ Name = 'Defender left passive by an expired one';     Others = @(0x043000); Mode = 'Passive Mode'; RealTime = $true; Expect = 'off' }
        @{ Name = 'Defender side-by-side passive, nobody else';  Mode = 'SxS Passive Mode'; RealTime = $true; Expect = 'off' }
        @{ Name = 'Defender EDR block mode, nobody else';        Mode = 'EDR Block Mode'; RealTime = $true; Expect = 'off' }
        @{ Name = 'Defender service stopped, nobody else';       MpFails = $true; Service = 'Stopped'; Expect = 'off' }
        @{ Name = 'Defender removed, nobody else';               MpFails = $true; Service = 'absent'; Expect = 'off' }
        @{ Name = 'Security Center unreadable, Defender off';    WscFails = $true; Expect = 'off' }
        @{ Name = 'status unreadable, the service runs';         MpFails = $true; Service = 'Running'; Expect = 'unknown' }
        @{ Name = 'status and service unreadable';               MpFails = $true; Service = 'unreadable'; Expect = 'unknown' }
        @{ Name = 'nothing can be read';                         MpFails = $true; WscFails = $true; Service = 'Stopped'; Expect = 'unknown' }
        @{ Name = 'Defender on, nobody else';                    RealTime = $true; Expect = 'on' }
        @{ Name = 'Defender on, Security Center unreadable';     RealTime = $true; WscFails = $true; Expect = 'on' }
    )
    try {
        foreach ($case in $cases) {
            It "$($case.Name) = $($case.Expect)" {
                $global:DefCase = $case
                $results = @(ConvertTo-DefenderResults -Facts (Get-DefenderFacts))
                $card = $results[0]
                switch ($case.Expect) {
                    'other' {
                        $results.Count | Should Be 1
                        $card.TextKey | Should Be 'defOtherAv'
                        $card.Severity | Should Be 'OK'
                        Get-HealthScore -Results $results | Should Be 100
                        $script:LastScan = [pscustomobject]@{ Results = $results }
                        Test-FixAvailable -Fix $script:FixRegistry['defenderRealtime'] | Should Be $false          # nothing to switch on
                        @(Get-OfferedFixes -Result $card).Count | Should Be 0
                    }
                    'off' {
                        $card.TextKey | Should Be 'defRealtimeOff'
                        $card.Severity | Should Be 'Critical'
                        Get-HealthScore -Results $results | Should Be 85
                        Test-CanAcknowledge -Result $card | Should Be $false
                        { Set-Acknowledgement -Result $card -On $true } | Should Throw 'cannot be accepted'
                        # accepted with an earlier version: no longer silences it
                        $old = [pscustomobject]@{ id = 'def-1-protection'; key = 'defRealtimeOff'; sev = 'Critical' }
                        $again = @(Apply-Acknowledgements -Results $results -Records @($old))[0]
                        $again.Severity | Should Be 'Critical'
                        [bool]$again.Acknowledged | Should Be $false
                        $script:LastScan = [pscustomobject]@{ Results = $results }
                        Test-FixAvailable -Fix $script:FixRegistry['defenderRealtime'] | Should Be $true
                        @(Get-OfferedFixes -Result $card | ForEach-Object Id) -contains 'defenderRealtime' | Should Be $true
                        $details = Get-ResultText $card 'details'
                        $details | Should Not Match '\{\w+\}|@def\.|@disk\.'
                        if ($case.WscFails) { $details | Should Match 'could not be checked' } else { $details | Should Match 'no other antivirus is active' }
                    }
                    'unknown' { $card.Severity | Should Be 'Unknown' }
                    'on' {
                        $card.TextKey | Should Be 'defRealtimeOK'
                        $card.Severity | Should Be 'OK'
                    }
                }
            }
        }
    }
    finally {
        $script:Paths.Acknowledged = $saved.Ack; $script:LastScan = $saved.Last
        Remove-Variable -Name DefCase -Scope Global -ErrorAction SilentlyContinue
    }
}
