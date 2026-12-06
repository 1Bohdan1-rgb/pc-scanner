. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Regressions found on the signed 1.2 build (VM and a real PC): every .ps1 of a signed release ends with an Authenticode
# block (# SIG # Begin ... # SIG # End). Where code is put together from the TEXT of several files - a background job
# (every check), a fix step's own process, the agent, a remote check - a block in the middle made PowerShell refuse it
# all ("Executable script code found in signature block"), so every check failed at once. And a scan that mostly did not
# run then showed a green "about 100 - PC is in good shape". Both must never come back.

$script:FakeBlock = "`r`n# SIG # Begin signature block`r`n# MIIqzAYJKoZIhvcNAQcCoIIqvTCCKrkCAQExDzANBglghkgBZQMEAgEFADB5Bgor`r`n# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG`r`n# SIG # End signature block`r`n"
function Add-FakeSignature { param([string]$Path) [IO.File]::WriteAllText($Path, ([IO.File]::ReadAllText($Path).TrimEnd() + $script:FakeBlock), (New-Object Text.UTF8Encoding $true)) }

Describe 'Signed build: a check runs although its files carry a signature block' {
    It 'the block is left out - only the whole block at the end, nothing else' {
        $code = "function Get-X { 'x' }`r`nGet-X"
        ConvertTo-UnsignedScript -Text ($code + $script:FakeBlock) | Should BeExactly $code
        ConvertTo-UnsignedScript -Text $code | Should BeExactly $code
        # text that is not one whole block at the end stays as it is
        $notAtEnd = $code + $script:FakeBlock + "Write-Output 'after'"
        ConvertTo-UnsignedScript -Text $notAtEnd | Should BeExactly $notAtEnd
        ConvertTo-UnsignedScript -Text "x`n# SIG # Begin signature block`nStart-Process calc`n# SIG # End signature block" | Should Match 'Start-Process calc'
    }
    It 'a background job of signed files (the engine and a collector, each with its block) runs and returns its facts' {
        $dir = Join-Path $script:TestTemp ('signed-' + [guid]::NewGuid().ToString('N'))
        [void](New-Item -ItemType Directory -Path $dir)
        $engine = @(foreach ($f in $script:Paths.EngineFiles) { $copy = Join-Path $dir (Split-Path -Leaf $f); Copy-Item -LiteralPath $f -Destination $copy; Add-FakeSignature -Path $copy; $copy })
        $collector = Join-Path $dir 'Test.Collect.ps1'
        [IO.File]::WriteAllText($collector, "function Get-TestFacts { param([int]`$N) [pscustomobject]@{ Value = `$N * 2; Engine = [bool](Get-Command Get-ValueOrNull -ErrorAction SilentlyContinue) } }")
        Add-FakeSignature -Path $collector
        $saved = $script:Paths.EngineFiles
        try {
            $script:Paths.EngineFiles = $engine
            $job = Start-BackgroundJob -Files @($collector) -Command 'Get-TestFacts' -Parameters @{ N = 21 } -Dedicated
            [void]$job.Handle.AsyncWaitHandle.WaitOne(60000)
            $out = @($job.PowerShell.EndInvoke($job.Handle))
            $out[0].Value | Should Be 42
            $out[0].Engine | Should Be $true
        }
        finally { $script:Paths.EngineFiles = $saved; Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'the old way (the raw text, one file after another) is what broke: it really refuses such code' {
        $text = "function A { 1 }" + $script:FakeBlock + "`nfunction B { 2 }" + $script:FakeBlock + "`nA"
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseInput($text, [ref]$null, [ref]$errors)
        (@($errors | ForEach-Object Message) -join ' ') | Should Match 'signature block'
    }
    It 'a fix step''s own process gets its code without the blocks too (signed copies of its files)' {
        $root = Join-Path $script:TestTemp ('signedfix-' + [guid]::NewGuid().ToString('N'))
        foreach ($sub in 'engine', 'fixes') { [void](New-Item -ItemType Directory -Path (Join-Path $root $sub) -Force) }
        foreach ($f in 'Facts.ps1', 'SignedInUser.ps1', 'Reads.ps1') { Copy-Item -LiteralPath (Join-Path $script:RepoRoot "src\engine\$f") -Destination (Join-Path $root "engine\$f"); Add-FakeSignature -Path (Join-Path $root "engine\$f") }
        foreach ($f in 'Fix.Run.ps1', 'Fix.Job.ps1') { Copy-Item -LiteralPath (Join-Path $script:RepoRoot "src\fixes\$f") -Destination (Join-Path $root "fixes\$f"); Add-FakeSignature -Path (Join-Path $root "fixes\$f") }
        try {
            $probe = Join-Path $root 'probe.ps1'
            [IO.File]::WriteAllText($probe, ". '$(Join-Path $root 'fixes\Fix.Run.ps1')'`n`$e = `$null; [void][Management.Automation.Language.Parser]::ParseInput(`$script:FixStepSource, [ref]`$null, [ref]`$e)`n'blocks=' + (`$script:FixStepSource -match '(?m)^# SIG # Begin signature block') + ';errors=' + @(`$e).Count")
            $answer = & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -ExecutionPolicy Bypass -File $probe
            ($answer -join ' ') | Should Match 'blocks=False;errors=0'
        }
        finally { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'every place that puts code together from files leaves the blocks out (the app, the agent, a remote check)' {
        (Get-Command Start-BackgroundJob).Definition | Should Match 'Read-ScriptCode -Path'
        Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1') -Raw | Should Match ([regex]::Escape("[regex]::Replace((Get-Content -LiteralPath (Join-Path `$PSScriptRoot `$_) -Raw -Encoding UTF8), `$unsigned, '')"))
        foreach ($file in 'src\remote\Transport.Remote.ps1', 'agent\Agent.Scan.ps1') {
            $path = Join-Path $script:RepoRoot $file
            if (Test-Path -LiteralPath $path) { Get-Content -LiteralPath $path -Raw | Should Match 'Read-ScriptCode -Path' }
        }
        # no other code reads a script's raw text to run it
        foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'src') -Recurse -Filter '*.ps1') {
            foreach ($line in @(Get-Content -LiteralPath $file.FullName | Where-Object { $_ -match 'Get-Content[^|]*-Raw' -and $_ -match '-join "`n"' })) {
                "$($file.Name): $line" | Should Match 'unsigned|Read-ScriptCode'
            }
        }
    }
}

Describe 'Signed build: a scan that mostly did not run shows no reassuring score' {
    $failedCard = { param([string]$Check) New-ScanResult -Id "$Check-error" -CheckId $Check -Severity Unknown -TextKey 'checkFailed' -TextArgs @{ part = 'x'; message = 'y' } }
    $okCard = { param([string]$Check) New-ScanResult -Id "$Check-1" -CheckId $Check -Severity OK -TextKey 'diskSpaceOK' -TextArgs @{} }
    $checks = @(1..10 | ForEach-Object { "check$_" })
    It 'every check failed: "failed", with how many of how many' {
        $gaps = @(Get-HealthScoreGaps -Results @($checks | ForEach-Object { & $failedCard $_ }) -Demo $false)
        $failed = @($gaps | Where-Object Reason -eq 'failed')[0]
        $failed.Count | Should Be 10
        $failed.Total | Should Be 10
    }
    It 'from about a third of the checks on (3 of 10): no score; fewer (2 of 10): the score, marked approximate' {
        $three = @($checks[0..2] | ForEach-Object { & $failedCard $_ }) + @($checks[3..9] | ForEach-Object { & $okCard $_ })
        @(Get-HealthScoreGaps -Results $three -Demo $false | Where-Object Reason -eq 'failed').Count | Should Be 1
        $two = @($checks[0..1] | ForEach-Object { & $failedCard $_ }) + @($checks[2..9] | ForEach-Object { & $okCard $_ })
        @(Get-HealthScoreGaps -Results $two -Demo $false | Where-Object Reason -eq 'failed').Count | Should Be 0
        @(Get-HealthScoreGaps -Results $two -Demo $false | Where-Object Reason -eq 'unknown').Count | Should Be 1
    }
    It 'a check with one card it could not read, but others it could, has not failed' {
        $mixed = @($checks | ForEach-Object { & $okCard $_ }) + @(& $failedCard 'check1') + @(& $failedCard 'check2') + @(& $failedCard 'check3')
        @(Get-HealthScoreGaps -Results $mixed -Demo $false | Where-Object Reason -eq 'failed').Count | Should Be 0
    }
    $saved = @{ Ui = $script:UI; Score = $script:HealthScore; Gaps = $script:HealthScoreGaps }
    try {
        It 'on screen: no number, no green, not "in good shape" - "Could not check" and what to do (both languages)' {
            foreach ($code in 'en', 'uk') {
                Set-Language -Code $code
                try {
                    $script:UI = @{}
                    foreach ($n in 'HealthScoreText', 'HealthEmoji', 'HealthVerdict', 'HealthCaption') { $script:UI[$n] = New-Object Windows.Controls.TextBlock }
                    $results = @($checks | ForEach-Object { & $failedCard $_ })
                    $script:HealthScore = Get-HealthScore -Results $results
                    $script:HealthScore | Should Be 100          # the number alone would say "healthy" - that is why it is not shown
                    $script:HealthScoreGaps = @(Get-HealthScoreGaps -Results $results -Demo $false)
                    Update-HealthScore
                    $script:UI.HealthScoreText.Text | Should Be ([string][char]0x2013)
                    $script:UI.HealthScoreText.Text | Should Not Match '\d'
                    $script:UI.HealthEmoji.Text | Should Be ''
                    $script:UI.HealthVerdict.Text | Should Be (Get-Text -Key 'health.failed')
                    $script:UI.HealthVerdict.Text | Should Not Be (Get-Text -Key 'health.good')
                    $script:UI.HealthCaption.Text | Should Be (Get-Text -Key 'health.failedText' -Arguments @{ count = 10; total = 10 })
                    $script:UI.HealthCaption.Text | Should Not Match '\{\w+\}'
                }
                finally { Set-Language -Code 'en' }
            }
            Get-Text -Key 'health.failed' | Should Be 'Could not check'
            Get-Text -Key 'health.failedText' -Arguments @{ count = 23; total = 23 } | Should Match 'Administrator'
        }
        It 'a complete scan still shows its score and colour as before' {
            $script:UI = @{}
            foreach ($n in 'HealthScoreText', 'HealthEmoji', 'HealthVerdict', 'HealthCaption') { $script:UI[$n] = New-Object Windows.Controls.TextBlock }
            $results = @($checks | ForEach-Object { & $okCard $_ })
            $script:HealthScore = Get-HealthScore -Results $results
            $script:HealthScoreGaps = @(Get-HealthScoreGaps -Results $results -Demo $false)
            Update-HealthScore
            $script:UI.HealthScoreText.Text | Should Be '100'
            $script:UI.HealthVerdict.Text | Should Be (Get-Text -Key 'health.good')
        }
    }
    finally { $script:UI = $saved.Ui; $script:HealthScore = $saved.Score; $script:HealthScoreGaps = $saved.Gaps }
}

Describe 'Main window: no tagline under "PC Scanner"' {
    It 'neither in the window nor in the texts' {
        Get-Content -LiteralPath $script:Paths.MainXaml -Raw | Should Not Match 'app\.subtitle'
        foreach ($code in 'en', 'uk') {
            $json = Get-Content -LiteralPath (Join-Path $script:RepoRoot "src\lang\$code.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            $json.app.PSObject.Properties['subtitle'] | Should Be $null
        }
    }
}
