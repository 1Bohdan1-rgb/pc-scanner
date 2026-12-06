. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Guardian + safe drivers, PC Scanner's paid subscription (1.2): the Premium slot next to the health score once a scan of
# this PC is on screen (the key, or where PRO is active the management block: PremiumKey.Tests.ps1,
# PremiumManage.Tests.ps1), and a "PRO - Guardian" tag on the driver installs. Nothing is sold yet, nothing of the free
# scan is hidden, and its words never sell on fear. The old Guardian card and its "Learn more" panel are gone.

$script:Xaml = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\ui\MainWindow.xaml') -Raw -Encoding UTF8

# Every text of the Premium screen and of the tag, in one language.
function Get-PremiumTexts {
    param([string]$Code)
    Set-Language -Code $Code
    try {
        $keys = @($script:Strings.Keys | Where-Object { $_ -like 'premium.*' }) + @('fix.guardianTag', 'fix.guardianTagTip')
        @($keys | Sort-Object | ForEach-Object { Get-Text -Key $_ })
    }
    finally { Set-Language -Code 'en' }
}

Describe 'Guardian offer: the old card is gone' {
    It 'no Guardian card, no "Learn more" panel, no offer.* texts left' {
        $script:Xaml | Should Not Match 'x:Name="GuardianOffer'
        foreach ($name in 'Get-GuardianOfferView', 'Invoke-GuardianOfferButton', 'Show-GuardianOffer') { Get-Command $name -ErrorAction SilentlyContinue | Should BeNullOrEmpty }
        foreach ($code in 'en', 'uk') {
            $json = Get-Content -LiteralPath (Join-Path $script:RepoRoot "src\lang\$code.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            $json.PSObject.Properties.Name -contains 'offer' | Should Be $false
        }
        foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'src') -Recurse -File -Include *.ps1, *.xaml) {
            Get-Content -LiteralPath $file.FullName -Raw | Should Not Match "Get-Text -Key 'offer\.|DynamicResource offer\."
        }
    }
    It 'a locked driver install opens the Premium description panel instead of running' {
        (Get-Command Invoke-Fix).Definition | Should Match ([regex]::Escape("Write-ActionLog -FixId `$FixId -Result 'not run: a PRO action (Guardian), locked on this PC'"))
        (Get-Command Invoke-Fix).Definition | Should Match 'Show-PremiumPanel'
    }
}

Describe 'Guardian offer: the Premium slot' {
    It 'shown once a scan of THIS PC is on screen - not before, not for another PC''s scan' {
        Test-GuardianOfferShown -Scan $null | Should Be $false
        $saved = $script:LastScan
        try {
            $script:LastScan = [pscustomobject]@{ Context = [pscustomobject]@{ Source = 'Local' }; Results = @() }
            Test-GuardianOfferShown | Should Be $true
            $script:LastScan = [pscustomobject]@{ Context = [pscustomobject]@{ Source = 'Remote' }; Results = @() }
            Test-GuardianOfferShown | Should Be $false
        }
        finally { $script:LastScan = $saved }
    }
    It 'the results set it each time they are shown' {
        (Get-Command Show-ScanResults).Definition | Should Match 'Update-GuardianOffer'
    }
    It 'its face: the mascot''s calm green frame' {
        $path = Get-GuardianOfferImagePath
        $path | Should Match 'assets\\guardian\\green_march\\f_\d{3}\.png$'
        Test-Path -LiteralPath $path | Should Be $true
        Get-GuardianOfferImagePath -Root 'C:\nowhere' | Should Be $null
    }
    It 'Freemius only: no other payment provider, no purchase inside the app (payment happens on Freemius'' own page, step 4b)' {
        foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'src') -Recurse -File -Include *.ps1, *.xaml, *.cs) {
            Get-Content -LiteralPath $file.FullName -Raw | Should Not Match '(?i)paddle\.com|stripe\.com|\bpurchase\b'          # (Get-LicenceFacts reads the Windows / Office licence: a check, not this)
        }
    }
}

