. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Switching the language (EN <-> UA) with many result cards on screen must not freeze the window. It took ~40 s with 94
# cards ("Not Responding", a white window on a click, the title showing "PC Scanner {version}"): every one of the ~3800
# texts was set into the window's resources one by one, and WPF walked the whole window for each. Now the texts are one
# dictionary replaced as a whole, and the cards change a few at a time on later dispatcher turns.

Describe 'Language switch: the window''s texts are one dictionary, replaced as a whole' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Dictionary = $script:UiTextDictionary }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:UiTextDictionary = $null

    try {
        It 'the texts sit in one merged dictionary; a second update replaces it, never adds another' {
            Update-UiStrings
            $first = $script:UiTextDictionary
            $merged = $script:UI.Root.Resources.MergedDictionaries
            $merged.Contains($first) | Should Be $true
            $count = $merged.Count
            Update-UiStrings
            $merged.Count | Should Be $count
            $merged.Contains($first) | Should Be $false
            $merged.Contains($script:UiTextDictionary) | Should Be $true
        }
        It 'no text is set into the window''s own dictionary (one change per update, not ~3800)' {
            Update-UiStrings
            @($script:UI.Root.Resources.Keys) -contains 'app.windowTitle' | Should Be $false      # its own keys: only styles and brushes
            @($script:UI.Root.Resources.Keys | Where-Object { $script:Strings.ContainsKey([string]$_) }).Count | Should Be 0
            $script:UI.Root.Resources['app.windowTitle'] | Should Be 'PC Scanner 1.2'      # found through it
        }
        It 'the title is always "PC Scanner 1.2", never "{version}" - in both languages' {
            foreach ($code in 'uk', 'en') {
                Set-Language -Code $code
                Update-UiStrings
                $script:UI.Root.Title | Should Be 'PC Scanner 1.2'
                $script:UiTextDictionary['app.windowTitle'] | Should Not Match '\{'
            }
        }
        It 'a dialog that merges the window''s resources follows the new language' {
            Set-Language -Code 'en'
            Update-UiStrings
            $dialog = New-Object Windows.Window
            $dialog.Resources.MergedDictionaries.Add($script:UI.Root.Resources)
            $text = New-Object Windows.Controls.TextBlock
            $text.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, 'health.caption')
            $dialog.Content = $text
            $text.Text | Should Be 'PC health score'
            try {
                Set-Language -Code 'uk'
                Update-UiStrings
                $text.Text | Should Be (Get-Text -Key 'health.caption')
                $text.Text | Should Not Be 'PC health score'
            }
            finally { Set-Language -Code 'en'; $dialog.Close() }
        }
    }
    finally { $script:UI = $saved.UI; $script:UiTextDictionary = $saved.Dictionary; Set-Language -Code 'en' }
}

