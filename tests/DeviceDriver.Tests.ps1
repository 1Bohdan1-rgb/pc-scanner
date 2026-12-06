. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\DriverUpdates.Collect.ps1')

# A driver for the device with an error (1.2, item 2): which offered driver update is for which device card, and the
# ONE driver preselected for a device. Pure functions only - no Windows Update, no device is read here.

function New-Offer { param([string]$Id, [string]$HardwareId, $Date = $null, [string]$Version = $null)
    [pscustomobject]@{ Id = $Id; Title = "Driver $Id"; HardwareId = $HardwareId; Date = $Date; Version = $Version } }
function New-ErrDevice { param([string]$CardId, [string[]]$HardwareIds = @(), [string[]]$CompatibleIds = @(), [int]$Code = 28, $Present = $true)
    [pscustomobject]@{ CardId = $CardId; HardwareIds = $HardwareIds; CompatibleIds = $CompatibleIds; Code = $Code; Present = $Present } }
function Get-Pairs { param([object[]]$Updates, [object[]]$Devices)
    @(Find-DeviceDriverOffers -Updates $Updates -Devices $Devices | ForEach-Object { '{0}>{1}:{2}' -f $_.UpdateId, $_.CardId, $_.Match }) -join ',' }
# An offer as Select-DeviceDriverOffer gets it: the update with its match for that device.
function New-Tied { param([string]$Id, [string]$Match = 'exact', $Date = $null, [string]$Version = $null)
    [pscustomobject]@{ Id = $Id; Match = $Match; Date = $Date; Version = $Version } }

# A fake IWindowsDriverUpdate and IUpdateSearcher, as the Windows Update Agent gives them (the collector tests, C).
function New-FakeWuaDriver { param([string]$Id, [string]$Title, [string]$HardwareId, $Date = (Get-Date '2025-03-10'))
    [pscustomobject]@{ Title = $Title; DriverModel = ($Title -split ' - ')[0]; DriverManufacturer = 'Contoso'; DriverProvider = 'Contoso'; DriverClass = 'System'
        DriverHardwareID = $HardwareId; DriverVerDate = $Date; Identity = [pscustomobject]@{ UpdateID = $Id } } }
function New-WuaSearcher { param([object[]]$Updates = @())
    $searcher = [pscustomobject]@{ Updates = @($Updates) }
    $searcher | Add-Member -MemberType ScriptMethod -Name Search -Value { param($Criteria) [pscustomobject]@{ ResultCode = 2; Updates = $this.Updates } }
    $searcher }

# A Realtek card reader with no driver (code 28): its Hardware IDs from the most to the least detailed, its Compatible IDs.
$script:Reader = @('PCI\VEN_10EC&DEV_525A&SUBSYS_08551028&REV_01', 'PCI\VEN_10EC&DEV_525A&SUBSYS_08551028', 'PCI\VEN_10EC&DEV_525A&CC_FF0000', 'PCI\VEN_10EC&DEV_525A')
$script:ReaderCompat = @('PCI\VEN_10EC&CC_FF0000', 'PCI\VEN_10EC', 'PCI\CC_FF0000', 'PCI\CC_FF')

Describe 'Device driver: which offered update is for which device with an error (A)' {
    It 'an exact match on one of the device''s Hardware IDs = exact' {
        Get-Pairs @(New-Offer 'u1' 'PCI\VEN_10EC&DEV_525A&SUBSYS_08551028') @(New-ErrDevice 'drv-aaa' $script:Reader $script:ReaderCompat) | Should Be 'u1>drv-aaa:exact'
        Get-Pairs @(New-Offer 'u1' 'PCI\VEN_10EC&DEV_525A') @(New-ErrDevice 'drv-aaa' $script:Reader $script:ReaderCompat) | Should Be 'u1>drv-aaa:exact'
    }
    It 'a match only on a Compatible ID = compatible (a generic driver, the weaker match)' {
        Get-Pairs @(New-Offer 'u1' 'PCI\CC_FF0000') @(New-ErrDevice 'drv-aaa' $script:Reader $script:ReaderCompat) | Should Be 'u1>drv-aaa:compatible'
    }
    It 'a Hardware ID wins over a Compatible ID that is the same text' {
        Get-Pairs @(New-Offer 'u1' 'PCI\VEN_10EC') @(New-ErrDevice 'drv-aaa' @('PCI\VEN_10EC') @('PCI\VEN_10EC')) | Should Be 'u1>drv-aaa:exact'
    }
    It 'case does not matter, surrounding spaces neither' {
        Get-Pairs @(New-Offer 'u1' ' pci\ven_10ec&dev_525a ') @(New-ErrDevice 'drv-aaa' $script:Reader) | Should Be 'u1>drv-aaa:exact'
    }
    It 'nothing matches: no pair (the ID of another device, or only a part of an ID)' {
        Get-Pairs @(New-Offer 'u1' 'PCI\VEN_8086&DEV_A370') @(New-ErrDevice 'drv-aaa' $script:Reader $script:ReaderCompat) | Should Be ''
        # exact comparison: a prefix of a Hardware ID is no match (Windows Update gives the ID it matched, in full)
        Get-Pairs @(New-Offer 'u1' 'PCI\VEN_10EC&DEV_52') @(New-ErrDevice 'drv-aaa' $script:Reader $script:ReaderCompat) | Should Be ''
    }
    It 'one offer for two devices: both cards' {
        $twin = @('USB\VID_0BDA&PID_8153&REV_3000', 'USB\VID_0BDA&PID_8153')
        Get-Pairs @(New-Offer 'u1' 'USB\VID_0BDA&PID_8153') @((New-ErrDevice 'drv-one' $twin), (New-ErrDevice 'drv-two' $twin)) | Should Be 'u1>drv-one:exact,u1>drv-two:exact'
    }
    It 'two offers for one device: both in its list, each with its own match' {
        $updates = @((New-Offer 'u1' 'PCI\VEN_10EC&DEV_525A&SUBSYS_08551028'), (New-Offer 'u2' 'PCI\VEN_10EC&CC_FF0000'))
        Get-Pairs $updates @(New-ErrDevice 'drv-aaa' $script:Reader $script:ReaderCompat) | Should Be 'u1>drv-aaa:exact,u2>drv-aaa:compatible'
    }
    It 'a device without IDs, an offer without a hardware ID or an Id: tied to nothing, no error' {
        Get-Pairs @(New-Offer 'u1' 'PCI\VEN_10EC&DEV_525A') @(New-ErrDevice 'drv-aaa') | Should Be ''
        Get-Pairs @((New-Offer 'u1' ''), (New-Offer '' 'PCI\VEN_10EC&DEV_525A')) @(New-ErrDevice 'drv-aaa' $script:Reader) | Should Be ''
        Get-Pairs @() @(New-ErrDevice 'drv-aaa' $script:Reader) | Should Be ''
        Get-Pairs @(New-Offer 'u1' 'PCI\VEN_10EC&DEV_525A') @() | Should Be ''
        Get-Pairs @(New-Offer 'u1' 'PCI\VEN_10EC&DEV_525A') @($null, (New-ErrDevice '' $script:Reader)) | Should Be ''
    }
    It 'a device that is not connected now (code 45, or not present) has no card: left out' {
        Get-Pairs @(New-Offer 'u1' 'PCI\VEN_10EC&DEV_525A') @(New-ErrDevice 'drv-aaa' $script:Reader -Code 45) | Should Be ''
        Get-Pairs @(New-Offer 'u1' 'PCI\VEN_10EC&DEV_525A') @(New-ErrDevice 'drv-aaa' $script:Reader -Present $false) | Should Be ''
        # Windows does not report Present ($null): the device counts, as its card does
        Get-Pairs @(New-Offer 'u1' 'PCI\VEN_10EC&DEV_525A') @(New-ErrDevice 'drv-aaa' $script:Reader -Present $null) | Should Be 'u1>drv-aaa:exact'
    }
    It 'only card ids and the match leave it - never a hardware ID of the device' {
        $pairs = @(Find-DeviceDriverOffers -Updates @(New-Offer 'u1' 'PCI\VEN_10EC&DEV_525A') -Devices @(New-ErrDevice 'drv-aaa' $script:Reader $script:ReaderCompat))
        (@($pairs[0].PSObject.Properties.Name | Sort-Object) -join ',') | Should Be 'CardId,Match,UpdateId'
        ($pairs | ConvertTo-Json -Compress) | Should Not Match 'VEN_10EC|CC_FF'
    }
}

