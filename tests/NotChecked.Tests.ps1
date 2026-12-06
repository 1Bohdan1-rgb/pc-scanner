. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\System.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Battery.Collect.ps1')

# "Could not read / unknown value" = Not checked (Unknown, costs 0 points) - NEVER Critical or Warning.
# A bad state that WAS read stays as it was.

# The card's severity and what it alone costs from the health score (0 = no penalty).
function Get-Penalty { param($Card) 100 - (Get-HealthScore -Results @($Card)) }
function Assert-NotChecked {
    param([object[]]$Results, [string]$Id, [string]$GoneId)
    $card = Get-Card $Results $Id
    $card | Should Not BeNullOrEmpty
    $card.Severity | Should Be 'Unknown'
    $card.TextKey | Should Be 'checkFailed'
    Get-Penalty $card | Should Be 0
    if ($GoneId) { Get-Card $Results $GoneId | Should BeNullOrEmpty }
    @($Results | Where-Object { $_.Severity -in 'Critical', 'Warning' -and ($_.Id -eq $Id -or $_.Id -eq $GoneId) }).Count | Should Be 0
}

Describe 'Not checked costs nothing (health score)' {
    It 'Unknown cards take no points; Critical takes 15, Warning 4' {
        Get-HealthScore -Results @((New-ScanResult -Id 'a' -CheckId 'x' -Severity Unknown -TextKey 'checkFailed'), (New-ScanResult -Id 'b' -CheckId 'x' -Severity Unknown -TextKey 'checkFailed')) | Should Be 100
        Get-HealthScore -Results @(New-ScanResult -Id 'a' -CheckId 'x' -Severity Critical -TextKey 'checkFailed') | Should Be 85
        Get-HealthScore -Results @(New-ScanResult -Id 'a' -CheckId 'x' -Severity Warning -TextKey 'checkFailed') | Should Be 96
    }
}

Describe 'Defender: signature date not usable = not checked' {
    $cases = @(
        @{ Name = 'empty';                 Date = $null }
        @{ Name = '1601-01-01 (FILETIME 0)'; Date = [datetime]::FromFileTimeUtc(0) }
        @{ Name = 'DateTime.MinValue';     Date = [datetime]::MinValue }
        @{ Name = 'DateTime.MaxValue';     Date = [datetime]::MaxValue }
        @{ Name = 'not a date (text)';     Date = 'yesterday' }
    )
    foreach ($c in $cases) {
        It "$($c.Name) = Not checked, 0 points" {
            $facts = New-DefenderFacts
            $facts.Status.SigUpdated = $c.Date
            Assert-NotChecked -Results @(ConvertTo-DefenderResults -Facts $facts) -Id 'def-2-error' -GoneId 'def-2-signatures'
        }
    }
    It 'a real date 20 days old is still Critical, 10 days still Warning' {
        (Get-Card (ConvertTo-DefenderResults -Facts (New-DefenderFacts -SignatureDays 20)) 'def-2-signatures').Severity | Should Be 'Critical'
        (Get-Card (ConvertTo-DefenderResults -Facts (New-DefenderFacts -SignatureDays 10)) 'def-2-signatures').Severity | Should Be 'Warning'
    }
}

Describe 'Defender: last quick scan not reported = not checked' {
    foreach ($date in @($null, [datetime]::FromFileTimeUtc(0), [datetime]::MinValue)) {
        It "quick scan date '$date' = Not checked, not ""never"" (Warning)" {
            $facts = New-DefenderFacts
            $facts.Status.QuickScanEnd = $date
            Assert-NotChecked -Results @(ConvertTo-DefenderResults -Facts $facts) -Id 'def-3-error' -GoneId 'def-3-scan'
        }
    }
    It 'a real scan 40 days ago is still a Warning' {
        (Get-Card (ConvertTo-DefenderResults -Facts (New-DefenderFacts -QuickScanDays 40)) 'def-3-scan').Severity | Should Be 'Warning'
    }
}

Describe 'Defender: real-time protection not reported = not checked' {
    It 'RealTime / Antivirus $null = Not checked, never "off" (Critical)' {
        foreach ($field in 'RealTime', 'Antivirus') {
            $facts = New-DefenderFacts
            $facts.Status.$field = $null
            Assert-NotChecked -Results @(ConvertTo-DefenderResults -Facts $facts) -Id 'def-1-error' -GoneId 'def-1-protection'
        }
    }
    It 'really off (reported $false) is still Critical' {
        (Get-Card (ConvertTo-DefenderResults -Facts (New-DefenderFacts -RealTime $false)) 'def-1-protection').Severity | Should Be 'Critical'
    }
    It 'the collector keeps "not reported" as $null instead of turning it into $false' {
        Mock Get-MpComputerStatus { [pscustomobject]@{ AMRunningMode = 'Normal'; AntivirusEnabled = $null; RealTimeProtectionEnabled = $null; IsTamperProtected = $true; AntivirusSignatureLastUpdated = $null; AntivirusSignatureVersion = ''; QuickScanEndTime = $null } }
        Mock Get-CimInstance { @() }
        Mock Get-MpThreatDetection { @() }
        Mock Get-MpThreat { @() }
        . (Join-Path $script:RepoRoot 'src\checks\Defender.Collect.ps1')
        $facts = Get-DefenderFacts
        $facts.Status.RealTime | Should BeNullOrEmpty
        $facts.Status.Antivirus | Should BeNullOrEmpty
        ($null -eq $facts.Status.RealTime) | Should Be $true
    }
}

