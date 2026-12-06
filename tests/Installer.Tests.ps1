. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
if (-not (Test-DevFile 'tools\Installer.ps1')) {          # tools\ is not in this edition
    Describe 'Installer (3b): tools\Installer.ps1' { It 'tools\Installer.ps1 is not in this edition' { Set-TestInconclusive -Message 'no tools\ in this edition' } }
    return
}
. (Join-Path $script:RepoRoot 'tools\Installer.ps1')
. (Join-Path $script:RepoRoot 'src\setup\Uninstall.ps1')       # dot-sourced: only its functions, nothing is removed

# The installer (1.2, item 3b): installer\PCScanner.iss (Inno Setup 6), built by tools\Installer.ps1 from the checked
# public copy; src\setup\Uninstall.ps1 run by its uninstaller; what an installed copy does differently (no shortcuts of
# its own, "Update" opens the download page). Nothing is installed, uninstalled or compiled here.

$script:Iss = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'installer\PCScanner.iss') -Raw -Encoding UTF8
function Get-IssValue { param([string]$Name) if ($script:Iss -match "(?m)^$([regex]::Escape($Name))=(.*)\r?$") { $Matches[1].Trim() } }
function Get-IssSection {
    param([string]$Name)
    if ($script:Iss -match "(?s)\[$([regex]::Escape($Name))\]\r?\n(.*?)(?=\r?\n\[[A-Za-z]+\]|\z)") { $Matches[1] } else { '' }
}

