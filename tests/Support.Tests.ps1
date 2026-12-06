. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# ---------- fake facts (same shape as Get-SupportFacts); "now" = $script:FixedNow (2026-10-28) ----------
function New-SupportFacts {
    param(
        [int]$Build = 26200, [string]$Edition = 'Core', [string]$Version = '25H2', [bool]$Insider = $false, [string]$Branch, [bool]$Server = $false,
        [object]$Licence = 1, [string]$Channel = 'Retail', [int]$GraceMinutes = 0,
        [bool]$TpmPresent = $true, [object]$TpmVersion = '2.0', [object]$TpmReady = $true, [string]$TpmError,
        [bool]$Uefi = $true, [object]$SecureBoot = $true,
        [double]$RamGB = 16, [object]$DiskGB = 476, [bool]$Is64 = $true,
        $Office = $null
    )
    $facts = [pscustomobject]@{
        Now      = $script:FixedNow
        Windows  = [pscustomobject]@{ Caption = $(if ($Build -ge 22000) { 'Windows 11 Pro' } else { 'Windows 10 Pro' }); Edition = $Edition; DisplayVersion = $Version; Build = $Build; Ubr = 100
                                      InstallationType = 'Client'; Server = $Server; Insider = $Insider; InsiderBranch = $Branch }
        Licence  = [pscustomobject]@{ Status = $Licence; Channel = $Channel; GraceMinutes = $GraceMinutes; Found = $null -ne $Licence }
        Tpm      = [pscustomobject]@{ Present = $TpmPresent; Version = $TpmVersion; Ready = $TpmReady; Source = 'cim' }
        Firmware = [pscustomobject]@{ Uefi = $Uefi; SecureBoot = $SecureBoot }
        Hardware = [pscustomobject]@{ RamGB = $RamGB; DiskGB = $DiskGB; Is64 = $Is64 }
        Office   = $Office
        Errors   = @{}
    }
    if ($TpmError) { $facts.Errors['tpm'] = $TpmError }
    $facts
}
function New-C2ROffice { param([string[]]$Products, [string]$Version = '16.0.18000.20000') [pscustomobject]@{ Installed = $true; ClickToRun = $true; Version = $Version; Products = $Products; ChannelId = $null; PolicyBranch = $null } }
function New-MsiOffice { param([string]$Version) [pscustomobject]@{ Installed = $true; ClickToRun = $false; Version = $Version; Products = @(); ChannelId = $null; PolicyBranch = $null } }
function Get-Sup { param($Facts, $Id) Get-Card (ConvertTo-SupportResults -Facts $Facts) $Id }

Describe 'Support: Insider / preview builds are never "out of support"' {
    It 'a build newer than every build in supportDates, no Insider keys = Info "Insider build"' {
        $card = Get-Sup (New-SupportFacts -Build 29000 -Version '27H2') 'sup-1-windows'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'supInsider'
        Get-ResultText $card 'title' | Should Be 'Insider build - support follows the Insider programme'
    }
    It 'Ukrainian title' {
        Set-Language -Code 'uk'
        try { Get-ResultText (Get-Sup (New-SupportFacts -Build 29000) 'sup-1-windows') 'title' | Should Be 'Інсайдерська збірка — підтримка за правилами програми Windows Insider' }
        finally { Set-Language -Code 'en' }
    }
    It 'enrolled in the Insider programme on a build whose release ENDED = still Info, not Critical' {
        $card = Get-Sup (New-SupportFacts -Build 26100 -Insider $true -Branch 'ReleasePreview') 'sup-1-windows'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'details' | Should Match 'channel: ReleasePreview'
    }
    It 'the same build without Insider = Warning (24H2 Home / Pro ended 2026-10-13; a Windows 11 release, not Critical)' {
        (Get-Sup (New-SupportFacts -Build 26100) 'sup-1-windows').Severity | Should Be 'Warning'
    }
    It 'a new build added to thresholds.json is judged normally - it is no longer "newer than every build"' {
        $saved = $script:SupportDates.Windows[29000]
        try {
            $script:SupportDates.Windows[29000] = @{ Name = 'Windows 11 27H2'; homePro = [datetime]'2029-10-09'; enterprise = [datetime]'2030-10-08'; ltsc = $null }
            $card = Get-Sup (New-SupportFacts -Build 29000) 'sup-1-windows'
            $card.Severity | Should Be 'OK'
            $card.TextArgs.end | Should Be '2029-10-09'
        }
        finally { if ($saved) { $script:SupportDates.Windows[29000] = $saved } else { $script:SupportDates.Windows.Remove(29000) } }
    }
    It 'build 26300 enrolled in the Insider programme = still Info: the same number is a normal release without it' {
        (Get-Sup (New-SupportFacts -Build 26300 -Insider $true -Branch 'Dev') 'sup-1-windows').TextKey | Should Be 'supInsider'
    }
}

