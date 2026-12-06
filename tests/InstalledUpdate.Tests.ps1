. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\update\Update.Verify.ps1')
. (Join-Path $script:RepoRoot 'src\update\Updater.ps1')

# An installed copy updates itself (1.2, item 3d, src\update\Update.ps1 + Updater.ps1): only with Administrator rights, a
# signature checked against PC Scanner's own certificate and a trusted data folder - else the release's page or "start
# with rights"; everything in %ProgramData%\PCScanner\update (never %TEMP%); the app folder checked after the copy; the
# version in Apps & features. Nothing goes to the internet, nothing is installed: stand-ins and folders of this test run.

$script:Thumb = 'AB' * 20

function New-AppFolder {
    $root = Join-Path $TestDrive "app-$([guid]::NewGuid().ToString('N'))"
    foreach ($item in @(@('src\PCScanner.ps1', 'old app'), @('src\checks\Disk.ps1', 'old disk'))) {
        $path = Join-Path $root $item[0]; [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path)); [IO.File]::WriteAllText($path, $item[1])
    }
    $root
}
function New-NewVersion {
    $source = Join-Path $TestDrive "src-$([guid]::NewGuid().ToString('N'))"
    foreach ($item in @(@('src\PCScanner.ps1', 'new app'), @('src\checks\Disk.ps1', 'new disk'), @('src\checks\New.ps1', 'new check'))) {
        $path = Join-Path $source $item[0]; [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path)); [IO.File]::WriteAllText($path, $item[1])
    }
    $source
}
function New-HelperConfig {
    param([string]$Root, [string]$Source, [bool]$Installed = $true, [string]$Thumbprint = $script:Thumb)
    $work = Join-Path $TestDrive "PCScanner-update-$([guid]::NewGuid().ToString('N'))"
    [void][IO.Directory]::CreateDirectory($work)
    $logs = Join-Path $TestDrive "logs-$([guid]::NewGuid().ToString('N'))"          # the user's logs (not the work folder: the helper empties that)
    $config = Join-Path $work 'update.json'
    @{ AppPid = 0; Source = $Source; Root = $Root; ViewOnly = $false; Log = (Join-Path $logs 'update.log'); WorkFolder = $work
        EnforceSignature = $Installed; ExpectedThumbprint = $Thumbprint; FromVersion = '1.1.0'; ToVersion = '1.2.0'
        Installed = $Installed; ResultPath = (Join-Path $logs 'update-result.json'); UninstallKey = 'HKLM:\SOFTWARE\x_is1' } | ConvertTo-Json | Set-Content -LiteralPath $config -Encoding UTF8
    @{ Config = $config; Work = $work; Log = (Join-Path $logs 'update.log'); Result = (Join-Path $logs 'update-result.json') }
}