Describe 'Installer (3b): where and how it installs' {
    It 'for the whole PC, with Administrator rights, nothing to lower them' {
        Get-IssValue 'PrivilegesRequired' | Should Be 'admin'
        $script:Iss | Should Not Match 'PrivilegesRequiredOverridesAllowed'
    }
    It 'ALWAYS into Program Files\PC Scanner: no folder to choose, the previous choice never reused' {
        Get-IssValue 'DefaultDirName' | Should Be '{autopf}\PC Scanner'
        Get-IssValue 'DisableDirPage' | Should Be 'yes'
        Get-IssValue 'UsePreviousAppDir' | Should Be 'no'
        Get-IssValue 'ArchitecturesInstallIn64BitMode' | Should Be 'x64compatible'
        Get-AppInstallKind -AppRoot 'C:\Program Files\PC Scanner' | Should Be 'installed'          # what DataPaths.ps1 calls it
    }
    It 'one fixed AppId (a new version goes in over the old one), Windows 10 or newer, the wizard in English only' {
        Get-IssValue 'AppId' | Should Match '^\{\{[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\}$'
        Get-IssValue 'MinVersion' | Should Be '10.0'
        $languages = Get-IssSection 'Languages'
        $languages | Should Match 'Name: "en"; MessagesFile: "compiler:Default.isl"'
        @($languages -split "`n" | Where-Object { $_ -match '^Name:' }).Count | Should Be 1
        # Inno Setup's Ukrainian messages have no licence stated in the file (docs/THIRD-PARTY-LICENSES-AUDIT.md): not shipped
        $script:Iss | Should Not Match '(?i)Ukrainian\.isl|Name: "uk"|(?m)^uk\.'
    }
    It 'src\ and assets\ emptied first: a file the new version no longer has does not stay' {
        $delete = Get-IssSection 'InstallDelete'
        $delete | Should Match 'Type: filesandordirs; Name: "\{app\}\\src"'
        $delete | Should Match 'Type: filesandordirs; Name: "\{app\}\\assets"'
    }
    It 'only from the public copy given to it (SourceDir), without its empty logs\ and reports\' {
        $files = Get-IssSection 'Files'
        @($files -split "`n" | Where-Object { $_ -match '^Source:' }).Count | Should Be 1
        $files | Should Match 'Source: "\{#SourceDir\}\\\*"; DestDir: "\{app\}"; Excludes: "\\logs,\\reports"'
        $script:Iss | Should Match '#error SourceDir is required'
    }
    It 'Start menu for everyone, the desktop as a task ticked by default, the app''s icon; Apps & features with it' {
        $icons = Get-IssSection 'Icons'
        $icons | Should Match 'Name: "\{autoprograms\}\\PC Scanner"; Filename: "\{app\}\\PC Scanner\.exe"'
        $icons | Should Match 'Name: "\{autodesktop\}\\PC Scanner".*Tasks: desktopicon'
        $tasks = Get-IssSection 'Tasks'
        $tasks | Should Match 'Name: "desktopicon"'
        $tasks | Should Not Match 'unchecked'
        Get-IssValue 'UninstallDisplayIcon' | Should Be '{app}\PC Scanner.exe'
    }
    It 'PC Scanner is started after the install as the person, not elevated (it asks for rights itself)' {
        Get-IssSection 'Run' | Should Match 'Filename: "\{app\}\\PC Scanner\.exe".*runasoriginaluser'
    }
    It 'asks to close PC Scanner and the guardian first: the same mutex names the app and the guardian hold' {
        Get-IssValue 'AppMutex' | Should Be 'Global\PCScanner.App,Local\PCScanner.Guardian'
        Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\PCScanner.ps1') -Raw | Should Match ([regex]::Escape("New-Object Threading.Mutex(`$false, 'Global\PCScanner.App')"))
        (Get-Command Enter-GuardianInstance).Parameters['Name'].Attributes | Out-Null
        (Get-Command Enter-GuardianInstance).Definition | Should Match ([regex]::Escape("'Local\PCScanner.Guardian'"))
    }
    It 'nothing it runs comes from a folder a user can write: only {app} (Program Files) and Windows'' own PowerShell' {
        foreach ($line in @($script:Iss -split "`n" | Where-Object { $_ -match 'Filename:|Exec\(' })) {
            $line | Should Match '\{app\}|\{sys\}'
            $line | Should Not Match '\{tmp\}|\{userappdata\}|\{localappdata\}|\{commonappdata\}|\{src\}|\{userdesktop\}'
        }
        $script:Iss | Should Match ([regex]::Escape("Exec(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe')"))
    }
    It 'removing it: Uninstall.ps1 from Program Files; the data only after a Yes (No preselected), never when silent' {
        $code = Get-IssSection 'Code'
        $code | Should Match ([regex]::Escape("ExpandConstant('{app}\src\setup\Uninstall.ps1')"))
        $code | Should Match 'MB_DEFBUTTON2'
        $code | Should Match '\(not UninstallSilent\) and \(MsgBox\(CustomMessage\(''RemoveData''\)'
        $code | Should Match ([regex]::Escape("Arguments := Arguments + ' -RemoveData'"))
        $script:Iss | Should Match '(?m)^en\.RemoveData=.*Other users'' settings and reports are not touched'
    }
    It 'signed only when the build gives a sign command (3e); no elevated task in the installer' {
        $script:Iss | Should Match '(?s)#ifdef SignTool\r?\nSignTool=\{#SignTool\}\r?\nSignedUninstaller=yes\r?\n#endif'
        @([regex]::Matches($script:Iss, '(?m)^SignTool=')).Count | Should Be 1
        $script:Iss | Should Not Match 'RunLevel|schtasks|Register-ScheduledTask'
    }
}

