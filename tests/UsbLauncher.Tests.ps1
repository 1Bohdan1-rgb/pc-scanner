. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# USB mode: "PC Scanner.exe" (tests\Launcher.Tests.ps1) + README-USB.txt in the root, and the -ViewOnly mode it falls
# back to when the Administrator (UAC) prompt is declined (src\PCScanner.ps1, src\fixes\Fixes.ps1: Test-ViewOnlyBlocksFix).

$script:UsbReadme = Join-Path $script:RepoRoot 'README-USB.txt'

Describe 'USB launcher: README-USB.txt' {
    $text = [IO.File]::ReadAllText($script:UsbReadme, [Text.Encoding]::UTF8)
    It 'sits in the root, where the launcher is' {
        Test-Path -LiteralPath $script:UsbReadme | Should Be $true
    }
    It 'tells the steps in Ukrainian and English, with the launcher''s name' {
        $text | Should Match 'Вставте флешку'
        $text | Should Match 'Insert the USB stick'
        $text | Should Match ([regex]::Escape('PC Scanner.exe'))
        $text | Should Not Match 'Запустити PC Scanner'
        $text | Should Match '«Так»'
        $text | Should Match '"Yes"'
    }
    It 'explains the view-only mode in both languages' {
        $text | Should Match 'Лише перегляд'
        $text | Should Match 'View only'
    }
    It 'Start.bat as the way in when "PC Scanner.exe" does not start (an antivirus, a policy), in both languages' {
        $text | Should Match 'Якщо «PC Scanner\.exe» не запускається[^-]*антивірус[\s\S]*?запустіть Start\.bat'
        $text | Should Match 'If "PC Scanner\.exe" does not start[^-]*antivirus[\s\S]*?run Start\.bat'
    }
    It '"Unblock" by hand only as the last resort: PC Scanner takes the mark off its own files itself (1.2)' {
        $text | Should Match 'розблоковувати файли вручну\s+не потрібно'
        $text | Should Match 'no need to unblock the\s+files by hand'
        $text | Should Not Match 'перед розпакуванням'
        $text | Should Not Match 'before extracting'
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
