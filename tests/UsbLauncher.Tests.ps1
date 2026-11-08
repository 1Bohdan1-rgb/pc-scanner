. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# USB mode: "Запустити PC Scanner.bat" + README-USB.txt in the root, and the -ViewOnly mode it falls back to
# when the Administrator (UAC) prompt is declined (src\PCScanner.ps1, src\fixes\Fixes.ps1: Test-ViewOnlyBlocksFix).

$script:UsbLauncher = Join-Path $script:RepoRoot 'Запустити PC Scanner.bat'
$script:UsbReadme = Join-Path $script:RepoRoot 'README-USB.txt'

Describe 'USB launcher: the file' {
    $bytes = [IO.File]::ReadAllBytes($script:UsbLauncher)
    $text = [IO.File]::ReadAllText($script:UsbLauncher)

    It 'sits in the root, next to Start.bat' {
        Test-Path -LiteralPath $script:UsbLauncher | Should Be $true
        Test-Path -LiteralPath (Join-Path $script:RepoRoot 'Start.bat') | Should Be $true
    }
    It 'is plain ASCII with CRLF line endings (cmd.exe misreads anything else)' {
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should Be 0
        ($text -replace "`r`n", '') -match "`n" | Should Be $false
    }
    It 'takes every path from its own folder (%~dp0), never from a fixed drive letter' {
        $text | Should Match ([regex]::Escape('set "PCS_SCRIPT=%~dp0src\PCScanner.ps1"'))
        $code = ($text -split "`r`n" | Where-Object { $_ -notmatch '^\s*rem\b' }) -join "`n"
        $code | Should Not Match '(?<![%\w])[A-Za-z]:\\'
        $code | Should Not Match '(?i)cd /d'      # no dependency on the current folder either
    }
    It 'points at the script that exists in this folder structure' {
        Test-Path -LiteralPath (Join-Path $script:RepoRoot 'src\PCScanner.ps1') | Should Be $true
    }
    It 'runs Windows'' own PowerShell, never one planted next to it' {
        $text | Should Match ([regex]::Escape('set "PCS_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"'))
        $text | Should Match ([regex]::Escape('set "PCS_FLTMC=%SystemRoot%\System32\fltmc.exe"'))
    }
    It 'starts the scripts directly: -ExecutionPolicy Bypass -File, no .exe' {
        $text | Should Match ([regex]::Escape("'-NoProfile -ExecutionPolicy Bypass -STA -File '"))
        $code = ($text -split "`r`n" | Where-Object { $_ -notmatch '^\s*rem\b' }) -join "`n"
        $code | Should Not Match '(?i)\.exe\b(?<!powershell\.exe)(?<!fltmc\.exe)'
    }
    It 'asks for Administrator rights, and falls back to -ViewOnly without them' {
        $text | Should Match 'set "PCS_VERB=RunAs"'
        $text | Should Match ([regex]::Escape("-Verb `$env:PCS_VERB"))
        $text | Should Match ([regex]::Escape("(`$a + ' -ViewOnly')"))
    }

    $line = @($text -split "`r`n" | Where-Object { $_ -match '^"%PCS_PS%" .* -Command "' })
    It 'has one PowerShell start line, and its command parses' {
        $line.Count | Should Be 1
        $command = $line[0] -replace '^"%PCS_PS%" .*? -Command "', '' -replace '"$', ''
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseInput($command, [ref]$null, [ref]$errors)
        @($errors).Count | Should Be 0
    }
    It 'the command elevates first, then starts view-only, and reports which one it did' {
        $command = $line[0]
        $command.IndexOf('-Verb $env:PCS_VERB') | Should BeLessThan $command.IndexOf("' -ViewOnly'")
        $command | Should Match 'exit 0'
        $command | Should Match 'exit 2'
        $command | Should Match 'exit 1'
    }
}

Describe 'USB launcher: README-USB.txt' {
    $text = [IO.File]::ReadAllText($script:UsbReadme, [Text.Encoding]::UTF8)
    It 'sits next to the launcher' {
        Test-Path -LiteralPath $script:UsbReadme | Should Be $true
    }
    It 'tells the steps in Ukrainian and English, with the launcher''s name' {
        $text | Should Match 'Вставте флешку'
        $text | Should Match 'Insert the USB stick'
        $text | Should Match ([regex]::Escape('Запустити PC Scanner.bat'))
        $text | Should Match '«Так»'
        $text | Should Match '"Yes"'
    }
    It 'explains the view-only mode in both languages' {
        $text | Should Match 'Лише перегляд'
        $text | Should Match 'View only'
    }
}

Describe 'View-only mode (-ViewOnly)' {
    $saved = $script:ViewOnlyMode
    $kinds = @{ Fix = $true; Restart = $true; Open = $false; Report = $false }

    It 'is a parameter of PCScanner.ps1, kept when the script relaunches itself with -STA' {
        $source = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\PCScanner.ps1') -Raw
        $source | Should Match '\[switch\]\$ViewOnly'
        $source | Should Match ([regex]::Escape("if (`$ViewOnly) { `$relaunchArgs += ' -ViewOnly' }"))
    }
    It 'off (the normal start): no fix is blocked by it' {
        $script:ViewOnlyMode = $false
        foreach ($kind in $kinds.Keys) { Test-ViewOnlyBlocksFix -Fix ([pscustomobject]@{ Kind = $kind }) | Should Be $false }
    }
    It 'on: fixes and restarts are blocked, opening Windows settings and reports are not' {
        $script:ViewOnlyMode = $true
        foreach ($kind in $kinds.Keys) { Test-ViewOnlyBlocksFix -Fix ([pscustomobject]@{ Kind = $kind }) | Should Be $kinds[$kind] }
    }
    It 'on: every registered fix that changes the PC is blocked' {
        $script:ViewOnlyMode = $true
        $changing = @($script:FixRegistry.Values | Where-Object { $_.Kind -in 'Fix', 'Restart' })
        $changing.Count | Should BeGreaterThan 0
        @($changing | Where-Object { -not (Test-ViewOnlyBlocksFix -Fix $_) }).Count | Should Be 0
    }
    It 'Invoke-Fix stops before anything runs, and logs why' {
        $script:ViewOnlyMode = $true
        $script:ShownTitle = $null
        Mock Show-ViewOnlyBlocked { $script:ShownTitle = $Title }
        Mock Write-ActionLog { }
        Mock Set-ToolsResult { }
        Mock Start-FixRun { throw 'must not run' }
        Mock Test-FixesAllowed { $true }
        Mock Test-AgentFixContext { $false }
        $script:FixInProgress = $false; $script:IsScanning = $false
        Invoke-Fix -FixId 'flushDns' -ResultId 'r1'
        $script:ShownTitle | Should Be (Get-Text -Key 'fixes.flushDns.title')
        Assert-MockCalled Write-ActionLog -Times 1 -ParameterFilter { $Result -match 'view-only' }
        Assert-MockCalled Start-FixRun -Times 0
    }
    It 'has its texts in every language' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            foreach ($key in 'top.viewOnly', 'fix.viewOnlyTitle', 'fix.viewOnlyText') {
                Get-Text -Key $key | Should Not BeNullOrEmpty
                Get-Text -Key $key | Should Not Be $key
            }
        }
        Set-Language -Code 'en'
    }
    $script:ViewOnlyMode = $saved
}
