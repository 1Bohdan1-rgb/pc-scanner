. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Stability.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Updates.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Performance.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Hygiene.Collect.ps1')

function New-Event { param([int]$Id, [datetime]$Time, [object[]]$Values) [pscustomobject]@{ Id = $Id; TimeCreated = $Time; Properties = @($Values | ForEach-Object { [pscustomobject]@{ Value = $_ } }) } }
function New-Service { param([string]$Name, [bool]$Delayed = $false, [bool]$Trigger = $false, [int]$ExitCode = 0) [pscustomobject]@{ Name = $Name; DisplayName = "$Name display"; Delayed = $Delayed; Trigger = $Trigger; ExitCode = $ExitCode } }
function New-Cert { param([int]$Days, [string]$Subject = 'CN=PC1', [string]$Issuer = 'CN=Contoso CA', [bool]$Key = $true, [object[]]$Purposes = @('1.3.6.1.5.5.7.3.2')) [pscustomobject]@{ Subject = $Subject; Issuer = $Issuer; NotAfter = $script:FixedNow.AddDays($Days); HasPrivateKey = $Key; Purposes = $Purposes } }
function New-HygieneFacts {
    param(
        [object[]]$Stopped = @(), [int]$Normal = 3,
        [int]$GpoCount = 0, [bool]$Domain = $true,
        [bool]$Entra = $false, [bool]$Mdm = $false,
        [int]$CertTotal = 1, [int]$Expiring = 0, [int]$Expired = 0, [object]$Soonest = $null,
        [hashtable]$Errors = @{}
    )
    [pscustomobject]@{
        Services     = [pscustomobject]@{ Stopped = $Stopped; NormalCount = $Normal }
        GroupPolicy  = [pscustomobject]@{ PartOfDomain = $Domain; Days = 7; Count = $GpoCount; Newest = $(if ($GpoCount) { $script:FixedNow.AddDays(-1) }); Ids = @($(if ($GpoCount) { [pscustomobject]@{ Id = 1129; Count = $GpoCount } })) }
        Mdm          = [pscustomobject]@{ EntraJoined = $Entra; MdmUrlSet = $Mdm }
        Certificates = [pscustomobject]@{ Total = $CertTotal; Expiring = $Expiring; Expired = $Expired; SoonestDays = $Soonest }
        Errors       = $Errors
    }
}
function Get-Hyg { param($Facts, $Id) Get-Card (ConvertTo-HygieneResults -Facts $Facts) $Id }
function Get-AllText { param($Card) @('title', 'summary', 'details', 'why', 'steps' | ForEach-Object { Get-ResultText $Card $_ }) -join ' ' }
function New-Regional {
    param([string]$GeoName = 'GB', [string]$Nation = '242', [string]$Locale = 'en-GB', [string]$Zone = 'GMT Standard Time', [string[]]$Layouts = @('00000809'))
    [pscustomobject]@{ User = [pscustomobject]@{ Source = 'explorer'; OtherUser = $false }; Locale = $Locale; GeoName = $GeoName; GeoNation = $Nation; Layouts = $Layouts; TimeZone = $Zone }
}
function Get-TimeCard {
    param($Regional, $Id)
    $facts = New-TimeFacts -OffsetSec 0.1
    $facts | Add-Member -NotePropertyName Regional -NotePropertyValue $Regional
    $facts | Add-Member -NotePropertyName RegionalError -NotePropertyValue $null
    Get-Card (ConvertTo-TimeResults -Facts $facts) $Id
}

Describe 'Time zone (Info when it does not fit the region)' {
    $cases = @(
        @{ Name = 'UK region, GMT Standard Time = OK';               Regional = (New-Regional);                                                    Expected = 'OK';   Key = 'timeZoneOK' }
        @{ Name = 'UK region, Pacific time = Info';                  Regional = (New-Regional -Zone 'Pacific Standard Time');                       Expected = 'Info'; Key = 'timeZoneWrong' }
        @{ Name = 'UK region, Greenwich (no summer time) = Info';    Regional = (New-Regional -Zone 'Greenwich Standard Time');                     Expected = 'Info'; Key = 'timeZoneWrong' }
        @{ Name = 'Ukraine, FLE Standard Time = OK';                 Regional = (New-Regional -GeoName 'UA' -Nation '241' -Zone 'FLE Standard Time'); Expected = 'OK';   Key = 'timeZoneOK' }
        @{ Name = 'Ukraine, GMT = Info';                             Regional = (New-Regional -GeoName 'UA' -Nation '241');                         Expected = 'Info'; Key = 'timeZoneWrong' }
        @{ Name = 'a country with several zones is not judged';      Regional = (New-Regional -GeoName 'US' -Nation '244' -Zone 'Pacific Standard Time'); Expected = 'OK'; Key = 'timeZoneOK' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            $card = Get-TimeCard $c.Regional 'time-3-zone'
            $card.Severity | Should Be $c.Expected
            $card.TextKey | Should Be $c.Key
        }
    }
    It 'home location missing: the number, then the regional format decide the region' {
        Get-RegionCode -Regional (New-Regional -GeoName '' -Nation '242' -Locale 'en-US') | Should Be 'GB'
        Get-RegionCode -Regional (New-Regional -GeoName '' -Nation '' -Locale 'en-GB') | Should Be 'GB'
        Get-RegionCode -Regional (New-Regional -GeoName '' -Nation '' -Locale '') | Should Be ''
    }
    It 'the card tells that being abroad is fine' { Get-ResultText (Get-TimeCard (New-Regional -Zone 'Pacific Standard Time') 'time-3-zone') 'details' | Should Match 'abroad' }
}

