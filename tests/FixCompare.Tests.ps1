. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Before / after a fix: "Fixed N of M", what is OK now and what is left (Fixes.ps1, Set-FixCompare).

function New-Card {
    param([string]$Id, [string]$Severity, [string]$CheckId = 'security', [string]$TextKey = 'secSmb1Server')
    New-ScanResult -CheckId $CheckId -Id $Id -Severity $Severity -TextKey $TextKey -Source Live
}

Describe 'Before / after: Get-FixComparison (counting)' {
    It 'all fixed: N of N' {
        $before = @((New-Card a Critical), (New-Card b Warning), (New-Card c Warning))
        $after = @((New-Card a OK), (New-Card b OK), (New-Card c Info))
        $c = Get-FixComparison -Before $before -After $after
        $c.Fixed | Should Be 3
        $c.Total | Should Be 3
        $c.Remaining | Should Be 0
        $c.Kind | Should Be 'all'
    }
    It 'part failed: the right N, M and K' {
        $before = @((New-Card a Critical), (New-Card b Warning), (New-Card c Warning), (New-Card d Critical))
        $after = @((New-Card a OK), (New-Card b Warning), (New-Card c OK), (New-Card d Critical))
        $c = Get-FixComparison -Before $before -After $after
        $c.Fixed | Should Be 2
        $c.Total | Should Be 4
        $c.Remaining | Should Be 2
        $c.Kind | Should Be 'partial'
        (@($c.Items | Where-Object { $_.State -eq 'remains' } | ForEach-Object Id) -join ',') | Should Be 'b,d'
    }
    It 'nothing changed: 0 fixed, all left' {
        $before = @((New-Card a Critical), (New-Card b Warning))
        $c = Get-FixComparison -Before $before -After $before
        $c.Fixed | Should Be 0
        $c.Remaining | Should Be 2
        $c.Kind | Should Be 'none'
    }
    It 'a problem card gone after a re-check that worked = fixed' {
        $c = Get-FixComparison -Before @(New-Card a Warning) -After @(New-Card other OK)
        $c.Kind | Should Be 'all'
    }
    It 'a check that could not run again is never claimed as fixed' {
        $failedCheck = New-Card 'security-error' Unknown
        (Get-FixComparison -Before @(New-Card a Warning) -After @($failedCheck)).Items[0].State | Should Be 'unverified'
        (Get-FixComparison -Before @(New-Card a Warning) -After @(New-Card a Unknown)).Items[0].State | Should Be 'unverified'
        (Get-FixComparison -Before @(New-Card a Warning) -After @($failedCheck)).Fixed | Should Be 0
    }
    It 'only problems count; a card offered by two fixes counts once' {
        $c = Get-FixComparison -Before @((New-Card a Warning), (New-Card a Warning), (New-Card ok OK), (New-Card i Info)) -After @(New-Card a OK)
        $c.Total | Should Be 1
    }
    It 'no problem to compare = empty (no card)' {
        (Get-FixComparison -Before @() -After @(New-Card a OK)).Kind | Should Be 'empty'
        (Get-FixComparison -Before $null -After $null).Total | Should Be 0
    }
}

Describe 'Before / after: the headline (UA / EN)' {
    $text = {
        param($Comparison, [string]$Language)
        Set-Language -Code $Language
        try { $t = Get-FixComparisonTitle -Comparison $Comparison; Get-Text -Key $t.Key -Arguments $t.Arguments }
        finally { Set-Language -Code 'en' }
    }
    $all3 = Get-FixComparison -Before @((New-Card a Critical), (New-Card b Warning), (New-Card c Warning)) -After @()
    $partial = Get-FixComparison -Before @((New-Card a Critical), (New-Card b Warning), (New-Card c Warning)) -After @((New-Card b Warning))
    $none = Get-FixComparison -Before @((New-Card a Critical), (New-Card b Warning)) -After @((New-Card a Critical), (New-Card b Warning))

    It 'all fixed' {
        & $text $all3 'uk' | Should Be '✅ Виправлено всі 3 проблеми'
        & $text $all3 'en' | Should Be '✅ All 3 problems fixed'
        (Get-FixComparisonTitle -Comparison $all3).Brush | Should Be 'OKBrush'
        & $text (Get-FixComparison -Before @(New-Card a Warning) -After @()) 'uk' | Should Be '✅ Проблему виправлено'
    }
    It 'part failed' {
        & $text $partial 'uk' | Should Be 'Виправлено 2 з 3 · лишилось 1 (подивіться нижче)'
        & $text $partial 'en' | Should Be 'Fixed 2 of 3 · 1 left (see below)'
        (Get-FixComparisonTitle -Comparison $partial).Brush | Should Be 'WarningBrush'
    }
    It 'nothing changed' {
        & $text $none 'uk' | Should Be 'Нічого не виправлено · лишилось 2 з 2 (подивіться нижче)'
        & $text $none 'en' | Should Be 'Nothing fixed · 2 of 2 left (see below)'
        (Get-FixComparisonTitle -Comparison $none).Brush | Should Be 'CriticalBrush'
    }
    It 'Ukrainian plural forms' {
        (@(1, 2, 4, 5, 11, 12, 14, 21, 22, 25, 111) | ForEach-Object { Get-PluralForm -Count $_ -Language 'uk' }) -join ',' |
            Should Be 'one,few,few,many,many,many,many,one,few,many,many'
        Get-PluralForm -Count 1 -Language 'en' | Should Be 'one'
        Get-PluralForm -Count 7 -Language 'en' | Should Be 'many'
    }
}