Describe 'Support: Windows release dates' {
    $cases = @(
        @{ Name = 'Windows 11 26H2 Home = OK, not an Insider build';          Build = 26300; Edition = 'Core';         Expected = 'OK';       Key = 'supWindowsOK' }
        @{ Name = 'Windows 11 26H1 Pro = OK, not an Insider build';           Build = 28000; Edition = 'Professional'; Expected = 'OK';       Key = 'supWindowsOK' }
        @{ Name = 'a build between 26H2 and 26H1, not listed = Info, not guessed'; Build = 26400; Edition = 'Core';    Expected = 'Info';     Key = 'supWindowsUnknown' }
        @{ Name = 'Windows 11 25H2 Home = OK';                                Build = 26200; Edition = 'Core';         Expected = 'OK';       Key = 'supWindowsOK' }
        @{ Name = 'Windows 11 24H2 Pro = Warning (ended 2026-10-13)';         Build = 26100; Edition = 'Professional'; Expected = 'Warning';  Key = 'supWindowsEnded' }
        @{ Name = 'Windows 11 24H2 Enterprise = OK (until 2027-10-12)';       Build = 26100; Edition = 'Enterprise';   Expected = 'OK';       Key = 'supWindowsOK' }
        @{ Name = 'Windows 11 LTSC 2024 = OK (until 2029-10-09)';             Build = 26100; Edition = 'EnterpriseS';  Expected = 'OK';       Key = 'supWindowsOK' }
        @{ Name = 'Windows 11 23H2 Education = Warning (ends 2026-11-10)';    Build = 22631; Edition = 'Education';    Expected = 'Warning';  Key = 'supWindowsEnding' }
        @{ Name = 'Windows 11 23H2 Home = Warning (ended Windows 11 release)'; Build = 22631; Edition = 'Core';        Expected = 'Warning';  Key = 'supWindowsEnded' }
        @{ Name = 'Windows 10 22H2 Pro = Warning (ended 2025-10-14; plan the upgrade), not Critical'; Build = 19045; Edition = 'Professional'; Expected = 'Warning'; Key = 'supWin10Ended' }
        @{ Name = 'Windows 10 LTSC 2021 = Warning (ends 2027-01-12, in 76 days)'; Build = 19044; Edition = 'EnterpriseS';  Expected = 'Warning';  Key = 'supWindowsEnding' }
        @{ Name = 'an old Windows 10 build not in the list = Warning';        Build = 18363 + 1; Edition = 'Professional'; Expected = 'Warning'; Key = 'supWindowsEndedOld' }
        @{ Name = 'Windows 7 SP1 (build 7601) = Critical';                   Build = 7601;  Edition = 'Professional'; Expected = 'Critical'; Key = 'supWindowsLegacy' }
        @{ Name = 'Windows 8.1 (build 9600) = Critical';                     Build = 9600;  Edition = 'Professional'; Expected = 'Critical'; Key = 'supWindowsLegacy' }
        @{ Name = 'a Windows 11 build not in the list (older than newest) = Info'; Build = 22500; Edition = 'Core';   Expected = 'Info';     Key = 'supWindowsUnknown' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            $card = Get-Sup (New-SupportFacts -Build $c.Build -Edition $c.Edition) 'sup-1-windows'
            $card.Severity | Should Be $c.Expected
            $card.TextKey | Should Be $c.Key
        }
    }
    It 'the end dates of 26H2 and 26H1 follow the edition' {
        foreach ($c in @(
                @{ Build = 26300; Edition = 'Core'; End = '2028-10-10' }
                @{ Build = 26300; Edition = 'Enterprise'; End = '2029-10-09' }
                @{ Build = 28000; Edition = 'Professional'; End = '2028-03-14' }
                @{ Build = 28000; Edition = 'Education'; End = '2029-03-13' }
            )) {
            (Get-Sup (New-SupportFacts -Build $c.Build -Edition $c.Edition) 'sup-1-windows').TextArgs.end | Should Be $c.End
        }
    }
    It 'Windows 10 ended: the card mentions Extended Security Updates' {
        Get-ResultText (Get-Sup (New-SupportFacts -Build 19045) 'sup-1-windows') 'details' | Should Match 'Extended Security Updates \(ESU\)'
    }
    It 'the warning window comes from thresholds.json (support.warnDaysBefore = 90)' { Get-Threshold 'support.warnDaysBefore' | Should Be 90 }
    It 'Windows Server = Info, not judged' { (Get-Sup (New-SupportFacts -Build 26100 -Server $true) 'sup-1-windows').TextKey | Should Be 'supServer' }
    It 'Pro Education follows the Home / Pro dates, IoT Enterprise the Enterprise ones' {
        Get-WindowsEditionFamily -Edition 'ProfessionalEducation' | Should Be 'homePro'
        Get-WindowsEditionFamily -Edition 'IoTEnterprise' | Should Be 'enterprise'
        Get-WindowsEditionFamily -Edition 'IoTEnterpriseS' | Should Be 'ltsc'
    }
}