Describe 'Keyboard layout (Info: US layout on a UK PC)' {
    $cases = @(
        @{ Name = 'UK + Ukrainian on a UK PC (this PC) = OK'; Layouts = @('00000809', '00000422'); Expected = 'OK' }
        @{ Name = 'US first on a UK PC = Info';               Layouts = @('00000409');             Expected = 'Info' }
        @{ Name = 'US-International on a UK PC = Info';       Layouts = @('00020409');             Expected = 'Info' }
        @{ Name = 'US first, UK second = Info (default US)';  Layouts = @('00000409', '00000809'); Expected = 'Info' }
        @{ Name = 'UK first, US second = OK';                 Layouts = @('00000809', '00000409'); Expected = 'OK' }
        @{ Name = 'Ukrainian first, US second, no UK = Info'; Layouts = @('00000422', '00000409'); Expected = 'Info' }
    )
    foreach ($c in $cases) {
        It $c.Name { (Get-TimeCard (New-Regional -Layouts $c.Layouts) 'time-4-keyboard').Severity | Should Be $c.Expected }
    }
    It 'a US layout outside the UK is OK' { (Get-TimeCard (New-Regional -GeoName 'UA' -Nation '241' -Locale 'uk-UA' -Zone 'FLE Standard Time' -Layouts @('00000409')) 'time-4-keyboard').Severity | Should Be 'OK' }
    It 'UK regional format with another home location still counts as a UK PC' { (Get-TimeCard (New-Regional -GeoName 'US' -Layouts @('00000409')) 'time-4-keyboard').Severity | Should Be 'Info' }
    It 'no layouts could be read: no card' { Get-TimeCard (New-Regional -Layouts @()) 'time-4-keyboard' | Should BeNullOrEmpty }
    It 'names the swapped keys' { Get-ResultText (Get-TimeCard (New-Regional -Layouts @('00000409')) 'time-4-keyboard') 'summary' | Should Match '@' }
    It 'the time check still reports the rest when the region could not be read' {
        $facts = New-TimeFacts -OffsetSec 0.1
        $facts | Add-Member -NotePropertyName Regional -NotePropertyValue $null
        $facts | Add-Member -NotePropertyName RegionalError -NotePropertyValue 'denied'
        $results = @(ConvertTo-TimeResults -Facts $facts)
        (Get-Card $results 'time-1-offset').Severity | Should Be 'OK'
        (Get-Card $results 'time-3-error').Severity | Should Be 'Unknown'
    }
    It 'region and layout are read for the user at the screen (their hive), never for the account PC Scanner runs as' {
        $root = 'HKCU:\Software\PCScanner-tests\region-hive'
        New-Item -Path "$root\Keyboard Layout\Preload" -Force | Out-Null
        New-Item -Path "$root\Keyboard Layout\Substitutes" -Force | Out-Null
        New-Item -Path "$root\Control Panel\International\Geo" -Force | Out-Null
        Set-ItemProperty -Path "$root\Keyboard Layout\Preload" -Name '1' -Value 'd0010409'
        Set-ItemProperty -Path "$root\Keyboard Layout\Preload" -Name '2' -Value '00000422'
        Set-ItemProperty -Path "$root\Keyboard Layout\Substitutes" -Name 'd0010409' -Value '00000809'
        Set-ItemProperty -Path "$root\Control Panel\International" -Name 'LocaleName' -Value 'en-GB'
        Set-ItemProperty -Path "$root\Control Panel\International\Geo" -Name 'Name' -Value 'GB'
        . (Join-Path $script:RepoRoot 'src\checks\Time.Collect.ps1')
        try {
            Mock Get-SignedInUser { [pscustomobject]@{ Sid = 'S-1-5-21-1-2-3-1001'; Source = 'explorer'; IsProcessUser = $false; Hive = $root } }
            $facts = Get-RegionalFacts
            ($facts.Layouts -join ',') | Should Be '00000809,00000422'
            $facts.GeoName | Should Be 'GB'
            $facts.User.OtherUser | Should Be $true
            $facts.PSObject.Properties.Name -contains 'Sid' | Should Be $false
        }
        finally { Remove-Item 'HKCU:\Software\PCScanner-tests' -Recurse -Force }
    }
}