Describe 'Before / after: the card above the results' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Compare = $script:FixCompare }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $before = @((New-Card a Critical), (New-Card b Warning -CheckId network -TextKey netDnsBroken))
    $after = @((New-Card a OK), (New-Card b Warning -CheckId network -TextKey netDnsBroken))

    It 'shows the headline, what fixed and what is left; follows a language switch' {
        Set-FixCompare -FixId 'enableFirewall' -Before $before -After $after
        $script:UI.FixCompare.Visibility | Should Be 'Visible'
        $script:UI.FixCompareTitle.Text | Should Be 'Fixed 1 of 2 · 1 left (see below)'
        $script:UI.FixCompareSubtitle.Text | Should Match ([regex]::Escape((Get-Text -Key 'fixes.enableFirewall.title')))
        $lines = @($script:UI.FixCompareList.Children | ForEach-Object { ($_.Inlines | ForEach-Object { $_.Text }) -join '' })
        $lines.Count | Should Be 2
        $lines[0] | Should Match '^Fixed'
        $lines[1] | Should Match '^Still there'
        Set-Language -Code 'uk'
        try {
            Update-FixCompare
            $script:UI.FixCompareTitle.Text | Should Be 'Виправлено 1 з 2 · лишилось 1 (подивіться нижче)'
        }
        finally { Set-Language -Code 'en'; Update-FixCompare }
    }
    It '"Fix all safe issues" says so' {
        Set-FixCompare -FixId 'fixAllSafe' -Before $before -After @()
        $script:UI.FixCompareSubtitle.Text | Should Match 'Fix all safe issues'
        $script:UI.FixCompareTitle.Text | Should Be '✅ All 2 problems fixed'
    }
    It 'nothing to compare, the close button, a new scan: no card' {
        Set-FixCompare -FixId 'enableFirewall' -Before @(New-Card a OK) -After @()
        $script:UI.FixCompare.Visibility | Should Be 'Collapsed'
        Set-FixCompare -FixId 'enableFirewall' -Before $before -After $after
        Hide-FixCompare
        $script:UI.FixCompare.Visibility | Should Be 'Collapsed'
        (Get-Command Register-UiEvents).Definition | Should Match 'FixCompareClose\.add_Click\(\{ Invoke-UiAction \{ Hide-FixCompare \} \}\)'
        (Get-Command Start-Scan).Definition | Should Match 'Hide-FixCompare'
    }
    $script:UI = $saved.UI; $script:FixCompare = $saved.Compare
}

Describe 'Before / after: "Fix all safe issues" compares after its re-check, and the health score is counted from it' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Last = $script:LastScan; Compare = $script:FixCompare; History = $script:FixHistory; Outcomes = $script:FixOutcomes; Banner = $script:FixBannerState; Batch = $script:BatchSummary; Scanning = $script:IsScanning }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
    $script:IsScanning = $false
    Mock Write-ActionLog { }
    Mock Save-FixOutput { $null }

    It 'two problems before, one OK after: Fixed 1 of 2, the score from the results after' {
        $before = @((New-Card 'sec-a' Critical), (New-Card 'sec-b' Warning))
        $afterResults = @((New-Card 'sec-a' OK), (New-Card 'sec-b' Warning))
        $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Local -Elevated $true); Results = $afterResults }   # the re-check already replaced the cards
        $script:FixHistory = New-Object System.Collections.Generic.List[object]
        $script:FixOutcomes = @{}
        $script:FixBannerState = @{ FixId = 'fixAllSafe' }
        $fix = @($script:FixRegistry.Values | Where-Object { $_.CheckId -eq 'security' })[0]
        $items = @(
            [pscustomobject]@{ Fix = $fix; ResultIds = @('sec-a'); Command = 'x'; Run = [pscustomobject]@{ Success = $true; Steps = @() }; Started = (Get-Date); RunError = $null; Outcome = $null }
            [pscustomobject]@{ Fix = $fix; ResultIds = @('sec-b'); Command = 'y'; Run = [pscustomobject]@{ Success = $true; Steps = @() }; Started = (Get-Date); RunError = $null; Outcome = $null }
        )
        Complete-Batch -Context @{ Items = $items; Started = (Get-Date); Fresh = @{ security = $afterResults }; Before = $before }

        $script:FixCompare.FixId | Should Be 'fixAllSafe'
        $script:FixCompare.Comparison.Fixed | Should Be 1
        $script:FixCompare.Comparison.Total | Should Be 2
        $script:UI.FixCompare.Visibility | Should Be 'Visible'
        $script:HealthScore | Should Be (Get-HealthScore -Warning 1)      # 96: after, not before (81)
        $script:FixOutcomes['sec-a'] | Should Be 'fixed'                  # the card itself is marked
        $script:FixOutcomes['sec-b'] | Should Be 'still'
    }
    $script:UI = $saved.UI; $script:LastScan = $saved.Last; $script:FixCompare = $saved.Compare; $script:FixHistory = $saved.History
    $script:FixOutcomes = $saved.Outcomes; $script:FixBannerState = $saved.Banner; $script:BatchSummary = $saved.Batch; $script:IsScanning = $saved.Scanning
}
