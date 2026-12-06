. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\DriverUpdates.Collect.ps1')

# Driver updates: DETECTION only, from the official Windows Update Agent. The Agent is always a fake here - no test asks
# the real Windows Update or goes to the network. An offered update is Info (no health points); Windows Update not
# reachable = "Not checked" (Unknown), never a problem.

# A fake IUpdateSearcher: Search() records the criteria and answers with the given updates (or fails like COM does).
function New-FakeSearcher {
    param([object[]]$Updates = @(), [int]$ResultCode = 2, [switch]$Fail)
    $searcher = [pscustomobject]@{ Updates = @($Updates); Code = $ResultCode; Fail = [bool]$Fail; Criteria = $null; Calls = 0 }
    $searcher | Add-Member -MemberType ScriptMethod -Name Search -Value {
        param($Criteria)
        $this.Criteria = $Criteria
        $this.Calls++
        if ($this.Fail) { throw (New-Object Runtime.InteropServices.COMException 'Exception from HRESULT: 0x8024402C', -2145107924) }
        [pscustomobject]@{ ResultCode = $this.Code; Updates = $this.Updates }
    }
    $searcher
}

# A fake IWindowsDriverUpdate, as the Agent returns it.
function New-FakeDriverUpdate {
    param([string]$Title, [string]$Model, [string]$HardwareId, $Date = (Get-Date '2025-03-10'), [string]$Id = [guid]::NewGuid().ToString(), [string]$Maker = 'Contoso')
    [pscustomobject]@{
        Title = $Title; DriverModel = $Model; DriverManufacturer = $Maker; DriverProvider = $Maker; DriverClass = 'Display'
        DriverHardwareID = $HardwareId; DriverVerDate = $Date; Identity = [pscustomobject]@{ UpdateID = $Id }
    }
}

function New-InstalledDriver {
    param([string]$DeviceId, [string]$Name, [string]$HardwareId, [string]$Version, $Date = (Get-Date '2023-01-05'))
    [pscustomobject]@{ DeviceId = $DeviceId; Name = $Name; HardwareId = $HardwareId; Version = $Version; Date = $Date }
}

# Facts as the collector returns them (for the rules).
function New-DriverUpdateFacts {
    param([object[]]$Updates = @(), [string]$Failure, [int]$ResultCode = 2)
    [pscustomobject]@{ Online = $true; Error = $(if ($Failure) { $Failure } else { $null }); ResultCode = $ResultCode; Updates = @($Updates); InstalledError = $null }
}

function New-OfferedUpdate {
    param([string]$Model = 'Contoso Graphics 3000', [string]$Version = '31.0.15.3623', $Date = (Get-Date '2025-03-10'), $Current = $null, [string]$Id = [guid]::NewGuid().ToString())
    [pscustomobject]@{
        Id = $Id; Title = "Contoso - Display - $Version"; Model = $Model; Manufacturer = 'Contoso'; Provider = 'Contoso'; Class = 'Display'
        HardwareId = 'PCI\VEN_1234&DEV_5678'; Version = $Version; Date = $Date; Current = $Current
    }
}

# A Warning card of another check: the base the driver update cards are added to.
function Get-BaseResults {
    @((New-ScanResult -Id 'wu-1-last' -CheckId 'updates' -Severity Warning -TextKey 'wuLastOld' -TextArgs @{ days = 45; date = '2026-09-01'; id = 'KB1' }),
        (New-ScanResult -Id 'drv-all' -CheckId 'drivers' -Severity OK -TextKey 'drvAllOK'))
}