Describe 'Support: dates in thresholds.json' {
    $json = Get-Content -LiteralPath $script:Paths.Thresholds -Raw -Encoding UTF8 | ConvertFrom-Json
    It 'every Windows and Office entry has a valid yyyy-MM-dd date and a source' {
        foreach ($entry in @($json.supportDates.windows.PSObject.Properties)) {
            $entry.Value.source | Should Not BeNullOrEmpty
            foreach ($family in 'homePro', 'enterprise', 'ltsc') { if ($entry.Value.$family) { ConvertTo-SupportDate $entry.Value.$family | Should Not Be $null } }
            $entry.Value.homePro | Should Not BeNullOrEmpty
        }
        foreach ($entry in @($json.supportDates.office.PSObject.Properties)) {
            $entry.Value.source | Should Not BeNullOrEmpty
            ConvertTo-SupportDate $entry.Value.end | Should Not Be $null
        }
    }
    It 'the file and the built-in copy have the same dates (so a missing file changes nothing)' {
        foreach ($build in $script:SupportDateDefaults.windows.Keys) {
            $d = $script:SupportDateDefaults.windows[$build]
            $entry = $json.supportDates.windows.([string]$build)
            $entry.homePro | Should Be $d[1]
            $entry.enterprise | Should Be $d[2]
            [string]$entry.ltsc | Should Be ([string]$d[3])
        }
        @($json.supportDates.windows.PSObject.Properties).Count | Should Be $script:SupportDateDefaults.windows.Count
        foreach ($version in $script:SupportDateDefaults.office.Keys) { $json.supportDates.office.$version.end | Should Be $script:SupportDateDefaults.office[$version][1] }
    }
    It 'a broken date falls back to the built-in one and is logged; a new build in the file is used' {
        $original = $script:Paths.Thresholds
        $bad = Join-Path $script:TestTemp 'thresholds-support.json'
        $logFile = Join-Path $script:Paths.Logs ('pcscanner-{0:yyyy-MM-dd}.log' -f (Get-Date))
        $before = @(Get-Content -LiteralPath $logFile -ErrorAction SilentlyContinue).Count
        try {
            $text = (Get-Content -LiteralPath $original -Raw -Encoding UTF8) -replace '"homePro": "2026-10-13"', '"homePro": "13/10/2026"'
            $text = $text -replace '"26200": \{', '"29000": { "name": "Windows 11 27H2", "homePro": "2029-10-09", "enterprise": "2030-10-08", "source": "test" }, "26200": {'
            Set-Content -LiteralPath $bad -Value $text -Encoding UTF8
            $script:Paths.Thresholds = $bad
            Import-Thresholds
            $script:SupportDates.Windows[26100].homePro | Should Be ([datetime]'2026-10-13')
            $script:SupportDates.Windows[29000].homePro | Should Be ([datetime]'2029-10-09')
            (@(Get-Content -LiteralPath $logFile | Select-Object -Skip $before) -join "`n") | Should Match "supportDates.windows.26100.homePro '13/10/2026' is not a yyyy-MM-dd date"
        }
        finally {
            $script:Paths.Thresholds = $original
            Import-Thresholds
            Remove-Item -LiteralPath $bad -ErrorAction SilentlyContinue
        }
        $script:SupportDates.Windows.ContainsKey(29000) | Should Be $false
    }
    It 'missing file: the built-in dates are used' {
        $original = $script:Paths.Thresholds
        try {
            $script:Paths.Thresholds = Join-Path $script:TestTemp 'does-not-exist.json'
            Import-Thresholds
            $script:SupportDates.Windows[19045].homePro | Should Be ([datetime]'2025-10-14')
            $script:SupportDates.Office['2016'].End | Should Be ([datetime]'2025-10-14')
        }
        finally { $script:Paths.Thresholds = $original; Import-Thresholds }
    }
}

