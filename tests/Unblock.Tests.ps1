. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# 1.2: Windows' "downloaded" mark (mark of the web) taken off PC Scanner's OWN files at the start (src\setup\Unblock.ps1),
# once per version; what could not be taken off is a WARN line in the log, never a stop. ("PC Scanner.exe" does the same
# before any script runs: Launcher.Tests.ps1.)

function New-MarkedApp {
    param([string]$Root)
    $outside = Join-Path (Split-Path -Parent $Root) 'outside'
    foreach ($dir in "$Root\src\ui", "$Root\assets", $outside) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $mark = "[ZoneTransfer]`r`nZoneId=3"
    $own = @("$Root\src\PCScanner.ps1", "$Root\src\ui\MainWindow.xaml", "$Root\PC Scanner.exe", "$Root\Start.bat")
    $notOwn = @("$Root\assets\icon.png", "$Root\notes.txt", "$outside\system.ps1")
    foreach ($file in $own + $notOwn) {
        Set-Content -LiteralPath $file -Value 'x'
        Set-Content -LiteralPath $file -Stream 'Zone.Identifier' -Value $mark
    }
    cmd /c mklink /J "$Root\src\link" "$outside" | Out-Null
    @{ Own = $own; NotOwn = $notOwn; Link = "$Root\src\link" }
}

Describe 'Unblock: whose files (Get-AppOwnFiles)' {
    $app = Join-Path $TestDrive 'app1'
    $made = New-MarkedApp -Root $app
    try {
        It 'src\ (every file), "PC Scanner.exe", Start.bat - nothing else, and never through a link out of src\' {
            $files = @(Get-AppOwnFiles -AppRoot $app | Sort-Object)
            ($files -join '|') | Should Be (($made.Own | Sort-Object) -join '|')
        }
    }
    finally { cmd /c rmdir $made.Link | Out-Null }
}

Describe 'Unblock: the mark taken off (Invoke-AppFilesUnblock, real files)' {
    $app = Join-Path $TestDrive 'app2'
    $made = New-MarkedApp -Root $app
    try {
        It 'its own files lose the mark; the others keep it' {
            $result = Invoke-AppFilesUnblock -Files (Get-AppOwnFiles -AppRoot $app)
            $result.Checked | Should Be 4
            @($result.Unblocked).Count | Should Be 4
            @($result.Failed).Count | Should Be 0
            foreach ($file in $made.Own) { Test-FileDownloadMark -Path $file | Should Be $false }
            foreach ($file in $made.NotOwn) { Test-FileDownloadMark -Path $file | Should Be $true }
        }
        It 'a second time: nothing marked, nothing done' {
            $result = Invoke-AppFilesUnblock -Files (Get-AppOwnFiles -AppRoot $app)
            @($result.Unblocked).Count | Should Be 0
        }
    }
    finally { cmd /c rmdir $made.Link | Out-Null }
    It 'a file it cannot change: listed with the reason, the others still done - never throws' {
        $result = Invoke-AppFilesUnblock -Files @('a', 'b', 'c') -HasMark { $true } -Unblock { param($Path) if ($Path -eq 'b') { throw 'Access is denied' } }
        @($result.Unblocked) -join ',' | Should Be 'a,c'
        @($result.Failed) | Should Be 'b: Access is denied'
    }
    It 'only where the mark is: an unmarked file is not touched' {
        $script:Touched = @()
        [void](Invoke-AppFilesUnblock -Files @('a', 'b') -HasMark { param($Path) $Path -eq 'b' } -Unblock { param($Path) $script:Touched += $Path })
        $script:Touched -join ',' | Should Be 'b'
    }
}

Describe 'Unblock: at the start, once per version (Initialize-AppFilesUnblock)' {
    $saved = @{ Extra = $script:SettingsExtra; Version = $script:AppVersion }
    try {
        Mock Save-Settings { }
        Mock Write-Log { }
        It 'done, nothing failed: remembered for this version - the next start does not look again' {
            $script:SettingsExtra = [ordered]@{}
            $script:AppVersion = '1.2.0'
            $script:Runs = 0
            $run = { $script:Runs++; [pscustomobject]@{ Checked = 3; Unblocked = @('x', 'y'); Failed = @() } }
            [void](Initialize-AppFilesUnblock -Run $run)
            $script:SettingsExtra['filesUnblockedVersion'] | Should Be '1.2.0'
            Assert-MockCalled Write-Log -Times 1 -Exactly -Scope It -ParameterFilter { $Message -match '2 of PC Scanner''s own files' }
            Initialize-AppFilesUnblock -Run $run | Should BeNullOrEmpty
            $script:Runs | Should Be 1
        }
        It 'a new version looks again' {
            $script:SettingsExtra = [ordered]@{ filesUnblockedVersion = '1.2.0' }
            $script:AppVersion = '1.3.0'
            $script:Runs = 0
            [void](Initialize-AppFilesUnblock -Run { $script:Runs++; [pscustomobject]@{ Checked = 1; Unblocked = @(); Failed = @() } })
            $script:Runs | Should Be 1
            $script:SettingsExtra['filesUnblockedVersion'] | Should Be '1.3.0'
        }
        It 'could not (no rights): a WARN line per file, not remembered (tried again next start), never a stop' {
            $script:SettingsExtra = [ordered]@{}
            $script:AppVersion = '1.2.0'
            [void](Initialize-AppFilesUnblock -Run { [pscustomobject]@{ Checked = 1; Unblocked = @(); Failed = @('C:\x\src\a.ps1: Access is denied') } })
            Assert-MockCalled Write-Log -Times 1 -Exactly -Scope It -ParameterFilter { $Level -eq 'WARN' -and $Message -match 'Access is denied' }
            $script:SettingsExtra.Contains('filesUnblockedVersion') | Should Be $false
            { Initialize-AppFilesUnblock -Run { throw 'boom' } } | Should Not Throw
        }
        It 'called by the start, after the settings are read (and the remote module, so Save-Settings keeps its values)' {
            $init = (Get-Command Initialize-App).Definition
            $init | Should Match ([regex]::Escape('[void](Initialize-AppFilesUnblock)'))
            $init.IndexOf('Initialize-AppFilesUnblock') | Should BeGreaterThan $init.IndexOf('Initialize-RemoteModule')
        }
    }
    finally { $script:SettingsExtra = $saved.Extra; $script:AppVersion = $saved.Version }
}