Describe 'Driver updates: the collector asks only the official Windows Update (mocked)' {
    # the devices with an error are read only to tie an offer to its device (DeviceDriver.Tests.ps1): none here, and
    # nothing of this PC is read
    Mock Get-ErrorDeviceIds { @() }
    It 'asks the Windows Update Agent with exactly "IsInstalled=0 and Type=''Driver''"' {
        $fake = New-FakeSearcher
        Mock New-DriverUpdateSearcher { $fake }
        $null = Get-DriverUpdateFacts
        $fake.Criteria | Should BeExactly "IsInstalled=0 and Type='Driver'"
        $fake.Calls | Should Be 1
    }
    It 'updates found: each offer with its device, version from the title, date, and the installed driver it is for' {
        $fake = New-FakeSearcher -Updates @(
            (New-FakeDriverUpdate -Title 'Contoso - Display - 31.0.15.3623' -Model 'Contoso Graphics 3000' -HardwareId 'PCI\VEN_1234&DEV_5678' -Id 'u1'),
            (New-FakeDriverUpdate -Title 'Fabrikam - Net - Wireless' -Model 'Fabrikam Wi-Fi' -HardwareId 'PCI\VEN_AAAA&DEV_0001' -Id 'u2'))
        Mock New-DriverUpdateSearcher { $fake }
        Mock Get-InstalledDriverList { @(
                (New-InstalledDriver -DeviceId 'PCI\VEN_1234&DEV_5678&SUBSYS_1\3&1' -Name 'Contoso Graphics 3000' -HardwareId 'PCI\VEN_1234&DEV_5678&SUBSYS_00011234&REV_A1' -Version '30.0.14.9649'),
                (New-InstalledDriver -DeviceId 'USB\VID_1\1' -Name 'Mouse' -HardwareId 'USB\VID_1&PID_2' -Version '1.0')) }
        $facts = Get-DriverUpdateFacts
        $facts.Error | Should Be $null
        @($facts.Updates).Count | Should Be 2
        $first = @($facts.Updates | Where-Object Id -eq 'u1')[0]
        $first.Model | Should Be 'Contoso Graphics 3000'
        $first.Version | Should Be '31.0.15.3623'
        $first.Date | Should Be (Get-Date '2025-03-10')
        $first.Current.Version | Should Be '30.0.14.9649'
        $second = @($facts.Updates | Where-Object Id -eq 'u2')[0]
        $second.Version | Should Be $null                  # no version in the title: not guessed
        $second.Current | Should Be $null                  # no installed driver for it: not guessed
    }
    It 'none offered: no updates, no error, and the installed drivers are not even read' {
        Mock New-DriverUpdateSearcher { New-FakeSearcher }
        Mock Get-InstalledDriverList { throw 'must not be called' }
        $facts = Get-DriverUpdateFacts
        $facts.Error | Should Be $null
        @($facts.Updates).Count | Should Be 0
        Assert-MockCalled Get-InstalledDriverList -Times 0 -Scope It
    }
    It 'the Windows Update query fails (offline / service off): the error is kept, nothing else is assumed' {
        Mock New-DriverUpdateSearcher { New-FakeSearcher -Fail }
        $facts = Get-DriverUpdateFacts
        $facts.Error | Should Match '0x8024402C'
        @($facts.Updates).Count | Should Be 0
    }
    It 'the Agent itself cannot be created (COM error): kept as the error' {
        Mock New-DriverUpdateSearcher { throw 'Retrieving the COM class factory failed' }
        (Get-DriverUpdateFacts).Error | Should Match 'COM class factory'
    }
    It 'the search ends as failed / aborted (result code 4 / 5): an error, not "no updates"' {
        foreach ($code in 4, 5) {
            Mock New-DriverUpdateSearcher { New-FakeSearcher -ResultCode $code -Updates @(New-FakeDriverUpdate -Title 'x - 1.0' -Model 'x' -HardwareId 'X') }
            $facts = Get-DriverUpdateFacts
            $facts.Error | Should Match "result code $code"
            @($facts.Updates).Count | Should Be 0
        }
    }
    It 'installed drivers not readable: the offers stay, only "current" is not known' {
        Mock New-DriverUpdateSearcher { New-FakeSearcher -Updates @(New-FakeDriverUpdate -Title 'Contoso - Display - 2.0' -Model 'Contoso' -HardwareId 'PCI\VEN_1') }
        Mock Get-InstalledDriverList { throw 'Access denied' }
        $facts = Get-DriverUpdateFacts
        $facts.Error | Should Be $null
        @($facts.Updates).Count | Should Be 1
        $facts.InstalledError | Should Match 'Access denied'
        $facts.Updates[0].Current | Should Be $null
    }
    It 'the offline search (no network) is passed to the Agent when asked' {
        Mock New-DriverUpdateSearcher { New-FakeSearcher }
        (Get-DriverUpdateFacts -Online $false).Online | Should Be $false
        Assert-MockCalled New-DriverUpdateSearcher -Times 1 -Scope It -ParameterFilter { $Online -eq $false }
    }
    It 'nothing is ever downloaded, installed or hidden: the collector has no such call' {
        $text = Get-Content (Join-Path $script:RepoRoot 'src\checks\DriverUpdates.Collect.ps1') -Raw
        $text | Should Not Match 'CreateUpdateInstaller|CreateUpdateDownloader|\.Install\(|\.Download\(|IsHidden\s*='
    }
}