Describe 'Device driver: the ONE driver preselected for a device (B)' {
    $d = { param([string]$Text) [datetime]::ParseExact($Text, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }
    It 'one offer: preselected' {
        $r = Select-DeviceDriverOffer -Offers @(New-Tied 'u1' -Date (& $d '2024-01-10') -Version '1.0.0.1')
        $r.Selected | Should Be 'u1'
        @($r.Offers).Count | Should Be 1
    }
    It 'one offer with no date and no version: still preselected (nothing to compare it with)' {
        (Select-DeviceDriverOffer -Offers @(New-Tied 'u1')).Selected | Should Be 'u1'
    }
    It 'several exact offers: the newest by the driver''s date, listed first' {
        $r = Select-DeviceDriverOffer -Offers @(
            (New-Tied 'old' -Date (& $d '2022-03-01') -Version '9.0.0.0'),
            (New-Tied 'new' -Date (& $d '2024-06-01') -Version '1.0.0.0'),
            (New-Tied 'mid' -Date (& $d '2023-01-01') -Version '5.0.0.0'))
        $r.Selected | Should Be 'new'
        (@($r.Offers | ForEach-Object Id) -join ',') | Should Be 'new,mid,old'
    }
    It 'the same date: the version decides, as a version (10.0.10 is newer than 10.0.2)' {
        $r = Select-DeviceDriverOffer -Offers @(
            (New-Tied 'a' -Date (& $d '2024-06-01') -Version '10.0.2.0'),
            (New-Tied 'b' -Date (& $d '2024-06-01') -Version '10.0.10.0'))
        $r.Selected | Should Be 'b'
    }
    It 'no dates: the version decides' {
        (Select-DeviceDriverOffer -Offers @((New-Tied 'a' -Version '2.1'), (New-Tied 'b' -Version '2.10'))).Selected | Should Be 'b'
    }
    It 'an older exact driver wins over a newer generic one: a generic driver is preselected only without an exact one' {
        $r = Select-DeviceDriverOffer -Offers @(
            (New-Tied 'generic' 'compatible' -Date (& $d '2025-01-01') -Version '9.9.9.9'),
            (New-Tied 'own' 'exact' -Date (& $d '2021-01-01') -Version '1.0.0.0'))
        $r.Selected | Should Be 'own'
        (@($r.Offers | ForEach-Object Id) -join ',') | Should Be 'own,generic'      # the generic one stays as an alternative
    }
    It 'only generic offers: the newest of them, its match kept for the "generic driver" note' {
        $r = Select-DeviceDriverOffer -Offers @(
            (New-Tied 'g1' 'compatible' -Date (& $d '2023-01-01')),
            (New-Tied 'g2' 'compatible' -Date (& $d '2024-01-01')))
        $r.Selected | Should Be 'g2'
        @($r.Offers)[0].Match | Should Be 'compatible'
    }
    It 'cannot tell which is newest (no dates and no comparable versions): nothing preselected, all listed' {
        $r = Select-DeviceDriverOffer -Offers @((New-Tied 'a'), (New-Tied 'b' -Version 'beta'))
        $r.Selected | Should Be $null
        @($r.Offers).Count | Should Be 2
        # the same date and the same version: two offers that cannot be told apart either
        $same = Select-DeviceDriverOffer -Offers @((New-Tied 'a' -Date (& $d '2024-01-01') -Version '1.0'), (New-Tied 'b' -Date (& $d '2024-01-01') -Version '1.0'))
        $same.Selected | Should Be $null
    }
    It 'a newest that is only partly known is not guessed: one date known, the other offer only a version' {
        # a: date only; b: version only -> neither can be told newer than the other
        (Select-DeviceDriverOffer -Offers @((New-Tied 'a' -Date (& $d '2024-01-01')), (New-Tied 'b' -Version '3.0'))).Selected | Should Be $null
    }
    It 'nothing offered: nothing preselected, an empty list' {
        $r = Select-DeviceDriverOffer -Offers @()
        $r.Selected | Should Be $null
        @($r.Offers).Count | Should Be 0
    }
    It 'the age comparison itself: date first, then version, else 0' {
        Compare-DriverOfferAge -A (New-Tied 'a' -Date (& $d '2024-02-01')) -B (New-Tied 'b' -Date (& $d '2024-01-01')) | Should Be 1
        Compare-DriverOfferAge -A (New-Tied 'a' -Date (& $d '2024-01-01') -Version '1.0') -B (New-Tied 'b' -Date (& $d '2024-01-01') -Version '1.1') | Should Be -1
        Compare-DriverOfferAge -A (New-Tied 'a') -B (New-Tied 'b') | Should Be 0
    }
}

Describe 'Device driver: the collector ties each offer to its device with an error (C, mocked)' {
    # Windows Update and the PC are fakes: a card reader with no driver (code 28) and a webcam whose driver fails (43)
    $readerId = 'PCI\VEN_10EC&DEV_525A&SUBSYS_08551028&REV_01\4&2B8260C2&0&00E5'
    $camId = 'USB\VID_0C45&PID_6713&MI_00\6&1F2C3A4B&0&0000'
    $pnp = @(
        [pscustomobject]@{ DeviceID = $readerId; HardwareID = $script:Reader; CompatibleID = $script:ReaderCompat; ConfigManagerErrorCode = 28; Present = $true }
        [pscustomobject]@{ DeviceID = $camId; HardwareID = @('USB\VID_0C45&PID_6713&REV_5605&MI_00', 'USB\VID_0C45&PID_6713&MI_00'); CompatibleID = @('USB\Class_0E&SubClass_01&Prot_00', 'USB\Class_0E'); ConfigManagerErrorCode = 43; Present = $true }
    )
    $offers = @(
        (New-FakeWuaDriver -Id 'u-reader' -Title 'Realtek - Extension - 10.0.22000.21355' -HardwareId 'PCI\VEN_10EC&DEV_525A&SUBSYS_08551028')
        (New-FakeWuaDriver -Id 'u-uvc' -Title 'Microsoft - Camera - 10.0.26100.1' -HardwareId 'USB\Class_0E')
        (New-FakeWuaDriver -Id 'u-gpu' -Title 'NVIDIA - Display - 31.0.15.3623' -HardwareId 'PCI\VEN_10DE&DEV_1F91')
    )
    Mock New-DriverUpdateSearcher { New-WuaSearcher -Updates $offers }
    Mock Get-InstalledDriverList { @() }
    Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_PnPEntity' } { $pnp }

    It 'each offer gets the device cards it is for, with the kind of match; the others none' {
        $facts = Get-DriverUpdateFacts
        $facts.DevicesError | Should Be $null
        $byId = @{}; foreach ($u in $facts.Updates) { $byId[$u.Id] = $u }
        (@($byId['u-reader'].ForDevices | ForEach-Object { '{0}:{1}' -f $_.CardId, $_.Match }) -join ',') | Should Be ('{0}:exact' -f (Get-DeviceCardId -DeviceId $readerId))
        (@($byId['u-uvc'].ForDevices | ForEach-Object { '{0}:{1}' -f $_.CardId, $_.Match }) -join ',') | Should Be ('{0}:compatible' -f (Get-DeviceCardId -DeviceId $camId))
        @($byId['u-gpu'].ForDevices).Count | Should Be 0
    }
    It 'the card id is the Drivers check''s own (the same hash as Get-DeviceCardId), never the Device ID' {
        Get-DriverDeviceCardKey -DeviceId $readerId | Should Be (Get-DeviceCardId -DeviceId $readerId)
        Get-DriverDeviceCardKey -DeviceId $camId | Should Be (Get-DeviceCardId -DeviceId $camId)
        Get-DriverDeviceCardKey -DeviceId '' | Should Be $null
    }
    It 'the device list keeps only card id, IDs, code and presence - the Device ID itself is dropped' {
        $devices = @(Get-ErrorDeviceIds)
        $devices.Count | Should Be 2
        (@($devices[0].PSObject.Properties.Name | Sort-Object) -join ',') | Should Be 'CardId,Code,CompatibleIds,HardwareIds,Present'
        ($devices | ConvertTo-Json -Compress) | Should Not Match '4&2B8260C2|6&1F2C3A4B'
    }
    It 'privacy: the facts hold no Hardware / Compatible ID of a device and no Device ID - only what an offer itself names' {
        $json = Get-DriverUpdateFacts | ConvertTo-Json -Depth 6 -Compress
        # the instance parts of the Device IDs (a USB device's serial number would be there)
        $json | Should Not Match '4&2B8260C2|6&1F2C3A4B'
        # IDs of the devices that no offer names: other levels of detail, their Compatible IDs
        foreach ($id in @('PCI\VEN_10EC&DEV_525A&SUBSYS_08551028&REV_01', 'PCI\VEN_10EC&DEV_525A&CC_FF0000', 'PCI\VEN_10EC&CC_FF0000', 'PCI\CC_FF',
                'USB\VID_0C45&PID_6713&REV_5605&MI_00', 'USB\VID_0C45&PID_6713&MI_00', 'USB\Class_0E&SubClass_01&Prot_00')) {
            $json.Contains(($id | ConvertTo-Json).Trim('"')) | Should Be $false
        }
    }
    It 'the devices are read only when something is offered' {
        Mock New-DriverUpdateSearcher { New-WuaSearcher -Updates @() }
        Mock Get-ErrorDeviceIds { throw 'must not be called' }
        $facts = Get-DriverUpdateFacts
        $facts.DevicesError | Should Be $null
        Assert-MockCalled Get-ErrorDeviceIds -Times 0 -Scope It
    }
    It 'the devices cannot be read: the offers stay, tied to nothing, and the facts say why' {
        Mock New-DriverUpdateSearcher { New-WuaSearcher -Updates $offers }      # a mock of an earlier It stays in this Describe
        Mock Get-ErrorDeviceIds { throw 'Access denied' }
        $facts = Get-DriverUpdateFacts
        $facts.Error | Should Be $null
        @($facts.Updates).Count | Should Be 3
        @($facts.Updates | Where-Object { @($_.ForDevices).Count }).Count | Should Be 0
        $facts.DevicesError | Should Match 'Access denied'
    }
}

Describe 'Device driver: what the device card says, and "Find a driver for this device" (D)' {
    $readerDeviceId = 'PCI\VEN_10EC&DEV_525A&SUBSYS_08551028&REV_01\4&2B8260C2&0&00E5'
    $card = { @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = @(
                        [pscustomobject]@{ Name = 'Realtek PCIE CardReader'; Class = 'MTD'; Code = 28; DeviceId = $readerDeviceId; Present = $true }) }))[0] }
    $cardId = Get-DeviceCardId -DeviceId $readerDeviceId
    $d = { param([string]$Text) [datetime]::ParseExact($Text, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }
    # the step's facts: offers, each tied (or not) to the reader's card
    $stepFacts = {
        param([object[]]$Offers = @(), [string]$Failure, [string]$DevicesError)
        [pscustomobject]@{ Online = $true; Error = $(if ($Failure) { $Failure } else { $null }); ResultCode = 2; InstalledError = $null
            DevicesError = $(if ($DevicesError) { $DevicesError } else { $null }); Updates = @($Offers) }
    }
    $offer = {
        param([string]$Id, [string]$Match, $Date, [string]$Version, [string]$Model = 'Realtek Card Reader')
        [pscustomobject]@{ Id = $Id; Title = "Realtek - Extension - $Version"; Model = $Model; Manufacturer = 'Realtek'; Provider = 'Realtek'; Class = 'Extension'
            HardwareId = 'PCI\VEN_10EC&DEV_525A'; Version = $Version; Date = $Date; Current = $null
            ForDevices = @($(if ($Match) { [pscustomobject]@{ CardId = $cardId; Match = $Match } })) }
    }
    $view = { param($State, $Facts, [bool]$Shown = $true) Get-DeviceDriverOfferView -CardId $cardId -State $State -Facts $Facts -Shown $Shown }
    $setScreen = {
        param([string]$State = 'idle', $Facts = $null, [string]$Source = 'Local', [bool]$Demo = $false)
        $script:DemoMode = $Demo; $script:IsScanning = $false; $script:FixInProgress = $false
        $script:DriverStep = @{ State = $State }
        $script:CheckFacts = @{}; if ($Facts) { $script:CheckFacts['driverupdates'] = $Facts }
        $script:LastScan = [pscustomobject]@{ Context = [pscustomobject]@{ Source = $Source }; Results = @(& $card); Profile = 'work'; Mode = 'Full'; Started = (Get-Date); Finished = (Get-Date) }
    }
    $saved = @{ Last = $script:LastScan; Step = $script:DriverStep; Facts = $script:CheckFacts; Demo = $script:DemoMode }
    try {
        It 'the states, each its own line' {
            (& $view 'idle' $null).Key | Should Be 'drv.offer.notRun'
            (& $view 'running' $null).Key | Should Be 'drv.offer.running'
            (& $view 'done' (& $stepFacts -Failure '0x8024402C: offline')).Key | Should Be 'drv.offer.unknown'
            (& $view 'done' $null).Key | Should Be 'drv.offer.unknown'
            (& $view 'done' (& $stepFacts -Offers @(& $offer 'u1' 'exact' $null '1.0') -DevicesError 'Access denied')).Key | Should Be 'drv.offer.devicesUnknown'
            (& $view 'done' (& $stepFacts -Offers @(& $offer 'u-other' $null $null '1.0'))).Key | Should Be 'drv.offer.none'
            (& $view 'done' (& $stepFacts)).Key | Should Be 'drv.offer.none'
        }
        It 'one offer: found, with its name and version; a generic one says so' {
            $found = & $view 'done' (& $stepFacts -Offers @(& $offer 'u1' 'exact' (& $d '2024-05-02') '10.0.22000.21355'))
            $found.Key | Should Be 'drv.offer.found'
            $found.Arguments.name | Should Be 'Realtek Card Reader'
            $found.Arguments.generic | Should Be ''
            Get-Text -Key $found.Key -Arguments $found.Arguments | Should Be 'Windows Update offers a driver for it: Realtek Card Reader, 10.0.22000.21355 (2024-05-02).'
            $generic = & $view 'done' (& $stepFacts -Offers @(& $offer 'u1' 'compatible' $null '10.0.1' 'Generic SD Host'))
            Get-Text -Key $generic.Key -Arguments $generic.Arguments | Should Be 'Windows Update offers a driver for it: Generic SD Host, 10.0.1 (a generic driver).'
        }
        It 'several offers: the preselected newest is named; which is newest not known = choose when installing' {
            $many = & $view 'done' (& $stepFacts -Offers @((& $offer 'old' 'exact' (& $d '2022-01-01') '1.0' 'Reader old'), (& $offer 'new' 'exact' (& $d '2024-01-01') '2.0' 'Reader new')))
            $many.Key | Should Be 'drv.offer.foundMany'
            Get-Text -Key $many.Key -Arguments $many.Arguments | Should Be 'Windows Update offers 2 drivers for it; the newest: Reader new, 2.0 (2024-01-01).'
            $choose = & $view 'done' (& $stepFacts -Offers @((& $offer 'a' 'exact' $null $null 'A'), (& $offer 'b' 'exact' $null $null 'B')))
            $choose.Key | Should Be 'drv.offer.foundChoose'
            $choose.Arguments.count | Should Be 2
        }
        It 'nothing is said where there is nothing to press: another PC''s scan, the demo, no card id' {
            & $view 'idle' $null $false | Should Be $null
            Get-DeviceDriverOfferView -CardId '' -State 'idle' -Shown $true | Should Be $null
            & $setScreen -Source 'Remote'
            Get-DeviceDriverOfferText -CardId $cardId | Should Be ''
            & $setScreen -Demo $true
            Get-DeviceDriverOfferText -CardId $cardId | Should Be ''
        }
        It 'the real device card: its details end with the line, which follows the step, in both languages, no raw placeholder' {
            foreach ($code in 'en', 'uk') {
                Set-Language -Code $code
                try {
                    foreach ($case in @(
                            @{ State = 'idle'; Facts = $null },
                            @{ State = 'running'; Facts = $null },
                            @{ State = 'done'; Facts = (& $stepFacts -Offers @(& $offer 'u1' 'compatible' (& $d '2024-05-02') '10.0.1')) },
                            @{ State = 'done'; Facts = (& $stepFacts -Offers @((& $offer 'a' 'exact' (& $d '2022-01-01') '1.0'), (& $offer 'b' 'exact' (& $d '2024-01-01') '2.0'))) },
                            @{ State = 'done'; Facts = (& $stepFacts -Offers @((& $offer 'a' 'exact' $null $null), (& $offer 'b' 'exact' $null $null))) },
                            @{ State = 'done'; Facts = (& $stepFacts) },
                            @{ State = 'done'; Facts = (& $stepFacts -Failure 'offline') },
                            @{ State = 'done'; Facts = (& $stepFacts -Offers @(& $offer 'u1' 'exact' $null '1.0') -DevicesError 'x') })) {
                        & $setScreen -State $case.State -Facts $case.Facts
                        $details = Get-ResultText -Result $script:LastScan.Results[0] -Field 'details'
                        $details | Should Not Match '\{driverOffer\}|\{tool:|drv\.offer|\{\w+\}'
                        $line = Get-DeviceDriverOfferText -CardId $cardId
                        $line | Should Not Be ''
                        $details.EndsWith($line) | Should Be $true
                    }
                    # the generic note and the button's name, in this language
                    & $setScreen -State 'done' -Facts (& $stepFacts -Offers @(& $offer 'u1' 'compatible' $null '10.0.1'))
                    Get-DeviceDriverOfferText -CardId $cardId | Should Match $(if ($code -eq 'uk') { 'загальний драйвер' } else { 'a generic driver' })
                    & $setScreen
                    Get-DeviceDriverOfferText -CardId $cardId | Should Match ([regex]::Escape((Get-Text -Key 'fixes.findDeviceDriver.title')))
                }
                finally { Set-Language -Code 'en' }
            }
        }
        It 'a card of another PC: no line, and its details have no placeholder left; the "next" line stays without values' {
            & $setScreen -Source 'Remote'
            Get-ResultText -Result $script:LastScan.Results[0] -Field 'details' | Should Not Match '\{driverOffer\}'
            Get-ResultText -Result $script:LastScan.Results[0] -Field 'next' | Should Not Match 'Windows Update'
        }
        It '"Find a driver for this device" is on the card while the step has not run, also on a card counted lower (Info)' {
            & $setScreen
            @(Get-OfferedFixes -Result $script:LastScan.Results[0] | ForEach-Object Id) -contains 'findDeviceDriver' | Should Be $true
            $lower = New-ScanResult -Id $cardId -CheckId 'drivers' -Severity Info -TextKey 'drvProblemMore' -TextArgs @{} -Source Live
            @(Get-OfferedFixes -Result $lower | ForEach-Object Id) -contains 'findDeviceDriver' | Should Be $true
        }
        It 'not while it runs, not once it ran, not on another PC''s card, not in the demo' {
            foreach ($state in 'running', 'done') {
                & $setScreen -State $state -Facts (& $stepFacts)
                @(Get-OfferedFixes -Result $script:LastScan.Results[0] | ForEach-Object Id) -contains 'findDeviceDriver' | Should Be $false
            }
            & $setScreen -Source 'Remote'
            @(Get-OfferedFixes -Result $script:LastScan.Results[0] | ForEach-Object Id) -contains 'findDeviceDriver' | Should Be $false
            & $setScreen -Demo $true
            @(Get-OfferedFixes -Result $script:LastScan.Results[0] | ForEach-Object Id) -contains 'findDeviceDriver' | Should Be $false
        }
        It 'starting the step redraws the cards (they say "being asked" and lose the button); a new scan puts it back to "not asked"' {
            & $setScreen
            Mock Start-BackgroundJob { [pscustomobject]@{ Name = 'driverupdates'; Dedicated = $true; Handle = [pscustomobject]@{ IsCompleted = $false }; State = @{ Started = (Get-Date) } } }
            Mock Show-ScanResults { }
            Mock Update-DriversSection { }
            Start-DriverStep
            $script:DriverStep.State | Should Be 'running'
            Assert-MockCalled Show-ScanResults -Times 1 -Exactly -Scope It
            Get-DeviceDriverOfferText -CardId $cardId | Should Be (Get-Text -Key 'drv.offer.running')
            Mock Stop-BackgroundJob { }
            Reset-DriverStep
            Get-DeviceDriverOfferText -CardId $cardId | Should Match ([regex]::Escape((Get-Text -Key 'fixes.findDeviceDriver.title')))
        }
        # below: Start-DriverStep is a fake (a mock made in an It stays for the whole Describe in Pester 3)
        It 'pressing it starts the Drivers step at once: no confirmation, no restore point, nothing changed (also in "view only")' {
            & $setScreen
            Mock Start-DriverStep { }
            Mock Show-ConfirmDialog { throw 'no confirmation for a tool that only reads' }
            Mock Start-RestorePoint { throw 'no restore point' }
            $savedView = $script:ViewOnlyMode
            try {
                $script:ViewOnlyMode = $true
                Invoke-Fix -FixId 'findDeviceDriver' -ResultId $cardId
                Assert-MockCalled Start-DriverStep -Times 1 -Exactly -Scope It
            }
            finally { $script:ViewOnlyMode = $savedView }
        }
        It 'pressed when it may not start (a scan running, another PC): nothing happens' {
            Mock Start-DriverStep { }
            & $setScreen; $script:IsScanning = $true
            Invoke-Fix -FixId 'findDeviceDriver' -ResultId $cardId
            & $setScreen -Source 'Remote'
            Invoke-Fix -FixId 'findDeviceDriver' -ResultId $cardId
            Assert-MockCalled Start-DriverStep -Times 0 -Scope It
        }
        It 'facts left from an earlier run say nothing: only a finished run of THIS scan counts' {
            & $setScreen -State 'idle' -Facts (& $stepFacts -Offers @(& $offer 'u1' 'exact' $null '1.0'))
            Get-DeviceDriverOfferText -CardId $cardId | Should Not Match 'offers a driver'
        }
    }
    finally {
        $script:LastScan = $saved.Last; $script:DriverStep = $saved.Step; $script:CheckFacts = $saved.Facts; $script:DemoMode = $saved.Demo; $script:IsScanning = $false
    }
}