Describe 'Audio: services that could not be read = not checked' {
    function New-Services { param($Builder, $Audio) [pscustomobject]@{
            Services = @([pscustomobject]@{ Name = 'AudioEndpointBuilder'; Status = $Builder; StartType = $null }, [pscustomobject]@{ Name = 'Audiosrv'; Status = $Audio; StartType = $null })
            Endpoints = @(); Cameras = @(); Camera = $null; Microphone = $null; Errors = @{} } }
    It 'Get-Service failed for both (''Missing'') = Not checked, 0 points' {
        Assert-NotChecked -Results @(ConvertTo-AudioResults -Facts (New-Services 'Missing' 'Missing')) -Id 'aud-1-error' -GoneId 'aud-1-services'
    }
    It 'one read as running, the other not readable = Not checked' {
        Assert-NotChecked -Results @(ConvertTo-AudioResults -Facts (New-Services 'Running' 'Missing')) -Id 'aud-1-error' -GoneId 'aud-1-services'
        Assert-NotChecked -Results @(ConvertTo-AudioResults -Facts (New-Services 'Running' '')) -Id 'aud-1-error' -GoneId 'aud-1-services'
    }
    It 'a service READ as stopped is still Critical (also when the other one was not readable)' {
        (Get-Card (ConvertTo-AudioResults -Facts (New-Services 'Running' 'Stopped')) 'aud-1-services').Severity | Should Be 'Critical'
        (Get-Card (ConvertTo-AudioResults -Facts (New-Services 'Missing' 'Stopped')) 'aud-1-services').Severity | Should Be 'Critical'
    }
}

Describe 'Disk: a health state PC Scanner does not know = not checked' {
    foreach ($health in 'Degraded', '2', 'Lost Communication', 'Unknown', '') {
        It "HealthStatus '$health' = Not checked, 0 points" {
            $facts = New-DiskFacts -FreeGB 200 -SizeGB 500
            $facts.Physical[0].Health = $health
            $results = @(ConvertTo-DiskResults -Facts $facts)
            $card = Get-Card $results 'disk-health-0'
            $card.Severity | Should Be 'Unknown'
            Get-Penalty $card | Should Be 0
        }
    }
    It 'Unhealthy is still Critical, Warning still Warning, Healthy OK' {
        foreach ($c in @(@('Unhealthy', 'Critical'), @('Warning', 'Warning'), @('Healthy', 'OK'))) {
            $facts = New-DiskFacts -FreeGB 200 -SizeGB 500
            $facts.Physical[0].Health = $c[0]
            (Get-Card (ConvertTo-DiskResults -Facts $facts) 'disk-health-0').Severity | Should Be $c[1]
        }
    }
}

Describe 'Integrity: a component store state PC Scanner does not know = not checked' {
    foreach ($state in 'Corrupted', 'Unknown', '3', '', $null) {
        It "state '$state' = Not checked, 0 points" {
            Assert-NotChecked -Results @(ConvertTo-IntegrityResults -Facts ([pscustomobject]@{ State = $state; RestartNeeded = $false; Error = $null })) -Id 'sys-1-error' -GoneId 'sys-1'
        }
    }
    It 'NonRepairable is still Critical, Repairable Warning, Healthy OK' {
        foreach ($c in @(@('NonRepairable', 'Critical'), @('Repairable', 'Warning'), @('Healthy', 'OK'))) {
            (Get-Card (ConvertTo-IntegrityResults -Facts ([pscustomobject]@{ State = $c[0]; RestartNeeded = $false; Error = $null })) 'sys-1').Severity | Should Be $c[1]
        }
    }
    It 'the collector''s own error is kept as the message' {
        $card = Get-Card (ConvertTo-IntegrityResults -Facts ([pscustomobject]@{ State = $null; RestartNeeded = $false; Error = 'Access denied' })) 'sys-1-error'
        Get-ResultText $card 'summary' | Should Match 'Access denied'
    }
}