Describe 'Support: activation (status only, never the key)' {
    It 'activated = OK' { (Get-Sup (New-SupportFacts -Licence 1) 'sup-2-licence').Severity | Should Be 'OK' }
    It 'grace period = Warning with the days left' {
        $card = Get-Sup (New-SupportFacts -Licence 2 -GraceMinutes (20 * 1440)) 'sup-2-licence'
        $card.Severity | Should Be 'Warning'
        Get-ResultText $card 'summary' | Should Be 'Grace period: 20 days left'
    }
    It 'not activated = Warning (a licence matter, not a threat)' { (Get-Sup (New-SupportFacts -Licence 0) 'sup-2-licence').Severity | Should Be 'Warning' }
    It 'no Windows licence found = Warning' { (Get-Sup (New-SupportFacts -Licence $null) 'sup-2-licence').Severity | Should Be 'Warning' }
    It 'notification mode = Warning' {
        $card = Get-Sup (New-SupportFacts -Licence 5) 'sup-2-licence'
        $card.TextKey | Should Be 'supLicenceNotification'
        $card.Severity | Should Be 'Warning'
    }
    It 'the collector never selects the product key (only status, channel, grace period)' {
        $text = Get-Content (Join-Path $script:RepoRoot 'src\checks\Support.Collect.ps1') -Raw
        $text | Should Match '-Property LicenseStatus, ProductKeyChannel, GracePeriodRemaining'
        $text | Should Not Match 'OA3xOriginalProductKey|BackupProductKeyDefault|DigitalProductId'
        $text | Should Not Match '\.PartialProductKey'
    }
}