Describe 'Fast Startup' {
    function New-Perf {
        param($Setting, [bool]$Hibernate = $true, $Policy = $null, [double]$UptimeDays = 1)
        [pscustomobject]@{ Now = $script:FixedNow; BootTime = $script:FixedNow.AddDays(-$UptimeDays); MemoryKB = 0; Errors = @{}; Startup = @(); FastStartup = [pscustomobject]@{ Setting = $Setting; Hibernate = $Hibernate; Policy = $Policy } }
    }
    function Get-FastCard { param($Facts) Get-Card (ConvertTo-PerformanceResults -Facts $Facts) 'perf-8-faststartup' }
    $cases = @(
        @{ Name = 'on, with hibernation = Info';                           Setting = 1; Hibernate = $true;  Policy = $null; Severity = 'Info'; Key = 'perfFastStartupOn' }
        @{ Name = 'off = OK';                                              Setting = 0; Hibernate = $true;  Policy = $null; Severity = 'OK';   Key = 'perfFastStartupOff' }
        @{ Name = 'on, but hibernation off (this PC) = OK, it cannot work'; Setting = 1; Hibernate = $false; Policy = $null; Severity = 'OK';   Key = 'perfFastStartupNoHibernate' }
        @{ Name = 'a group policy wins over the setting';                  Setting = 0; Hibernate = $true;  Policy = 1;     Severity = 'Info'; Key = 'perfFastStartupOn' }
        @{ Name = 'off by group policy = OK';                              Setting = 1; Hibernate = $true;  Policy = 0;     Severity = 'OK';   Key = 'perfFastStartupOff' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            $card = Get-FastCard (New-Perf -Setting $c.Setting -Hibernate $c.Hibernate -Policy $c.Policy)
            $card.Severity | Should Be $c.Severity
            $card.TextKey | Should Be $c.Key
        }
    }
    It 'no setting found: no card, and no claim on the uptime card' {
        $facts = New-Perf -Setting $null
        Get-FastCard $facts | Should BeNullOrEmpty
        Get-ResultText (Get-Card (ConvertTo-PerformanceResults -Facts $facts) 'perf-1-uptime') 'details' | Should Match 'does not count as a restart'
    }
    It 'the uptime card says the number can be misleading only while Fast Startup is really on' {
        Get-ResultText (Get-Card (ConvertTo-PerformanceResults -Facts (New-Perf -Setting 1 -UptimeDays 9)) 'perf-1-uptime') 'details' | Should Match 'misleading'
        Get-ResultText (Get-Card (ConvertTo-PerformanceResults -Facts (New-Perf -Setting 1 -Hibernate $false -UptimeDays 9)) 'perf-1-uptime') 'details' | Should Match 'not active'
    }
    It 'the Info card explains uptime and driver problems in both languages' {
        $card = Get-FastCard (New-Perf -Setting 1)
        Get-AllText $card | Should Match 'uptime.*(.|\n)*[Dd]rivers'
        Set-Language -Code 'uk'
        try { Get-AllText $card | Should Not Match 'Drivers|uptime' } finally { Set-Language -Code 'en' }
    }
    It 'the fix is offered on the Info card, but not when a group policy sets Fast Startup' {
        $on = Get-FastCard (New-Perf -Setting 1)
        $script:LastScan = [pscustomobject]@{ Results = @($on) }
        try { @(Get-OfferedFixes -Result $on | ForEach-Object { $_.Id }) | Should Be 'turnOffFastStartup' } finally { $script:LastScan = $null }
        $policy = Get-FastCard (New-Perf -Setting 1 -Policy 1)
        $script:LastScan = [pscustomobject]@{ Results = @($policy) }
        try { @(Get-OfferedFixes -Result $policy).Count | Should Be 0 } finally { $script:LastScan = $null }
    }
    Context 'Set-FastStartupOff without a policy' {
        It 'sets only HiberbootEnabled = 0' {
            Mock Get-RegistryValue { $null }
            Mock New-ItemProperty { }
            Set-FastStartupOff | Should Match 'turned off'
            Assert-MockCalled New-ItemProperty -Times 1 -ParameterFilter { $Name -eq 'HiberbootEnabled' -and $Value -eq 0 }
        }
    }
    Context 'Set-FastStartupOff with a policy' {
        It 'changes nothing when a group policy sets it' {
            Mock Get-RegistryValue { 1 }
            Mock New-ItemProperty { }
            { Set-FastStartupOff } | Should Throw 'group policy'
            Assert-MockCalled New-ItemProperty -Times 0
        }
    }
    It 'collector: hibernation off is seen from HibernateEnabled, a missing value counts as available' {
        Mock Get-ItemProperty { [pscustomobject]@{ HiberbootEnabled = 1 } } -ParameterFilter { $Path -like '*Session Manager*' }
        Mock Get-ItemProperty { [pscustomobject]@{ HibernateEnabled = 0 } } -ParameterFilter { $Path -like '*Control\Power' }
        Mock Get-ItemProperty { $null } -ParameterFilter { $Path -like '*Policies*' }
        (Get-FastStartupFacts).Hibernate | Should Be $false
        Mock Get-ItemProperty { [pscustomobject]@{ Other = 1 } } -ParameterFilter { $Path -like '*Control\Power' }
        (Get-FastStartupFacts).Hibernate | Should Be $true
    }
}

