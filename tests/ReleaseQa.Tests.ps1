. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Defects found in the v1.1 pre-release review, each with the input that showed it. Each Describe = one fix.

Describe 'QA v1.1: a failed update whose error code could not be read' {
    function New-WuFailedFacts { param([object[]]$Failed) $f = New-UpdateFacts -DaysSinceUpdate 1; $f | Add-Member FailedDays 30; $f | Add-Member Failed $Failed; $f | Add-Member FailedError $null; $f }
    $noCode = [pscustomobject]@{ Time = $script:FixedNow.AddDays(-2); Code = $null; Title = '2026-11 Cumulative Update (KB5099999)'; Resolved = $false }

    It 'no crash: every update card is still there, not one grey "could not check"' {
        $results = @(ConvertTo-UpdateResults -Facts (New-WuFailedFacts -Failed @($noCode)))
        @($results | Where-Object { $_.TextKey -eq 'checkFailed' }).Count | Should Be 0
        $card = Get-Card $results 'wu-4-failed'
        $card.Severity | Should Be 'Warning'
        $card.TextArgs.meaning | Should Be '@wu.code.unknown'
    }
    It 'the list names the update without a made-up code' {
        $card = Get-Card @(ConvertTo-UpdateResults -Facts (New-WuFailedFacts -Failed @($noCode))) 'wu-4-failed'
        $card.TextArgs.list | Should Be 'KB5099999'
        Get-ResultText $card 'summary' | Should Not Match '\?|\{'
    }
    It 'real problem: a known code is still explained' {
        $known = [pscustomobject]@{ Time = $script:FixedNow.AddDays(-2); Code = '0x80070002'; Title = 'KB5099999'; Resolved = $false }
        (Get-Card @(ConvertTo-UpdateResults -Facts (New-WuFailedFacts -Failed @($known))) 'wu-4-failed').TextArgs.meaning | Should Be '@wu.code.x80070002'
    }
}

Describe 'QA v1.1: free Office add-ons are not "Office 2016"' {
    function Get-Releases { param([string[]]$Products) @(Get-OfficeReleases -Office ([pscustomobject]@{ Installed = $true; ClickToRun = $true; Version = '16.0.1'; Products = $Products })) -join ',' }
    It 'Microsoft 365 with the free OneNote / Skype for Business Basic / Access Runtime = Microsoft 365 only' {
        Get-Releases -Products @('O365ProPlusRetail', 'OneNoteFreeRetail') | Should Be 'm365'
        Get-Releases -Products @('O365BusinessRetail', 'SkypeForBusinessEntryRetail', 'AccessRuntimeRetail') | Should Be 'm365'
    }
    It 'only a free add-on: not a supported or ended Office release' {
        Get-Releases -Products @('OneNoteFreeRetail') | Should Be 'unknown'
    }
    It 'real problem: Office 2016 Click-to-Run (no year in its id) is still Office 2016' {
        Get-Releases -Products @('HomeBusinessRetail', 'OneNoteFreeRetail') | Should Be '2016'
        Get-Releases -Products @('ProPlus2019Volume') | Should Be '2019'
    }
}

Describe 'QA v1.1: a domain password with less than a day left is not "expired"' {
    . (Join-Path $script:RepoRoot 'src\checks\Account.Collect.ps1')
    $now = [datetime]'2026-11-14T12:00:00Z'
    It 'expires in 10 hours = 1 day left, not 0 ("has expired")' {
        ConvertTo-PasswordDaysLeft -Expiry $now.AddHours(10) -Now $now | Should Be 1
        ConvertTo-PasswordDaysLeft -Expiry $now.AddDays(5).AddHours(1) -Now $now | Should Be 6
    }
    It 'real problem: expired an hour ago, or just now = 0 or less (the card says it has expired)' {
        ConvertTo-PasswordDaysLeft -Expiry $now.AddHours(-1) -Now $now | Should Be -1
        ConvertTo-PasswordDaysLeft -Expiry $now -Now $now | Should Be 0
    }
}