Describe 'Installed update (3d): how "Update" goes' {
    It 'a portable copy: itself, as always' {
        (Get-UpdateMode -Kind portable -IsAdmin $false -Enforce $false -Thumbprint '' -MachineTrusted $false).Mode | Should Be 'portable'
    }
    It 'installed, without Administrator rights: asks for them, whatever else is set' {
        (Get-UpdateMode -Kind installed -IsAdmin $false -Enforce $true -Thumbprint $script:Thumb -MachineTrusted $true).Mode | Should Be 'needsAdmin'
    }
    It 'installed, the signature not set up (off, no thumbprint, a broken one): the release page - never a self-update' {
        foreach ($case in @(@{ E = $false; T = $script:Thumb }, @{ E = $true; T = '' }, @{ E = $true; T = 'ABC' }, @{ E = $true; T = ('ZZ' * 20) })) {
            $m = Get-UpdateMode -Kind installed -IsAdmin $true -Enforce $case.E -Thumbprint $case.T -MachineTrusted $true
            $m.Mode | Should Be 'page'
            $m.Why | Should Match 'signature check is not set up'
        }
    }
    It 'installed, its data folder not trusted: the release page' {
        (Get-UpdateMode -Kind installed -IsAdmin $true -Enforce $true -Thumbprint $script:Thumb -MachineTrusted $false).Why | Should Match 'not safe'
    }
    It 'installed, with rights, a signature with the thumbprint (spaces and case do not matter), a trusted folder: itself' {
        (Get-UpdateMode -Kind installed -IsAdmin $true -Enforce $true -Thumbprint $script:Thumb -MachineTrusted $true).Mode | Should Be 'installed'
        (Get-UpdateMode -Kind installed -IsAdmin $true -Enforce $true -Thumbprint ('ab cd ' * 10) -MachineTrusted $true).Mode | Should Be 'installed'
    }
    It 'since 1.2 item 3e (thresholds.json as shipped: the signature required, the thumbprint set): an installed copy updates itself' {
        $m = Get-UpdateMode -Kind installed -IsAdmin $true -Enforce ([bool](Get-UpdateSetting 'enforceSignature')) -Thumbprint ([string](Get-UpdateSetting 'expectedCertThumbprint')) -MachineTrusted $true
        $m.Mode | Should Be 'installed'
    }
}

Describe 'Installed update (3d): the work folder is one only Administrators can change' {
    It 'a portable copy: %TEMP%, as always' {
        $f = New-UpdateWorkFolder
        try {
            $f.StartsWith([IO.Path]::GetTempPath().TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase) | Should Be $true
            Split-Path -Leaf $f | Should Match '^PCScanner-update-[0-9a-f]{32}$'
        }
        finally { Remove-Item -LiteralPath $f -Recurse -Force }
    }
}

Describe 'Installed update (3d): the update folder itself, and its old work folders' {
    It 'its update folder is made with the machine folder''s security; one that is not trusted is never used' {
        Mock Test-Path { $false } -ParameterFilter { $LiteralPath -like '*\PCScanner\update' }
        Mock New-DataFolder { }
        Mock Get-DataAclView { [pscustomobject]@{ Owner = 'S-1-5-32-544'; Rules = @() } }
        [void](Get-UpdateWorkRoot)
        Assert-MockCalled New-DataFolder -Times 1 -Exactly -Scope It
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*\PCScanner\update' }
        Mock Get-DataAclView { [pscustomobject]@{ Owner = 'S-1-5-21-1-2-3-1001'; Rules = @() } }
        { Get-UpdateWorkRoot } | Should Throw 'is not safe'
    }
    It 'only old work folders of PC Scanner are removed (older than a day, named PCScanner-update-<32 hex>)' {
        $root = Join-Path $TestDrive "old-$([guid]::NewGuid().ToString('N'))"
        $old = Join-Path $root ('PCScanner-update-' + ('a' * 32)); $fresh = Join-Path $root ('PCScanner-update-' + ('b' * 32)); $other = Join-Path $root 'Something'
        foreach ($d in $old, $fresh, $other) { [void][IO.Directory]::CreateDirectory($d) }
        [IO.File]::WriteAllText((Join-Path $root 'file.txt'), 'x')
        (Get-Item -LiteralPath $old).LastWriteTime = (Get-Date).AddDays(-2)
        (Get-Item -LiteralPath $other).LastWriteTime = (Get-Date).AddDays(-2)
        @(Remove-OldUpdateFolders -Root $root) -join ',' | Should Be (Split-Path -Leaf $old)
        Test-Path -LiteralPath $old | Should Be $false
        Test-Path -LiteralPath $fresh | Should Be $true
        Test-Path -LiteralPath $other | Should Be $true
    }
    It 'the new version''s confirmation works from there too (the same folder name)' {
        $work = Join-Path $TestDrive ('PCScanner-update-' + ('c' * 32)); [void][IO.Directory]::CreateDirectory($work)
        $flag = Join-Path $work 'started.flag'
        $env:PCS_UPDATE_CONFIRM = $flag
        Mock Write-Log { }
        try { Confirm-UpdateStarted | Should Be $true } finally { $env:PCS_UPDATE_CONFIRM = $null }
        Test-Path -LiteralPath $flag | Should Be $true
    }
}