Describe 'Failed Windows updates (WindowsUpdateClient 20)' {
    $t = $script:FixedNow
    $preview = '2026-10 Preview Update (KB5127936) (26300.9818)'
    It 'error codes come out as hex, from a negative number or from text' {
        ConvertTo-UpdateErrorCode -Value -1048575735 | Should Be '0xC1800109'
        ConvertTo-UpdateErrorCode -Value -2147009278 | Should Be '0x80073D02'
        ConvertTo-UpdateErrorCode -Value '0x80073712' | Should Be '0x80073712'
        ConvertTo-UpdateErrorCode -Value 'none' | Should BeNullOrEmpty
    }
    It 'Microsoft Store apps and Defender updates do not count (as seen on this PC)' {
        $events = @(
            New-Event 20 $t @(-2147009278, '9WZDNCRFJBH4-Microsoft.Windows.Photos', 'g', 1, 's')
            New-Event 20 $t @(-2147009278, '9PC1H9VN18CM-Microsoft.StartExperiencesApp', 'g', 1, 's')
            New-Event 20 $t @(-2147009278, 'Security Intelligence Update for Microsoft Defender Antivirus - KB2267602 (Version 1.0)', 'g', 1, 's')
            New-Event 20 $t @(-1048575735, $preview, 'g', 1, 's')
        )
        $failed = @(Select-FailedUpdates -Events $events)
        $failed.Count | Should Be 1
        $failed[0].Code | Should Be '0xC1800109'
        $failed[0].Resolved | Should Be $false
    }
    It 'installed after it failed = resolved; installed before it failed = still open' {
        $later = @(Select-FailedUpdates -Events @((New-Event 20 $t.AddDays(-2) @(-1048575735, $preview)), (New-Event 19 $t.AddDays(-1) @($preview))))
        $later[0].Resolved | Should Be $true
        $earlier = @(Select-FailedUpdates -Events @((New-Event 20 $t.AddDays(-1) @(-1048575735, $preview)), (New-Event 19 $t.AddDays(-2) @($preview))))
        $earlier[0].Resolved | Should Be $false
    }
    function New-WuFacts { param([object[]]$Failed) $f = New-UpdateFacts -DaysSinceUpdate 1; $f | Add-Member FailedDays 30; $f | Add-Member Failed $Failed; $f | Add-Member FailedError $null; $f }
    function Get-Failed { param([object[]]$Failed) Get-Card (ConvertTo-UpdateResults -Facts (New-WuFacts -Failed $Failed)) 'wu-4-failed' }
    $open = [pscustomobject]@{ Time = $t; Code = '0x80073712'; Title = $preview; Resolved = $false }
    $done = [pscustomobject]@{ Time = $t; Code = '0x800705B4'; Title = 'Update (KB111)'; Resolved = $true }
    It 'none = OK' { (Get-Failed -Failed @()).TextKey | Should Be 'wuFailedNone' }
    It 'not installed since = Warning, with the KB number, the code and its meaning' {
        $card = Get-Failed -Failed @($open, $open)
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'wuFailed'
        Get-ResultText $card 'summary' | Should Be 'KB5127936: 0x80073712 x2'
        Get-ResultText $card 'details' | Should Match 'component store'
    }
    It 'an unknown code gets the general explanation' { Get-ResultText (Get-Failed -Failed @([pscustomobject]@{ Time = $t; Code = '0xC1800109'; Title = $preview; Resolved = $false })) 'details' | Should Match 'no short explanation' }
    It 'all installed later = Info' {
        $card = Get-Failed -Failed @($done)
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'wuFailedResolved'
    }
    It 'every code with an explanation has its text in both languages' {
        foreach ($code in $script:KnownUpdateCodes) {
            foreach ($lang in 'en', 'uk') {
                Set-Language -Code $lang
                try { $script:Strings.ContainsKey("wu.code.x$($code.Substring(2))") | Should Be $true } finally { Set-Language -Code 'en' }
            }
        }
    }
    It 'no fix is offered, and no restart of a service is suggested as a batch fix' { @($script:FixRegistry.Values | Where-Object { $_.OfferedFor -match '^wuFailed' }).Count | Should Be 0 }
}

Describe 'Windows Update limit for a Work PC (14 days after release)' {
    It 'finds the newest second Tuesday released at least 14 days ago' {
        (Get-DuePatchTuesday -Now (Get-Date '2026-10-28 12:00') -GraceDays 14).ToString('yyyy-MM-dd') | Should Be '2026-10-13'
        (Get-DuePatchTuesday -Now (Get-Date '2026-10-26 12:00') -GraceDays 14).ToString('yyyy-MM-dd') | Should Be '2026-09-08'
        (Get-DuePatchTuesday -Now (Get-Date '2026-10-05 12:00') -GraceDays 14).ToString('yyyy-MM-dd') | Should Be '2026-09-08'
        (Get-DuePatchTuesday -Now (Get-Date '2027-01-02 12:00') -GraceDays 14).ToString('yyyy-MM-dd') | Should Be '2026-12-08'
    }
    It 'Work PC: nothing installed since the release = Warning, even under the 40 days' {
        $card = Get-Card (ConvertTo-UpdateResults -Facts (New-UpdateFacts -DaysSinceUpdate 20)) 'wu-1-last'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'wuLastWorkOld'
        Get-ResultText $card 'summary' | Should Match '2026-10-13'
    }
    It 'Work PC: installed after the release = OK (a fully patched PC is not flagged in the second half of the month)' {
        (Get-Card (ConvertTo-UpdateResults -Facts (New-UpdateFacts -DaysSinceUpdate 15)) 'wu-1-last').Severity | Should Be 'OK'
    }
    It 'Home PC: the old limit only' {
        $script:Profile = 'home'
        try { (Get-Card (ConvertTo-UpdateResults -Facts (New-UpdateFacts -DaysSinceUpdate 20)) 'wu-1-last').Severity | Should Be 'OK' } finally { $script:Profile = 'work' }
    }
    It 'the Critical limit still comes first on a Work PC' { (Get-Card (ConvertTo-UpdateResults -Facts (New-UpdateFacts -DaysSinceUpdate 80)) 'wu-1-last').TextKey | Should Be 'wuLastVeryOld' }
    It 'the check is re-rated when the profile changes' { @($script:CheckRegistry | Where-Object Id -eq 'updates')[0].ProfileAware | Should Be $true }
    It 'the limit comes from thresholds.json (updates.workPatchDays = 14)' { Get-Threshold 'updates.workPatchDays' | Should Be 14 }
}

