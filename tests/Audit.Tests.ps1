. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Defender.Collect.ps1')

# Problems found by the full audit before testing on other PCs - each one must stay fixed.

Describe 'Audit: verdicts on PCs unlike the dev PC' {
    It 'Bitdefender is another antivirus, not Microsoft Defender' {
        Test-DefenderProduct -Name 'Bitdefender Antivirus' -Path 'C:\Program Files\Bitdefender\wsccommunicator.exe' | Should Be $false
        Test-DefenderProduct -Name 'Windows Defender' -Path 'windowsdefender://' | Should Be $true
        Test-DefenderProduct -Name 'Microsoft Defender Antivirus' -Path '' | Should Be $true
    }
    It 'company network that blocks ping but has internet = OK "ping blocked", not "no internet"' {
        $facts = New-NetworkFacts -Lost 8
        $facts | Add-Member -NotePropertyName HttpOk -NotePropertyValue $true -Force
        $card = Get-Card (ConvertTo-NetworkResults -Facts $facts) 'net-4-internet'
        $card.Severity | Should Be 'OK'
        $card.TextKey | Should Be 'netInternetPingBlocked'
        (Get-Card (ConvertTo-NetworkResults -Facts $facts) 'net-5-dns').Severity | Should Be 'OK'
    }
    It 'no ping and no HTTP = still Critical "no internet"' {
        $facts = New-NetworkFacts -Lost 8
        $facts | Add-Member -NotePropertyName HttpOk -NotePropertyValue $false -Force
        (Get-Card (ConvertTo-NetworkResults -Facts $facts) 'net-4-internet').Severity | Should Be 'Critical'
    }
    It 'blue screen 0xC000021A (above Int32) = Critical card, the check does not fail' {
        $facts = New-StabilityFacts -BsodDaysAgo @(2)
        $facts.BugChecks[0].Code = '0xc000021a'
        $card = Get-Card (ConvertTo-StabilityResults -Facts $facts) 'stab-1-bsod'
        $card.Severity | Should Be 'Critical'
        $card.TextArgs.code | Should Be '0xC000021A'
    }
    It 'stop code 0x1000007E is recognised as 0x7E' { (Get-StopCodeInfo -Code '0x1000007e').Name | Should Be 'SYSTEM_THREAD_EXCEPTION_NOT_HANDLED' }
    It 'disk health Warning = Warning, Unknown = "could not check" (not Critical)' {
        $warn = New-DiskFacts -FreeGB 100 -SizeGB 476; $warn.Physical[0].Health = 'Warning'
        (Get-Card (ConvertTo-DiskResults -Facts $warn) 'disk-health-0').Severity | Should Be 'Warning'
        $unknown = New-DiskFacts -FreeGB 100 -SizeGB 476; $unknown.Physical[0].Health = 'Unknown'
        (Get-Card (ConvertTo-DiskResults -Facts $unknown) 'disk-health-0').Severity | Should Be 'Unknown'
    }
    It 'device encryption waiting for activation (no protector) = Info on Work and Home - not "suspended"' {
        $facts = New-EncryptionFacts -Status 'FullyEncrypted' -Protected $false -IsHome $true
        $facts | Add-Member -NotePropertyName Protectors -NotePropertyValue 0 -Force
        $card = Get-Card (ConvertTo-EncryptionResults -Facts $facts)
        $card.TextKey | Should Be 'encWaiting'
        $card.Severity | Should Be 'Info'
        $script:Profile = 'home'
        try { (Get-Card (ConvertTo-EncryptionResults -Facts $facts)).Severity | Should Be 'Info' } finally { $script:Profile = 'work' }
    }
    It 'suspended BitLocker (protectors exist) = Info on Work (routine, resumes by itself), not Critical' {
        $facts = New-EncryptionFacts -Status 'FullyEncrypted' -Protected $false -SuspendCount 1
        $facts | Add-Member -NotePropertyName Protectors -NotePropertyValue 2 -Force
        (Get-Card (ConvertTo-EncryptionResults -Facts $facts)).Severity | Should Be 'Info'
    }
    It 'paused encryption = Warning, not "in progress"' {
        (Get-Card (ConvertTo-EncryptionResults -Facts (New-EncryptionFacts -Status 'EncryptionPaused' -Protected $false))).TextKey | Should Be 'encPaused'
    }
    It 'a software network device with an error (VPN / WAN Miniport) is Warning, a real network adapter Critical' {
        $devices = @(
            [pscustomobject]@{ Name = 'WAN Miniport (IKEv2)'; Class = 'Net'; Code = 31; DeviceId = 'SWD\MSRRAS\MS_AGILEVPNMINIPORT' }
            [pscustomobject]@{ Name = 'Intel Wi-Fi'; Class = 'Net'; Code = 43; DeviceId = 'PCI\VEN_8086&DEV_2723' }
        )
        $results = @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = $devices }))
        ($results | Where-Object { $_.TextArgs.name -like 'WAN*' }).Severity | Should Be 'Warning'
        ($results | Where-Object { $_.TextArgs.name -like 'Intel*' }).Severity | Should Be 'Critical'
    }
    It 'a name from the PC that starts with "@" (Wi-Fi "@Home") is shown as it is' {
        Format-Text -Text 'Wi-Fi "{ssid}"' -Arguments @{ ssid = '@Home' } | Should Be 'Wi-Fi "@Home"'
        Format-Text -Text '{x}' -Arguments @{ x = '@severity.OK' } | Should Be 'OK'          # real text keys still work
    }
}