Describe 'Installer (3b): removing - the guardian''s tasks, and the data only when asked' {
    It 'the task names are the guardian''s own' {
        @($script:UninstallTaskNames | Sort-Object) -join '|' | Should Be (@($script:GuardianTaskNames.Values | Sort-Object) -join '|')
    }
    It 'only PC Scanner''s tasks are removed, whoever registered them' {
        Mock Get-ScheduledTask { @([pscustomobject]@{ TaskName = 'PC Scanner Guardian (log on)'; TaskPath = '\' }, [pscustomobject]@{ TaskName = 'OneDrive Standalone Update Task'; TaskPath = '\' },
                [pscustomobject]@{ TaskName = 'PC Scanner Guardian (idle, on mains power)'; TaskPath = '\' }) }
        Mock Unregister-ScheduledTask { }
        @(Remove-PcScannerTasks) -join '|' | Should Be 'PC Scanner Guardian (log on)|PC Scanner Guardian (idle, on mains power)'
        Assert-MockCalled Unregister-ScheduledTask -Times 2 -Exactly -Scope It
        Assert-MockCalled Unregister-ScheduledTask -Times 0 -Scope It -ParameterFilter { $TaskName -eq 'OneDrive Standalone Update Task' }
    }
    It 'without -RemoveData (No, or a silent uninstall) no data is touched; with it, ProgramData and this account''s own folder' {
        Mock Remove-PcScannerTasks { @() }
        Mock Remove-DataTree { }
        Invoke-PcScannerUninstall
        Assert-MockCalled Remove-DataTree -Times 0 -Exactly -Scope It
        Invoke-PcScannerUninstall -RemoveData
        Assert-MockCalled Remove-DataTree -Times 2 -Exactly -Scope It
        Assert-MockCalled Remove-DataTree -Times 1 -Exactly -Scope It -ParameterFilter { $Path -eq (Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'PCScanner') }
        Assert-MockCalled Remove-DataTree -Times 1 -Exactly -Scope It -ParameterFilter { $Path -eq (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PCScanner') }
    }
}

# its own Describe: the one above mocks Remove-DataTree for the whole Describe (a Pester 3 mock lasts that long)
Describe 'Installer (3b): the data is removed without following links (real folders of this test run)' {
    It 'the data is removed WITHOUT following a junction: what it points to stays (a real folder of this test run)' {
        $base = Join-Path $script:TestTemp ('uninstall-' + [guid]::NewGuid().ToString('N'))
        $data = Join-Path $base 'PCScanner'
        $outside = Join-Path $base 'outside'
        foreach ($d in (Join-Path $data 'guardian'), (Join-Path $data 'logs\old'), $outside) { [void](New-Item -ItemType Directory -Path $d -Force) }
        [IO.File]::WriteAllText((Join-Path $data 'acknowledged.json'), '{}')
        [IO.File]::WriteAllText((Join-Path $data 'logs\old\a.log'), 'x')
        [IO.File]::SetAttributes((Join-Path $data 'acknowledged.json'), 'ReadOnly')
        [IO.File]::WriteAllText((Join-Path $outside 'precious.txt'), 'keep me')
        $junction = Join-Path $data 'guardian\link'
        cmd /c mklink /J "$junction" "$outside" | Out-Null
        try {
            Test-Path -LiteralPath (Join-Path $junction 'precious.txt') | Should Be $true          # the link works
            Remove-DataTree -Path $data
            Test-Path -LiteralPath $data | Should Be $false
            [IO.File]::ReadAllText((Join-Path $outside 'precious.txt')) | Should Be 'keep me'
            Remove-DataTree -Path $data          # gone already: nothing to do, no error
        }
        finally { cmd /c rmdir "$junction" 2>$null | Out-Null; Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'a data folder that is itself a junction: only the link goes' {
        $base = Join-Path $script:TestTemp ('uninstall-' + [guid]::NewGuid().ToString('N'))
        $outside = Join-Path $base 'outside'
        [void](New-Item -ItemType Directory -Path $outside -Force)
        [IO.File]::WriteAllText((Join-Path $outside 'precious.txt'), 'keep me')
        $link = Join-Path $base 'PCScanner'
        cmd /c mklink /J "$link" "$outside" | Out-Null
        try {
            Remove-DataTree -Path $link
            Test-Path -LiteralPath $link | Should Be $false
            Test-Path -LiteralPath (Join-Path $outside 'precious.txt') | Should Be $true
        }
        finally { Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Installer (3b): the build (tools\Installer.ps1)' {
    It 'the name: the same version name as the release ZIP' {
        Get-InstallerBaseName -Version '1.1.0' | Should Be 'PC-Scanner-Setup-1.1'
        Get-InstallerBaseName -Version '1.2.3' | Should Be 'PC-Scanner-Setup-1.2.3'
        { Get-InstallerBaseName -Version '1.2; calc' } | Should Throw 'Not a version'
    }
    It 'Inno Setup 6: the one given, else the first that is there; none = $null' {
        $there = Join-Path $script:TestTemp 'ISCC-there.exe'
        [IO.File]::WriteAllText($there, '')
        try {
            Find-InnoCompiler -Candidates @('C:\nowhere\ISCC.exe', $there) | Should Be $there
            Find-InnoCompiler -Candidates @('C:\nowhere\ISCC.exe') | Should Be $null
            Find-InnoCompiler -Path $there | Should Be $there
            Find-InnoCompiler -Path 'C:\nowhere\ISCC.exe' -Candidates @($there) | Should Be $null          # the one given or none
            @(Get-InnoCompilerCandidates) -join '|' | Should Match 'Programs\\Inno Setup 6\\ISCC\.exe'
        }
        finally { Remove-Item -LiteralPath $there -Force }
    }
    It 'only from the public copy: anything else is refused before Inno Setup runs' {
        $dir = Join-Path $script:TestTemp ('src-' + [guid]::NewGuid().ToString('N'))
        foreach ($f in 'PC Scanner.exe', 'files.manifest', 'LICENSE', 'src\PCScanner.ps1', 'src\setup\Uninstall.ps1', 'assets\pcscanner.ico') {
            [void](New-Item -ItemType Directory -Path (Split-Path -Parent (Join-Path $dir $f)) -Force); [IO.File]::WriteAllText((Join-Path $dir $f), '')
        }
        try {
            @(Get-InstallerSourceProblems -SourceDir $dir).Count | Should Be 0
            [void](New-Item -ItemType Directory -Path (Join-Path $dir 'src\remote'))
            @(Get-InstallerSourceProblems -SourceDir $dir) -join ',' | Should Be 'not public: src\remote'
            Mock Find-InnoCompiler { throw 'must not be asked' }
            { New-PublicInstaller -SourceDir $dir -OutDir (Join-Path $dir 'out') -Version '1.2.0' } | Should Throw 'Not the public copy'
            @(Get-InstallerSourceProblems -SourceDir $script:RepoRoot) -join ',' | Should Match 'missing: files.manifest'
        }
        finally { Remove-Item -LiteralPath $dir -Recurse -Force }
    }
    It 'Export-Public builds it only with -Installer, after the ZIP, from the same copy' {
        $text = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tools\Export-Public.ps1') -Raw
        $text | Should Match ([regex]::Escape('New-PublicInstaller -SourceDir $OutDir -OutDir $ZipDir'))
        $text.IndexOf('New-PublicInstaller -SourceDir') -gt $text.IndexOf('New-PublicReleaseZip -SourceDir') | Should Be $true
    }
}

Describe 'Installer (3b): what an installed copy does differently' {
    It 'no shortcut of its own: the installer made them' {
        $plan = Get-DesktopShortcutPlan -Done '' -Demo $false -ViewOnly $false -DriveType 'Fixed' -SameUser $true -Installed $true `
            -Desktop 'C:\Users\x\Desktop' -Launcher 'C:\Program Files\PC Scanner\PC Scanner.exe' -Icon 'C:\Program Files\PC Scanner\assets\pcscanner.ico' -Exists $false
        $plan.Create | Should Be $false
        $plan.Record | Should Be $null
        $plan.Why | Should Match 'installer'
        (Get-DesktopShortcutPlan -Done '' -Demo $false -ViewOnly $false -DriveType 'Fixed' -SameUser $true -Installed $false `
            -Desktop 'C:\Users\x\Desktop' -Launcher 'E:\PC Scanner\PC Scanner.exe' -Icon 'E:\PC Scanner\assets\pcscanner.ico' -Exists $false).Create | Should Be $true
    }
    It 'the release''s own page, of this repository only' {
        $info = ConvertFrom-ReleaseInfo -Release ([pscustomobject]@{ tag_name = 'v1.2.0'; draft = $false; prerelease = $false
                assets = @([pscustomobject]@{ name = 'PC-Scanner-1.2.zip'; size = 1; browser_download_url = 'https://github.com/1Bohdan1-rgb/pc-scanner/releases/download/v1.2.0/PC-Scanner-1.2.zip' }) }) -Repo '1Bohdan1-rgb/pc-scanner'
        $info.PageUrl | Should Be 'https://github.com/1Bohdan1-rgb/pc-scanner/releases/tag/v1.2.0'
    }
    $saved = @{ Kind = $script:InstallKind; State = $script:UpdateState; Ui = $script:UI }
    try {
        It '"Update" in an installed copy, the signature not set up (until 3e): the page is opened, nothing is downloaded or replaced' {
            $script:InstallKind = 'installed'; $script:UI = $null
            Mock Test-IsAdmin { $true }
            Mock Get-UpdateSetting { if ($Name -eq 'updateRepo') { '1Bohdan1-rgb/pc-scanner' } elseif ($Name -eq 'expectedCertThumbprint') { '' } else { $false } }
            $script:UpdateState = @{ Release = [pscustomobject]@{ Version = '1.2.0'; PageUrl = 'https://github.com/1Bohdan1-rgb/pc-scanner/releases/tag/v1.2.0'; Sha256 = 'a'; ZipUrl = 'x'; ZipName = 'x'; Size = 1 }; Downloading = $false }
            Mock Start-Process { }
            Mock Start-BackgroundJob { throw 'nothing is downloaded' }
            Mock Start-Updater { throw 'no file is replaced' }
            Mock Write-Log { }
            Invoke-UpdateNow -Consent
            Assert-MockCalled Start-Process -Times 1 -Exactly -Scope It -ParameterFilter { $FilePath -eq 'https://github.com/1Bohdan1-rgb/pc-scanner/releases/tag/v1.2.0' }
            Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
            $script:UpdateState.Downloading | Should Be $false
        }
        It 'a page that is not a release page of this repository is never opened' {
            $opened = @()
            Mock Write-Log { }
            Open-UpdatePage -Release ([pscustomobject]@{ Version = '9'; PageUrl = 'https://evil.example/releases/x' }) -Open { param($Url) $script:OpenedUrl = $Url } | Should Be $false
            Open-UpdatePage -Release ([pscustomobject]@{ Version = '9'; PageUrl = 'https://github.com/someone/else/releases/tag/v9' }) -Open { param($Url) $script:OpenedUrl = $Url } | Should Be $false
            Open-UpdatePage -Release ([pscustomobject]@{ Version = '9' }) -Open { param($Url) $script:OpenedUrl = $Url } | Should Be $false
        }
        It 'it cannot be opened: the note gives the address instead (both languages)' {
            foreach ($code in 'en', 'uk') {
                Set-Language -Code $code
                try { Get-Text -Key 'update.installedPageFailed' -Arguments @{ url = 'https://x' } | Should Match 'https://x' }
                finally { Set-Language -Code 'en' }
            }
            Get-Text -Key 'update.installedPage' | Should Match 'installer'
        }
        It 'a portable copy updates itself as before' {
            $script:InstallKind = 'portable'
            (Get-UpdateMode -Kind portable -IsAdmin $false -Enforce $false -Thumbprint '' -MachineTrusted $false).Mode | Should Be 'portable'
        }
    }
    finally { $script:InstallKind = $saved.Kind; $script:UpdateState = $saved.State; $script:UI = $saved.Ui }
}

Describe 'Installer (3c): removing also removes every task of \PC Scanner\' {
    It 'start without prompt of every account and the disk reader, then the folder' {
        Mock Get-ScheduledTask { @([pscustomobject]@{ TaskName = 'Start without prompt - S-1-5-21-1-2-3-1001'; TaskPath = '\PC Scanner\' }, [pscustomobject]@{ TaskName = 'Disk health reader'; TaskPath = '\PC Scanner\' },
                [pscustomobject]@{ TaskName = 'Something else'; TaskPath = '\Other\' }) }
        Mock Unregister-ScheduledTask { }
        Mock Remove-PcScannerTaskFolder { }
        @(Remove-PcScannerTasks) -join '|' | Should Be 'Start without prompt - S-1-5-21-1-2-3-1001|Disk health reader'
        Assert-MockCalled Unregister-ScheduledTask -Times 0 -Scope It -ParameterFilter { $TaskPath -eq '\Other\' }
        Assert-MockCalled Remove-PcScannerTaskFolder -Times 1 -Exactly -Scope It
        $script:UninstallTaskFolder | Should Be $script:ElevatedTaskFolder
    }
}