Describe 'Installed update (3d): an installed copy''s work folder (its root a stand-in)' {
    It 'installed: in %ProgramData%\PCScanner\update, after its old folders are removed - never %TEMP%' {
        $root = Join-Path $TestDrive 'update-root'; [void][IO.Directory]::CreateDirectory($root)
        Mock Get-UpdateWorkRoot { (Join-Path $TestDrive 'update-root') }
        Mock Remove-OldUpdateFolders { @() }
        $f = New-UpdateWorkFolder -Installed
        Split-Path -Parent $f | Should Be $root
        Split-Path -Leaf $f | Should Match '^PCScanner-update-[0-9a-f]{32}$'
        Assert-MockCalled Remove-OldUpdateFolders -Times 1 -Exactly -Scope It
        Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\update\Update.ps1') -Raw | Should Match ([regex]::Escape("[IO.Path]::Combine([Environment]::GetFolderPath('CommonApplicationData'), `$script:DataFolderName, 'update')"))
    }
}

Describe 'Installed update (3d): "Update" pressed in an installed copy' {
    $saved = @{ Kind = $script:InstallKind; State = $script:UpdateState; Ui = $script:UI; Trusted = $script:MachineDataTrusted }
    $release = [pscustomobject]@{ Version = '1.2.0'; PageUrl = 'https://github.com/1Bohdan1-rgb/pc-scanner/releases/tag/v1.2.0'; Sha256 = ('0' * 64); ZipUrl = 'x'; ZipName = 'x.zip'; Size = 1 }
    $fakeUi = {
        $ui = @{}
        foreach ($n in 'UpdateButton', 'UpdateCloseButton', 'UpdateProgress', 'UpdateNote') { $ui[$n] = [pscustomobject]@{ IsEnabled = $true; Visibility = 'Visible'; Value = 0; Text = '' } }
        $ui
    }
    $reset = { $script:InstallKind = 'installed'; $script:MachineDataTrusted = $true; $script:UI = & $fakeUi; $script:UpdateState = @{ Release = $release; Downloading = $false; Consented = $false } }
    Mock Write-Log { }
    Mock Start-Process { }
    Mock Start-UiTask { }
    Mock Start-BackgroundJob { [pscustomobject]@{ Parameters = $Parameters } }
    try {
        It 'without Administrator rights: nothing downloaded, the page not opened, asked to start with rights' {
            & $reset
            Mock Test-IsAdmin { $false }
            Invoke-UpdateNow -Consent
            Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
            Assert-MockCalled Start-Process -Times 0 -Exactly -Scope It
            $script:UI.UpdateNote.Text | Should Be (Get-Text -Key 'update.needsAdmin')
        }
        It 'with rights, the signature not set up (e.g. a thresholds.json changed by hand): the release page, nothing downloaded' {
            & $reset
            Mock Test-IsAdmin { $true }
            Mock Get-UpdateSetting { if ($Name -eq 'updateRepo') { '1Bohdan1-rgb/pc-scanner' } elseif ($Name -eq 'expectedCertThumbprint') { '' } else { $false } }
            Invoke-UpdateNow -Consent
            Assert-MockCalled Start-Process -Times 1 -Exactly -Scope It -ParameterFilter { $FilePath -eq $release.PageUrl }
            Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
        }
        It 'everything set: downloaded into the protected folder, with the signature required and the thumbprint' {
            & $reset
            Mock Test-IsAdmin { $true }
            Mock Get-UpdateSetting { if ($Name -eq 'enforceSignature') { $true } elseif ($Name -eq 'expectedCertThumbprint') { 'AB' * 20 } elseif ($Name -eq 'updateRepo') { '1Bohdan1-rgb/pc-scanner' } else { $true } }
            Mock New-UpdateWorkFolder { (Join-Path $TestDrive ('PCScanner-update-' + ('d' * 32))) }
            Invoke-UpdateNow -Consent
            Assert-MockCalled New-UpdateWorkFolder -Times 1 -Exactly -Scope It -ParameterFilter { $Installed }
            Assert-MockCalled Start-BackgroundJob -Times 1 -Exactly -Scope It -ParameterFilter { $Parameters.EnforceSignature -eq $true -and $Parameters.ExpectedThumbprint -eq ('AB' * 20) }
            $script:UpdateState.Installed | Should Be $true
            if ($script:UpdateState.Timer) { $script:UpdateState.Timer.Stop() }
        }
        It 'the protected folder cannot be used: stopped, nothing downloaded, said' {
            & $reset
            Mock Test-IsAdmin { $true }
            Mock Get-UpdateSetting { if ($Name -eq 'enforceSignature') { $true } elseif ($Name -eq 'expectedCertThumbprint') { 'AB' * 20 } else { '1Bohdan1-rgb/pc-scanner' } }
            Mock New-UpdateWorkFolder { throw 'C:\ProgramData\PCScanner\update is not safe' }
            Invoke-UpdateNow -Consent
            Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
            $script:UI.UpdateNote.Text | Should Be (Get-Text -Key 'update.failed')
        }
    }
    finally { $script:InstallKind = $saved.Kind; $script:UpdateState = $saved.State; $script:UI = $saved.Ui; $script:MachineDataTrusted = $saved.Trusted }
}