Describe 'Audit: safety of fixes' {
    It 'temp cleanup roots are only %LOCALAPPDATA%\Temp and %windir%\Temp (TMP / TEMP are not trusted)' {
        $savedTmp = $env:TMP; $savedTemp = $env:TEMP
        try {
            $env:TMP = 'C:\'; $env:TEMP = 'C:\'
            $roots = @(Get-CleanupTempRoots)
            $expected = @((Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Temp'), (Join-Path $env:windir 'Temp'))
            ($roots -join '|') | Should Be ($expected -join '|')
        }
        finally { $env:TMP = $savedTmp; $env:TEMP = $savedTemp }
    }
    It 'a folder swapped for a link after the scan is not deleted through' {
        $root = Join-Path $TestDrive 'root'; $target = Join-Path $TestDrive 'victim'
        New-Item -ItemType Directory -Path $root, $target | Out-Null
        cmd.exe /c mklink /J (Join-Path $root 'sub') $target | Out-Null
        Test-NoLinkOnPath -Path (Join-Path $root 'sub\file.txt') -Roots @($root) | Should Be $false
        Test-NoLinkOnPath -Path (Join-Path $root 'plain.txt') -Roots @($root) | Should Be $true
        Test-NoLinkOnPath -Path (Join-Path $TestDrive 'elsewhere\file.txt') -Roots @($root) | Should Be $false
    }
    It '/ResetBase is refused also inside a combined or lower-case argument' {
        { Invoke-AllowedProcess -File 'dism.exe' -Arguments @('/Online', '/Cleanup-Image/resetbase') } | Should Throw 'not allowed'
    }
    It 'DISM and SFC have their own time budget (a slow DISM does not starve SFC)' {
        $steps = @(Resolve-FixSteps -Fix $script:FixRegistry['repairSystem'])
        $steps[0].TimeoutMs | Should Be 10800000
        $steps[1].TimeoutMs | Should Be 7200000
        $script:FixRegistry['repairSystem'].TimeoutMs -ge ($steps[0].TimeoutMs + $steps[1].TimeoutMs) | Should Be $true
    }
    It 'Device Manager is opened by its full System32 path' {
        (@(Resolve-FixSteps -Fix $script:FixRegistry['openDeviceManager'])[0].Args)[0] | Should Be (Join-Path ([Environment]::SystemDirectory) 'devmgmt.msc')
    }
    It 'modules are loaded only from Windows folders (no user Documents modules)' {
        $env:PSModulePath | Should Not Match ([regex]::Escape([Environment]::GetFolderPath('MyDocuments')))
    }
}

Describe 'Audit: privacy' {
    It 'IPv6 addresses are filtered, times are not' {
        $script:ReportNames = @()
        $text = Protect-ReportText -Text 'fe80::1c2d:3e4f:5a6b:7c8d%12 and 2a02:8084:4a03:b480:1d2e:3f4a:5b6c:7d8e at 12:00:00'
        $text | Should Not Match 'fe80|2a02'
        $text | Should Match '12:00:00'
    }
    It 'battery report XML is temporary: nothing named battery-report stays in reports\' {
        (Get-Command Get-PowercfgBattery -ErrorAction SilentlyContinue) -eq $null -or (Get-Command Get-PowercfgBattery).Definition -match 'Remove-Item' | Should Be $true
        $text = Get-Content (Join-Path $script:RepoRoot 'src\checks\Battery.Collect.ps1') -Raw
        $text | Should Match 'finally \{ Remove-Item -LiteralPath \$file'
    }
}