Describe 'Driver updates: matching an offer to the installed driver (pure)' {
    $installed = @(
        (New-InstalledDriver -DeviceId 'D1' -Name 'GPU' -HardwareId 'PCI\VEN_10DE&DEV_2484&SUBSYS_1&REV_A1' -Version '1.0'),
        (New-InstalledDriver -DeviceId 'D2' -Name 'Wi-Fi' -HardwareId 'PCI\VEN_8086&DEV_2723' -Version '2.0'),
        (New-InstalledDriver -DeviceId 'D3' -Name 'Port A' -HardwareId 'USB\VID_1&PID_1&REV_1' -Version '3.0'),
        (New-InstalledDriver -DeviceId 'D4' -Name 'Port B' -HardwareId 'USB\VID_1&PID_1&REV_2' -Version '3.0'))
    It 'the same ID, or one with more detail after "&" (either way), any case' {
        (Find-InstalledDriver -HardwareId 'pci\ven_10de&dev_2484' -Installed $installed).Name | Should Be 'GPU'
        (Find-InstalledDriver -HardwareId 'PCI\VEN_8086&DEV_2723&SUBSYS_00848086' -Installed $installed).Name | Should Be 'Wi-Fi'
    }
    It 'no match, or several devices: $null - never a guess' {
        Find-InstalledDriver -HardwareId 'PCI\VEN_FFFF' -Installed $installed | Should Be $null
        Find-InstalledDriver -HardwareId 'USB\VID_1&PID_1' -Installed $installed | Should Be $null
        Find-InstalledDriver -HardwareId 'PCI\VEN_10DE&DEV_24' -Installed $installed | Should Be $null      # not on a "&" boundary
        Find-InstalledDriver -HardwareId '' -Installed $installed | Should Be $null
    }
    It 'the version is read only from the end of the title' {
        Get-DriverTitleVersion -Title 'NVIDIA - Display - 31.0.15.3623' | Should Be '31.0.15.3623'
        Get-DriverTitleVersion -Title 'Intel - System - 10/3/2016 12:00:00 AM - 10.1.1.38' | Should Be '10.1.1.38'
        Get-DriverTitleVersion -Title 'Realtek Semiconductor Corp. - Extension' | Should Be $null
        Get-DriverTitleVersion -Title 'Intel(R) Wi-Fi 6 AX201 160MHz' | Should Be $null
        Get-DriverTitleVersion -Title '' | Should Be $null
    }
}