Describe 'Support: TPM and Secure Boot' {
    It 'TPM 2.0 ready = OK' { (Get-Sup (New-SupportFacts) 'sup-3-tpm').Severity | Should Be 'OK' }
    It 'no TPM = Warning' { (Get-Sup (New-SupportFacts -TpmPresent $false) 'sup-3-tpm').Severity | Should Be 'Warning' }
    It 'TPM 1.2 = Warning' { (Get-Sup (New-SupportFacts -TpmVersion '1.2') 'sup-3-tpm').TextKey | Should Be 'supTpmOld' }
    It 'TPM 2.0 not ready = Warning' { (Get-Sup (New-SupportFacts -TpmReady $false) 'sup-3-tpm').TextKey | Should Be 'supTpmNotReady' }
    It 'TPM not readable without Administrator = grey card' { (Get-Sup (New-SupportFacts -TpmError 'Administrator rights are needed to read the TPM') 'sup-3-error').Severity | Should Be 'Unknown' }
    It 'Secure Boot on = OK' { (Get-Sup (New-SupportFacts) 'sup-4-secureboot').Severity | Should Be 'OK' }
    It 'Secure Boot off = Warning' { (Get-Sup (New-SupportFacts -SecureBoot $false) 'sup-4-secureboot').Severity | Should Be 'Warning' }
    It 'legacy BIOS = Warning' { (Get-Sup (New-SupportFacts -Uefi $false -SecureBoot $null) 'sup-4-secureboot').TextKey | Should Be 'supLegacyBios' }
}

Describe 'Support: Windows 11 readiness (Windows 10 only)' {
    It 'no card on Windows 11' { Get-Sup (New-SupportFacts -Build 26200) 'sup-5-win11' | Should Be $null }
    It 'Windows 10 with TPM 2.0, UEFI, 8 GB, 256 GB = Info "basic requirements met", CPU not checked' {
        $card = Get-Sup (New-SupportFacts -Build 19045 -RamGB 8 -DiskGB 256) 'sup-5-win11'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'summary' | Should Be 'CPU not checked'
    }
    It 'Windows 10 with TPM 1.2 and legacy BIOS = Info (a future upgrade), both listed' {
        $card = Get-Sup (New-SupportFacts -Build 19045 -TpmVersion '1.2' -Uefi $false) 'sup-5-win11'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'summary' | Should Be 'Missing: TPM 2.0, UEFI / Secure Boot (PC starts in legacy BIOS mode)'
    }
    It 'Windows 10 with 2 GB RAM and a 32 GB disk = Info, both listed' {
        (Get-Sup (New-SupportFacts -Build 19045 -RamGB 2 -DiskGB 32) 'sup-5-win11').Severity | Should Be 'Info'
        Get-ResultText (Get-Sup (New-SupportFacts -Build 19045 -RamGB 2 -DiskGB 32) 'sup-5-win11') 'summary' | Should Be 'Missing: 4 GB RAM, 64 GB system drive'
    }
}

Describe 'Support: Office release' {
    $cases = @(
        @{ Name = 'Microsoft 365 Apps = OK';                       Office = (New-C2ROffice @('O365ProPlusRetail'));    Expected = 'OK';       Key = 'supOfficeM365' }
        @{ Name = 'Office 2019 (volume) = Warning (ended)';        Office = (New-C2ROffice @('ProPlus2019Volume'));    Expected = 'Warning'; Key = 'supOfficeEnded' }
        @{ Name = 'Office 2016 Click-to-Run (no year in id) = Warning (ended)'; Office = (New-C2ROffice @('HomeBusinessRetail')); Expected = 'Warning'; Key = 'supOfficeEnded' }
        @{ Name = 'Office 2021 = Warning (ended 2026-10-13)';      Office = (New-C2ROffice @('ProPlus2021Retail'));    Expected = 'Warning'; Key = 'supOfficeEnded' }
        @{ Name = 'Office LTSC 2024 = OK';                         Office = (New-C2ROffice @('ProPlus2024Volume'));    Expected = 'OK';       Key = 'supOfficeOK' }
        @{ Name = 'Microsoft 365 + Visio 2019 = ended (worst wins), Warning'; Office = (New-C2ROffice @('O365ProPlusRetail', 'VisioPro2019Retail')); Expected = 'Warning'; Key = 'supOfficeEnded' }
        @{ Name = 'MSI Office 2013 = Warning (ended)';             Office = (New-MsiOffice '15.0.5603.1000');          Expected = 'Warning'; Key = 'supOfficeEnded' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            $card = Get-Sup (New-SupportFacts -Office $c.Office) 'sup-6-office'
            $card.Severity | Should Be $c.Expected
            $card.TextKey | Should Be $c.Key
        }
    }
    It 'no Office installed = no card (the Office card already says so)' {
        Get-Sup (New-SupportFacts -Office ([pscustomobject]@{ Installed = $false; ClickToRun = $false })) 'sup-6-office' | Should Be $null
    }
}

