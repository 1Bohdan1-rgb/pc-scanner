. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# "PC health score" above the counters: Get-HealthScore (the number) and Get-HealthGrade (colour band).

$script:Green  = [char]::ConvertFromUtf32(0x1F7E2)
$script:Yellow = [char]::ConvertFromUtf32(0x1F7E1)
$script:Red    = [char]::ConvertFromUtf32(0x1F534)

Describe 'Health score: Get-HealthScore' {
    It 'no critical and no warnings = 100' {
        Get-HealthScore -Critical 0 -Warning 0 | Should Be 100
        Get-HealthScore | Should Be 100
    }
    It 'a few critical findings lower the score' {
        $one = Get-HealthScore -Critical 1
        $three = Get-HealthScore -Critical 3
        $one | Should BeLessThan 100
        $three | Should BeLessThan $one
        $three | Should Be 55
    }
    It 'a critical finding costs more than a warning' {
        Get-HealthScore -Critical 1 | Should BeLessThan (Get-HealthScore -Warning 1)
        Get-HealthScore -Warning 2 | Should Be 92
    }
    It 'a scanned PC is never 0: the score stops at 15' {
        Get-HealthScore -Critical 10 | Should Be 15
        Get-HealthScore -Critical 50 -Warning 50 | Should Be 15
        Get-HealthScore -Critical 5 -Warning 3 | Should Be 15      # 100 - 75 - 12 = 13 -> 15
    }
    It 'warnings alone never make a PC red: together they take at most 40' {
        Get-HealthScore -Warning 10 | Should Be 60
        Get-HealthScore -Warning 25 | Should Be 60      # was 0 before the cap
        Get-HealthScore -Warning 200 | Should Be 60
        (Get-HealthGrade -Score (Get-HealthScore -Warning 100)).Level | Should Be 'Fair'
    }
    It 'a really troubled PC still reads "Needs attention"' {
        (Get-HealthGrade -Score (Get-HealthScore -Critical 4)).Level | Should Be 'Poor'          # 40
        (Get-HealthGrade -Score (Get-HealthScore -Critical 2 -Warning 10)).Level | Should Be 'Poor'   # 100 - 30 - 40 = 30
        (Get-HealthGrade -Score (Get-HealthScore -Critical 10)).Level | Should Be 'Poor'
    }
    It 'more findings never raise the score' {
        $last = 100
        foreach ($c in 0..8) {
            foreach ($w in 0..15) {
                $s = Get-HealthScore -Critical $c -Warning $w
                $s | Should Not BeGreaterThan (Get-HealthScore -Critical $c -Warning ([math]::Max(0, $w - 1)))
                $s | Should Not BeGreaterThan (Get-HealthScore -Critical ([math]::Max(0, $c - 1)) -Warning $w)
                $s | Should Not BeLessThan 15
            }
        }
    }
    It 'counts scan results: only Critical and Warning cost points' {
        $results = @(
            New-ScanResult -CheckId security -Severity Critical -TextKey secSmb1Server
            New-ScanResult -CheckId security -Severity Warning -TextKey secSmb1Server
            New-ScanResult -CheckId security -Severity Warning -TextKey secSmb1Server
            New-ScanResult -CheckId security -Severity OK -TextKey secSmb1Server
            New-ScanResult -CheckId security -Severity Info -TextKey secSmb1Server
            New-ScanResult -CheckId security -Severity Unknown -TextKey secSmb1Server
        )
        Get-HealthScore -Results $results | Should Be 77      # 100 - 15 - 2 * 4
    }
    It 'an empty result list = 100' {
        Get-HealthScore -Results @() | Should Be 100
    }
}