Describe 'Program crashes (Application Error, top 5 in 7 days)' {
    $t = $script:FixedNow
    function New-Crash { param($App) New-Event 1000 $t @($App, '1.0', 'x', 'module.dll', 'y', 'z', '0xc0000005', 'off', 'pid', 'start', "C:\Users\someone\AppData\$App") }
    It 'counts per program, most crashes first, at most 5, file names only' {
        $events = @(1..3 | ForEach-Object { New-Crash 'chrome.exe' }) + @(1..2 | ForEach-Object { New-Crash 'CHROME.EXE' }) + @('a.exe', 'b.exe', 'c.exe', 'd.exe', 'e.exe' | ForEach-Object { New-Crash $_ })
        $result = Select-CrashedApps -Events $events
        $result.Total | Should Be 10
        @($result.Apps).Count | Should Be 5
        $result.Apps[0].Count | Should Be 5
        ($result.Apps | ConvertTo-Json) | Should Not Match 'someone|Users'
    }
    It 'an entry with a path keeps the file name only; an entry that is no program is skipped' {
        (Select-CrashedApps -Events @(New-Crash 'C:\Users\someone\tool.exe')).Apps[0].Name | Should Be 'tool.exe'
        (Select-CrashedApps -Events @(New-Crash 'WindowsServicingFailureInfo')).Total | Should Be 0
    }
    function Get-CrashCard { param($Facts) Get-Card (ConvertTo-StabilityResults -Facts $Facts) 'stab-4-crashes' }
    function New-CrashFacts { param([object[]]$Apps, [int]$Total) $f = New-StabilityFacts; $f | Add-Member CrashDays 7; $f | Add-Member Crashes ([pscustomobject]@{ Total = $Total; Apps = $Apps }); $f | Add-Member CrashesError $null; $f }
    $cases = @(
        @{ Name = 'none = OK';                      Count = 0; Expected = 'OK';      Key = 'stabCrashesNone' }
        @{ Name = '4 crashes of one program = Info'; Count = 4; Expected = 'Info';    Key = 'stabCrashes' }
        @{ Name = '5 crashes of one program = Warning'; Count = 5; Expected = 'Warning'; Key = 'stabCrashesMany' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            $apps = @($(if ($c.Count) { [pscustomobject]@{ Name = 'chrome.exe'; Count = $c.Count } }))
            $card = Get-CrashCard (New-CrashFacts -Apps $apps -Total $c.Count)
            $card.Severity | Should Be $c.Expected
            $card.TextKey | Should Be $c.Key
        }
    }
    It 'many programs with few crashes each stay Info' {
        $apps = @(1..5 | ForEach-Object { [pscustomobject]@{ Name = "app$_.exe"; Count = 2 } })
        (Get-CrashCard (New-CrashFacts -Apps $apps -Total 10)).Severity | Should Be 'Info'
    }
    It 'the card lists name and count' { Get-ResultText (Get-CrashCard (New-CrashFacts -Apps @([pscustomobject]@{ Name = 'chrome.exe'; Count = 2 }) -Total 2)) 'summary' | Should Be 'chrome.exe x2' }
    It 'the collector asks for provider Application Error only, not Windows Error Reporting (its 1001 also logs reports that are not crashes)' {
        Mock Read-SystemEvents { @() }
        Mock Test-Path { $false }
        $facts = Get-StabilityFacts -Days 30 -CrashDays 7
        $facts.Crashes.Total | Should Be 0
        Assert-MockCalled Read-SystemEvents -Times 1 -ParameterFilter { $Filter.ProviderName -eq 'Application Error' -and $Filter.LogName -eq 'Application' }
    }
}

