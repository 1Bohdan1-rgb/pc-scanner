. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Windows 10 or newer at start (src\setup\Requirements.ps1, Start.bat, PC Scanner.exe, PCScanner.ps1): on Windows 7 / 8 / 8.1
# a clear message in English and Ukrainian and exit code 3 instead of a silent failure; Windows 10 / 11 as always.

$script:RequirementsFile = Join-Path $script:RepoRoot 'src\setup\Requirements.ps1'
. $script:RequirementsFile

Describe 'Windows version: what is supported' {
    It 'Windows 10 and 11 (major 10) = supported; 7 / 8 / 8.1 / Vista (major 6) = not' {
        Test-WindowsSupported -Major 10 | Should Be $true
        Test-WindowsSupported -Major 11 | Should Be $true
        Test-WindowsSupported -Major 6 | Should Be $false
        Test-WindowsSupported -Major 5 | Should Be $false
    }
    It 'old versions are named the way people know them' {
        Get-OldWindowsName -Version '6.1' | Should Be 'Windows 7'
        Get-OldWindowsName -Version '6.2' | Should Be 'Windows 8'
        Get-OldWindowsName -Version '6.3' | Should Be 'Windows 8.1'
        Get-OldWindowsName -Version '6.0' | Should Be 'Windows Vista'
        Get-OldWindowsName -Version '5.1' | Should Be 'Windows 5.1'
    }
    It 'this PC (Windows 10 / 11) is supported, and the check shows nothing' {
        (Get-WindowsVersionInfo).Major | Should BeGreaterThan 9
        Mock Show-WindowsRequirementMessage { }
        Assert-WindowsSupported | Should Be $true
        Assert-MockCalled Show-WindowsRequirementMessage -Times 0 -Scope It
    }
}

Describe 'Windows version: the message on Windows 7 / 8 / 8.1' {
    It 'says "Windows 10 or newer is required" in English and in Ukrainian, with the Windows it found' {
        $text = Get-WindowsRequirementText -Version '6.3'
        $text | Should Match 'Windows 10 or newer is required\.'
        $text | Should Match 'Потрібна Windows 10 або новіша\.'
        $text | Should Match 'This PC runs Windows 8\.1\.'
        $text | Should Match 'На цьому ПК встановлено Windows 8\.1\.'
        $text | Should Match 'Nothing was changed'
    }
    Context 'Windows 7' {
        Mock Get-WindowsVersionInfo { New-Object PSObject -Property @{ Major = 6; Version = '6.1' } }
        Mock Show-WindowsRequirementMessage { }
        It 'not supported: the message is shown once, with Windows 7, and the caller is told to stop' {
            Assert-WindowsSupported | Should Be $false
            Assert-MockCalled Show-WindowsRequirementMessage -Times 1 -Exactly -Scope It -ParameterFilter { $Text -match 'Windows 7' -and $Text -match 'Потрібна Windows 10' }
        }
    }
    Context 'Windows 8.1' {
        Mock Get-WindowsVersionInfo { New-Object PSObject -Property @{ Major = 6; Version = '6.3' } }
        Mock Show-WindowsRequirementMessage { }
        It 'not supported either' {
            Assert-WindowsSupported | Should Be $false
            Assert-MockCalled Show-WindowsRequirementMessage -Times 1 -Exactly -Scope It -ParameterFilter { $Text -match 'Windows 8\.1' }
        }
    }
    Context 'Windows 11' {
        Mock Get-WindowsVersionInfo { New-Object PSObject -Property @{ Major = 10; Version = '10.0' } }
        Mock Show-WindowsRequirementMessage { }
        It 'supported: no message' {
            Assert-WindowsSupported | Should Be $true
            Assert-MockCalled Show-WindowsRequirementMessage -Times 0 -Scope It
        }
    }
}

Describe 'Windows version: Requirements.ps1 runs on PowerShell 2.0 (Windows 7)' {
    $text = [IO.File]::ReadAllText($script:RequirementsFile)
    It 'is UTF-8 with a BOM (Windows PowerShell reads the Ukrainian text right)' {
        $bytes = [IO.File]::ReadAllBytes($script:RequirementsFile)
        ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should Be $true
    }
    It 'parses, and uses nothing newer than PowerShell 2.0' {
        $errors = $null; $tokens = $null
        [void][Management.Automation.Language.Parser]::ParseFile($script:RequirementsFile, [ref]$tokens, [ref]$errors)
        @($errors).Count | Should Be 0
        # the code without its comments (the header names these very things)
        $code = [IO.File]::ReadAllText($script:RequirementsFile)
        foreach ($comment in @($tokens | Where-Object { $_.Kind -eq 'Comment' } | Sort-Object { $_.Extent.StartOffset } -Descending)) {
            $code = $code.Remove($comment.Extent.StartOffset, $comment.Extent.EndOffset - $comment.Extent.StartOffset)
        }
        $code | Should Match 'function Assert-WindowsSupported'
        foreach ($newer in '[ordered]', ' -in ', ' -notin ', '::new(', '.Where(', '.ForEach(', 'ConvertFrom-Json', '(Mandatory)', '$PSItem', 'Get-CimInstance') {
            $code.Contains($newer) | Should Be $false
        }
    }
    It 'run as a script with -Check on this PC (Windows 10 / 11): exit code 0, no window' {
        $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        & $ps -NoProfile -ExecutionPolicy Bypass -File $script:RequirementsFile -Check | Out-Null
        $LASTEXITCODE | Should Be 0
    }
}