Describe 'QA v1.1: an encryption percentage that was not read is not "0 %"' {
    function New-EncPercentFacts { param([string]$Status, $Percent, [string]$Source = 'shell')
        [pscustomobject]@{ Drive = 'C:'; Edition = 'Professional'; IsHome = $false; IsLaptop = $true; Source = $Source; Status = $Status; Protected = $false
            Protectors = $null; SuspendCount = $null; Percent = $Percent; Error = $null } }
    It 'encrypting, read without Administrator rights: "progress unknown", no 0 %' {
        Mock Test-ScanHadRights { $false }      # the case under test, also when the tests run as Administrator
        $card = @(ConvertTo-EncryptionResults -Facts (New-EncPercentFacts -Status 'EncryptionInProgress' -Percent $null))[0]
        $card.TextKey | Should Be 'encInProgress'
        Get-ResultText $card 'summary' | Should Be 'Progress: unknown without Administrator rights'
        Get-ResultText $card 'details' | Should Not Match '0 ?%'
    }
    It 'real value: shown as it is, also 0 % and in Ukrainian' {
        $card = @(ConvertTo-EncryptionResults -Facts (New-EncPercentFacts -Status 'EncryptionInProgress' -Percent 45.5 -Source 'bitlocker'))[0]
        Get-ResultText $card 'summary' | Should Be 'Progress: 45.5%'
        $zero = @(ConvertTo-EncryptionResults -Facts (New-EncPercentFacts -Status 'EncryptionInProgress' -Percent 0 -Source 'bitlocker'))[0]
        Get-ResultText $zero 'summary' | Should Be 'Progress: 0%'
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'summary' | Should Be 'Виконано: 45,5%' } finally { Set-Language -Code 'en' }
    }
    It 'paused, percentage unknown: said so' {
        $card = @(ConvertTo-EncryptionResults -Facts (New-EncPercentFacts -Status 'EncryptionPaused' -Percent $null -Source 'cim'))[0]
        $card.TextKey | Should Be 'encPaused'
        Get-ResultText $card 'summary' | Should Match 'progress: unknown'
    }
}

Describe 'QA v1.1: Ntfs errors on a drive letter that is gone (a removed USB stick)' {
    function New-LetterFacts { param([object[]]$Events, [object[]]$Smart)
        $f = [pscustomobject]@{ Days = 30; Now = $script:FixedNow; Whea = @(); DiskEvents = $Events; MemoryTest = $null; Throttle = @(); Wakes = @($script:FixedNow.AddDays(-20))
            Clock = [pscustomobject]@{ BaseMHz = 2400; MHz = 2400; LoadPercent = 10; OnBattery = $false }
            Bios = [pscustomobject]@{ ReleaseDate = $script:FixedNow.AddDays(-365); Version = '1'; Maker = 'C' }
            Display = [pscustomobject]@{ Adapters = @(); Monitors = @() }; Usb = @(); Errors = @{} }
        if ($Smart) { $f | Add-Member DiskSmart $Smart }
        $f }
    function New-NtfsEvent { param([int]$Days, [string]$Target) [pscustomobject]@{ Time = $script:FixedNow.AddDays(-$Days); Id = 55; Source = 'ntfs'; Target = $Target } }
    $internal = @([pscustomobject]@{ Target = 'disk 0'; Drives = @('C:'); Health = 'Healthy'; ReadErrors = 0; WriteErrors = 0; External = $false })

    It 'E: is on none of this PC''s disks: an outside disk, never Critical' {
        $card = Get-Card @(ConvertTo-HardwareResults -Facts (New-LetterFacts -Events @((New-NtfsEvent 1 'E:'), (New-NtfsEvent 3 'E:')) -Smart $internal)) 'hw-2-disk'
        $card.Severity | Should Not Be 'Critical'
        $card.TextKey | Should Be 'hwDiskErrorsExternal'
    }
    It 'real problem: the same errors on C: (this PC''s own disk) stay Critical' {
        (Get-Card @(ConvertTo-HardwareResults -Facts (New-LetterFacts -Events @((New-NtfsEvent 1 'C:'), (New-NtfsEvent 3 'C:')) -Smart $internal)) 'hw-2-disk').Severity | Should Be 'Critical'
    }
    It 'disks not readable (no SMART facts): a letter cannot be told apart, counted as before' {
        (Get-Card @(ConvertTo-HardwareResults -Facts (New-LetterFacts -Events @((New-NtfsEvent 1 'E:'), (New-NtfsEvent 3 'E:')))) 'hw-2-disk').TextKey | Should Be 'hwDiskErrors'
    }
}