Describe 'Driver updates: the cards (rules)' {
    BeforeEach { $script:Profile = 'work' }
    AfterEach { $script:Profile = 'work' }

    It 'updates found: one Info card per offer - never Warning, never Critical' {
        $results = @(ConvertTo-DriverUpdateResults -Facts (New-DriverUpdateFacts -Updates @((New-OfferedUpdate -Model 'A GPU'), (New-OfferedUpdate -Model 'B Wi-Fi'))))
        $results.Count | Should Be 2
        @($results | Where-Object { $_.Severity -ne 'Info' }).Count | Should Be 0
        @($results | Where-Object { $_.CheckId -ne 'driverupdates' -or $_.TextKey -ne 'drvUpdAvailable' }).Count | Should Be 0
    }
    It 'the card: "Driver update available" with the device, current -> offered version and date' {
        $current = New-InstalledDriver -DeviceId 'D1' -Name 'Contoso Graphics 3000' -HardwareId 'X' -Version '30.0.14.9649' -Date (Get-Date '2023-01-05')
        $card = @(ConvertTo-DriverUpdateResults -Facts (New-DriverUpdateFacts -Updates @(New-OfferedUpdate -Current $current)))[0]
        Get-ResultText $card 'title' | Should Be 'Driver update available: Contoso Graphics 3000'
        Get-ResultText $card 'summary' | Should Be 'Installed: 30.0.14.9649 (2023-01-05) → offered: 31.0.15.3623 (2025-03-10)'
        Get-ResultText $card 'details' | Should Match 'official Windows Update offers'
        Get-ResultText $card 'details' | Should Match 'Nothing was downloaded or installed'
    }
    It 'current driver not known: says so, nothing invented' {
        $card = @(ConvertTo-DriverUpdateResults -Facts (New-DriverUpdateFacts -Updates @(New-OfferedUpdate -Version '' -Date $null)))[0]
        Get-ResultText $card 'summary' | Should Be 'Installed: not known → offered: not known'
    }
    It 'the honest note: vendor apps (NVIDIA App) are not managed by PC Scanner - on the card and in its steps' {
        $card = @(ConvertTo-DriverUpdateResults -Facts (New-DriverUpdateFacts -Updates @(New-OfferedUpdate)))[0]
        Get-ResultText $card 'details' | Should Match 'does not manage vendor apps \(e\.g\. NVIDIA App\)'
        (@(Get-ResultText $card 'steps') -join ' ') | Should Match 'not a problem PC Scanner found'
    }
    It 'a stable card id per offered update (the next scan finds the same card)' {
        $a = @(ConvertTo-DriverUpdateResults -Facts (New-DriverUpdateFacts -Updates @(New-OfferedUpdate -Id 'same')))[0]
        $b = @(ConvertTo-DriverUpdateResults -Facts (New-DriverUpdateFacts -Updates @(New-OfferedUpdate -Id 'same')))[0]
        $a.Id | Should Be $b.Id
        $a.Id | Should Match '^drvupd-[0-9a-f]{10}$'
    }
    It 'more offers than driverUpdates.maxCards: the rest on one more Info card' {
        $updates = @(1..13 | ForEach-Object { New-OfferedUpdate -Model ('Device {0:00}' -f $_) })
        $results = @(ConvertTo-DriverUpdateResults -Facts (New-DriverUpdateFacts -Updates $updates))
        $results.Count | Should Be ($script:DriverUpdateLimits.MaxCards + 1)
        @($results | Where-Object { $_.Severity -ne 'Info' }).Count | Should Be 0
        $more = Get-Card $results 'drvupd-more'
        Get-ResultText $more 'title' | Should Be 'More driver updates available: 3'
    }
    It 'none offered: one OK card "No driver updates offered"' {
        $results = @(ConvertTo-DriverUpdateResults -Facts (New-DriverUpdateFacts))
        $results.Count | Should Be 1
        $results[0].Id | Should Be 'drvupd-none'
        $results[0].Severity | Should Be 'OK'
        Get-ResultText $results[0] 'title' | Should Be 'No driver updates offered'
    }
    It 'Windows Update query failed: ONE "Not checked" card (Unknown) - not Warning, not Critical, not "no updates"' {
        $results = @(ConvertTo-DriverUpdateResults -Facts (New-DriverUpdateFacts -Failure '0x8024402C: no connection'))
        $results.Count | Should Be 1
        $results[0].Id | Should Be 'drvupd-notchecked'
        $results[0].Severity | Should Be 'Unknown'
        Get-ResultText $results[0] 'title' | Should Be 'Driver updates: not checked'
        Get-ResultText $results[0] 'summary' | Should Be '0x8024402C: no connection'
        Get-ResultText $results[0] 'whyLine' | Should Match 'not a problem of this PC'
    }
    It 'the facts a failed collector really returns give the same "Not checked" card' {
        Mock New-DriverUpdateSearcher { New-FakeSearcher -Fail }
        $card = @(ConvertTo-DriverUpdateResults -Facts (Get-DriverUpdateFacts))[0]
        $card.Severity | Should Be 'Unknown'
        $card.TextKey | Should Be 'drvUpdNotChecked'
    }
    It 'profiles: the first step - Home points to Optional updates in Settings, Work to IT' {
        $script:Profile = 'home'
        $homeCard = @(ConvertTo-DriverUpdateResults -Facts (New-DriverUpdateFacts -Updates @(New-OfferedUpdate)))[0]
        @(Get-ResultText $homeCard 'steps')[0] | Should Match 'Optional updates > Driver updates'
        $script:Profile = 'work'
        $workCard = @(ConvertTo-DriverUpdateResults -Facts (New-DriverUpdateFacts -Updates @(New-OfferedUpdate)))[0]
        @(Get-ResultText $workCard 'steps')[0] | Should Match 'ask IT'
        Get-ResultText $workCard 'next' | Should Match 'Nothing urgent'
        $homeCard.Severity | Should Be 'Info'
        $workCard.Severity | Should Be 'Info'
    }
    It 'Ukrainian: the label "Доступне оновлення драйвера" and the grey badge "Не перевірено"' {
        try {
            Set-Language -Code 'uk'
            $card = @(ConvertTo-DriverUpdateResults -Facts (New-DriverUpdateFacts -Updates @(New-OfferedUpdate -Model 'GPU')))[0]
            Get-ResultText $card 'title' | Should Be 'Доступне оновлення драйвера: GPU'
            Get-Text -Key 'severity.Unknown' | Should Be 'Не перевірено'
            Get-Text -Key 'severity.Info' | Should Be 'Інфо'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Driver updates: the health score is NOT lowered' {
    $base = @(Get-BaseResults)
    $before = Get-HealthScore -Results $base
    $cases = @(
        @{ Name = 'updates found'; Facts = (New-DriverUpdateFacts -Updates @(1..13 | ForEach-Object { New-OfferedUpdate -Model "Device $_" })) }
        @{ Name = 'none found'; Facts = (New-DriverUpdateFacts) }
        @{ Name = 'query failed (Not checked)'; Facts = (New-DriverUpdateFacts -Failure 'service disabled') }
    )
    foreach ($case in $cases) {
        It "$($case.Name): the score stays the same, and no card is Warning or Critical" {
            $cards = @(ConvertTo-DriverUpdateResults -Facts $case.Facts)
            @($cards | Where-Object { $_.Severity -in 'Warning', 'Critical' }).Count | Should Be 0
            Get-HealthScore -Results (@($base) + $cards) | Should Be $before
            Get-HealthScore -Results $cards | Should Be 100
        }
    }
    It 'Info is counted with OK on the counters (not a problem)' {
        Get-CounterSeverity -Severity 'Info' | Should Be 'OK'
    }
}

Describe 'Driver updates: the check and its config' {
    $check = @($script:CheckRegistry | Where-Object Id -eq 'driverupdates')[0]
    It 'is in the registry as a step of its own (never part of the scan), profile-aware, online search, timeout from thresholds.json' {
        $null -ne $check | Should Be $true
        @($check.Modes).Count | Should Be 0
        $check.OnDemand | Should Be $true
        @(Get-ScanChecks -Mode Full | Where-Object Id -eq 'driverupdates').Count | Should Be 0
        @(Get-ScanChecks -Mode Quick | Where-Object Id -eq 'driverupdates').Count | Should Be 0
        $check.ProfileAware | Should Be $true
        $check.TimeoutMs | Should Be ([int](Get-Threshold 'driverUpdates.searchTimeoutMs'))
        $check.Background.Command | Should Be 'Get-DriverUpdateFacts'
        (Get-BackgroundParameters -Background $check.Background).Online | Should Be $true
    }
    It 'its Evaluate gives the cards of the rules' {
        @(& $check.Evaluate (New-DriverUpdateFacts -Failure 'x'))[0].TextKey | Should Be 'drvUpdNotChecked'
    }
    It 'the limits come from thresholds.json "driverUpdates"' {
        $script:DriverUpdateLimits.MaxCards | Should Be ([int](Get-Threshold 'driverUpdates.maxCards'))
    }

    $json = Get-Content -LiteralPath $script:Paths.Thresholds -Raw -Encoding UTF8 | ConvertFrom-Json
    It 'driverUpdateTexts: every text in both languages, with description and source, the same as the built-in copy' {
        foreach ($name in $script:DriverUpdateTextKeys.Keys) {
            $entry = $json.driverUpdateTexts.$name
            if (-not $entry) { throw "missing in thresholds.json: driverUpdateTexts.$name" }
            if (-not $entry.description -or -not $entry.source) { throw "incomplete: driverUpdateTexts.$name" }
            foreach ($code in 'en', 'uk') {
                $builtIn = Import-LanguageFile -Code $code
                foreach ($key in $script:DriverUpdateTextKeys[$name]) { $entry.$code | Should BeExactly $builtIn[$key] }
            }
        }
    }

    $original = $script:Paths.Thresholds
    $temp = Join-Path $script:TestTemp 'thresholds-driverupdates.json'
    try {
        It 'a text changed in thresholds.json is what the card says (label, reason, Home / Work advice)' {
            $text = (Get-Content -LiteralPath $original -Raw -Encoding UTF8).Replace('"en": "Driver update available"', '"en": "New driver from Windows Update"').Replace(
                '"en": "On a work PC drivers are often managed by IT (WSUS / Intune): ask IT before installing it."', '"en": "Ask the service desk."')
            Set-Content -LiteralPath $temp -Value $text -Encoding UTF8
            $script:Paths.Thresholds = $temp
            Import-Thresholds
            Set-Language -Code 'en'
            $card = @(ConvertTo-DriverUpdateResults -Facts (New-DriverUpdateFacts -Updates @(New-OfferedUpdate -Model 'GPU')))[0]
            Get-ResultText $card 'title' | Should Be 'New driver from Windows Update: GPU'
            @(Get-ResultText $card 'steps')[0] | Should Be 'Ask the service desk.'
        }
        It 'a text that is not valid (a {placeholder}) or missing keeps the built-in one' {
            $text = (Get-Content -LiteralPath $original -Raw -Encoding UTF8).Replace('"en": "Driver update available"', '"en": "Update {name}"')
            Set-Content -LiteralPath $temp -Value $text -Encoding UTF8
            $script:Paths.Thresholds = $temp
            Import-Thresholds
            Set-Language -Code 'en'
            Get-Text -Key 'drvUpd.label' | Should Be 'Driver update available'
        }
    }
    finally {
        $script:Paths.Thresholds = $original
        Import-Thresholds
        Set-Language -Code 'en'
        Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue
    }
    It 'the vendor utility texts still come from the same mechanism' {
        Get-Text -Key 'result.hygVendorUtility.whyLine' | Should Be $json.vendorUtilities.texts.note.en
    }
}
