. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# 1.2: "What's new" - a card shown ONCE after an update to a newer version, never at a clean install
# (src\setup\WhatsNew.ps1, src\ui\WhatsNewDialog.xaml). settings.json "lastSeenVersion" remembers it.

Add-Type -AssemblyName PresentationFramework

Describe "What's new: when it is shown (Get-WhatsNewAction)" {
    It 'a clean install (no settings.json yet): not shown, only remembered' {
        Get-WhatsNewAction -Current '1.2.0' -LastSeen '' -SettingsExisted $false | Should Be 'remember'
    }
    It 'an update from 1.1 (settings.json there, no lastSeenVersion yet): shown' {
        Get-WhatsNewAction -Current '1.2.0' -LastSeen '' -SettingsExisted $true | Should Be 'show'
    }
    It 'an update from a version that remembered it (1.2 -> 1.3): shown' {
        Get-WhatsNewAction -Current '1.3.0' -LastSeen '1.2.0' -SettingsExisted $true | Should Be 'show'
        Get-WhatsNewAction -Current '2.0.0' -LastSeen '1.2.0' -SettingsExisted $true | Should Be 'show'
    }
    It 'already seen for this version: not again' {
        Get-WhatsNewAction -Current '1.2.0' -LastSeen '1.2.0' -SettingsExisted $true | Should Be 'none'
    }
    It 'a fix of the same version (1.2 -> 1.2.1): not shown, only remembered' {
        Get-WhatsNewAction -Current '1.2.1' -LastSeen '1.2.0' -SettingsExisted $true | Should Be 'remember'
    }
    It 'an older version started (downgrade): not shown' {
        Get-WhatsNewAction -Current '1.2.0' -LastSeen '1.3.0' -SettingsExisted $true | Should Be 'remember'
    }
    It 'a broken lastSeenVersion counts as none' {
        Get-WhatsNewAction -Current '1.2.0' -LastSeen 'garbage' -SettingsExisted $true | Should Be 'show'
        Get-WhatsNewAction -Current '1.2.0' -LastSeen 'garbage' -SettingsExisted $false | Should Be 'remember'
    }
    It 'demo mode: never' {
        Get-WhatsNewAction -Current '1.2.0' -LastSeen '' -SettingsExisted $true -Demo $true | Should Be 'none'
    }
}