Describe 'QA v1.1: SD / MMC / FireWire disks are outside disks in the Disk check too' {
    . (Join-Path $script:RepoRoot 'src\checks\Disk.Collect.ps1')
    It 'USB, SD, MMC and 1394 are not judged; NVMe, SATA, SAS, RAID, Virtual are' {
        foreach ($bus in 'USB', 'SD', 'MMC', '1394') { Test-ExternalBusType -BusType $bus | Should Be $true }
        foreach ($bus in 'NVMe', 'SATA', 'SAS', 'RAID', 'Virtual', 'Unknown', '') { Test-ExternalBusType -BusType $bus | Should Be $false }
    }
    It 'the same list as the Hardware check' {
        $hardware = Get-Content (Join-Path $script:RepoRoot 'src\checks\Hardware.Collect.ps1') -Raw
        $hardware | Should Match "'USB', 'SD', 'MMC', '1394'"
    }
}

Describe 'QA v1.1: a USB stick or SD card with a driver problem is not Critical' {
    function New-DevFacts { param([object[]]$Devices) [pscustomobject]@{ Devices = $Devices } }
    function New-Dev { param([string]$Name, [string]$Class, [string]$DeviceId, [int]$Code = 43) [pscustomobject]@{ Name = $Name; Class = $Class; Code = $Code; DeviceId = $DeviceId; Present = $true } }
    It 'USB stick (DiskDrive, USBSTOR), its volume and an SD card = Warning' {
        $devices = @((New-Dev 'SanDisk Ultra USB Device' 'DiskDrive' 'USBSTOR\DISK&VEN_SANDISK&PROD_ULTRA&REV_1.00\0000&0'),
            (New-Dev 'Volume' 'Volume' 'STORAGE\VOLUME\_??_USBSTOR#DISK&VEN_SANDISK#0000&0#{53F56307-B6BF-11D0-94F2-00A0C91EFB8B}'),
            (New-Dev 'SD Card' 'DiskDrive' 'SD\VID_03&OID_5344&PID_SC32G\0000'))
        foreach ($d in $devices) { Test-CriticalDevice -Device $d | Should Be $false }
        @(ConvertTo-DriverResults -Facts (New-DevFacts -Devices $devices) | Where-Object { $_.Severity -eq 'Critical' }).Count | Should Be 0
    }
    It 'real problem: this PC''s own disk (SCSI / NVMe) and its display adapter stay Critical' {
        Test-CriticalDevice -Device (New-Dev 'Samsung SSD 980' 'DiskDrive' 'SCSI\DISK&VEN_NVME&PROD_SAMSUNG_SSD_980\5&1&0&000000') | Should Be $true
        Test-CriticalDevice -Device (New-Dev 'Intel UHD' 'Display' 'PCI\VEN_8086&DEV_9A49\3&11583659&0&10') | Should Be $true
    }
}

Describe 'QA v1.1: old profiles that cannot be read without Administrator rights are not "0 GB"' {
    . (Join-Path $script:RepoRoot 'src\checks\Account.Collect.ps1')
    function New-OldProfilesFacts { param($Profiles)
        [pscustomobject]@{ User = [pscustomobject]@{ Source = 'explorer'; OtherUser = $false }
            Temp = [pscustomobject]@{ IsTemp = $false; BakForUser = $false; BakOther = 0; Events = 0; EventsUser = 0; LastDaysAgo = $null; EventsError = $null }; Password = [pscustomobject]@{ Applies = $false }
            Profiles = $Profiles; Errors = @{} } }
    It 'a folder that cannot be read (as another user''s profile without Administrator rights): not complete, counted' {
        $root = Join-Path $TestDrive 'profile'; [void][IO.Directory]::CreateDirectory($root); [IO.File]::WriteAllText((Join-Path $root 'a.txt'), 'xyz')
        $readable = Measure-ProfileBytes -Roots @($root) -BudgetMs 5000
        $readable.Complete | Should Be $true
        $readable.Denied | Should Be 0
        $readable.Bytes | Should Be 3
        $locked = Join-Path $env:SystemDrive 'System Volume Information'      # denied even to Administrators
        if (Test-Path -LiteralPath $locked) {
            $denied = Measure-ProfileBytes -Roots @($locked) -BudgetMs 5000
            $denied.Complete | Should Be $false
            $denied.Denied | Should BeGreaterThan 0
        }
    }
    It 'nothing readable: "size unknown without Administrator rights", Info, no "0 GB"' {
        Mock Test-ScanHadRights { $false }      # the case under test, also when the tests run as Administrator
        $card = Get-Card @(ConvertTo-AccountResults -Facts (New-OldProfilesFacts -Profiles ([pscustomobject]@{ Count = 3; Old = 2; OldBytes = 0; SizeComplete = $false; SizeUnknown = $true }))) 'usr-3-profiles'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'summary' | Should Match 'size unknown without Administrator rights$'
        Get-ResultText $card 'details' | Should Not Match '\b0 GB'
    }
    It 'real problem: readable and large = Warning with the size; partly readable = "at least"' {
        $big = Get-Card @(ConvertTo-AccountResults -Facts (New-OldProfilesFacts -Profiles ([pscustomobject]@{ Count = 3; Old = 2; OldBytes = [long](30 * 1GB); SizeComplete = $true; SizeUnknown = $false }))) 'usr-3-profiles'
        $big.Severity | Should Be 'Warning'
        Get-ResultText $big 'summary' | Should Match ', 30 GB$'
        $part = Get-Card @(ConvertTo-AccountResults -Facts (New-OldProfilesFacts -Profiles ([pscustomobject]@{ Count = 3; Old = 2; OldBytes = [long](2 * 1GB); SizeComplete = $false; SizeUnknown = $false }))) 'usr-3-profiles'
        Get-ResultText $part 'summary' | Should Match 'at least 2 GB$'
        Set-Language -Code 'uk'
        try { Get-ResultText $part 'summary' | Should Match 'щонайменше 2 ГБ$' } finally { Set-Language -Code 'en' }
    }
}