Describe 'Installed update (3d): the helper is started from the protected folder, the signature required' {
    $saved = @{ State = $script:UpdateState; Ui = $script:UI }
    $closeUi = { $ui = @{ Root = [pscustomobject]@{} }; $ui.Root | Add-Member -MemberType ScriptMethod -Name Close -Value { }; $ui }
    Mock Write-Log { }
    Mock Start-Process { $script:StartedWith = $ArgumentList }
    try {
        It 'installed: its own copy, Update.Verify.ps1, DataPaths.ps1 and ElevatedTask.ps1 next to it; the config says so' {
            $work = Join-Path $TestDrive ('PCScanner-update-' + ('e' * 32)); [void][IO.Directory]::CreateDirectory($work)
            $script:UI = & $closeUi
            $script:UpdateState = @{ Consented = $true; Installed = $true; Release = [pscustomobject]@{ Version = '1.2.0' } }
            Mock Get-UpdateSetting { if ($Name -eq 'expectedCertThumbprint') { 'AB' * 20 } else { $false } }
            Start-Updater -Source (Join-Path $work 'unpacked') -Folder $work
            foreach ($n in 'Updater.ps1', 'Update.Verify.ps1', 'DataPaths.ps1', 'ElevatedTask.ps1') { Test-Path -LiteralPath (Join-Path $work $n) | Should Be $true }
            $config = Get-Content -LiteralPath (Join-Path $work 'update.json') -Raw | ConvertFrom-Json
            $config.Installed | Should Be $true
            $config.EnforceSignature | Should Be $true          # whatever the setting says
            $config.ExpectedThumbprint | Should Be ('AB' * 20)
            $config.ResultPath | Should Be (Join-Path $script:Paths.Logs 'update-result.json')
            $config.UninstallKey | Should Be $script:UninstallEntryKey
            Assert-MockCalled Start-Process -Times 1 -Exactly -Scope It -ParameterFilter { $FilePath -eq (Join-Path $PSHOME 'powershell.exe') }
            $script:StartedWith | Should Match ([regex]::Escape("-File `"$work\Updater.ps1`""))
        }
        It 'installed without the thumbprint: the helper is never started' {
            $work = Join-Path $TestDrive ('PCScanner-update-' + ('f' * 32)); [void][IO.Directory]::CreateDirectory($work)
            $script:UI = & $closeUi
            $script:UpdateState = @{ Consented = $true; Installed = $true; Release = [pscustomobject]@{ Version = '1.2.0' } }
            Mock Get-UpdateSetting { '' }
            { Start-Updater -Source $work -Folder $work } | Should Throw 'thumbprint'
            Assert-MockCalled Start-Process -Times 0 -Exactly -Scope It
        }
        It 'a portable copy: as before (no extra files, nothing about an installed copy)' {
            $work = Join-Path $TestDrive ('PCScanner-update-' + ('9' * 32)); [void][IO.Directory]::CreateDirectory($work)
            $script:UI = & $closeUi
            $script:UpdateState = @{ Consented = $true; Installed = $false; Release = [pscustomobject]@{ Version = '1.2.0' } }
            Mock Get-UpdateSetting { $false }
            Start-Updater -Source $work -Folder $work
            Test-Path -LiteralPath (Join-Path $work 'ElevatedTask.ps1') | Should Be $false
            (Get-Content -LiteralPath (Join-Path $work 'update.json') -Raw | ConvertFrom-Json).Installed | Should Be $false
        }
    }
    finally { $script:UpdateState = $saved.State; $script:UI = $saved.Ui }
}

Describe 'Installed update (3d): the helper (Updater.ps1)' {
    Mock Start-AppAgain { }
    Mock Set-UninstallVersion { $true }
    It 'installed, no thumbprint: nothing copied, the old version starts again' {
        $root = New-AppFolder
        $h = New-HelperConfig -Root $root -Source (New-NewVersion) -Thumbprint ''
        Invoke-Updater -ConfigPath $h.Config | Should Be $false
        Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'old app'
        Get-Content $h.Log -Raw | Should Match 'only with the certificate thumbprint'
        Assert-MockCalled Start-AppAgain -Times 1 -Exactly -Scope It
    }
    It 'installed: the signatures are always checked, with the thumbprint; another signer = nothing copied' {
        $root = New-AppFolder
        $h = New-HelperConfig -Root $root -Source (New-NewVersion)
        Mock Test-UpdateSignatures { throw '[signer] 3 of 3 files in the update are signed with another certificate' }
        Invoke-Updater -ConfigPath $h.Config | Should Be $false
        Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'old app'
        Assert-MockCalled Test-UpdateSignatures -Times 1 -Exactly -Scope It -ParameterFilter { $Enforce -and $Thumbprint -eq $script:Thumb }
    }
    It 'installed: the app folder not safe after the copy - the old version back, the note for its banner, it starts' {
        $root = New-AppFolder
        $h = New-HelperConfig -Root $root -Source (New-NewVersion)
        Mock Test-UpdateSignatures { }
        Mock Get-UpdatedTreeProblems { @("$root\src\checks\New.ps1: S-1-5-32-545 may change it") }
        Mock Wait-UpdateStarted { $true }
        Invoke-Updater -ConfigPath $h.Config | Should Be $false
        Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'old app'
        Test-Path (Join-Path $root 'src\checks\New.ps1') | Should Be $false
        (Get-Content $h.Result -Raw | ConvertFrom-Json).Version | Should Be '1.2.0'
        Get-Content $h.Log -Raw | Should Match 'not safe after the copy'
        Assert-MockCalled Start-AppAgain -Times 1 -Exactly -Scope It
        Assert-MockCalled Set-UninstallVersion -Times 0 -Exactly -Scope It
    }
    It 'installed, all right: the new version, and Apps & features says it' {
        $root = New-AppFolder
        $h = New-HelperConfig -Root $root -Source (New-NewVersion)
        Mock Test-UpdateSignatures { }
        Mock Get-UpdatedTreeProblems { @() }
        Mock Wait-UpdateStarted { $true }
        Invoke-Updater -ConfigPath $h.Config | Should Be $true
        Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'new app'
        Assert-MockCalled Set-UninstallVersion -Times 1 -Exactly -Scope It -ParameterFilter { $Key -eq 'HKLM:\SOFTWARE\x_is1' -and $Version -eq '1.2.0' }
    }
    It 'installed, the new version does not start: the old one back, its note at ResultPath (the user''s logs, not Program Files)' {
        $root = New-AppFolder
        $h = New-HelperConfig -Root $root -Source (New-NewVersion)
        Mock Test-UpdateSignatures { }
        Mock Get-UpdatedTreeProblems { @() }
        Mock Wait-UpdateStarted { $false }
        Invoke-Updater -ConfigPath $h.Config | Should Be $false
        Test-Path -LiteralPath $h.Result | Should Be $true
        Test-Path -LiteralPath (Join-Path $root 'logs\update-result.json') | Should Be $false
    }
    It 'a portable copy: no tree check, no Apps & features' {
        $root = New-AppFolder
        $h = New-HelperConfig -Root $root -Source (New-NewVersion) -Installed $false -Thumbprint ''
        Mock Get-UpdatedTreeProblems { throw 'must not be asked' }
        Mock Wait-UpdateStarted { $true }
        Invoke-Updater -ConfigPath $h.Config | Should Be $true
        Assert-MockCalled Set-UninstallVersion -Times 0 -Exactly -Scope It
    }
}

Describe 'Installed update (3d): small parts' {
    It 'the note for the old version''s banner: where it is asked to, else logs\ of the app folder as before' {
        $root = Join-Path $TestDrive 'r1'
        $path = Join-Path $TestDrive 'u\logs\update-result.json'
        Write-UpdateResult -Root $root -Version '1.2.0' -Path $path
        (Get-Content $path -Raw | ConvertFrom-Json).RolledBack | Should Be $true
        Write-UpdateResult -Root $root -Version '1.2.0'
        Test-Path (Join-Path $root 'logs\update-result.json') | Should Be $true
    }
    It 'Apps & features: only an entry that is there' {
        Set-UninstallVersion -Key 'HKLM:\SOFTWARE\PCScanner-no-such-key-test_is1' -Version '1.2.0' | Should Be $false
        Set-UninstallVersion -Key '' -Version '1.2.0' | Should Be $false
    }
    It 'the key is the installer''s own (its AppId)' {
        if (-not (Test-DevFile 'installer\PCScanner.iss')) { Set-TestInconclusive -Message 'no installer\ in this edition'; return }
        $iss = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'installer\PCScanner.iss') -Raw
        $iss -match '(?m)^AppId=\{(\{[0-9A-F-]+\})' | Should Be $true
        $script:UninstallEntryKey | Should Be ("HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$($Matches[1])_is1")
    }
    It 'the helper checks the folder with the copies PC Scanner put next to it; without them it is "not safe"' {
        (Get-Command Get-UpdatedTreeProblems).Definition | Should Match ([regex]::Escape("Join-Path `$PSScriptRoot `$name"))
        @(Get-UpdatedTreeProblems -Root 'C:\Program Files\PC Scanner') -join '' | Should Match 'missing next to the updater'
    }
    It 'removing PC Scanner removes its whole folder (also what an update added)' {
        if (-not (Test-DevFile 'installer\PCScanner.iss')) { Set-TestInconclusive -Message 'no installer\ in this edition'; return }
        $iss = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'installer\PCScanner.iss') -Raw
        $iss | Should Match '(?s)\[UninstallDelete\]\r?\n(?:;[^\n]*\n)*Type: filesandordirs; Name: "\{app\}"'
    }
    It 'texts in both languages' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try { Get-Text -Key 'update.needsAdmin' | Should Not Match '\{\w+\}|update\.' } finally { Set-Language -Code 'en' }
        }
    }
}