Describe 'Device driver: what may be installed on a device with an error, and the ONE step (E1)' {
    $cardId = 'drv-0123456789'
    $d = { param([string]$Text) [datetime]::ParseExact($Text, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }
    $facts = {
        param([object[]]$Offers = @(), [string]$Failure, [string]$DevicesError)
        [pscustomobject]@{ Online = $true; Error = $(if ($Failure) { $Failure } else { $null }); ResultCode = 2; InstalledError = $null
            DevicesError = $(if ($DevicesError) { $DevicesError } else { $null }); Updates = @($Offers) }
    }
    $offer = {
        param([string]$Id, [string]$Match = 'exact', $Date = $null, [string]$Version = '1.0', [string]$Class = 'Extension', [string]$Card = $cardId)
        [pscustomobject]@{ Id = $Id; Title = "Driver $Id"; Model = "Model $Id"; Manufacturer = 'Contoso'; Provider = 'Contoso'; Class = $Class
            HardwareId = 'PCI\VEN_10EC&DEV_525A'; Version = $Version; Date = $Date; Current = $null
            ForDevices = @($(if ($Match) { [pscustomobject]@{ CardId = $Card; Match = $Match } })) }
    }
    $install = { param($Facts, [int]$Code = 28, [bool]$IsDisplay = $false) Get-DeviceDriverInstallOffers -CardId $cardId -Code $Code -IsDisplay $IsDisplay -Facts $Facts }
    $ids = { param($Install) @($Install.Offers | ForEach-Object { $_.Id }) -join ',' }

    It 'one offer on one of the device''s own Hardware IDs: it may be installed, preselected' {
        $r = & $install (& $facts -Offers @(& $offer 'u1'))
        $r.Selected | Should Be 'u1'
        & $ids $r | Should Be 'u1'
        $r.IsDisplay | Should Be $false
    }
    It 'a generic driver (a Compatible ID match) is never installed from here - also next to an exact one' {
        & $install (& $facts -Offers @(& $offer 'g1' 'compatible')) | Should Be $null
        $r = & $install (& $facts -Offers @((& $offer 'g1' 'compatible' (& $d '2025-01-01') '9.0'), (& $offer 'u1' 'exact' (& $d '2020-01-01') '1.0')))
        & $ids $r | Should Be 'u1'
        $r.Selected | Should Be 'u1'
    }
    It 'several exact offers: all of them, newest first, only the newest preselected; newest not known = none preselected' {
        $r = & $install (& $facts -Offers @((& $offer 'old' 'exact' (& $d '2022-01-01') '1.0'), (& $offer 'new' 'exact' (& $d '2024-01-01') '2.0'), (& $offer 'mid' 'exact' (& $d '2023-01-01') '1.5')))
        & $ids $r | Should Be 'new,mid,old'
        $r.Selected | Should Be 'new'
        $tie = & $install (& $facts -Offers @((& $offer 'a' 'exact' $null $null), (& $offer 'b' 'exact' $null $null)))
        $tie.Selected | Should Be $null
        @($tie.Offers).Count | Should Be 2
    }
    It 'an offer for another device, or none: nothing to install' {
        & $install (& $facts -Offers @(& $offer 'u1' 'exact' -Card 'drv-ffffffffff')) | Should Be $null
        & $install (& $facts -Offers @(& $offer 'u1' $null)) | Should Be $null
        & $install (& $facts) | Should Be $null
    }
    It 'no finished step, Windows Update not asked, devices not read: nothing to install' {
        & $install $null | Should Be $null
        & $install (& $facts -Offers @(& $offer 'u1') -Failure '0x8024402C') | Should Be $null
        & $install (& $facts -Offers @(& $offer 'u1') -DevicesError 'Access denied') | Should Be $null
        Get-DeviceDriverInstallOffers -CardId '' -Code 28 -Facts (& $facts -Offers @(& $offer 'u1')) | Should Be $null
    }
    It 'a device that works (no error), is disabled (22) or is not connected (45): never touched' {
        foreach ($code in 0, 22, 45) { & $install (& $facts -Offers @(& $offer 'u1')) -Code $code | Should Be $null }
        foreach ($code in 1, 10, 18, 28, 31, 39, 43) { (& $install (& $facts -Offers @(& $offer 'u1')) -Code $code).Selected | Should Be 'u1' }
    }
    It 'a display adapter: only when it really fails (43, 28), never on another error' {
        foreach ($code in 43, 28) {
            $r = & $install (& $facts -Offers @(& $offer 'u1')) -Code $code -IsDisplay $true
            $r.Selected | Should Be 'u1'
            $r.IsDisplay | Should Be $true
        }
        foreach ($code in 1, 10, 12, 18, 31, 39, 52) { & $install (& $facts -Offers @(& $offer 'u1')) -Code $code -IsDisplay $true | Should Be $null }
    }
    It 'a driver of the Display class makes it a display adapter, whatever the card says (also when only a generic one is)' {
        & $install (& $facts -Offers @(& $offer 'u1' 'exact' -Class 'Display')) -Code 10 | Should Be $null
        (& $install (& $facts -Offers @(& $offer 'u1' 'exact' -Class 'Display')) -Code 43).IsDisplay | Should Be $true
        & $install (& $facts -Offers @((& $offer 'u1'), (& $offer 'g1' 'compatible' -Class 'Display'))) -Code 31 | Should Be $null
    }
    It 'a display adapter with only a generic driver: never' {
        & $install (& $facts -Offers @(& $offer 'g1' 'compatible' -Class 'Display')) -Code 43 -IsDisplay $true | Should Be $null
    }
    It 'the card it is pressed on: id, code and display adapter from the real device card; other cards none' {
        $card = { param([string]$Class, [int]$Code)
            @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = @([pscustomobject]@{ Name = 'Device'; Class = $Class; Code = $Code; DeviceId = "PCI\VEN_1234&DEV_$Class\1"; Present = $true }) }))[0] }
        $gpu = & $card 'Display' 43
        $target = Get-DeviceDriverCardTarget -Result $gpu
        $target.CardId | Should Be $gpu.Id
        $target.Code | Should Be 43
        $target.IsDisplay | Should Be $true
        $net = Get-DeviceDriverCardTarget -Result (& $card 'Net' 10)
        $net.IsDisplay | Should Be $false
        $net.Code | Should Be 10
        (Get-DeviceDriverCardTarget -Result (& $card '' 28)).IsDisplay | Should Be $false
        Get-DeviceDriverCardTarget -Result (New-ScanResult -Id 'drv-all' -CheckId 'drivers' -Severity OK -TextKey 'drvAllOK' -TextArgs @{}) | Should Be $null
        Get-DeviceDriverCardTarget -Result (New-ScanResult -Id 'drvupd-1' -CheckId 'driverupdates' -Severity Info -TextKey 'drvProblem' -TextArgs @{ code = 28 }) | Should Be $null
        Get-DeviceDriverCardTarget -Result $null | Should Be $null
    }
    It 'the step: exactly one chosen offer of this device = one step, with only the update id and the card id' {
        $r = & $install (& $facts -Offers @((& $offer '11111111-2222-3333-4444-555555555555' 'exact' (& $d '2024-01-01')), (& $offer 'u2' 'exact' (& $d '2023-01-01'))))
        $steps = @(Get-DeviceDriverSteps -Chosen @('11111111-2222-3333-4444-555555555555') -CardId $cardId -Install $r -StepTimeoutMs 600000)
        $steps.Count | Should Be 1
        $steps[0].Action | Should Be 'Install-DeviceDriver'
        $steps[0].Item | Should Be '11111111-2222-3333-4444-555555555555'
        $steps[0].TimeoutMs | Should Be 600000
        @($steps[0].Arguments.Keys | Sort-Object) -join ',' | Should Be 'CardId,UpdateId'
        $steps[0].Arguments.UpdateId | Should Be '11111111-2222-3333-4444-555555555555'
        $steps[0].Arguments.CardId | Should Be $cardId
        # the same one twice is still one
        @(Get-DeviceDriverSteps -Chosen @('u2', 'u2') -CardId $cardId -Install $r).Count | Should Be 1
    }
    It 'the step: two chosen, none, one not offered for this device, a generic one, no card: no step at all' {
        $r = & $install (& $facts -Offers @((& $offer 'u1' 'exact' (& $d '2024-01-01')), (& $offer 'u2' 'exact' (& $d '2023-01-01')), (& $offer 'g1' 'compatible')))
        @(Get-DeviceDriverSteps -Chosen @('u1', 'u2') -CardId $cardId -Install $r).Count | Should Be 0
        @(Get-DeviceDriverSteps -Chosen @() -CardId $cardId -Install $r).Count | Should Be 0
        @(Get-DeviceDriverSteps -Chosen @('', $null) -CardId $cardId -Install $r).Count | Should Be 0
        @(Get-DeviceDriverSteps -Chosen @('other') -CardId $cardId -Install $r).Count | Should Be 0
        @(Get-DeviceDriverSteps -Chosen @('g1') -CardId $cardId -Install $r).Count | Should Be 0
        @(Get-DeviceDriverSteps -Chosen @('u1') -CardId '' -Install $r).Count | Should Be 0
        @(Get-DeviceDriverSteps -Chosen @('u1') -CardId $cardId -Install $null).Count | Should Be 0
    }
}