Describe 'Support: registration' {
    It 'both new checks run in Quick and Full scans' {
        foreach ($id in 'security', 'support') { (@($script:CheckRegistry | Where-Object Id -eq $id)[0].Modes -join ',') | Should Be 'Quick,Full' }
    }
    It 'the Support check is the same in both profiles' {
        $facts = New-SupportFacts -Build 19045 -Licence 0
        $work = @(ConvertTo-SupportResults -Facts $facts | ForEach-Object { "$($_.Id)=$($_.Severity)" }) -join ','
        $script:Profile = 'home'
        try { (@(ConvertTo-SupportResults -Facts $facts | ForEach-Object { "$($_.Id)=$($_.Severity)" }) -join ',') | Should Be $work }
        finally { $script:Profile = 'work' }
    }
}

Describe 'Support: Windows 10 end of support - plan the upgrade, not a broken PC' {
    function Set-Esu { param($Facts, $Esu, [string]$EsuError) $Facts | Add-Member -NotePropertyName Esu -NotePropertyValue $Esu -Force; if ($EsuError) { $Facts.Errors['esu'] = $EsuError }; $Facts }

    It 'Windows 10 ended, no ESU = Warning, the card says to plan the upgrade' {
        $card = Get-Sup (Set-Esu (New-SupportFacts -Build 19045) ([pscustomobject]@{ Found = $false; Active = $false })) 'sup-1-windows'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'supWin10Ended'
        Get-ResultText $card 'summary' | Should Match 'plan the upgrade'
    }
    It 'an active ESU licence = Info' {
        $card = Get-Sup (Set-Esu (New-SupportFacts -Build 19045) ([pscustomobject]@{ Found = $true; Active = $true })) 'sup-1-windows'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'supWin10Esu'
        Get-HealthScore -Results @($card) | Should Be 100
    }
    It 'an ESU licence installed but not active = still Warning (no updates come)' {
        (Get-Sup (Set-Esu (New-SupportFacts -Build 19045) ([pscustomobject]@{ Found = $true; Active = $false })) 'sup-1-windows').Severity | Should Be 'Warning'
    }
    It 'ESU not readable = Warning (never assumed)' {
        (Get-Sup (Set-Esu (New-SupportFacts -Build 19045) $null 'Access denied') 'sup-1-windows').Severity | Should Be 'Warning'
    }
    It 'staying on Windows 10 on purpose can be accepted as "my setting" (no extra warning: not Critical)' {
        $card = Get-Sup (New-SupportFacts -Build 19045) 'sup-1-windows'
        $card.Source = 'Live'
        Test-CanAcknowledge -Result $card | Should Be $true
        Test-AcknowledgeNeedsWarning -Result $card | Should Be $false
    }
    It 'Windows 7 / 8 stays Critical and cannot be accepted' {
        $card = Get-Sup (New-SupportFacts -Build 7601) 'sup-1-windows'
        $card.Severity | Should Be 'Critical'
        $card.Source = 'Live'
        Test-CanAcknowledge -Result $card | Should Be $false
    }
    It 'Windows 10: no TPM, Secure Boot off and Windows 11 not ready are Info - nothing piled on top of the end of support' {
        $results = @(ConvertTo-SupportResults -Facts (New-SupportFacts -Build 19045 -TpmPresent $false -SecureBoot $false))
        (Get-Card $results 'sup-3-tpm').Severity | Should Be 'Info'
        (Get-Card $results 'sup-4-secureboot').Severity | Should Be 'Info'
        (Get-Card $results 'sup-5-win11').Severity | Should Be 'Info'
        @($results | Where-Object { $_.Severity -eq 'Critical' }).Count | Should Be 0
        @($results | Where-Object { $_.Severity -eq 'Warning' } | ForEach-Object Id) -join ',' | Should Be 'sup-1-windows'
        Get-HealthScore -Results $results | Should Be 96
    }
    It 'Windows 10: legacy BIOS and TPM 1.2 / not ready are Info too' {
        $results = @(ConvertTo-SupportResults -Facts (New-SupportFacts -Build 19045 -TpmVersion '1.2' -Uefi $false -SecureBoot $null))
        (Get-Card $results 'sup-3-tpm').Severity | Should Be 'Info'
        (Get-Card $results 'sup-4-secureboot').Severity | Should Be 'Info'
        (Get-Sup (New-SupportFacts -Build 19045 -TpmReady $false) 'sup-3-tpm').Severity | Should Be 'Info'
    }
    It 'Windows 11: no TPM / Secure Boot off are still Warnings (not about an upgrade there)' {
        (Get-Sup (New-SupportFacts -Build 26200 -TpmPresent $false) 'sup-3-tpm').Severity | Should Be 'Warning'
        (Get-Sup (New-SupportFacts -Build 26200 -SecureBoot $false) 'sup-4-secureboot').Severity | Should Be 'Warning'
    }
    It 'texts in both languages' {
        $card = Get-Sup (Set-Esu (New-SupportFacts -Build 19045) ([pscustomobject]@{ Found = $true; Active = $true })) 'sup-1-windows'
        Get-ResultText $card 'title' | Should Match 'Extended Security Updates \(ESU\)'
        Set-Language -Code 'uk'
        try {
            Get-ResultText $card 'title' | Should Match 'розширені оновлення безпеки \(ESU\)'
            Get-ResultText (Get-Sup (New-SupportFacts -Build 19045) 'sup-1-windows') 'summary' | Should Match 'сплануйте оновлення'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Support: ESU licence collector (status only)' {
    . (Join-Path $script:RepoRoot 'src\checks\Support.Collect.ps1')
    It 'an activated ESU add-on = Active' {
        Mock Get-CimInstance { [pscustomobject]@{ Name = 'Windows(R), Client-ESU-Year1 add-on for 10'; Description = 'Windows(R) Operating System, ESU'; LicenseStatus = 1 } }
        $esu = Get-EsuFacts
        $esu.Found | Should Be $true
        $esu.Active | Should Be $true
    }
    It 'only the Windows licence itself (no ESU in its name) = not found' {
        Mock Get-CimInstance { [pscustomobject]@{ Name = 'Windows(R), Professional edition'; Description = 'Windows(R) Operating System, RETAIL channel'; LicenseStatus = 1 } }
        (Get-EsuFacts).Found | Should Be $false
    }
    It 'the ESU add-on installed but not licensed = Found, not Active' {
        Mock Get-CimInstance { [pscustomobject]@{ Name = 'Windows(R), Client-ESU-Year1 add-on for 10'; Description = 'ESU'; LicenseStatus = 0 } }
        (Get-EsuFacts).Active | Should Be $false
    }
    It 'the collector never selects the product key' {
        $text = Get-Content (Join-Path $script:RepoRoot 'src\checks\Support.Collect.ps1') -Raw
        ([regex]::Match($text, 'function Get-EsuFacts[\s\S]*?\n}').Value) | Should Not Match '-Property[^
]*(ProductKey|OA3x)'
    }
}
