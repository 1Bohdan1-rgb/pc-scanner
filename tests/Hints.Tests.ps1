. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# "Why it matters" / "What to do next" on every result card, and tooltips for technical terms.

$script:HintLangs = @{}
foreach ($code in 'en', 'uk') {
    $script:HintLangs[$code] = Get-Content (Join-Path $script:RepoRoot "src\lang\$code.json") -Raw -Encoding UTF8 | ConvertFrom-Json
}

Describe 'Card hints: why it matters / what to do next' {
    $maxLength = 130
    foreach ($code in 'en', 'uk') {
        $results = @($script:HintLangs[$code].result.PSObject.Properties)
        It "${code}: every result has both lines" {
            @($results | Where-Object { -not $_.Value.whyLine -or -not $_.Value.next } | ForEach-Object Name) -join ', ' | Should Be ''
        }
        It "${code}: one short line each, no line breaks" {
            $bad = foreach ($r in $results) {
                foreach ($line in $r.Value.whyLine, $r.Value.next) { if ($line.Length -gt $maxLength -or $line -match '[\r\n]') { "$($r.Name) ($($line.Length))" } }
            }
            @($bad) -join ', ' | Should Be ''
        }
        It "${code}: the only placeholder is a tool that exists (values may be missing on a card)" {
            $bad = foreach ($r in $results) {
                foreach ($line in $r.Value.whyLine, $r.Value.next) {
                    foreach ($m in [regex]::Matches($line, '\{([^}]+)\}')) {
                        $name = $m.Groups[1].Value
                        if (-not $name.StartsWith('tool:') -or -not $script:FixRegistry.Contains($name.Substring(5))) { "$($r.Name): $name" }
                    }
                }
            }
            @($bad) -join ', ' | Should Be ''
        }
    }
    It 'a card reads both lines in the current language' {
        $card = New-ScanResult -CheckId security -Severity Critical -TextKey secSmb1Server
        Get-ResultText $card 'whyLine' | Should Match 'WannaCry'
        Get-ResultText $card 'next' | Should Match 'Turn off SMBv1'      # {tool:disableSmb1} is the fix's own title
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'next' | Should Match 'перезавантажте' } finally { Set-Language -Code 'en' }
    }
    It 'every demo card has them too' {
        $keys = [regex]::Matches((Get-Content $script:Paths.DemoData -Raw -Encoding UTF8), '"[tT]extKey"\s*:\s*"(\w+)"') | ForEach-Object { $_.Groups[1].Value }
        @($keys).Count | Should BeGreaterThan 0
        @($keys | Where-Object { -not $script:HintLangs.en.result.$_.next }) -join ', ' | Should Be ''
    }
}

