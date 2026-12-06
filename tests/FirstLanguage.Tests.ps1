. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The language of the first start follows Windows: Ukrainian Windows = Ukrainian, any other = English. Once
# settings.json has a language (the EN / UA switch saves it), that one is used.

Describe 'Language at the first start' {
    It 'Windows in Ukrainian (uk-UA, uk): Ukrainian' {
        Get-DefaultLanguage -Culture 'uk-UA' | Should Be 'uk'
        Get-DefaultLanguage -Culture 'uk' | Should Be 'uk'
    }
    It 'any other Windows language: English' {
        foreach ($culture in 'en-US', 'en-GB', 'ru-RU', 'pl-PL', 'de-DE', '') { Get-DefaultLanguage -Culture $culture | Should Be 'en' }
    }
    It 'without a culture it reads this Windows'' display language' {
        $expected = if ([Globalization.CultureInfo]::CurrentUICulture.Name -like 'uk*') { 'uk' } else { 'en' }
        Get-DefaultLanguage | Should Be $expected
    }

    $path = $script:Paths.Settings
    $saved = if (Test-Path -LiteralPath $path) { [IO.File]::ReadAllText($path) } else { $null }
    try {
        It 'no settings.json yet: the language of Windows' {
            Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
            Mock Get-DefaultLanguage { 'uk' }
            (Get-Settings).language | Should Be 'uk'
        }
        It 'settings.json without a language: the language of Windows too' {
            [IO.File]::WriteAllText($path, '{ "profile": "home" }')
            Mock Get-DefaultLanguage { 'uk' }
            (Get-Settings).language | Should Be 'uk'
        }
        It 'a language chosen before wins, whatever Windows shows' {
            [IO.File]::WriteAllText($path, '{ "language": "en", "profile": "work" }')
            Mock Get-DefaultLanguage { 'uk' }
            (Get-Settings).language | Should Be 'en'
            [IO.File]::WriteAllText($path, '{ "language": "uk", "profile": "work" }')
            Mock Get-DefaultLanguage { 'en' }
            (Get-Settings).language | Should Be 'uk'
        }
        It 'the switch is still there and saves the choice' {
            $source = [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'src\PCScanner.ps1'))
            $source | Should Match ([regex]::Escape('$values = [ordered]@{ language = $script:Language; profile = $script:Profile }'))
            $source | Should Match ([regex]::Escape('Set-Language -Code $settings.language'))
        }
    }
    finally {
        if ($null -ne $saved) { [IO.File]::WriteAllText($path, $saved) } else { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    }
}