Describe 'Automatic services that are stopped' {
    It 'trigger-start, delayed and self-stopping services do not count (the list of this PC)' {
        $services = @(
            New-Service 'edgeupdate' -Delayed $true -Trigger $true
            New-Service 'gpsvc' -Trigger $true
            New-Service 'MapsBroker' -Delayed $true
            New-Service 'sppsvc' -Delayed $true -Trigger $true
            New-Service 'GoogleUpdaterService157.0.8089.0'
            New-Service 'GoogleUpdaterInternalService157.0.8089.0'
            New-Service 'Intel(R) TPM Provisioning Service'
        )
        $result = Select-StoppedServices -Services $services
        @($result.Stopped).Count | Should Be 0
        $result.NormalCount | Should Be 7
    }
    It 'the rest counts, with its exit code' {
        $result = Select-StoppedServices -Services @((New-Service 'VpnAgent' -ExitCode 1067), (New-Service 'edgeupdate' -Delayed $true))
        @($result.Stopped).Count | Should Be 1
        $result.Stopped[0].Name | Should Be 'VpnAgent'
        $result.Stopped[0].ExitCode | Should Be 1067
    }
    It 'none = OK' { (Get-Hyg (New-HygieneFacts) 'hyg-1-services').Severity | Should Be 'OK' }
    It 'one = Warning, name and exit code on the card, the number of normal ones in the details' {
        $card = Get-Hyg (New-HygieneFacts -Stopped @((New-Service 'VpnAgent' -ExitCode 1067), (New-Service 'Spooler'))) 'hyg-1-services'
        $card.Severity | Should Be 'Warning'
        Get-ResultText $card 'summary' | Should Be 'VpnAgent display (exit 1067), Spooler display'
        Get-ResultText $card 'details' | Should Match 'Not counted: 3'
    }
    It 'the collector never asks for the account or the path of a service' {
        Mock Get-CimInstance { @() } -ParameterFilter { $ClassName -eq 'Win32_Service' }
        Get-StoppedServiceFacts | Out-Null
        Assert-MockCalled Get-CimInstance -Times 1 -ParameterFilter { $Property -notcontains 'StartName' -and $Property -notcontains 'PathName' -and $Property -contains 'DelayedAutoStart' }
    }
}

Describe 'Start a stopped automatic service' {
    $fix = $script:FixRegistry['startAutoService']
    $services = @([pscustomobject]@{ Name = 'VpnAgent'; DisplayName = 'VPN Agent'; ExitCode = 1067 }, [pscustomobject]@{ Name = 'Backup'; DisplayName = 'Backup Service'; ExitCode = 0 })
    It 'one choice per service, nothing ticked first' {
        $choices = @(Get-StoppedServiceChoices -Services $services)
        $choices.Count | Should Be 2
        @($choices | Where-Object { $_.IsChecked }).Count | Should Be 0
        $choices[1].Text | Should Be 'VPN Agent'
    }
    It 'steps only for what you ticked, and only for services the last scan listed' {
        $steps = @(Get-StoppedServiceSteps -Chosen @('VpnAgent', 'NotListed') -Services $services)
        $steps.Count | Should Be 1
        $steps[0].Action | Should Be 'Start-StoppedAutoService'
        $steps[0].Arguments.Name | Should Be 'VpnAgent'
    }
    It 'the summary names the service that did not start' {
        $context = @{ Chosen = @('VpnAgent', 'Backup'); Run = [pscustomobject]@{ Steps = @(
                    [pscustomobject]@{ Item = 'VpnAgent'; Error = 'did not keep running'; TimedOut = $false; ExitCode = $null }
                    [pscustomobject]@{ Item = 'Backup'; Error = $null; TimedOut = $false; ExitCode = 0 }) } }
        $summary = Get-StoppedServiceSummary -Context $context -Services $services
        $summary.Key | Should Be 'fixes.startAutoService.result.failed'
        $summary.Arguments.services | Should Be 'VPN Agent'
    }
    function New-Wmi { param($Mode = 'Auto', $State = 'Stopped') [pscustomobject]@{ Name = 'VpnAgent'; StartMode = $Mode; State = $State } }
    Context 'no longer automatic' {
        It 'is refused right before the start' {
            Mock Get-CimInstance { New-Wmi -Mode 'Manual' }
            Mock Invoke-ServiceStartMethod { }
            { Start-StoppedAutoService -Name VpnAgent } | Should Throw 'no longer'
            Assert-MockCalled Invoke-ServiceStartMethod -Times 0
        }
    }
    Context 'already running' {
        It 'is not started again' {
            Mock Get-CimInstance { New-Wmi -State 'Running' }
            Mock Invoke-ServiceStartMethod { }
            Start-StoppedAutoService -Name VpnAgent | Should Match 'already running'
            Assert-MockCalled Invoke-ServiceStartMethod -Times 0
        }
    }
    Context 'stops again at once' {
        It 'fails with a clear message' {
            Mock Get-CimInstance { New-Wmi }
            Mock Invoke-ServiceStartMethod { 0 }
            Mock Start-Sleep { }
            { Start-StoppedAutoService -Name VpnAgent -WaitSeconds 0 } | Should Throw 'did not keep running'
        }
    }
    Context 'Windows refuses' {
        It 'fails with its answer' {
            Mock Get-CimInstance { New-Wmi }
            Mock Invoke-ServiceStartMethod { 5 }
            { Start-StoppedAutoService -Name VpnAgent } | Should Throw 'answered 5'
        }
    }
    Context 'a name with a quote or backslash' {
        It 'is escaped in the query' {
            Mock Get-CimInstance { $null }
            { Start-StoppedAutoService -Name "a'b\c" } | Should Throw 'not found'
            Assert-MockCalled Get-CimInstance -Times 1 -ParameterFilter { $Filter -eq "Name='a\'b\\c'" }
        }
    }
    It 'warns that a service may have been stopped on purpose' { Get-Text -Key $fix.NoteKey | Should Match 'on purpose' }
}