Describe "What's new: once, then never again until the next update (settings.json)" {
    $savedExtra = $script:SettingsExtra
    $savedDemo = $script:DemoMode
    $script:DemoMode = $false
    Mock Write-Log { }
    BeforeEach {
        Remove-Item -LiteralPath $script:Paths.Settings -ErrorAction SilentlyContinue
        $script:WhatsNewShow = $null
        $script:WhatsNewOpen = $false
    }

    # one start of the app, as Initialize-App does it: settings.json read, then decided; the card "shown" by a stand-in
    function Invoke-TestStart {
        param([string]$Version)
        $script:AppVersion = $Version
        $settings = Get-Settings
        $script:SettingsExtra = $settings.extra
        $script:Profile = $settings.profile      # as Initialize-App: Save-Settings writes it back
        $script:TestShown = 0
        $action = Initialize-WhatsNew -SettingsExisted ([bool]$settings.existed) -Show { $script:TestShown++ }
        [void](Invoke-WhatsNew)
        @{ Action = $action; Shown = $script:TestShown }
    }

    $savedVersion = $script:AppVersion
    $savedProfile = $script:Profile
    try {
        It 'a clean install: no card, and the version is remembered at once' {
            $start = Invoke-TestStart -Version '1.2.0'
            $start.Action | Should Be 'remember'
            $start.Shown | Should Be 0
            (Get-Content -LiteralPath $script:Paths.Settings -Raw | ConvertFrom-Json).lastSeenVersion | Should Be '1.2.0'
            (Invoke-TestStart -Version '1.2.0').Shown | Should Be 0      # and the next start: nothing either
        }
        It 'an update from 1.1: shown once; closed = remembered; the next start shows nothing' {
            # what 1.1 left: settings.json with its language and shortcut, no lastSeenVersion
            '{ "language": "uk", "profile": "home", "desktopShortcut": "created" }' | Set-Content -LiteralPath $script:Paths.Settings -Encoding UTF8
            $first = Invoke-TestStart -Version '1.2.0'
            $first.Action | Should Be 'show'
            $first.Shown | Should Be 1
            $saved = Get-Content -LiteralPath $script:Paths.Settings -Raw | ConvertFrom-Json
            $saved.lastSeenVersion | Should Be '1.2.0'
            $saved.desktopShortcut | Should Be 'created'      # the other settings stay
            $saved.profile | Should Be 'home'
            $second = Invoke-TestStart -Version '1.2.0'
            $second.Action | Should Be 'none'
            $second.Shown | Should Be 0
        }
        It 'the next update shows it again, once' {
            '{ "language": "en", "lastSeenVersion": "1.2.0" }' | Set-Content -LiteralPath $script:Paths.Settings -Encoding UTF8
            (Invoke-TestStart -Version '1.3.0').Shown | Should Be 1
            (Invoke-TestStart -Version '1.3.0').Shown | Should Be 0
        }
        It 'the card fails to open: still remembered (no loop at every start)' {
            '{ "language": "en" }' | Set-Content -LiteralPath $script:Paths.Settings -Encoding UTF8
            $script:AppVersion = '1.2.0'
            $settings = Get-Settings
            $script:SettingsExtra = $settings.extra
            [void](Initialize-WhatsNew -SettingsExisted $true -Show { throw 'no window' })
            Invoke-WhatsNew | Should Be $true
            $script:WhatsNewOpen | Should Be $false
            (Get-Content -LiteralPath $script:Paths.Settings -Raw | ConvertFrom-Json).lastSeenVersion | Should Be '1.2.0'
        }
        It 'while it is to be shown, the automatic Guardian registration (UAC) waits for it' {
            '{ "language": "en" }' | Set-Content -LiteralPath $script:Paths.Settings -Encoding UTF8
            $script:AppVersion = '1.2.0'
            $script:SettingsExtra = (Get-Settings).extra
            [void](Initialize-WhatsNew -SettingsExisted $true -Show { })
            $script:WhatsNewOpen | Should Be $true
            (Get-Command Start-GuardianScheduleAuto).Definition | Should Match 'if \(\$script:WhatsNewOpen\) \{ return \}'
            [void](Invoke-WhatsNew)
            $script:WhatsNewOpen | Should Be $false
        }
    }
    finally {
        $script:AppVersion = $savedVersion
        $script:Profile = $savedProfile
        $script:SettingsExtra = $savedExtra
        $script:DemoMode = $savedDemo
        $script:WhatsNewShow = $null
        $script:WhatsNewOpen = $false
        Remove-Item -LiteralPath $script:Paths.Settings -ErrorAction SilentlyContinue
    }
}

Describe "What's new: the start wires it" {
    It 'Initialize-App decides it after the remote module (its server address is kept), the window shows it' {
        $init = (Get-Command Initialize-App).Definition
        $init | Should Match 'Initialize-WhatsNew -SettingsExisted'
        $init.IndexOf('Initialize-WhatsNew') | Should BeGreaterThan $init.IndexOf('Initialize-RemoteModule')
        (Get-Command Register-UiEvents).Definition | Should Match 'add_ContentRendered\(\{ Invoke-UiAction \{ Start-WhatsNewCard \} \}\)'
    }
}

Describe "What's new: the card (both languages)" {
    $saved = @{ UI = $script:UI; Language = $script:Language }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    try {
        foreach ($case in @(@{ Code = 'en'; Title = "What's new in 1.2"; Button = 'Got it' }, @{ Code = 'uk'; Title = 'Що нового у 1.2'; Button = 'Зрозуміло' })) {
            It "$($case.Code): the title with the version, the five points, the button" {
                Set-Language -Code $case.Code
                Update-UiStrings
                $ui = New-WhatsNewDialog
                $ui.WhatsNewTitle.Text | Should Be $case.Title
                $ui.WhatsNewList.Children.Count | Should Be 5
                $ui.WhatsNewList.Children[0].Children[1].Text | Should Be @(Get-Text -Key 'whatsNew.items')[0]
                $ui.WhatsNewClose.Content.Text | Should Be $case.Button
                $ui.WhatsNewClose.IsCancel | Should Be $true      # the X / Esc closes it as "Got it" does
            }
        }
        It 'the texts say nothing about how they were made' {
            foreach ($code in 'en', 'uk') {
                $json = Get-Content -LiteralPath (Join-Path $script:Paths.LangDir "$code.json") -Raw -Encoding UTF8 | ConvertFrom-Json
                ($json.whatsNew | ConvertTo-Json -Depth 3) | Should Not Match '\bAI\b|Claude|\bШІ\b'
            }
        }
    }
    finally {
        Set-Language -Code $saved.Language
        $script:UI = $saved.UI
    }
}