Describe 'Battery: full-charge capacity not reported = not checked' {
    Mock Get-IsPortablePC { $true }
    Mock Get-CimInstance { @([pscustomobject]@{ Name = 'Test battery' }) } -ParameterFilter { $ClassName -eq 'Win32_Battery' }
    Mock Get-CimInstance { throw 'not supported' } -ParameterFilter { $Namespace -eq 'root\wmi' }
    It 'powercfg reports a full charge of 0: Not checked, not "badly worn"' {
        Mock Get-PowercfgBattery { [pscustomobject]@{ Design = 50000; Full = 0; Cycles = 0; File = $null } }
        $facts = Get-BatteryHealthFacts -ReportDir $TestDrive
        $facts.Error | Should Match 'Full charge capacity not reported'
        Assert-NotChecked -Results @(ConvertTo-BatteryResults -Facts $facts) -Id 'bat-1-error' -GoneId 'bat-1-health'
    }
    It 'a real 40 % battery is still a (strong) Warning - battery is never Critical' {
        Mock Get-PowercfgBattery { [pscustomobject]@{ Design = 50000; Full = 20000; Cycles = 400; File = $null } }
        $facts = Get-BatteryHealthFacts -ReportDir $TestDrive
        $facts.Health | Should Be 40
        $card = Get-Card (ConvertTo-BatteryResults -Facts $facts) 'bat-1-health'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'batHealthBad'
    }
}

Describe 'Screen lock: the sleep setting could not be read = not checked' {
    function New-LockFacts { param($InactivitySec = 0, $SleepSec, $WakeLock)
        [pscustomobject]@{
            Firewall = $null; Uac = $null; Smb1 = $null; Rdp = $null; AutoLogon = $null; Accounts = $null; AutoRun = $null; Remote = @()
            Lock = [pscustomobject]@{ InactivitySec = $InactivitySec; Saver = $null; SaverPolicy = $false; SleepSec = $SleepSec; WakeLock = $WakeLock }
            Errors = @{ firewall = 'x'; uac = 'x'; smb1 = 'x'; rdp = 'x'; autologon = 'x'; accounts = 'x'; autorun = 'x'; remote = 'x' }
        } }
    It 'no lock found and sleep not readable: Not checked, not "no lock" (Warning)' {
        Assert-NotChecked -Results @(ConvertTo-SecurityResults -Facts (New-LockFacts -SleepSec $null -WakeLock $null)) -Id 'sec-8-error' -GoneId 'sec-8-lock'
    }
    It 'sleep readable, "lock on wake" not readable: Not checked' {
        Assert-NotChecked -Results @(ConvertTo-SecurityResults -Facts (New-LockFacts -SleepSec 600 -WakeLock $null)) -Id 'sec-8-error' -GoneId 'sec-8-lock'
    }
    It 'everything read and really no lock (sleep never): still a Warning' {
        (Get-Card (ConvertTo-SecurityResults -Facts (New-LockFacts -SleepSec 0 -WakeLock 1)) 'sec-8-lock').TextKey | Should Be 'secLockNone'
        (Get-Card (ConvertTo-SecurityResults -Facts (New-LockFacts -SleepSec 600 -WakeLock 0)) 'sec-8-lock').Severity | Should Be 'Warning'
    }
    It 'a lock that was read wins, even when sleep is unreadable' {
        (Get-Card (ConvertTo-SecurityResults -Facts (New-LockFacts -InactivitySec 300 -SleepSec $null -WakeLock $null)) 'sec-8-lock').Severity | Should Be 'OK'
    }
}

Describe 'BitLocker: number of key protectors not read = not checked' {
    It 'encrypted, not protected, protectors unknown (CIM fallback): Not checked, never a guessed Critical' {
        $facts = New-EncryptionFacts -Status 'FullyEncrypted' -Protected $false -Protectors $null
        $facts.Source = 'cim'
        Assert-NotChecked -Results @(ConvertTo-EncryptionResults -Facts $facts) -Id 'enc-1-error' -GoneId 'enc-1'
    }
    It 'protectors read: suspended (1+) and waiting for activation (0) are told apart' {
        (Get-Card (ConvertTo-EncryptionResults -Facts (New-EncryptionFacts -Status 'FullyEncrypted' -Protected $false -Protectors 2))).TextKey | Should Be 'encSuspended'
        (Get-Card (ConvertTo-EncryptionResults -Facts (New-EncryptionFacts -Status 'FullyEncrypted' -Protected $false -Protectors 0))).TextKey | Should Be 'encWaiting'
    }
}

Describe 'Not checked: the texts exist in both languages' {
    It 'every new message and part name' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($key in 'def.part.realtime', 'def.part.signatures', 'def.part.scan', 'def.unreadable.realtime', 'def.unreadable.signatures', 'def.unreadable.scan',
                    'aud.part.services', 'aud.unreadable.services', 'sys.unreadable', 'sec.unreadable.lock', 'enc.unreadable.protectors') {
                    $script:Strings.ContainsKey($key) | Should Be $true
                }
            }
            finally { Set-Language -Code 'en' }
        }
        $card = Get-Card @(ConvertTo-IntegrityResults -Facts ([pscustomobject]@{ State = 'Weird'; Error = $null })) 'sys-1-error'
        Get-ResultText $card 'summary' | Should Be 'Windows returned a component store state PC Scanner does not know.'
    }
}