Describe 'Group policy errors' {
    It 'errors = Info, with counts and event ids only' {
        $card = Get-Hyg (New-HygieneFacts -GpoCount 4) 'hyg-2-gpo'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'summary' | Should Match '1129 x4'
        Get-ResultText $card 'why' | Should Match 'printers'
    }
    It 'none on a domain PC = OK' { (Get-Hyg (New-HygieneFacts) 'hyg-2-gpo').TextKey | Should Be 'hygGpoNone' }
    It 'none outside a domain: no card' { Get-Hyg (New-HygieneFacts -Domain $false) 'hyg-2-gpo' | Should BeNullOrEmpty }
    It 'the collector groups by id and never keeps a message' {
        Mock Read-SystemEvents { @((New-Event 1129 $script:FixedNow @('x')), (New-Event 1129 $script:FixedNow @('x')), (New-Event 1058 $script:FixedNow @('x'))) }
        Mock Get-CimInstance { [pscustomobject]@{ PartOfDomain = $true } }
        $facts = Get-GroupPolicyFacts -Days 7
        $facts.Count | Should Be 3
        $facts.Ids[0].Id | Should Be 1129
        ($facts | ConvertTo-Json -Depth 3) | Should Not Match 'Message|Properties'
    }
}

Describe 'Intune / MDM from dsregcmd' {
    It 'reads only "joined to Entra" and "is an MDM address set"' {
        $lines = @(
            '             AzureAdJoined : YES', '          DomainJoined : NO', '              DeviceId : 11111111-2222-3333-4444-555555555555',
            '            TenantName : Contoso', '                MdmUrl : https://enrollment.manage.microsoft.com/enrollmentserver/discovery.svc')
        $facts = ConvertFrom-DsregStatus -Lines $lines
        $facts.EntraJoined | Should Be $true
        $facts.MdmUrlSet | Should Be $true
        ($facts | ConvertTo-Json) | Should Not Match 'https|11111111|Contoso'
    }
    It 'an empty MDM line is no MDM; this PC (registered only, AzureAdJoined NO) is not an Entra PC' {
        (ConvertFrom-DsregStatus -Lines @('AzureAdJoined : YES', 'MdmUrl : ')).MdmUrlSet | Should Be $false
        (ConvertFrom-DsregStatus -Lines @('AzureAdJoined : NO', 'WorkplaceJoined : YES')).EntraJoined | Should Be $false
    }
    It 'Entra PC with MDM = Info' {
        $card = Get-Hyg (New-HygieneFacts -Entra $true -Mdm $true) 'hyg-3-mdm'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'hygMdmSet'
    }
    It 'Entra PC without MDM = Info' {
        $card = Get-Hyg (New-HygieneFacts -Entra $true) 'hyg-3-mdm'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'hygMdmNone'
    }
    It 'not joined to Entra: no card' { Get-Hyg (New-HygieneFacts) 'hyg-3-mdm' | Should BeNullOrEmpty }
}

Describe 'Expiring computer certificates' {
    function Select-Certs { param([object[]]$Certs) Select-ExpiringCertificates -Certificates $Certs -Now $script:FixedNow -WarningDays 30 -IgnoreDays 90 }
    It 'expires in 30 days = counted, in 31 days = not' {
        (Select-Certs @(New-Cert 30)).Expiring | Should Be 1
        (Select-Certs @(New-Cert 31)).Expiring | Should Be 0
    }
    It 'gives the soonest expiry in days' { (Select-Certs @((New-Cert 20 -Subject 'CN=A'), (New-Cert 5 -Subject 'CN=B'))).SoonestDays | Should Be 5 }
    It 'expired recently = counted as expired; long ago = a leftover' {
        (Select-Certs @(New-Cert -10)).Expired | Should Be 1
        (Select-Certs @(New-Cert -91)).Expired | Should Be 0
    }
    It 'already renewed (same subject lasts longer) = not counted' {
        $result = Select-Certs @((New-Cert 10), (New-Cert 365))
        $result.Expiring | Should Be 0
        $result.Total | Should Be 2
    }
    It 'not counted: self-signed, no private key, another purpose, Entra''s daily MS-Organization certificates' {
        $ignored = @(
            New-Cert 5 -Subject 'CN=localhost' -Issuer 'CN=localhost'
            New-Cert 5 -Key $false
            New-Cert 5 -Purposes @('1.3.6.1.5.5.7.3.1')
            New-Cert 0 -Issuer 'CN=MS-Organization-P2P-Access [2026]'
        )
        (Select-Certs $ignored).Total | Should Be 0
    }
    It 'a certificate with no purpose list can be used for anything, so it counts' { (Select-Certs @(New-Cert 5 -Purposes @())).Expiring | Should Be 1 }
    It 'the result holds numbers only: no subject, issuer or thumbprint' { (Select-Certs @(New-Cert 5 -Subject 'CN=secret-pc' -Issuer 'CN=Secret CA') | ConvertTo-Json) | Should Not Match 'secret|Secret|CN=' }
    It 'expiring = Warning, naming the days' {
        $card = Get-Hyg (New-HygieneFacts -Expiring 2 -Soonest 12) 'hyg-4-certs'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'hygCertsExpiring'
        Get-ResultText $card 'title' | Should Be 'A computer certificate expires in 12 days'
        Get-ResultText $card 'why' | Should Match '802.1X'
    }
    It 'just expired = Warning' { (Get-Hyg (New-HygieneFacts -Expired 1) 'hyg-4-certs').TextKey | Should Be 'hygCertsExpired' }
    It 'none, or no certificates at all (this PC) = OK' { (Get-Hyg (New-HygieneFacts -CertTotal 0) 'hyg-4-certs').Severity | Should Be 'OK' }
}