Describe 'QA v1.1: Windows Search hanging in "Start Pending" days after the start' {
    function New-PendingFacts { param($UptimeMinutes)
        [pscustomobject]@{
            User = [pscustomobject]@{ Source = 'explorer'; OtherUser = $false }
            Service = [pscustomobject]@{ State = 'Start Pending'; StartMode = 'Auto'; Delayed = $true; UptimeMinutes = $UptimeMinutes }
            Index = [pscustomobject]@{ SetupDone = $true; Bytes = 1GB; NoOutlook = $false }; ErrorCount = 0; ErrorDays = 7
            Outlook = [pscustomobject]@{ Installed = $false; Profiles = 0; Checked = $true; MailIndexed = $null }
            Browser = [pscustomobject]@{ Default = 'edge'; Browsers = @() }; Errors = @{} } }
    It 'three days after the start: a hanging service = Warning, not "still starting"' {
        $card = Get-Card @(ConvertTo-SearchResults -Facts (New-PendingFacts -UptimeMinutes 4320)) 'srch-1-service'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'srchServiceStopped'
    }
    It 'right after the start, or start time unknown: still "starting" (Info)' {
        (Get-Card @(ConvertTo-SearchResults -Facts (New-PendingFacts -UptimeMinutes 3)) 'srch-1-service').TextKey | Should Be 'srchServiceStarting'
        (Get-Card @(ConvertTo-SearchResults -Facts (New-PendingFacts -UptimeMinutes $null)) 'srch-1-service').TextKey | Should Be 'srchServiceStarting'
    }
}

Describe 'QA v1.1: speaker volume - no "?%", no "Sound is volume 0"' {
    function New-SpeakerFacts { param($Volume, [int]$Muted = 0)
        [pscustomobject]@{ Services = @([pscustomobject]@{ Name = 'Audiosrv'; Status = 'Running'; StartType = 'Automatic' })
            Endpoints = @([pscustomobject]@{ Flow = 'playback'; State = 1; IsDefault = $true; Name = 'Speakers'; VolumePercent = $Volume; Muted = $Muted })
            Cameras = @(); Camera = $null; Microphone = $null; Errors = @{} } }
    It 'volume not readable: "unknown", no "?"' {
        $card = Get-Card @(ConvertTo-AudioResults -Facts (New-SpeakerFacts -Volume $null)) 'aud-2-playback'
        Get-ResultText $card 'summary' | Should Match '^Volume unknown'
        foreach ($part in 'summary', 'details') { Get-ResultText $card $part | Should Not Match '\?' }
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'summary' | Should Match '^Гучність невідома' } finally { Set-Language -Code 'en' }
    }
    It 'volume 0: the title reads as a sentence, the volume is shown' {
        $card = Get-Card @(ConvertTo-AudioResults -Facts (New-SpeakerFacts -Volume 0)) 'aud-2-playback'
        $card.TextKey | Should Be 'audSpeakerMuted'
        Get-ResultText $card 'title' | Should Be 'Sound is at volume 0'
        Get-ResultText $card 'summary' | Should Be 'Speakers · volume 0%'
    }
    It 'real problem: muted is still a Warning' {
        (Get-Card @(ConvertTo-AudioResults -Facts (New-SpeakerFacts -Volume 50 -Muted 1)) 'aud-2-playback').Severity | Should Be 'Warning'
    }
}