Describe 'Device driver (E3): "Install this driver" - the button, the dialog, the report' {
    $readerId = 'PCI\VEN_10EC&DEV_525A&SUBSYS_08551028&REV_01\4&2B8260C2&0&00E5'
    $gpuId = 'PCI\VEN_10DE&DEV_2504&SUBSYS_88F81043&REV_A1\4&1A2B3C4D&0&0008'
    $readerCard = Get-DeviceCardId -DeviceId $readerId
    $gpuCard = Get-DeviceCardId -DeviceId $gpuId
    $d = { param([string]$Text) [datetime]::ParseExact($Text, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }
    # the device cards of a scan: the reader (code 28) and / or a graphics card (its own code)
    $cards = {
        param([int]$GpuCode = 43, [int]$ReaderCode = 28)
        @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = @(
                        [pscustomobject]@{ Name = 'Realtek PCIE CardReader'; Class = 'MTD'; Code = $ReaderCode; DeviceId = $readerId; Present = $true },
                        [pscustomobject]@{ Name = 'NVIDIA GeForce RTX 3060'; Class = 'Display'; Code = $GpuCode; DeviceId = $gpuId; Present = $true }) }))
    }
    $offer = {
        param([string]$Id, [string]$Card, [string]$Match = 'exact', $Date = $null, [string]$Version = '1.0', [string]$Model = 'Realtek Card Reader', [string]$Class = 'Extension')
        [pscustomobject]@{ Id = $Id; Title = "$Model - $Version"; Model = $Model; Manufacturer = 'Contoso'; Provider = 'Contoso'; Class = $Class
            HardwareId = 'PCI\VEN_10EC&DEV_525A'; Version = $Version; Date = $Date; Current = $null
            ForDevices = @([pscustomobject]@{ CardId = $Card; Match = $Match }) }
    }
    $facts = { param([object[]]$Offers = @()) [pscustomobject]@{ Online = $true; Error = $null; ResultCode = 2; InstalledError = $null; DevicesError = $null; Updates = @($Offers) } }
    $setScreen = {
        param([string]$State = 'done', [object[]]$Offers = @(), [int]$GpuCode = 43, [string]$Source = 'Local', [bool]$Demo = $false)
        $script:DemoMode = $Demo; $script:IsScanning = $false; $script:FixInProgress = $false
        $script:DriverStep = @{ State = $State }
        $script:CheckFacts = @{ driverupdates = (& $facts $Offers) }
        $script:LastScan = [pscustomobject]@{ Context = [pscustomobject]@{ Source = $Source }; Results = @(& $cards -GpuCode $GpuCode); Profile = 'work'; Mode = 'Full'; Started = (Get-Date); Finished = (Get-Date) }
    }
    $card = { param([string]$Id) @($script:LastScan.Results | Where-Object { $_.Id -eq $Id })[0] }
    $offered = { param([string]$Id) @(Get-OfferedFixes -Result (& $card $Id) | ForEach-Object Id) -contains 'installDeviceDriver' }
    $saved = @{ Last = $script:LastScan; Step = $script:DriverStep; Facts = $script:CheckFacts; Demo = $script:DemoMode; Handled = $script:RestorePointHandled; Status = $script:RestorePointStatus; Banner = $script:FixBannerState }
    try {
        It 'the fix: pro, Administrator, restore point required, medium risk, the device cards, the driver updates read again' {
            $fix = $script:FixRegistry['installDeviceDriver']
            $fix.Tier | Should Be 'pro'
            $fix.Kind | Should Be 'Fix'
            $fix.NeedsAdmin | Should Be $true
            $fix.RequiresRestorePoint | Should Be $true
            $fix.Risk | Should Be 'medium'
            $fix.NeedsReboot | Should Be $false
            $fix.CheckId | Should Be 'drivers'
            @($fix.OfferedFor) -join ',' | Should Be 'drvProblem,drvProblemMore'
            @($fix.AlsoRecheck) -join ',' | Should Be 'driverupdates'
            $fix.DynamicChoice | Should Not Be $null
        }
        It 'never in "Fix all safe issues" or "Fix selected", never in the Quick tools strip' {
            $fix = $script:FixRegistry['installDeviceDriver']
            $script:BatchNeverFixes -contains 'installDeviceDriver' | Should Be $true
            Test-FixBatchSafe -Fix $fix | Should Be $false
            & $setScreen -Offers @(& $offer 'u1' $readerCard)
            @((Get-FixPlan -Results $script:LastScan.Results).Safe | ForEach-Object { $_.Fix.Id }) -contains 'installDeviceDriver' | Should Be $false
            $script:QuickToolsTiers -contains 'pro' | Should Be $false
        }
        It 'on the card of a device with an error and a driver made for it, also on a card counted lower (Info)' {
            & $setScreen -Offers @(& $offer 'u1' $readerCard)
            & $offered $readerCard | Should Be $true
            $lower = New-ScanResult -Id $readerCard -CheckId 'drivers' -Severity Info -TextKey 'drvProblemMore' -TextArgs @{ code = 28; class = '@drv.class.MTD' } -Source Live
            @(Get-OfferedFixes -Result $lower | ForEach-Object Id) -contains 'installDeviceDriver' | Should Be $true
        }
        It 'not before the Drivers step finished, not with only a generic driver, not on another device''s card' {
            foreach ($state in 'idle', 'running') { & $setScreen -State $state -Offers @(& $offer 'u1' $readerCard); & $offered $readerCard | Should Be $false }
            & $setScreen -Offers @(& $offer 'g1' $readerCard 'compatible')
            & $offered $readerCard | Should Be $false
            & $setScreen -Offers @(& $offer 'u1' $gpuCard)
            & $offered $readerCard | Should Be $false
        }
        It 'not on another PC''s scan, not in the demo' {
            & $setScreen -Offers @(& $offer 'u1' $readerCard) -Source 'Remote'
            & $offered $readerCard | Should Be $false
            & $setScreen -Offers @(& $offer 'u1' $readerCard) -Demo $true
            & $offered $readerCard | Should Be $false
        }
        It 'a device that works has no device card, so no button: a driver update for it stays on "Driver updates"' {
            & $setScreen -Offers @(& $offer 'u1' 'drv-ffffffffff')
            @($script:LastScan.Results | Where-Object { $_.Id -eq 'drv-ffffffffff' }).Count | Should Be 0
            @($script:LastScan.Results | Where-Object { & $offered $_.Id }).Count | Should Be 0
        }
        It 'a graphics card: the button only on code 43 / 28, never on another error, never for a generic driver' {
            foreach ($code in 43, 28) { & $setScreen -GpuCode $code -Offers @(& $offer 'n1' $gpuCard -Class 'Display' -Model 'NVIDIA'); & $offered $gpuCard | Should Be $true }
            foreach ($code in 10, 31, 18) { & $setScreen -GpuCode $code -Offers @(& $offer 'n1' $gpuCard -Class 'Display' -Model 'NVIDIA'); & $offered $gpuCard | Should Be $false }
            & $setScreen -GpuCode 43 -Offers @(& $offer 'n1' $gpuCard 'compatible' -Class 'Display')
            & $offered $gpuCard | Should Be $false
        }
        It 'the card''s line: how to install it, or why PC Scanner does not (generic only, graphics card not failing with 43 / 28)' {
            foreach ($code in 'en', 'uk') {
                Set-Language -Code $code
                try {
                    & $setScreen -Offers @(& $offer 'u1' $readerCard -Date (& $d '2024-05-02'))
                    $line = Get-DeviceDriverOfferText -CardId $readerCard
                    $line | Should Match ([regex]::Escape((Get-Text -Key 'fixes.installDeviceDriver.title')))
                    $next = Get-ResultText -Result (& $card $readerCard) -Field 'details'
                    $next | Should Not Match '\{install\}|\{tool:|drv\.offer|\{\w+\}'
                    & $setScreen -Offers @(& $offer 'g1' $readerCard 'compatible')
                    Get-DeviceDriverOfferText -CardId $readerCard | Should Match ([regex]::Escape((Get-Text -Key 'drv.offer.genericOnly').Trim()))
                    & $setScreen -GpuCode 10 -Offers @(& $offer 'n1' $gpuCard -Class 'Display' -Model 'NVIDIA')
                    Get-DeviceDriverOfferText -CardId $gpuCard | Should Match ([regex]::Escape((Get-Text -Key 'drv.offer.displayOnly').Trim()))
                    & $setScreen -GpuCode 43 -Offers @((& $offer 'a' $gpuCard -Class 'Display'), (& $offer 'b' $gpuCard -Class 'Display'))
                    $choose = Get-DeviceDriverOfferText -CardId $gpuCard
                    $choose | Should Match ([regex]::Escape((Get-Text -Key 'fixes.installDeviceDriver.title')))
                    $choose | Should Not Match '\{\w+\}'
                }
                finally { Set-Language -Code 'en' }
            }
        }
        It 'the dialog: ONE choice of every driver made for it, the newest preselected; its own message names the device and its error' {
            & $setScreen -Offers @((& $offer 'old' $readerCard -Date (& $d '2022-01-01') -Version '1.0' -Model 'Reader old'), (& $offer 'new' $readerCard -Date (& $d '2024-01-01') -Version '2.0' -Model 'Reader new'), (& $offer 'g1' $readerCard 'compatible' -Model 'Generic'))
            $context = @{ Fix = $script:FixRegistry['installDeviceDriver']; ResultId = $readerCard }
            $choice = Get-DeviceDriverChoice -Context $context
            $choice -is [hashtable] | Should Be $true
            @($choice.Options.Keys) -join ',' | Should Be 'new,old'          # the generic one is not there
            $choice.Selected | Should Be 'new'
            $choice.Options['new'] | Should Be 'Reader new, 2.0 (2024-01-01)'
            $choice.Message | Should Match 'Realtek PCIE CardReader'
            $choice.Message | Should Match 'error code 28'
            $choice.Message | Should Match 'signed by Microsoft'
            $choice.Notes | Should Be $null
            $choice.Acknowledge | Should Be $null
            $context.DriverNames['new'] | Should Be 'Reader new'
            ($choice | ConvertTo-Json -Depth 4 -Compress) | Should Not Match 'VEN_|2B8260C2'
        }
        It 'which one is newest not known: none preselected (the person chooses)' {
            & $setScreen -Offers @((& $offer 'a' $readerCard -Version $null -Model 'A'), (& $offer 'b' $readerCard -Version $null -Model 'B'))
            (Get-DeviceDriverChoice -Context @{ ResultId = $readerCard }).Selected | Should Be $null
        }
        It 'nothing installable any more (the step ran again, another scan): nothing to choose' {
            & $setScreen -Offers @(& $offer 'g1' $readerCard 'compatible')
            Get-DeviceDriverChoice -Context @{ ResultId = $readerCard } | Should Be $null
            & $setScreen -State 'idle' -Offers @(& $offer 'u1' $readerCard)
            Get-DeviceDriverChoice -Context @{ ResultId = $readerCard } | Should Be $null
        }
        It 'a graphics card: the warnings and the way back first (black screen, Safe Mode, Roll Back Driver, System Restore, DDU), a box to tick - in both languages' {
            foreach ($code in 'en', 'uk') {
                Set-Language -Code $code
                try {
                    & $setScreen -GpuCode 43 -Offers @(& $offer 'n1' $gpuCard -Class 'Display' -Model 'NVIDIA GeForce')
                    $choice = Get-DeviceDriverChoice -Context @{ ResultId = $gpuCard }
                    @($choice.Notes).Count | Should Be 3
                    $choice.Notes[0] | Should Be ([string][char]0x26A0 + ' ' + (Get-Text -Key 'fixes.installDeviceDriver.display.warning'))
                    $choice.Notes[1] | Should Match ([regex]::Escape((Get-Text -Key 'fixes.installDeviceDriver.display.rescue')))
                    $choice.Notes[2] | Should Match 'DDU'
                    $choice.Acknowledge | Should Be (Get-Text -Key 'fixes.installDeviceDriver.display.acknowledge')
                    ($choice.Notes + $choice.Message + $choice.Acknowledge + @($choice.Options.Values)) -join ' ' | Should Not Match '\{\w+\}|fixes\.|drv\.'
                }
                finally { Set-Language -Code 'en' }
            }
            Get-Text -Key 'fixes.installDeviceDriver.display.warning' | Should Match 'black'
            Get-Text -Key 'fixes.installDeviceDriver.display.rescue' | Should Match 'Safe Mode'
            Get-Text -Key 'fixes.installDeviceDriver.display.rescue' | Should Match 'Roll Back Driver'
            Get-Text -Key 'fixes.installDeviceDriver.display.rescue' | Should Match 'System Restore'
        }
        It 'through the confirmation: a graphics card without the box ticked = nothing; ticked = a restore point, then ONE install step' {
            Mock Write-ActionLog { }
            Mock Set-ToolsResult { }
            Mock Set-FixBusy { }
            Mock Start-FixRun { $script:E3Ran = $Context }
            Mock Start-RestorePoint { $script:E3Ran = $Context }
            foreach ($tick in $false, $true) {
                & $setScreen -GpuCode 43 -Offers @(& $offer '11111111-2222-3333-4444-555555555555' $gpuCard -Class 'Display' -Model 'NVIDIA')
                $script:E3Ran = $null; $script:E3Tick = $tick
                Mock Show-ConfirmDialog { if ($Option) { $Option.IsChecked = $script:E3Tick }; $true }
                $script:RestorePointHandled = $false
                Confirm-FixStart -Context @{ Fix = $script:FixRegistry['installDeviceDriver']; ResultId = $gpuCard; Command = '' }
                if (-not $tick) { $script:E3Ran | Should Be $null }
                else {
                    $steps = @($script:E3Ran.Steps)
                    $steps.Count | Should Be 1
                    $steps[0].Action | Should Be 'Install-DeviceDriver'
                    $steps[0].Arguments.UpdateId | Should Be '11111111-2222-3333-4444-555555555555'
                    $steps[0].Arguments.CardId | Should Be $gpuCard
                    $script:E3Ran.Command | Should Not Match 'VEN_'
                }
            }
            Assert-MockCalled Start-RestorePoint -Exactly 1 -Scope It
        }
        It 'the restore point is a must: without one made in this session, one is made before - and none = nothing installed' {
            $script:RestorePointStatus = $null
            Test-RestorePointNeeded -Fix $script:FixRegistry['installDeviceDriver'] | Should Be $true
            $script:RestorePointStatus = @{ Key = 'created' }
            Test-RestorePointNeeded -Fix $script:FixRegistry['installDeviceDriver'] | Should Be $false
            Get-Text -Key 'fixes.installDeviceDriver.noRestorePoint' | Should Match 'Nothing was changed'
        }
        It 'the report: fixed (the card is gone), still (its code now), restart, unverified, nothing (and why), unknown - in both languages' {
            $step = { param([bool]$Installed = $true, [bool]$Reboot = $false, [string]$Error, [bool]$TimedOut = $false)
                [pscustomobject]@{ Item = 'u1'; Error = $(if ($Error) { $Error } else { $null }); TimedOut = $TimedOut; Skipped = $false; Reason = $(if ($TimedOut) { 'timeoutUnverified' } else { $null })
                    Data = @{ Installed = $Installed; RebootRequired = $Reboot; Title = 'Realtek - Extension - 2.0'; Stage = $(if ($Installed) { 'done' } else { 'device' }); ResultCode = $null } } }
            $context = { param($Step, [bool]$Display = $false) @{ ResultId = $readerCard; Chosen = @('u1'); DriverNames = @{ u1 = 'Realtek Card Reader' }; DeviceDisplay = $Display; Run = [pscustomobject]@{ Steps = @($Step) } } }
            $still = @(& $cards -ReaderCode 10)
            $gone = @($still | Where-Object { $_.Id -ne $readerCard })
            $unread = @(New-CheckFailedResult -CheckId 'drivers' -Id 'drivers-error' -PartKey 'category.drivers' -Message 'x' -Command 'x')
            $cases = @(
                @{ S = (& $context (& $step)); R = $gone; Key = 'fixed' }
                @{ S = (& $context (& $step)); R = $still; Key = 'still' }
                @{ S = (& $context (& $step -Reboot $true)); R = $still; Key = 'restart' }
                @{ S = (& $context (& $step)); R = $unread; Key = 'unverified' }
                @{ S = (& $context (& $step -Installed $false -Error 'The device no longer has a Device Manager error (or is gone). Nothing was installed.')); R = $gone; Key = 'nothing' }
                @{ S = (& $context (& $step -Installed $false -TimedOut $true)); R = $still; Key = 'unknown' })
            foreach ($lang in 'en', 'uk') {
                Set-Language -Code $lang
                try {
                    foreach ($c in $cases) {
                        $summary = Get-DeviceDriverInstallSummary -Context $c.S -Results $c.R
                        $summary.Key | Should Be "fixes.installDeviceDriver.result.$($c.Key)"
                        $text = Get-Text -Key $summary.Key -Arguments $summary.Arguments
                        $text | Should Not Match '\{\w+\}|fixes\.'
                        foreach ($n in $summary.Notes) { Get-Text -Key $n -Arguments $summary.Arguments | Should Not Match '\{\w+\}' }
                        $summary.Log | Should Not Match 'VEN_'
                    }
                }
                finally { Set-Language -Code 'en' }
            }
            $s = Get-DeviceDriverInstallSummary -Context (& $context (& $step)) -Results $still
            Get-Text -Key $s.Key -Arguments $s.Arguments | Should Be 'Installed: Realtek Card Reader, but the device still reports error code 10 in Device Manager: this driver did not fix it.'
            $s.Notes -contains 'fixes.installDeviceDriver.stillNext' | Should Be $true
            $s.Notes -contains 'fixes.installDeviceDriver.rollback' | Should Be $true
            $n = Get-DeviceDriverInstallSummary -Context (& $context (& $step -Installed $false -Error 'Windows Update no longer offers this driver update (u1). Nothing was installed.')) -Results $still
            Get-Text -Key $n.Key -Arguments $n.Arguments | Should Match 'no longer offers'
            $n.Notes -contains 'fixes.installDeviceDriver.nothingChanged' | Should Be $true
            $n.Notes -contains 'fixes.installDeviceDriver.rollback' | Should Be $false          # nothing installed: no way back to promise
            (Get-DeviceDriverInstallSummary -Context (& $context (& $step) -Display $true) -Results $gone).Notes -contains 'fixes.installDeviceDriver.display.rescue' | Should Be $true
            (Get-DeviceDriverInstallSummary -Context (& $context (& $step -Reboot $true)) -Results $still).Restart | Should Be $true
        }
    }
    finally {
        $script:LastScan = $saved.Last; $script:DriverStep = $saved.Step; $script:CheckFacts = $saved.Facts; $script:DemoMode = $saved.Demo; $script:IsScanning = $false
        $script:RestorePointHandled = $saved.Handled; $script:RestorePointStatus = $saved.Status; $script:FixBannerState = $saved.Banner
    }
}