Describe 'Health score: incomplete scan (Get-HealthScoreGaps)' {
    It 'a complete, elevated scan has no gaps' {
        $results = @(New-ScanResult -CheckId security -Severity Warning -TextKey secSmb1Server)
        @(Get-HealthScoreGaps -Results $results -Context ([pscustomobject]@{ Elevated = $true })).Count | Should Be 0
        @(Get-HealthScoreGaps -Results @() -Context $null).Count | Should Be 0
    }
    It 'checks that could not run make the score approximate (and cost nothing)' {
        $results = @(
            New-ScanResult -CheckId security -Severity Unknown -TextKey secSmb1Server
            New-ScanResult -CheckId security -Severity Unknown -TextKey secSmb1Server
            New-ScanResult -CheckId security -Severity OK -TextKey secSmb1Server
        )
        $gaps = @(Get-HealthScoreGaps -Results $results -Context ([pscustomobject]@{ Elevated = $true }))
        $gaps.Count | Should Be 1
        $gaps[0].Reason | Should Be 'unknown'
        $gaps[0].Count | Should Be 2
        Get-HealthScore -Results $results | Should Be 100
    }
    It 'a scan without Administrator rights is approximate' {
        $gaps = @(Get-HealthScoreGaps -Results @() -Context ([pscustomobject]@{ Elevated = $false }))
        $gaps.Count | Should Be 1
        $gaps[0].Reason | Should Be 'notAdmin'
    }
    It 'demo mode never shows the score as approximate' {
        $results = @(New-ScanResult -CheckId security -Severity Unknown -TextKey secSmb1Server)
        $context = [pscustomobject]@{ Elevated = $false }
        @(Get-HealthScoreGaps -Results $results -Context $context -Demo $true).Count | Should Be 0
        # its only check gave nothing but "could not check": failed (no score at all), unknown cards, no Administrator rights
        (@(Get-HealthScoreGaps -Results $results -Context $context -Demo $false | ForEach-Object Reason) -join ',') | Should Be 'failed,unknown,notAdmin'
    }
    It 'the "approximate" captions exist in both languages' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($key in 'health.partialUnknown', 'health.partialNotAdmin') { $script:Strings.ContainsKey($key) | Should Be $true }
            }
            finally { Set-Language -Code 'en' }
        }
        Get-Text -Key 'health.partialUnknown' -Arguments @{ count = 3 } | Should Match '3 checks could not run'
    }
}

Describe 'Health score: Get-HealthGrade (thresholds)' {
    It '85 is green' {
        $g = Get-HealthGrade -Score 85
        $g.Emoji | Should Be $script:Green
        $g.Level | Should Be 'Good'
        $g.Brush | Should Be 'OKBrush'
    }
    It '60 is yellow' {
        $g = Get-HealthGrade -Score 60
        $g.Emoji | Should Be $script:Yellow
        $g.Level | Should Be 'Fair'
        $g.Brush | Should Be 'WarningBrush'
    }
    It '30 is red' {
        $g = Get-HealthGrade -Score 30
        $g.Emoji | Should Be $script:Red
        $g.Level | Should Be 'Poor'
        $g.Brush | Should Be 'CriticalBrush'
    }
    It 'band edges: 100/80 green, 79/50 yellow, 49/0 red' {
        foreach ($s in 100, 80) { (Get-HealthGrade -Score $s).Emoji | Should Be $script:Green }
        foreach ($s in 79, 50) { (Get-HealthGrade -Score $s).Emoji | Should Be $script:Yellow }
        foreach ($s in 49, 0) { (Get-HealthGrade -Score $s).Emoji | Should Be $script:Red }
    }
    It 'every verdict exists in both languages' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($s in 90, 60, 10) {
                    $key = (Get-HealthGrade -Score $s).TextKey
                    $script:Strings.ContainsKey($key) | Should Be $true
                }
            }
            finally { Set-Language -Code 'en' }
        }
        Set-Language -Code 'uk'
        try { Get-Text -Key (Get-HealthGrade -Score 90).TextKey | Should Be 'ПК у доброму стані' } finally { Set-Language -Code 'en' }
        Get-Text -Key (Get-HealthGrade -Score 30).TextKey | Should Be 'Needs attention'
    }
}