Describe 'Windows version: checked first when PC Scanner starts' {
    $main = [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'src\PCScanner.ps1'))
    It 'PCScanner.ps1 checks before the STA restart and before WPF is loaded, and stops with exit code 3' {
        $check = $main.IndexOf('-not (Assert-WindowsSupported)) { exit 3 }')
        $check | Should BeGreaterThan 0
        $check | Should BeLessThan $main.IndexOf('GetApartmentState()')
        $check | Should BeLessThan $main.IndexOf('Add-Type -AssemblyName PresentationFramework')
    }
    It 'not when dot-sourced (the tests load the app this way)' {
        $main | Should Match ([regex]::Escape("if (`$MyInvocation.InvocationName -ne '.' -and -not (Assert-WindowsSupported)) { exit 3 }"))
    }
}

Describe 'Windows version: Start.bat checks with "ver" before PowerShell starts the app (PC Scanner.exe: Launcher.Tests)' {
    $launchers = @('Start.bat')
    # the check block of a launcher, with "ver" and the PowerShell call replaced, run in cmd
    function Invoke-VersionBlock {
        param([string]$Launcher, [string]$VerLine)
        $lines = [IO.File]::ReadAllText((Join-Path $script:RepoRoot $Launcher)) -split "`r`n"
        $start = [array]::IndexOf($lines, 'rem --- Windows 10 or newer ---')
        $end = [array]::IndexOf($lines, 'rem --- end of the Windows version check ---')
        $block = $lines[$start..$end] -join "`r`n"
        $block = $block.Replace("('ver')", "('echo $VerLine')")
        $block = $block -replace '(?m)^\s*"%PCS_PS%".*$', '    echo OLD-WINDOWS-MESSAGE'
        $bat = Join-Path $TestDrive ('ver-' + [guid]::NewGuid().ToString('N') + '.bat')
        [IO.File]::WriteAllText($bat, "@echo off`r`nsetlocal`r`n$block`r`necho CONTINUES`r`n", [Text.Encoding]::ASCII)
        $output = & cmd.exe /d /c "`"$bat`""
        [pscustomobject]@{ Output = (@($output) -join ' '); Code = $LASTEXITCODE }
    }
    foreach ($launcher in $launchers) {
        $text = [IO.File]::ReadAllText((Join-Path $script:RepoRoot $launcher))
        It "${launcher}: the check comes before the app is started, and stops with exit code 3" {
            $check = $text.IndexOf('rem --- Windows 10 or newer ---')
            $check | Should BeGreaterThan 0
            $check | Should BeLessThan $text.IndexOf('-ExecutionPolicy Bypass -STA')
            $text | Should Match ([regex]::Escape('-File "%~dp0src\setup\Requirements.ps1" -Check'))
            $text | Should Match 'exit /b 3'
        }
        It "${launcher}: Windows 7 / 8 / 8.1 get the message and stop (exit 3)" {
            foreach ($ver in 'Microsoft Windows [Version 6.1.7601]', 'Microsoft Windows [Version 6.2.9200]', 'Microsoft Windows [Version 6.3.9600]') {
                $run = Invoke-VersionBlock -Launcher $launcher -VerLine $ver
                $run.Output | Should Match 'OLD-WINDOWS-MESSAGE'
                $run.Output | Should Not Match 'CONTINUES'
                $run.Code | Should Be 3
            }
        }
        It "${launcher}: Windows 10 / 11 start as always" {
            foreach ($ver in 'Microsoft Windows [Version 10.0.19045.5965]', 'Microsoft Windows [Version 10.0.26100.4652]') {
                $run = Invoke-VersionBlock -Launcher $launcher -VerLine $ver
                $run.Output | Should Be 'CONTINUES'
            }
        }
        It "${launcher}: a version that cannot be read is left to PCScanner.ps1 (no false stop)" {
            (Invoke-VersionBlock -Launcher $launcher -VerLine 'Microsoft Windows [Version x.y]').Output | Should Be 'CONTINUES'
            (Invoke-VersionBlock -Launcher $launcher -VerLine 'no brackets here').Output | Should Be 'CONTINUES'
        }
        It "${launcher}: the real ""ver"" of this PC passes" {
            $lines = [IO.File]::ReadAllText((Join-Path $script:RepoRoot $launcher)) -split "`r`n"
            $start = [array]::IndexOf($lines, 'rem --- Windows 10 or newer ---'); $end = [array]::IndexOf($lines, 'rem --- end of the Windows version check ---')
            $block = ($lines[$start..$end] -join "`r`n") -replace '(?m)^\s*"%PCS_PS%".*$', '    echo OLD-WINDOWS-MESSAGE'
            $bat = Join-Path $TestDrive 'ver-real.bat'
            [IO.File]::WriteAllText($bat, "@echo off`r`nsetlocal`r`n$block`r`necho CONTINUES`r`n", [Text.Encoding]::ASCII)
            (@(& cmd.exe /d /c "`"$bat`"") -join ' ') | Should Be 'CONTINUES'
        }
    }
}