Describe 'Language switch: many cards, and the window keeps answering' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Last = $script:LastScan; Dictionary = $script:UiTextDictionary; Demo = $script:DemoMode; Status = $script:ScanStatus }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:UiTextDictionary = $null
    $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
    Set-Language -Code 'en'
    Update-UiStrings
    Mock Initialize-ToolsPanel { }
    Mock Update-BatchButton { }
    Mock Save-Settings { }

    # 40 cards from the demo results (each check's own cards, numbered so their ids differ)
    $script:DemoMode = $true
    $demo = @(foreach ($check in $script:CheckRegistry) { Get-DemoResults -CheckId $check.Id })
    $script:DemoMode = $false
    $results = @(for ($i = 0; $i -lt 40; $i++) { $copy = $demo[$i % $demo.Count].PSObject.Copy(); $copy.Id = "$($copy.Id)-$i"; $copy })
    $script:LastScan = [pscustomobject]@{ Context = $null; Results = $results; Profile = 'work'; Mode = 'Full'; Started = (Get-Date); Finished = (Get-Date) }
    Show-ScanResults -Results $results
    $titleOf = { param($Card) (@($Card.FindName('TitleText').Inlines | ForEach-Object Text)) -join '' }
    $wait = {
        $clock = [Diagnostics.Stopwatch]::StartNew()
        while ($script:LanguageSwitching -and $clock.ElapsedMilliseconds -lt 60000) { $script:UI.Root.Dispatcher.Invoke([Action] { }, 'SystemIdle') }
    }

    try {
        It 'the switch returns at once: the window''s texts are new, the cards follow in steps, with "Switching the language..."' {
            @(Get-ResultCards).Count | Should Be 40
            $last = @(Get-ResultCards)[39]
            $before = & $titleOf $last
            $clock = [Diagnostics.Stopwatch]::StartNew()
            Switch-Language -Code 'uk'
            $clock.ElapsedMilliseconds | Should BeLessThan 5000      # was ~40 s with 94 cards
            $script:LanguageSwitching | Should Be $true
            $script:UI.ScanStepText.Text | Should Be 'Перемикаю мову...'
            $script:UI.LangEn.IsEnabled | Should Be $false
            $script:UI.LangUk.IsEnabled | Should Be $false
            $script:UI.Root.Title | Should Be 'PC Scanner 1.2'
            & $titleOf $last | Should Be $before                  # not all the cards in one go on the UI thread
            & $wait
            $script:LanguageSwitching | Should Be $false
            & $titleOf $last | Should Be (Get-ResultText -Result $last.Tag -Field 'title')
            & $titleOf $last | Should Not Be $before
        }
        It 'afterwards everything is as before: buttons on, normal cursor, the status line cleared, every card in Ukrainian' {
            $script:UI.LangEn.IsEnabled | Should Be $true
            $script:UI.LangUk.IsEnabled | Should Be $true
            $script:UI.Root.Cursor | Should BeNullOrEmpty
            $script:UI.ScanStepText.Text | Should Be ''
            foreach ($card in @(Get-ResultCards)) { & $titleOf $card | Should Be (Get-ResultText -Result $card.Tag -Field 'title') }
        }
        It 'a status that was shown before comes back' {
            Set-ScanStatus -Key 'scan.done' -Arguments @{ checks = 3; total = 40; seconds = 2.0 }
            $shown = $script:UI.ScanStepText.Text
            Switch-Language -Code 'en'
            & $wait
            $script:UI.ScanStepText.Text | Should Be (Get-Text -Key 'scan.done' -Arguments @{ checks = 3; total = 40; seconds = 2.0 })
            $script:UI.ScanStepText.Text | Should Not Be $shown                     # in English now
        }
        It 'no scan starts while the cards are switching' {
            Mock Get-ScanTransport { throw 'must not be reached' }
            $script:LanguageSwitching = $true
            try { { Start-Scan } | Should Not Throw }
            finally { $script:LanguageSwitching = $false }
            Assert-MockCalled Get-ScanTransport -Times 0 -Scope It
        }
        It 'a second switch while one runs is ignored (the buttons are off anyway)' {
            Switch-Language -Code 'uk'
            Switch-Language -Code 'en'
            $script:Language | Should Be 'uk'
            & $wait
            Switch-Language -Code 'en'
            & $wait
            $script:Language | Should Be 'en'
        }
    }
    finally {
        $script:UI = $saved.UI; $script:LastScan = $saved.Last; $script:UiTextDictionary = $saved.Dictionary
        $script:DemoMode = $saved.Demo; $script:ScanStatus = $saved.Status; $script:LanguageSwitching = $false
        Set-Language -Code 'en'
    }
}

Describe 'Language switch: without result cards nothing waits' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Dictionary = $script:UiTextDictionary }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:UiTextDictionary = $null
    Set-Language -Code 'en'
    Update-UiStrings
    Mock Save-Settings { }
    try {
        It 'done at once, nothing left switching' {
            Switch-Language -Code 'uk'
            $script:LanguageSwitching | Should Be $false
            $script:UI.LangEn.IsEnabled | Should Be $true
            $script:UI.Root.Title | Should Be 'PC Scanner 1.2'
        }
    }
    finally { $script:UI = $saved.UI; $script:UiTextDictionary = $saved.Dictionary; Set-Language -Code 'en' }
}