Describe 'System hygiene: decisions, privacy, one failing part' {
    It 'one failing part shows a grey card and the others still come' {
        $facts = New-HygieneFacts -Errors @{ certificates = 'denied' }
        $results = @(ConvertTo-HygieneResults -Facts $facts)
        (Get-Card $results 'hyg-4-error').Severity | Should Be 'Unknown'
        (Get-Card $results 'hyg-1-services').Severity | Should Be 'OK'
    }
    It 'the collector turns a failing part into an error without paths' {
        Mock Get-StoppedServiceFacts { throw 'cannot read C:\Users\someone\file' }
        Mock Get-GroupPolicyFacts { $null }
        Mock Get-MdmFacts { $null }
        Mock Get-MachineCertificateFacts { $null }
        (Get-HygieneFacts).Errors['services'] | Should Not Match 'someone'
    }
    It 'nothing of Package 5 is in "Fix all safe issues", even if it were flagged safe' {
        foreach ($id in 'turnOffFastStartup', 'startAutoService') {
            $fix = $script:FixRegistry[$id]
            $fix.BatchSafe | Should Be $false
            $copy = $fix.PSObject.Copy(); $copy.BatchSafe = $true; $copy.Risk = 'low'; $copy.Items = @()
            Test-FixBatchSafe -Fix $copy | Should Be $false
        }
    }
    It 'the plan puts the service fix under "Needs your decision" and leaves the Fast Startup Info card out' {
        $script:CheckFacts = @{ hygiene = [pscustomobject]@{ Services = [pscustomobject]@{ Stopped = @(New-Service 'VpnAgent') } } }
        try {
            $service = Get-Hyg (New-HygieneFacts -Stopped @(New-Service 'VpnAgent')) 'hyg-1-services'
            $fast = New-ScanResult -Id 'perf-8-faststartup' -CheckId 'performance' -Severity Info -TextKey 'perfFastStartupOn' -TextArgs @{ policy = $false }
            $plan = Get-FixPlan -Results @($service, $fast)
            @($plan.Safe).Count | Should Be 0
            @($plan.Decide | ForEach-Object { $_.Fix.Id }) | Should Be 'startAutoService'
        }
        finally { $script:CheckFacts = @{} }
    }
    It 'the actions are allowlisted' { foreach ($a in 'Set-FastStartupOff', 'Start-StoppedAutoService') { $AllowedActions -contains $a | Should Be $true } }
    It 'Quick tools: only when the last scan offers them' {
        $script:LastScan = $null; $script:CheckFacts = @{}
        foreach ($id in 'turnOffFastStartup', 'startAutoService') { Test-FixAvailable -Fix $script:FixRegistry[$id] | Should Be $false }
    }
    It 'the check runs in Quick and Full scans' { (@($script:CheckRegistry | Where-Object Id -eq 'hygiene')[0].Modes -join ',') | Should Be 'Quick,Full' }
    It 'no card text in either language shows a path, an e-mail address, a certificate name or a SID' {
        $all = @(
            New-HygieneFacts -Stopped @(New-Service 'VpnAgent' -ExitCode 1067) -GpoCount 3 -Entra $true -Mdm $true -Expiring 1 -Soonest 4
            New-HygieneFacts -Entra $true -Expired 1 -Domain $false
        )
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($facts in $all) {
                    foreach ($card in @(ConvertTo-HygieneResults -Facts $facts)) { Get-AllText $card | Should Not Match '[A-Za-z]:\\Users|@\w+\.\w+|https?://|S-1-5-21|CN=|\{\w+\}' }
                }
            }
            finally { Set-Language -Code 'en' }
        }
    }
    It 'every new card has no placeholder left in either language' {
        $failedFacts = New-UpdateFacts -DaysSinceUpdate 1
        $failedFacts | Add-Member FailedDays 30
        $failedFacts | Add-Member Failed @([pscustomobject]@{ Time = $script:FixedNow; Code = '0xC1800109'; Title = 'KB1'; Resolved = $false })
        $failedFacts | Add-Member FailedError $null
        $cards = @(
            ConvertTo-UpdateResults -Facts $failedFacts
            Get-TimeCard (New-Regional -Zone 'Pacific Standard Time' -Layouts @('00000409')) 'time-3-zone'
            Get-TimeCard (New-Regional -Zone 'Pacific Standard Time' -Layouts @('00000409')) 'time-4-keyboard'
            ConvertTo-HygieneResults -Facts (New-HygieneFacts -Stopped @(New-Service 'VpnAgent') -GpoCount 1 -Entra $true -Expiring 1 -Soonest 3)
        )
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try { foreach ($card in $cards) { Get-AllText $card | Should Not Match '\{[a-z.]+\}' } }
            finally { Set-Language -Code 'en' }
        }
    }
}