Describe 'Tooltips for technical terms' {
    It 'both languages have a one-line tip for every term' {
        foreach ($code in 'en', 'uk') {
            foreach ($g in $script:HintLangs[$code].glossary.PSObject.Properties) {
                @($g.Value.terms).Count | Should BeGreaterThan 0
                $g.Value.tip | Should Not BeNullOrEmpty
                $g.Value.tip.Length -le 100 | Should Be $true
                $g.Value.tip | Should Not Match '[\r\n{]'
            }
        }
    }
    It 'the terms the request names are explained in both languages' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($term in 'SMBv1', 'DNS', 'UAC', 'RDP', 'NLA', 'TPM', 'BitLocker', 'VPN', 'WHEA', 'MDM') {
                    @(Split-TermText -Text "x $term y" | Where-Object Tip).Count | Should Be 1
                }
            }
            finally { Set-Language -Code 'en' }
        }
    }
    It 'cuts the text without losing a character, and marks only the term' {
        $parts = @(Split-TermText -Text 'Turn off SMBv1 now.')
        ($parts | ForEach-Object Text) -join '' | Should Be 'Turn off SMBv1 now.'
        @($parts | Where-Object Tip | ForEach-Object Text) | Should Be 'SMBv1'
        $parts[0].Tip | Should Be $null
        @(Split-TermText -Text '').Count | Should Be 0
        @(Split-TermText -Text $null).Count | Should Be 0
    }
    It 'a term is marked only the first time in a text, its other forms included' {
        @(Split-TermText -Text 'DNS, DNS and DNS' | Where-Object Tip).Count | Should Be 1
        @(Split-TermText -Text 'A driver, then two drivers' | Where-Object Tip).Count | Should Be 1
        @(Split-TermText -Text 'SMBv1 and DNS' | Where-Object Tip).Count | Should Be 2
    }
    It 'only whole words count, in Ukrainian too' {
        @(Split-TermText -Text 'ADNSX undrivers' | Where-Object Tip).Count | Should Be 0
        Set-Language -Code 'uk'
        try {
            @(Split-TermText -Text 'кешування' | Where-Object Tip).Count | Should Be 0
            @(Split-TermText -Text 'Кеш Teams' | Where-Object Tip).Count | Should Be 1
        }
        finally { Set-Language -Code 'en' }
    }
    It 'acronyms keep their case: "bits" and "smart" are ordinary words' {
        @(Split-TermText -Text 'a few bits, a smart idea' | Where-Object Tip).Count | Should Be 0
        @(Split-TermText -Text 'BITS and SMART' | Where-Object Tip).Count | Should Be 2
    }
    It 'the glossary follows a language switch' {
        Set-Language -Code 'uk'
        try { @(Split-TermText -Text 'DNS' | Where-Object Tip)[0].Tip | Should Match 'телефонна' } finally { Set-Language -Code 'en' }
        @(Split-TermText -Text 'DNS' | Where-Object Tip)[0].Tip | Should Match 'phone book'
    }
}

Describe 'A real result card (WPF)' {
    Add-Type -AssemblyName PresentationFramework
    $script:CardXamlText = Get-Content (Join-Path $script:RepoRoot 'src\ui\ResultCard.xaml') -Raw -Encoding UTF8
    $newCard = { param($Severity, $Key) New-ResultCard -Result (New-ScanResult -CheckId security -Severity $Severity -TextKey $Key -Source Mock) }
    $inlineText = { param($Element) @($Element.Inlines | ForEach-Object Text) -join '' }     # TextBlock.Text stays empty once it has inlines

    It 'problem cards always show the lines, OK and Info cards when expanded' {
        (& $newCard Critical secSmb1Server).FindName('HintPanel').Visibility | Should Be 'Visible'
        (& $newCard Warning secSmb1Client).FindName('HintPanel').Visibility | Should Be 'Visible'
        (& $newCard Unknown checkFailed).FindName('HintPanel').Visibility | Should Be 'Visible'
        foreach ($sev in 'OK', 'Info') {
            $card = & $newCard $sev secSmb1Off
            $card.FindName('HintPanel').Visibility | Should Be 'Collapsed'
            Switch-CardExpanded -Card $card
            $card.FindName('HintPanel').Visibility | Should Be 'Visible'
            Switch-CardExpanded -Card $card
            $card.FindName('HintPanel').Visibility | Should Be 'Collapsed'
        }
    }
    It 'a term in the title carries its tooltip, and the visible text stays the same' {
        $card = & $newCard Critical secSmb1Server
        $title = $card.FindName('TitleText')
        & $inlineText $title | Should Be 'SMBv1 server is on'
        $run = @($title.Inlines)[0]
        $run.Text | Should Be 'SMBv1'
        $run.ToolTip | Should Match 'WannaCry'
        $run.TextDecorations.Count | Should Be 1
    }
    It 'a language switch fills the card again, without doubling the text' {
        $card = & $newCard Critical secSmb1Server
        Set-Language -Code 'uk'
        try {
            Update-ResultCardText -Card $card
            & $inlineText $card.FindName('TitleText') | Should Be 'Сервер SMBv1 увімкнено'
            & $inlineText $card.FindName('HintNextSpan') | Should Match 'перезавантажте ПК'
        }
        finally { Set-Language -Code 'en' }
    }
    It 'a result without the longer explanation hides that section, not its caption alone' {
        (& $newCard OK usrTempOK).FindName('WhySection').Visibility | Should Be 'Collapsed'
        (& $newCard Critical secSmb1Server).FindName('WhySection').Visibility | Should Be 'Visible'
    }
}