Describe 'QA v1.1: audio errors do not carry the user name' {
    . (Join-Path $script:RepoRoot 'src\checks\Audio.Collect.ps1')
    It 'an error with a path in the user''s profile is written without the name' {
        $path = Join-Path $env:USERPROFILE 'AppData\Local\Temp\abc.cs'
        Mock Get-AudioEndpoints { throw "error CS0001 in $path" }
        Mock Get-CameraDevices { @() }
        Mock Get-SignedInUser { throw "no user $path" }
        $facts = Get-AudioFacts
        foreach ($part in 'devices', 'privacy') {
            $facts.Errors[$part] | Should Not BeNullOrEmpty
            $facts.Errors[$part] | Should Not Match ([regex]::Escape($env:USERNAME))
        }
    }
}

Describe 'QA v1.1: a large Teams cache when Teams is not installed (or classic only)' {
    function New-QaOfficeFacts { param($Teams)
        [pscustomobject]@{
            Office  = [pscustomobject]@{ Installed = $true; ClickToRun = $true; Version = '16.0.19029.20208'; Platform = 'x64'; Products = @('O365ProPlusRetail'); ChannelId = 'x'; PolicyBranch = $null; UpdatesEnabled = $true }
            Outlook = [pscustomobject]@{ Installed = $false; NewOutlook = $false; ProfileCount = 0; DataFiles = @(); DisabledAddins = @(); Running = $false; SafeMode = $false }
            Teams   = $Teams; CredentialCount = 0; Errors = @{} } }
    It 'no version that does not exist: "Installed: Teams not installed."' {
        $facts = New-QaOfficeFacts -Teams ([pscustomobject]@{ New = $false; Classic = $false; NewVersion = $null; NewCacheBytes = 0; ClassicCacheBytes = [double](5 * 1GB) })
        $card = Get-Card @(ConvertTo-OfficeResults -Facts $facts) 'off-5-teams'
        $card.TextKey | Should Be 'offTeamsCacheLarge'
        Get-ResultText $card 'details' | Should Match 'Installed: Teams not installed\.$'
    }
    It 'new Teams with a version: named with it, in both languages' {
        $facts = New-QaOfficeFacts -Teams ([pscustomobject]@{ New = $true; Classic = $false; NewVersion = '25000.1'; NewCacheBytes = [double](5 * 1GB); ClassicCacheBytes = 0 })
        $card = Get-Card @(ConvertTo-OfficeResults -Facts $facts) 'off-5-teams'
        Get-ResultText $card 'details' | Should Match 'Installed: New Teams \(version 25000\.1\)\.$'
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'details' | Should Match 'Встановлено: Новий Teams \(версія 25000\.1\)\.$' } finally { Set-Language -Code 'en' }
    }
}