Describe 'Guardian offer: the tag on the driver installs' {
    It 'exactly the driver installs carry "PRO - Guardian" - the safe driver installation, part of the subscription' {
        @($script:GuardianOfferFixIds | Sort-Object) -join ',' | Should Be 'installAllDriverUpdates,installDeviceDriver,installDriverUpdate'
        foreach ($id in $script:GuardianOfferFixIds) {
            $button = New-FixButton -Fix $script:FixRegistry[$id] -ResultId 'x'
            $tags = @($button.Content.Children | Where-Object { $_ -is [Windows.Controls.Border] -and $_.Tag -eq 'GuardianTag' })
            $tags.Count | Should Be 1
        }
    }
    It 'no other button gets it (the free fixes and tools are not marked)' {
        foreach ($id in 'scanHardware', 'openDeviceManager', 'findDeviceDriver', 'cleanTemp') {
            if (-not $script:FixRegistry[$id]) { continue }
            $button = New-FixButton -Fix $script:FixRegistry[$id] -ResultId 'x'
            @($button.Content.Children | Where-Object { $_ -is [Windows.Controls.Border] -and $_.Tag -eq 'GuardianTag' }).Count | Should Be 0
        }
    }
    It 'the tag only informs: the free scan still finds the drivers, nothing is hidden behind it' {
        $saved = @{ Facts = $script:CheckFacts; Step = $script:DriverStep; Last = $script:LastScan }
        try {
            # a driver update offered: its card and its install button are offered exactly as before (no licence check)
            $script:CheckFacts = @{ driverupdates = [pscustomobject]@{ Online = $true; Error = $null; ResultCode = 2; InstalledError = $null
                    Updates = @([pscustomobject]@{ Id = '11111111-1111-1111-1111-111111111111'; Title = 'Contoso - System - 2.0'; Model = 'Device'; Manufacturer = 'Contoso'; Provider = 'Contoso'
                            Class = 'System'; HardwareId = 'PCI\VEN_1'; Version = '2.0'; Date = (Get-Date '2025-03-10'); Current = $null }) } }
            $card = @(ConvertTo-DriverUpdateResults -Facts $script:CheckFacts['driverupdates'])[0]
            @(Get-OfferedFixes -Result $card | ForEach-Object Id) -contains 'installDriverUpdate' | Should Be $true
        }
        finally { $script:CheckFacts = $saved.Facts; $script:DriverStep = $saved.Step; $script:LastScan = $saved.Last }
    }
}

Describe 'Guardian offer: the words of the Premium screen (English and Ukrainian)' {
    $en = Get-PremiumTexts -Code 'en'
    $uk = Get-PremiumTexts -Code 'uk'
    It 'every text there in both languages, the same keys' {
        @($en).Count | Should BeGreaterThan 20
        @($en).Count | Should Be @($uk).Count
        foreach ($t in @($en) + @($uk)) { $t | Should Not BeNullOrEmpty; $t | Should Not Match '^premium\.|^fix\.' }
    }
    It 'never sells on fear: no danger, threat or alarm' {
        ($en -join ' ') | Should Not Match '(?i)danger|at risk|threat|alarm|urgent|hurry|before it is too late|attack|infect|critical'
        ($uk -join ' ') | Should Not Match '(?i)небезпец|загроз|тривог|терміново|поспішайте|поки не пізно|атак|зараж|критичн'
    }
    It 'the moved texts are there: "Close"; the old "could not be turned on" of the manual start is gone' {
        Get-Text -Key 'premium.close' | Should Be 'Close'
        Get-Text -Key 'premium.startFailed.text' -Optional | Should BeNullOrEmpty
        Set-Language -Code 'uk'
        try {
            Get-Text -Key 'premium.close' | Should Be 'Закрити'        }
        finally { Set-Language -Code 'en' }
    }
}