Describe 'Device driver (G): "Install all driver updates" - ONE driver per device with an error' {
    $d = { param([string]$Text) [datetime]::ParseExact($Text, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }
    $upd = {
        param([string]$Id, [object[]]$For = @(), $Date = $null, [string]$Version = '1.0', [string]$Model = "Device $Id", [string]$Class = 'Extension')
        [pscustomobject]@{ Id = $Id; Title = "$Model - $Version"; Model = $Model; Manufacturer = 'Contoso'; Provider = 'Contoso'; Class = $Class
            HardwareId = 'PCI\VEN_10EC&DEV_525A'; Version = $Version; Date = $Date; Current = $null
            ForDevices = @($For | ForEach-Object { [pscustomobject]@{ CardId = $_[0]; Match = $_[1] } }) }
    }
    $names = @{ 'drv-aaaaaaaaaa' = 'Realtek PCIE CardReader'; 'drv-bbbbbbbbbb' = 'Intel Wireless-AC 9560' }
    $list = { param([object[]]$Updates) @(Get-DriverUpdateChoices -Updates $Updates -Context @{ ResultId = '' } -All -DeviceNames $names) }
    $ticked = { param($Items) (@($Items | Where-Object { $_.IsChecked } | ForEach-Object { $_.Value } | Sort-Object) -join ',') }
    $steps = { param([string[]]$Chosen, [object[]]$Updates) (@(Get-DriverUpdateSteps -Chosen $Chosen -Updates $Updates -StepTimeoutMs 1000 | ForEach-Object { $_.Item } | Sort-Object) -join ',') }
    Mock Write-Log { }

    It 'updates for devices that work: every one ticked, as before, no device note' {
        $items = & $list @((& $upd 'u1'), (& $upd 'u2'))
        & $ticked $items | Should Be 'u1,u2'
        ($items.Text -join ' ') | Should Not Match 'Device Manager|only one driver'
    }
    It 'two exact drivers for one device with an error: only the newest ticked, the other listed as an alternative' {
        $items = & $list @((& $upd 'old' @(, @('drv-aaaaaaaaaa', 'exact')) (& $d '2022-01-01') '1.0'), (& $upd 'new' @(, @('drv-aaaaaaaaaa', 'exact')) (& $d '2024-01-01') '2.0'), (& $upd 'other'))
        & $ticked $items | Should Be 'new,other'
        $old = @($items | Where-Object { $_.Value -eq 'old' })[0]
        $old.IsChecked | Should Be $false
        $old.Text | Should Match 'another driver for "Realtek PCIE CardReader": only one driver per device'
        @($items | Where-Object { $_.Value -eq 'new' })[0].Text | Should Match 'for "Realtek PCIE CardReader", which has an error in Device Manager'
    }
    It 'an exact and a generic one: the exact one ticked, the generic one not - even when it is newer' {
        $items = & $list @((& $upd 'exact' @(, @('drv-aaaaaaaaaa', 'exact')) (& $d '2022-01-01')), (& $upd 'generic' @(, @('drv-aaaaaaaaaa', 'compatible')) (& $d '2025-01-01')))
        & $ticked $items | Should Be 'exact'
    }
    It 'which one is newest cannot be told: none ticked for that device (the person ticks one), the others as before' {
        $items = & $list @((& $upd 'a' @(, @('drv-aaaaaaaaaa', 'exact')) $null $null), (& $upd 'b' @(, @('drv-aaaaaaaaaa', 'exact')) $null $null), (& $upd 'other'))
        & $ticked $items | Should Be 'other'
    }
    It 'one driver for a device with an error: ticked, with the device named; two devices each get their own' {
        $items = & $list @((& $upd 'r1' @(, @('drv-aaaaaaaaaa', 'exact'))), (& $upd 'w1' @(, @('drv-bbbbbbbbbb', 'compatible'))))
        & $ticked $items | Should Be 'r1,w1'
        @($items | Where-Object { $_.Value -eq 'w1' })[0].Text | Should Match 'Intel Wireless-AC 9560'
    }
    It 'the steps: two ticked for one device = one step (the first in its order), whatever the dialog hands over' {
        $updates = @((& $upd 'old' @(, @('drv-aaaaaaaaaa', 'exact')) (& $d '2022-01-01')), (& $upd 'new' @(, @('drv-aaaaaaaaaa', 'exact')) (& $d '2024-01-01')), (& $upd 'gen' @(, @('drv-aaaaaaaaaa', 'compatible')) (& $d '2025-01-01')), (& $upd 'other'))
        & $steps @('old', 'new', 'gen', 'other') $updates | Should Be 'new,other'
        & $steps @('old', 'gen') $updates | Should Be 'old'                # the exact one before the generic one
        & $steps @('gen') $updates | Should Be 'gen'                       # the person's own choice of one: it runs
        & $steps @('old') $updates | Should Be 'old'
        Assert-MockCalled Write-Log -Scope It -ParameterFilter { $Message -match 'only one driver per device' }
    }
    It 'the steps: one driver on each of two devices = two steps; updates for working devices untouched' {
        $updates = @((& $upd 'r1' @(, @('drv-aaaaaaaaaa', 'exact'))), (& $upd 'w1' @(, @('drv-bbbbbbbbbb', 'exact'))), (& $upd 'u1'), (& $upd 'u2'))
        & $steps @('r1', 'w1', 'u1', 'u2') $updates | Should Be 'r1,u1,u2,w1'
    }
    It '"Install this driver update" on one card: still only that one update' {
        $updates = @((& $upd 'old' @(, @('drv-aaaaaaaaaa', 'exact')) (& $d '2022-01-01')), (& $upd 'new' @(, @('drv-aaaaaaaaaa', 'exact')) (& $d '2024-01-01')))
        $items = @(Get-DriverUpdateChoices -Updates $updates -Context @{ ResultId = (Get-DriverUpdateCardId -Key 'old') } -DeviceNames $names)
        @($items | ForEach-Object { $_.Value }) -join ',' | Should Be 'old'
        $items[0].IsChecked | Should Be $true
    }
    It 'graphics drivers stay out of it (the fix lists only the installable updates)' {
        $saved = $script:CheckFacts
        try {
            $script:CheckFacts = @{ driverupdates = [pscustomobject]@{ Error = $null; Updates = @((& $upd 'gpu' @(, @('drv-aaaaaaaaaa', 'exact')) -Class 'Display'), (& $upd 'u1')) } }
            @(& $script:FixRegistry['installAllDriverUpdates'].DynamicItems @{ ResultId = '' } | ForEach-Object { $_.Value }) -join ',' | Should Be 'u1'
        }
        finally { $script:CheckFacts = $saved }
    }
    It 'both languages, no placeholder left, no hardware ID in the list' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                $items = & $list @((& $upd 'old' @(, @('drv-aaaaaaaaaa', 'exact')) (& $d '2022-01-01')), (& $upd 'new' @(, @('drv-aaaaaaaaaa', 'exact')) (& $d '2024-01-01')))
                ($items.Text -join ' ') | Should Not Match '\{\w+\}|fixes\.|VEN_'
                ($items.Text -join ' ') | Should Match 'Realtek PCIE CardReader'
            }
            finally { Set-Language -Code 'en' }
        }
    }
    It 'a device name not known (no card on screen): still says it is for a device, never an id' {
        $items = @(Get-DriverUpdateChoices -Updates @(& $upd 'r1' @(, @('drv-aaaaaaaaaa', 'exact'))) -Context @{ ResultId = '' } -All -DeviceNames @{})
        $items[0].Text | Should Not Match 'drv-aaaaaaaaaa'
        $items[0].Text | Should Match 'has an error in Device Manager'
    }
}