Describe 'QA v1.1: the serial number in a Device ID does not reach the driver card or the report' {
    function New-SerialDev { param([string]$Name, [string]$Class, [string]$DeviceId) [pscustomobject]@{ Name = $Name; Class = $Class; Code = 43; DeviceId = $DeviceId; Present = $true } }
    $serial = '4C530001234567890123'
    It 'the instance part (the serial) is cut off: "USB\VID_...&PID_...\*"' {
        Get-ShownDeviceId -DeviceId "USB\VID_0781&PID_5567\$serial" | Should Be 'USB\VID_0781&PID_5567\*'
        Get-ShownDeviceId -DeviceId "STORAGE\VOLUME\_??_USBSTOR#DISK&VEN_SANDISK#$serial&0#{53F56307-B6BF-11D0-94F2-00A0C91EFB8B}" | Should Be 'STORAGE\VOLUME\*'
        Get-ShownDeviceId -DeviceId 'ACPI\PNP0A08' | Should Be 'ACPI\PNP0A08'
    }
    It 'no serial anywhere on the card: texts, command, report (en and uk)' {
        $devices = @((New-SerialDev 'Phone RNDIS' 'Net' "USB\VID_04E8&PID_6863&MI_00\$serial"),
            (New-SerialDev "USB\VID_0781&PID_5567\$serial" 'USB' "USB\VID_0781&PID_5567\$serial"))
        $cards = @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = $devices }))
        $cards.Count | Should Be 2
        foreach ($card in $cards) {
            $card.Command | Should Not Match $serial
            $card.Command | Should Match '^Get-CimInstance Win32_PnPEntity \| Where-Object DeviceID -like .* \| Select-Object Name, PNPClass, ConfigManagerErrorCode, Status, DeviceID$'
            $card.Command | Should Match "DeviceID -like 'USB\\VID_[0-9A-F]{4}&PID_[0-9A-F]{4}(&MI_00)?\\\*'"
            foreach ($code in 'en', 'uk') {
                Set-Language -Code $code
                try { foreach ($part in 'title', 'summary', 'details') { Get-ResultText $card $part | Should Not Match $serial } } finally { Set-Language -Code 'en' }
            }
            (Get-ReportResult -Result $card | ConvertTo-Json -Depth 6) | Should Not Match $serial
        }
        Get-ResultText $cards[0] 'details' | Should Match ([regex]::Escape('Device ID: USB\VID_04E8&PID_6863&MI_00\*'))
    }
    It 'the card id still tells two identical devices apart (whole Device ID)' {
        $a = New-SerialDev 'Adapter' 'Net' 'USB\VID_0BDA&PID_8153\000001'
        $b = New-SerialDev 'Adapter' 'Net' 'USB\VID_0BDA&PID_8153\000002'
        $ids = @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = @($a, $b) }) | ForEach-Object Id)
        @($ids | Sort-Object -Unique).Count | Should Be 2
    }
    It 'the command still finds the device: the pattern matches the whole Device ID' {
        $id = "USB\VID_04E8&PID_6863&MI_00\$serial"
        $id -like (Get-ShownDeviceId -DeviceId $id) | Should Be $true
    }
}

Describe 'QA v1.1: a USB network / display adapter (dock, phone as modem) with a problem is a Warning, not Critical' {
    function New-UsbDev { param([string]$Name, [string]$Class, [string]$DeviceId) [pscustomobject]@{ Name = $Name; Class = $Class; Code = 43; DeviceId = $DeviceId; Present = $true } }
    It 'dock Ethernet, phone RNDIS, USB Wi-Fi stick and DisplayLink = Warning' {
        $devices = @((New-UsbDev 'Realtek USB GbE Family Controller' 'Net' 'USB\VID_0BDA&PID_8153\000001'),
            (New-UsbDev 'Remote NDIS based Internet Sharing Device' 'Net' 'USB\VID_04E8&PID_6863&MI_00\6&2A3B4C&0&0000'),
            (New-UsbDev 'TP-Link Wireless USB Adapter' 'Net' 'USB\VID_2357&PID_0120\00E04C000001'),
            (New-UsbDev 'DisplayLink USB Device' 'Display' 'USB\VID_17E9&PID_6006&MI_00\7&1F2E3D&0&0000'))
        foreach ($d in $devices) { Test-CriticalDevice -Device $d | Should Be $false }
        $cards = @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = $devices }))
        @($cards | Where-Object { $_.Severity -eq 'Critical' }).Count | Should Be 0
        @($cards | Where-Object { $_.Severity -eq 'Warning' }).Count | Should Be 3        # drivers.maxWarningCards = 3, the 4th is Info
    }
    It 'real problem: the PC''s own network and display adapters (PCI) stay Critical' {
        $devices = @((New-UsbDev 'Intel(R) Wi-Fi 6 AX201' 'Net' 'PCI\VEN_8086&DEV_A0F0&SUBSYS_00748086\3&11583659&0&A3'),
            (New-UsbDev 'Intel(R) Ethernet I219-LM' 'Net' 'PCI\VEN_8086&DEV_15BB\3&11583659&0&FE'),
            (New-UsbDev 'NVIDIA GeForce RTX 3060' 'Display' 'PCI\VEN_10DE&DEV_2503\4&2F1A&0&0008'))
        foreach ($d in $devices) { Test-CriticalDevice -Device $d | Should Be $true }
        $cards = @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = @($devices[0]) }))
        $cards[0].Severity | Should Be 'Critical'
    }
    It 'a USB device of another class (a camera) is a Warning, as before' {
        Test-CriticalDevice -Device (New-UsbDev 'USB Camera' 'Camera' 'USB\VID_0C45&PID_6366\1') | Should Be $false
    }
}
