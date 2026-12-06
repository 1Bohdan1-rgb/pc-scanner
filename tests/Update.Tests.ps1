. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Updates through GitHub Releases (src\update). Nothing here goes to the internet: "offline" is a real connection to a
# closed port on this PC, and a download is a file:// address.

. (Join-Path $script:RepoRoot 'src\update\Update.Fetch.ps1')
. (Join-Path $script:RepoRoot 'src\update\Update.Verify.ps1')
. (Join-Path $script:RepoRoot 'src\update\Updater.ps1')
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

function New-TestZip {
    param([string]$Path, [hashtable]$Files)
    $stream = [IO.File]::Open($Path, 'Create')
    $archive = New-Object IO.Compression.ZipArchive($stream, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($name in $Files.Keys) {
            $writer = New-Object IO.StreamWriter($archive.CreateEntry($name).Open())
            $writer.Write($Files[$name]); $writer.Dispose()
        }
    }
    finally { $archive.Dispose(); $stream.Dispose() }
}
function New-TestInstall {
    $root = Join-Path $TestDrive "app-$([guid]::NewGuid().ToString('N'))"
    foreach ($item in @(@('src\PCScanner.ps1', 'old app'), @('src\checks\Disk.ps1', 'old disk'), @('settings.json', '{"language":"uk"}'),
            @('logs\pcscanner.log', 'my log'), @('reports\r.html', 'my report'), @('src\remote\Remote.ps1', 'private, not in a public release'))) {
        $path = Join-Path $root $item[0]
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
        [IO.File]::WriteAllText($path, $item[1])
    }
    $root
}

function New-TestRelease {
    param([string]$Tag = 'v1.1.0', [string]$Repo = '1Bohdan1-rgb/pc-scanner', [string]$Name = 'PC-Scanner-1.1.0.zip', [string]$Digest)
    $asset = [pscustomobject]@{ name = $Name; size = 1234; browser_download_url = "https://github.com/$Repo/releases/download/$Tag/$Name" }
    if ($Digest) { $asset | Add-Member -NotePropertyName digest -NotePropertyValue $Digest }
    [pscustomobject]@{ tag_name = $Tag; draft = $false; prerelease = $false; assets = @($asset) }
}

Describe 'Updates: comparing versions' {
    foreach ($case in @(
            @{ A = '1.1.0'; B = '1.0.0'; Expected = 1 }
            @{ A = '1.0.0'; B = '1.1.0'; Expected = -1 }
            @{ A = '1.0.0'; B = '1.0.0'; Expected = 0 }
            @{ A = 'v1.1.0'; B = '1.0.0'; Expected = 1 }
            @{ A = 'V1.0.0'; B = 'v1.0.0'; Expected = 0 }
            @{ A = '1.0'; B = '1.0.0'; Expected = 0 }
            @{ A = '1.10.0'; B = '1.9.0'; Expected = 1 }       # numbers, not text: 10 > 9
            @{ A = '2.0.0'; B = '1.99.99'; Expected = 1 }
            @{ A = '1.0.1'; B = '1.0.0'; Expected = 1 }
            @{ A = '1.1.0-beta'; B = '1.1.0'; Expected = -1 }  # a pre-release comes before its release
            @{ A = '1.1.0-beta'; B = '1.0.0'; Expected = 1 }
            @{ A = '1.0.0+build.5'; B = '1.0.0'; Expected = 0 }
        )) {
        It "$($case.A) against $($case.B) is $($case.Expected)" {
            Compare-AppVersion -Left $case.A -Right $case.B | Should Be $case.Expected
        }
    }
    It 'a newer one, with or without v; the same or an older one is not newer' {
        Test-NewerVersion -Current '1.0.0' -Candidate 'v1.1.0' | Should Be $true
        Test-NewerVersion -Current '1.0.0' -Candidate '1.1.0' | Should Be $true
        Test-NewerVersion -Current '1.0.0' -Candidate 'v1.0.0' | Should Be $false
        Test-NewerVersion -Current '1.0.0' -Candidate '1.0' | Should Be $false
        Test-NewerVersion -Current '1.1.0' -Candidate 'v1.0.9' | Should Be $false
    }
    It 'what is not a version is never newer' {
        foreach ($tag in '', 'latest', 'release-1', '1.x', 'v', '1.0.0.0.0', 'v1..0') {
            Compare-AppVersion -Left $tag -Right '1.0.0' | Should Be $null
            Test-NewerVersion -Current '1.0.0' -Candidate $tag | Should Be $false
        }
    }
}

Describe 'Updates: what GitHub says about a release' {
    It 'takes the version from the tag, without v, and the ZIP of this repository''s release' {
        $info = ConvertFrom-ReleaseInfo -Release (New-TestRelease) -Repo '1Bohdan1-rgb/pc-scanner'
        $info.Version | Should Be '1.1.0'
        $info.ZipUrl | Should Be 'https://github.com/1Bohdan1-rgb/pc-scanner/releases/download/v1.1.0/PC-Scanner-1.1.0.zip'
        $info.Size | Should Be 1234
        $info.Sha256 | Should Be $null
    }
    It 'keeps the SHA-256 GitHub gives for the file' {
        $hash = 'AB' * 32
        (ConvertFrom-ReleaseInfo -Release (New-TestRelease -Digest "sha256:$hash") -Repo '1Bohdan1-rgb/pc-scanner').Sha256 | Should Be $hash.ToLowerInvariant()
    }
    It 'refuses a ZIP from anywhere but this repository''s releases, and a release with no ZIP' {
        $elsewhere = New-TestRelease
        $elsewhere.assets[0].browser_download_url = 'https://evil.example/PC-Scanner.zip'
        ConvertFrom-ReleaseInfo -Release $elsewhere -Repo '1Bohdan1-rgb/pc-scanner' | Should Be $null
        ConvertFrom-ReleaseInfo -Release (New-TestRelease -Repo 'someone/else') -Repo '1Bohdan1-rgb/pc-scanner' | Should Be $null
        ConvertFrom-ReleaseInfo -Release (New-TestRelease -Name 'notes.txt') -Repo '1Bohdan1-rgb/pc-scanner' | Should Be $null
    }
    It 'refuses a tag that is not a version, a draft, a pre-release, and nothing at all' {
        ConvertFrom-ReleaseInfo -Release (New-TestRelease -Tag 'latest') -Repo '1Bohdan1-rgb/pc-scanner' | Should Be $null
        $draft = New-TestRelease; $draft.draft = $true
        ConvertFrom-ReleaseInfo -Release $draft -Repo '1Bohdan1-rgb/pc-scanner' | Should Be $null
        $pre = New-TestRelease; $pre.prerelease = $true
        ConvertFrom-ReleaseInfo -Release $pre -Repo '1Bohdan1-rgb/pc-scanner' | Should Be $null
        ConvertFrom-ReleaseInfo -Release $null -Repo '1Bohdan1-rgb/pc-scanner' | Should Be $null
        ConvertFrom-ReleaseInfo -Release ([pscustomobject]@{ message = 'API rate limit exceeded' }) -Repo '1Bohdan1-rgb/pc-scanner' | Should Be $null
    }
    It 'the repository comes from thresholds.json (update.updateRepo), its default next to the version' {
        Get-UpdateSetting 'updateRepo' | Should Be '1Bohdan1-rgb/pc-scanner'
        $files = Get-ChildItem (Join-Path $script:RepoRoot 'src') -Recurse -Include *.ps1
        (@($files | Select-String -Pattern '\$script:UpdateDefaults\s*=' | ForEach-Object { "$($_.Filename)" }) -join ', ') | Should Be 'PCScanner.ps1'
        (@($files | Select-String -Pattern '1Bohdan1-rgb/pc-scanner' | ForEach-Object { "$($_.Filename)" }) -join ', ') | Should Be 'PCScanner.ps1'
    }
}

Describe 'Updates: TLS 1.2 and the certificate check' {
    It 'TLS 1.2 is on, and the old protocols are off' {
        $saved = [Net.ServicePointManager]::SecurityProtocol
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls -bor [Net.SecurityProtocolType]::Tls11
            Enable-UpdateTls
            $now = [Net.ServicePointManager]::SecurityProtocol
            ($now -band [Net.SecurityProtocolType]::Tls12) | Should Be ([Net.SecurityProtocolType]::Tls12)
            ($now -band [Net.SecurityProtocolType]::Tls) | Should Be 0
            ($now -band [Net.SecurityProtocolType]::Tls11) | Should Be 0
        }
        finally { [Net.ServicePointManager]::SecurityProtocol = $saved }
    }
    It 'nothing in the update code turns the certificate check off' {
        $text = (Get-ChildItem (Join-Path $script:RepoRoot 'src\update') -Filter *.ps1 | ForEach-Object { Get-Content $_.FullName -Raw }) -join "`n"
        $text | Should Not Match 'ServerCertificateValidationCallback|SkipCertificateCheck|CheckCertificateRevocationList\s*=\s*\$false'
        $text | Should Not Match 'http://'
    }
}

Describe 'Updates: offline, or GitHub refusing, is skipped quietly' {
    It 'a real connection that fails throws, for the caller to turn into nothing' {
        $saved = $script:UpdateApiHost
        $script:UpdateApiHost = 'https://127.0.0.1:9'      # nothing listens there
        try { { Get-LatestRelease -Repo '1Bohdan1-rgb/pc-scanner' -AppVersion '1.0.0' } | Should Throw }
        finally { $script:UpdateApiHost = $saved }
    }
    It 'a name that is not a repository is refused before any request' {
        Mock Invoke-RestMethod { throw 'must not be called' }
        { Get-LatestRelease -Repo 'not a repo; x' -AppVersion '1.0.0' } | Should Throw 'Not a GitHub repository'
        Assert-MockCalled Invoke-RestMethod -Times 0 -Exactly -Scope It
    }
}

Describe 'Updates: a failed check changes nothing on screen' {

    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Demo = $script:DemoMode; State = $script:UpdateState.Clone() }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Mock Write-Log { }
    BeforeEach { $script:UpdateState = @{ Checked = $false; Release = $null; Downloading = $false; Progress = $null; Timer = $null; Dismissed = $false }; $script:UI.UpdateBanner.Visibility = 'Collapsed' }

    foreach ($error in 'No such host is known (api.github.com:443)', 'The remote server returned an error: (403) Forbidden. API rate limit exceeded', 'The operation has timed out') {
        It "$error`: no banner, no error, a line in the log" {
            { Complete-UpdateCheck -Output $null -ErrorText $error -Context @{} } | Should Not Throw
            $script:UI.UpdateBanner.Visibility | Should Be 'Collapsed'
            Assert-MockCalled Write-Log -Scope It -ParameterFilter { $Message -like 'Update check skipped*' }
        }
    }
    It 'what came back is not a release: nothing, and no error' {
        { Complete-UpdateCheck -Output 'garbage' -ErrorText $null -Context @{} } | Should Not Throw
        { Complete-UpdateCheck -Output ([pscustomobject]@{ message = 'Not Found' }) -ErrorText $null -Context @{} } | Should Not Throw
        $script:UI.UpdateBanner.Visibility | Should Be 'Collapsed'
    }
    It 'a check that cannot even start is skipped too' {
        Mock Start-BackgroundJob { throw 'no runspace' }
        Start-UpdateCheck | Should Be $false
        $script:UI.UpdateBanner.Visibility | Should Be 'Collapsed'
    }
    It 'once per run: a second call asks nothing' {
        Mock Start-BackgroundJob { [pscustomobject]@{ Name = 'x'; Handle = [pscustomobject]@{ IsCompleted = $false } } }
        Mock Start-UiTask { }
        Start-UpdateCheck | Should Be $true
        Start-UpdateCheck | Should Be $false
        Assert-MockCalled Start-BackgroundJob -Times 1 -Exactly -Scope It
    }
    It 'never in demo mode' {
        Mock Start-BackgroundJob { throw 'must not be called' }
        $script:DemoMode = $true
        try { Start-UpdateCheck | Should Be $false }
        finally { $script:DemoMode = $saved.Demo }
        Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
    }

    $script:UI = $saved.UI
}

Describe 'Updates: the banner shows only when there is a newer version' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Version = $script:AppVersion; Busy = $script:IsScanning }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Mock Write-Log { }
    BeforeEach {
        $script:UpdateState = @{ Checked = $true; Release = $null; Downloading = $false; Progress = $null; Timer = $null; Dismissed = $false }
        $script:UI.UpdateBanner.Visibility = 'Collapsed'
        $script:AppVersion = '1.0.0'
    }
    AfterEach { $script:AppVersion = $saved.Version; $script:IsScanning = $saved.Busy }

    It 'it is there, hidden, at the top of the window' {
        $script:UI.UpdateBanner | Should Not Be $null
        (Import-Xaml -Path $script:Paths.MainXaml).UpdateBanner.Visibility | Should Be 'Collapsed'
        [Windows.Controls.Grid]::GetRow($script:UI.UpdateBanner) | Should Be 0
    }
    foreach ($case in @(@{ Tag = 'v1.0.0'; Shown = $false }, @{ Tag = '1.0.0'; Shown = $false }, @{ Tag = 'v0.9.5'; Shown = $false }, @{ Tag = 'v1.1.0'; Shown = $true }, @{ Tag = '2.0.0'; Shown = $true })) {
        It "the latest is $($case.Tag) and this is 1.0.0: shown = $($case.Shown)" {
            Complete-UpdateCheck -Output (New-TestRelease -Tag $case.Tag -Name 'PC-Scanner.zip') -ErrorText $null -Context @{}
            ($script:UI.UpdateBanner.Visibility -eq 'Visible') | Should Be $case.Shown
        }
    }
    It 'it names the new version and the one in use, in both languages, and has the button' {
        foreach ($language in 'en', 'uk') {
            Set-Language -Code $language
            try {
                Complete-UpdateCheck -Output (New-TestRelease -Tag 'v1.2.0' -Name 'PC-Scanner.zip') -ErrorText $null -Context @{}
                $script:UI.UpdateText.Text | Should Match '1\.2\.0'
                $script:UI.UpdateText.Text | Should Match '1\.0'
                $script:UI.UpdateText.Text | Should Be (Get-Text -Key 'update.available' -Arguments @{ version = '1.2.0'; current = '1.0' })
                $script:UI.UpdateButton.IsEnabled | Should Be $true
                Get-Text -Key 'update.button' | Should Not Be 'update.button'
            }
            finally { Set-Language -Code 'en' }
        }
    }
    It '"Not now" hides it for this run' {
        Complete-UpdateCheck -Output (New-TestRelease) -ErrorText $null -Context @{}
        Hide-UpdateBanner
        $script:UI.UpdateBanner.Visibility | Should Be 'Collapsed'
        Show-UpdateBanner
        $script:UI.UpdateBanner.Visibility | Should Be 'Collapsed'
    }
    It 'during a scan, Update waits and says so, and downloads nothing' {
        Mock Start-BackgroundJob { throw 'must not be called' }
        Complete-UpdateCheck -Output (New-TestRelease) -ErrorText $null -Context @{}
        $script:IsScanning = $true
        Invoke-UpdateNow -Consent
        $script:UI.UpdateNote.Text | Should Be (Get-Text -Key 'update.busy')
        Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
    }
    It 'a failed download says so in the banner, with no dialog, and Update can be pressed again' {
        Mock Show-ConfirmDialog { throw 'no dialog' }
        Complete-UpdateCheck -Output (New-TestRelease) -ErrorText $null -Context @{}
        $folder = Join-Path $TestDrive 'dl'; [void](New-Item -ItemType Directory -Path $folder)
        { Complete-UpdateDownload -Output $null -ErrorText 'The operation has timed out' -Context @{ Zip = (Join-Path $folder 'release.zip'); Folder = $folder } } | Should Not Throw
        $script:UI.UpdateNote.Text | Should Be (Get-Text -Key 'update.failed')
        $script:UI.UpdateButton.IsEnabled | Should Be $true
        $script:UI.UpdateBanner.Visibility | Should Be 'Visible'
        Test-Path -LiteralPath $folder | Should Be $false
    }
    It 'the progress is a percentage of what GitHub said the file is' {
        Get-UpdatePercent -Done 0 -Total 1000 | Should Be 0
        Get-UpdatePercent -Done 455 -Total 1000 | Should Be 45
        Get-UpdatePercent -Done 1000 -Total 1000 | Should Be 100
        Get-UpdatePercent -Done 5 -Total 0 | Should Be 0
    }
    It 'a finished, checked download starts the helper, which then has PC Scanner close' {
        Mock Start-Updater { }
        Complete-UpdateCheck -Output (New-TestRelease) -ErrorText $null -Context @{}
        $source = Join-Path $TestDrive 'unpacked'; [void][IO.Directory]::CreateDirectory($source)
        $output = [pscustomobject]@{ Sha256 = ('ab' * 32); Source = $source; Signatures = [pscustomobject]@{ Checked = 2; Valid = 0; Invalid = @('a', 'b'); Enforced = $false } }
        Complete-UpdateDownload -Output $output -ErrorText $null -Context @{ Folder = $TestDrive }
        Assert-MockCalled Start-Updater -Times 1 -Exactly -Scope It -ParameterFilter { $Source -eq (Join-Path $TestDrive 'unpacked') }
        $script:UI.UpdateNote.Text | Should Be (Get-Text -Key 'update.restarting')
    }

    $script:UI = $saved.UI
}

Describe 'Updates: the download' {
    $file = Join-Path $TestDrive 'source.zip'
    [IO.File]::WriteAllBytes($file, [byte[]](1..200))
    $url = ([Uri]$file).AbsoluteUri
    $sha = [Security.Cryptography.SHA256]::Create()
    $hash = ([BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($file))) -replace '-', '').ToLowerInvariant()

    It 'saves the file, counts its bytes, and returns its SHA-256' {
        $progress = [hashtable]::Synchronized(@{})
        $to = Join-Path $TestDrive 'a.zip'
        Save-ReleaseZip -Url $url -Path $to -Sha256 $hash -Progress $progress | Should Be $hash
        [IO.File]::ReadAllBytes($to).Length | Should Be 200
        $progress.Done | Should Be 200
    }
    It 'a file that is not the one GitHub describes is refused, and not kept' {
        $to = Join-Path $TestDrive 'b.zip'
        { Save-ReleaseZip -Url $url -Path $to -Sha256 ('0' * 64) } | Should Throw 'SHA-256'
        Test-Path -LiteralPath $to | Should Be $false
    }
    It 'one larger than any release could be is refused' {
        { Save-ReleaseZip -Url $url -Path (Join-Path $TestDrive 'c.zip') -Sha256 $hash -ExpectedBytes 1GB } | Should Throw 'too large'
        $saved = $script:UpdateMaxZipBytes
        $script:UpdateMaxZipBytes = 100
        try { { Save-ReleaseZip -Url $url -Path (Join-Path $TestDrive 'd.zip') -Sha256 $hash } | Should Throw 'too large' }
        finally { $script:UpdateMaxZipBytes = $saved }
        Test-Path -LiteralPath (Join-Path $TestDrive 'd.zip') | Should Be $false
    }
}

Describe 'Updates: the helper puts the new version over the folder' {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $release = @{
        'PC-Scanner/src/PCScanner.ps1' = 'new app'; 'PC-Scanner/src/checks/Disk.ps1' = 'new disk'; 'PC-Scanner/src/checks/New.ps1' = 'new check'
        'PC-Scanner/settings.json' = '{"language":"en"}'; 'PC-Scanner/logs/x.log' = 'not mine'
    }

    It 'new files in, the person''s settings, logs and reports kept, and files only this folder has left alone' {
        $root = New-TestInstall
        $zip = Join-Path $TestDrive 'r1.zip'; New-TestZip -Path $zip -Files $release
        $work = Join-Path $TestDrive 'w1'
        Expand-UpdateZip -Zip $zip -Destination (Join-Path $work 'unpacked')
        $source = Find-UpdateSource -Folder (Join-Path $work 'unpacked')
        (Install-UpdateFiles -Source $source -Root $root -Backup (Join-Path $work 'backup')).Count | Should Be 3
        Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'new app'
        Get-Content (Join-Path $root 'src\checks\New.ps1') -Raw | Should Be 'new check'
        Get-Content (Join-Path $root 'settings.json') -Raw | Should Be '{"language":"uk"}'
        Test-Path (Join-Path $root 'logs\x.log') | Should Be $false
        Get-Content (Join-Path $root 'src\remote\Remote.ps1') -Raw | Should Be 'private, not in a public release'
    }
    It 'a ZIP with the program at its top works too' {
        $zip = Join-Path $TestDrive 'r2.zip'; New-TestZip -Path $zip -Files @{ 'src/PCScanner.ps1' = 'new app' }
        Expand-UpdateZip -Zip $zip -Destination (Join-Path $TestDrive 'w2')
        Find-UpdateSource -Folder (Join-Path $TestDrive 'w2') | Should Be (Join-Path $TestDrive 'w2')
    }
    It 'a ZIP that is not PC Scanner is refused' {
        $zip = Join-Path $TestDrive 'r3.zip'; New-TestZip -Path $zip -Files @{ 'something/else.txt' = 'x' }
        Expand-UpdateZip -Zip $zip -Destination (Join-Path $TestDrive 'w3')
        { Find-UpdateSource -Folder (Join-Path $TestDrive 'w3') } | Should Throw 'does not hold PC Scanner'
    }
    It 'an entry that leaves its folder (zip slip) stops it all' {
        $zip = Join-Path $TestDrive 'r4.zip'; New-TestZip -Path $zip -Files @{ 'src/PCScanner.ps1' = 'x'; '../../evil.ps1' = 'x' }
        { Expand-UpdateZip -Zip $zip -Destination (Join-Path $TestDrive 'w4\deep') } | Should Throw 'outside its folder'
        Test-Path (Join-Path $TestDrive 'evil.ps1') | Should Be $false
    }
    It 'a failure halfway puts every replaced file back and removes the new ones' {
        $root = New-TestInstall
        $source = Join-Path $TestDrive 's5'
        foreach ($item in @(@('src\aaa.ps1', 'new'), @('src\PCScanner.ps1', 'new app'), @('src\checks\Disk.ps1', 'new disk'), @('src\zz\New.ps1', 'new'), @('src\zzz.ps1', 'blocked'))) {
            $path = Join-Path $source $item[0]; [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path)); [IO.File]::WriteAllText($path, $item[1])
        }
        # a file another program holds open: it cannot be replaced, after src\aaa.ps1 was added and PCScanner.ps1 replaced
        $locked = Join-Path $root 'src\zzz.ps1'; [IO.File]::WriteAllText($locked, 'in use')
        $handle = [IO.File]::Open($locked, 'Open', 'Read', 'None')
        try { { Install-UpdateFiles -Source $source -Root $root -Backup (Join-Path $TestDrive 'b5') } | Should Throw }
        finally { $handle.Dispose() }
        Test-Path (Join-Path $TestDrive 'b5\src\PCScanner.ps1') | Should Be $true      # it had been replaced, and is back
        Test-Path (Join-Path $root 'src\aaa.ps1') | Should Be $false
        Get-Content $locked -Raw | Should Be 'in use'
        Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'old app'
        Get-Content (Join-Path $root 'src\checks\Disk.ps1') -Raw | Should Be 'old disk'
        Test-Path (Join-Path $root 'src\zz\New.ps1') | Should Be $false
    }
    It 'the whole way: waits, installs, starts PC Scanner again as it was, and writes the log' {
        Mock Start-AppAgain { }
        Mock Wait-UpdateStarted { $true }
        $root = New-TestInstall
        $work = Join-Path $TestDrive 'PCScanner-update-test'
        [void][IO.Directory]::CreateDirectory($work)
        $zip = Join-Path $work 'release.zip'; New-TestZip -Path $zip -Files $release
        Expand-UpdateZip -Zip $zip -Destination (Join-Path $work 'unpacked')
        $config = Join-Path $work 'update.json'
        @{ AppPid = 0; Source = (Join-Path $work 'unpacked'); Root = $root; ViewOnly = $true; Log = (Join-Path $root 'logs\update.log'); WorkFolder = $work } | ConvertTo-Json | Set-Content -LiteralPath $config -Encoding UTF8
        Invoke-Updater -ConfigPath $config | Should Be $true
        Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'new app'
        Assert-MockCalled Start-AppAgain -Times 1 -Exactly -Scope It -ParameterFilter { $Root -eq $root -and $ViewOnly -eq $true }
        Get-Content (Join-Path $root 'logs\update.log') -Raw | Should Match 'Copied: 3 files'
    }
    It 'when it cannot update, the old version stays and still starts again' {
        Mock Start-AppAgain { }
        $root = New-TestInstall
        $work = Join-Path $TestDrive 'PCScanner-update-bad'
        [void][IO.Directory]::CreateDirectory($work)
        $notApp = Join-Path $work 'unpacked'; [void][IO.Directory]::CreateDirectory($notApp); [IO.File]::WriteAllText((Join-Path $notApp 'x.txt'), 'not PC Scanner')
        $config = Join-Path $work 'update.json'
        @{ AppPid = 0; Source = $notApp; Root = $root; ViewOnly = $false; Log = (Join-Path $root 'logs\update.log'); WorkFolder = $work } | ConvertTo-Json | Set-Content -LiteralPath $config -Encoding UTF8
        Invoke-Updater -ConfigPath $config | Should Be $false
        Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'old app'
        Assert-MockCalled Start-AppAgain -Times 1 -Exactly -Scope It
        Get-Content (Join-Path $root 'logs\update.log') -Raw | Should Match 'Not updated, the old version stays'
    }
    It 'it waits for PC Scanner to close' {
        $process = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList '-NoProfile -Command Start-Sleep -Milliseconds 1500' -WindowStyle Hidden -PassThru
        $clock = [Diagnostics.Stopwatch]::StartNew()
        Wait-AppExit -AppPid $process.Id -Seconds 20 | Should Be $true
        $clock.ElapsedMilliseconds | Should BeGreaterThan 500
        Wait-AppExit -AppPid $process.Id | Should Be $true      # gone already
    }
}

Describe 'Updates: settings in thresholds.json (update)' {
    $json = Get-Content -LiteralPath $script:Paths.Thresholds -Raw -Encoding UTF8 | ConvertFrom-Json
    $original = $script:Paths.Thresholds
    $bad = Join-Path $script:TestTemp 'thresholds-update-test.json'

    It 'updateRepo, checkOnLaunch and enforceSignature are in the file, with description and source, equal to the defaults' {
        foreach ($name in 'updateRepo', 'checkOnLaunch', 'enforceSignature', 'expectedCertThumbprint') {
            $entry = $json.update.$name
            $entry.description | Should Not BeNullOrEmpty
            $entry.source | Should Not BeNullOrEmpty
            $entry.value | Should Be $script:UpdateDefaults[$name]
            Get-UpdateSetting $name | Should Be $script:UpdateDefaults[$name]
        }
        $json.update.checkOnLaunch.value -is [bool] | Should Be $true
        $json.update.enforceSignature.value | Should Be $true       # since 1.2 (item 3e): every release is signed (Certum)
    }
    It 'a value that is not valid falls back to the default, with a line in the log; an empty repository is allowed' {
        Mock Write-Log { }
        try {
            $text = (Get-Content -LiteralPath $original -Raw -Encoding UTF8) -replace '"updateRepo":(\s*)\{ "value": "[^"]*"', '"updateRepo":$1{ "value": "evil.example/x; rm"' `
                -replace '"checkOnLaunch":(\s*)\{ "value": true', '"checkOnLaunch":$1{ "value": "no"' -replace '"enforceSignature":(\s*)\{ "value": false', '"enforceSignature":$1{ "value": true'
            Set-Content -LiteralPath $bad -Value $text -Encoding UTF8
            $script:Paths.Thresholds = $bad
            Import-Thresholds
            Get-UpdateSetting 'updateRepo' | Should Be '1Bohdan1-rgb/pc-scanner'
            Get-UpdateSetting 'checkOnLaunch' | Should Be $true
            Get-UpdateSetting 'enforceSignature' | Should Be $true      # a valid true is read
            Assert-MockCalled Write-Log -Scope It -ParameterFilter { $Message -match "'update.updateRepo' is missing or not valid" }
            Assert-MockCalled Write-Log -Scope It -ParameterFilter { $Message -match "'update.checkOnLaunch' is missing or not valid" }

            Set-Content -LiteralPath $bad -Value ($text -replace '"updateRepo":(\s*)\{ "value": "[^"]*"', '"updateRepo":$1{ "value": ""') -Encoding UTF8
            Import-Thresholds
            Get-UpdateSetting 'updateRepo' | Should Be ''
        }
        finally { $script:Paths.Thresholds = $original; Import-Thresholds; Remove-Item -LiteralPath $bad -ErrorAction SilentlyContinue }
    }
    It 'no file at all: the built-in defaults' {
        Mock Write-Log { }
        try {
            $script:Paths.Thresholds = Join-Path $script:TestTemp 'does-not-exist.json'
            Import-Thresholds
            Get-UpdateSetting 'checkOnLaunch' | Should Be $true
            Get-UpdateSetting 'enforceSignature' | Should Be $true          # strict also without the file (1.2 item 3e)
        }
        finally { $script:Paths.Thresholds = $original; Import-Thresholds }
    }
}

Describe 'Updates: checkOnLaunch and "Check for updates"' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Version = $script:AppVersion; Demo = $script:DemoMode }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Mock Write-Log { }
    Mock Show-ConfirmDialog { throw 'no dialog' }
    BeforeEach {
        $script:UpdateState = @{ Checked = $false; Checking = $false; ManualPending = $false; Release = $null; Downloading = $false; Progress = $null; Timer = $null; Dismissed = $false }
        $script:UpdateSettings = @{ updateRepo = '1Bohdan1-rgb/pc-scanner'; checkOnLaunch = $true; enforceSignature = $false }
        $script:UI.UpdateBanner.Visibility = 'Collapsed'
        $script:AppVersion = '1.0.0'
        $script:AboutDialog = New-AboutDialog
    }
    AfterEach { $script:AppVersion = $saved.Version; $script:DemoMode = $saved.Demo; $script:AboutDialog = $null; Import-Thresholds }

    It 'checkOnLaunch = false: nothing is asked at start' {
        Mock Start-BackgroundJob { throw 'must not be called' }
        $script:UpdateSettings.checkOnLaunch = $false
        Start-UpdateCheck | Should Be $false
        Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
    }
    It 'checkOnLaunch = false: "Check for updates" still asks' {
        Mock Start-BackgroundJob { [pscustomobject]@{ Name = 'x' } }
        Mock Start-UiTask { }
        $script:UpdateSettings.checkOnLaunch = $false
        Start-UpdateCheck -Manual | Should Be $true
        Assert-MockCalled Start-BackgroundJob -Times 1 -Exactly -Scope It -ParameterFilter { $Parameters.Repo -eq '1Bohdan1-rgb/pc-scanner' }
        $script:AboutDialog.UpdateStatus.Text | Should Be (Get-Text -Key 'update.checking')
        $script:AboutDialog.CheckUpdatesButton.IsEnabled | Should Be $false
    }
    It 'no repository (updateRepo = ""): never asks, and the button says checks are off' {
        Mock Start-BackgroundJob { throw 'must not be called' }
        $script:UpdateSettings.updateRepo = ''
        Start-UpdateCheck | Should Be $false
        Start-UpdateCheck -Manual | Should Be $false
        Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
        $script:AboutDialog.UpdateStatus.Text | Should Be (Get-Text -Key 'update.checkOff')
        (New-AboutDialog).CheckUpdatesButton.IsEnabled | Should Be $false
    }
    It 'the button is in About, usable; not in demo mode' {
        $script:AboutDialog.CheckUpdatesButton.IsEnabled | Should Be $true
        $script:DemoMode = $true
        (New-AboutDialog).CheckUpdatesButton.IsEnabled | Should Be $false
    }
    It 'up to date: one calm line, no banner' {
        Complete-UpdateCheck -Output (New-TestRelease -Tag 'v1.0.0') -ErrorText $null -Context @{ Manual = $true }
        $script:UI.UpdateBanner.Visibility | Should Be 'Collapsed'
        $script:AboutDialog.UpdateStatus.Text | Should Be (Get-Text -Key 'update.upToDate' -Arguments @{ current = '1.0' })
        $script:AboutDialog.CheckUpdatesButton.IsEnabled | Should Be $true
    }
    It 'offline: no error, no dialog, "could not check now" - and the button can be pressed again' {
        { Complete-UpdateCheck -Output $null -ErrorText 'No such host is known (api.github.com:443)' -Context @{ Manual = $true } } | Should Not Throw
        $script:AboutDialog.UpdateStatus.Text | Should Be (Get-Text -Key 'update.checkFailed')
        $script:AboutDialog.CheckUpdatesButton.IsEnabled | Should Be $true
        $script:UI.UpdateBanner.Visibility | Should Be 'Collapsed'
        Assert-MockCalled Show-ConfirmDialog -Times 0 -Exactly -Scope It
    }
    It 'a newer one: the banner, also after "Not now", and the line says so' {
        $script:UpdateState.Dismissed = $true
        Complete-UpdateCheck -Output (New-TestRelease -Tag 'v1.3.0') -ErrorText $null -Context @{ Manual = $true }
        $script:UI.UpdateBanner.Visibility | Should Be 'Visible'
        $script:AboutDialog.UpdateStatus.Text | Should Be (Get-Text -Key 'update.checkNewer' -Arguments @{ version = '1.3.0' })
    }
    It 'pressed while the check at start still runs: no second request, the running one answers the press' {
        Mock Start-BackgroundJob { [pscustomobject]@{ Name = 'x' } }
        Mock Start-UiTask { }
        Start-UpdateCheck | Should Be $true
        Start-UpdateCheck -Manual | Should Be $true
        Assert-MockCalled Start-BackgroundJob -Times 1 -Exactly -Scope It
        Complete-UpdateCheck -Output (New-TestRelease -Tag 'v1.0.0') -ErrorText $null -Context @{ Manual = $false }
        $script:AboutDialog.UpdateStatus.Text | Should Be (Get-Text -Key 'update.upToDate' -Arguments @{ current = '1.0' })
    }
    It 'texts in both languages' {
        foreach ($key in 'checkButton', 'checking', 'upToDate', 'checkNewer', 'checkFailed', 'checkOff', 'notesTitle') {
            Get-Text -Key "update.$key" | Should Not Be "update.$key"
        }
        Set-Language -Code 'uk'
        try { Get-Text -Key 'update.checkButton' | Should Be 'Перевірити оновлення' } finally { Set-Language -Code 'en' }
    }

    $script:UI = $saved.UI
}

Describe 'Updates: a newer version is found (GitHub API mocked)' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Version = $script:AppVersion }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Mock Write-Log { }
    BeforeEach {
        $script:UpdateState = @{ Checked = $true; Checking = $false; Release = $null; Downloading = $false; Progress = $null; Timer = $null; Dismissed = $false }
        $script:UI.UpdateBanner.Visibility = 'Collapsed'
        $script:AppVersion = '1.1.0'
    }
    AfterEach { $script:AppVersion = $saved.Version }

    It 'asks only api.github.com for this repository''s latest release, naming itself without anything about this PC' {
        Mock Invoke-RestMethod { New-TestRelease -Tag 'v1.2.0' }
        $answer = Get-LatestRelease -Repo '1Bohdan1-rgb/pc-scanner' -AppVersion '1.1.0'
        Assert-MockCalled Invoke-RestMethod -Times 1 -Exactly -Scope It -ParameterFilter {
            $Uri -eq 'https://api.github.com/repos/1Bohdan1-rgb/pc-scanner/releases/latest' -and $Headers['User-Agent'] -eq 'PC-Scanner/1.1.0' -and
            (@($Headers.Keys) -join ',') -notmatch 'Authorization|Cookie' -and $Uri -notmatch [regex]::Escape($env:COMPUTERNAME)
        }
        Complete-UpdateCheck -Output $answer -ErrorText $null -Context @{}
        $script:UI.UpdateBanner.Visibility | Should Be 'Visible'
        $script:UI.UpdateText.Text | Should Match '1\.2\.0'
        $script:UpdateState.Release.Version | Should Be '1.2.0'
    }
    It 'the same version from the API: nothing shown' {
        Mock Invoke-RestMethod { New-TestRelease -Tag 'v1.1.0' }
        Complete-UpdateCheck -Output (Get-LatestRelease -Repo '1Bohdan1-rgb/pc-scanner' -AppVersion '1.1.0') -ErrorText $null -Context @{}
        $script:UI.UpdateBanner.Visibility | Should Be 'Collapsed'
    }
    It 'the release notes are in the banner, as plain text' {
        $release = New-TestRelease -Tag 'v1.2.0'
        $release | Add-Member -NotePropertyName body -NotePropertyValue "## What's new`r`n`r`n- **Faster** disk check`r`n* Fewer false warnings`a"
        Complete-UpdateCheck -Output $release -ErrorText $null -Context @{}
        $script:UI.UpdateNotesPanel.Visibility | Should Be 'Visible'
        $script:UI.UpdateNotes.Text | Should Be ("What's new`n`n" + [char]0x2022 + " Faster disk check`n" + [char]0x2022 + ' Fewer false warnings')
    }
    It 'no notes: no notes panel; very long notes are cut' {
        Complete-UpdateCheck -Output (New-TestRelease -Tag 'v1.2.0') -ErrorText $null -Context @{}
        $script:UI.UpdateNotesPanel.Visibility | Should Be 'Collapsed'
        $long = ConvertTo-ReleaseNotesText -Body ('x' * 5000)
        $long.Length | Should Be ($script:UpdateNotesMaxChars + 1)
        $long | Should Match ([string][char]0x2026 + '$')
    }

    $script:UI = $saved.UI
}

Describe 'Updates: the SHA-256 check before anything is installed' {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $zipPath = Join-Path $TestDrive 'PC-Scanner-1.2.0.zip'
    New-TestZip -Path $zipPath -Files @{ 'PC-Scanner/src/PCScanner.ps1' = 'new app'; 'PC-Scanner/src/lang/en.json' = '{}' }
    $url = ([Uri]$zipPath).AbsoluteUri
    $hash = Get-FileSha256 -Path $zipPath
    function New-WorkFolder { $f = Join-Path $TestDrive "PCScanner-update-$([guid]::NewGuid().ToString('N'))"; [void][IO.Directory]::CreateDirectory($f); $f }

    It 'the same SHA-256: downloaded, unpacked, PC Scanner found in it' {
        $work = New-WorkFolder
        $result = Save-VerifiedUpdate -Url $url -Folder $work -FileName 'PC-Scanner-1.2.0.zip' -Sha256 $hash.ToUpperInvariant()
        $result.Sha256 | Should Be $hash
        Get-Content (Join-Path $result.Source 'src\PCScanner.ps1') -Raw | Should Be 'new app'
    }
    It 'another SHA-256: stopped with [hash], and nothing kept - not the ZIP, not what was unpacked' {
        $work = New-WorkFolder
        { Save-VerifiedUpdate -Url $url -Folder $work -FileName 'PC-Scanner-1.2.0.zip' -Sha256 ('0' * 64) } | Should Throw '[hash]'
        @(Get-ChildItem -LiteralPath $work -Recurse -Force).Count | Should Be 0
        { Save-ReleaseZip -Url $url -Path (Join-Path $work 'x.zip') -Sha256 'not-a-hash' } | Should Throw '[nohash]'
    }
    Context 'no SHA-256' {
        It 'no SHA-256 in the release: stopped with [nohash] before anything is downloaded' {
            $work = New-WorkFolder
            Mock Save-ReleaseZip { throw 'must not be called' }
            { Save-VerifiedUpdate -Url $url -Folder $work -FileName 'PC-Scanner-1.2.0.zip' } | Should Throw '[nohash]'
            Assert-MockCalled Save-ReleaseZip -Times 0 -Exactly -Scope It
        }
    }
    It 'the release''s checksum file (<zip>.sha256): its SHA-256 is used; a wrong one stops it' {
        $sums = Join-Path $TestDrive 'PC-Scanner-1.2.0.zip.sha256'
        [IO.File]::WriteAllText($sums, "$hash  PC-Scanner-1.2.0.zip`n")
        (Save-VerifiedUpdate -Url $url -Folder (New-WorkFolder) -FileName 'PC-Scanner-1.2.0.zip' -ShaUrl ([Uri]$sums).AbsoluteUri).Sha256 | Should Be $hash
        [IO.File]::WriteAllText($sums, "$('1' * 64) *PC-Scanner-1.2.0.zip`n")
        { Save-VerifiedUpdate -Url $url -Folder (New-WorkFolder) -FileName 'PC-Scanner-1.2.0.zip' -ShaUrl ([Uri]$sums).AbsoluteUri } | Should Throw '[hash]'
    }
    It 'GitHub''s SHA-256 and the checksum file disagree: stopped' {
        $sums = Join-Path $TestDrive 'other.sha256'
        [IO.File]::WriteAllText($sums, ('2' * 64))
        { Save-VerifiedUpdate -Url $url -Folder (New-WorkFolder) -FileName 'PC-Scanner-1.2.0.zip' -Sha256 $hash -ShaUrl ([Uri]$sums).AbsoluteUri } | Should Throw 'two different'
        Get-ReleaseChecksum -Url ([Uri]$sums).AbsoluteUri -FileName 'whatever.zip' | Should Be ('2' * 64)      # one hash alone: that one
    }
    It 'the release says where its checksum file is, only from this repository''s releases' {
        $release = New-TestRelease -Tag 'v1.2.0' -Name 'PC-Scanner-1.2.0.zip'
        $release.assets += [pscustomobject]@{ name = 'PC-Scanner-1.2.0.zip.sha256'; size = 90; browser_download_url = 'https://github.com/1Bohdan1-rgb/pc-scanner/releases/download/v1.2.0/PC-Scanner-1.2.0.zip.sha256' }
        (ConvertFrom-ReleaseInfo -Release $release -Repo '1Bohdan1-rgb/pc-scanner').ShaUrl | Should Be 'https://github.com/1Bohdan1-rgb/pc-scanner/releases/download/v1.2.0/PC-Scanner-1.2.0.zip.sha256'
        $release.assets[1].browser_download_url = 'https://evil.example/PC-Scanner-1.2.0.zip.sha256'
        (ConvertFrom-ReleaseInfo -Release $release -Repo '1Bohdan1-rgb/pc-scanner').ShaUrl | Should Be $null
    }
}

Describe 'Updates: the Authenticode signature (update.enforceSignature)' {
    $folder = Join-Path $TestDrive 'unsigned'
    foreach ($item in @(@('src\PCScanner.ps1', 'Write-Output 1'), @('src\checks\Disk.ps1', 'Write-Output 2'), @('src\lang\en.json', '{}'))) {
        $path = Join-Path $folder $item[0]; [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path)); [IO.File]::WriteAllText($path, $item[1])
    }

    It 'enforceSignature = true and the scripts are not signed: stopped with [signature], naming them' {
        { Test-UpdateSignatures -Folder $folder -Enforce } | Should Throw '[signature] 2 of 2 files'
    }
    Context 'HashMismatch' {
        It 'enforceSignature = true and a signature that does not match the file (HashMismatch): stopped' {
            Mock Get-UpdateSignatureInfo { [pscustomobject]@{ Status = $(if ($Path -like '*Disk.ps1') { 'HashMismatch' } else { 'Valid' }); Thumbprint = 'AB' * 20 } }
            { Test-UpdateSignatures -Folder $folder -Enforce } | Should Throw 'Disk.ps1 (HashMismatch)'
        }
    }
    Context 'all valid' {
        It 'enforceSignature = true and every script validly signed: goes on' {
            Mock Get-UpdateSignatureInfo { [pscustomobject]@{ Status = 'Valid'; Thumbprint = 'AB' * 20 } }
            $report = Test-UpdateSignatures -Folder $folder -Enforce
            $report.Checked | Should Be 2      # scripts and programs only: en.json cannot be signed
            $report.Valid | Should Be 2
        }
    }
    It 'enforceSignature = false (until Certum): not signed goes on, and the report says so for the log' {
        $report = Test-UpdateSignatures -Folder $folder
        $report.Enforced | Should Be $false
        @($report.Invalid).Count | Should Be 2
        $report.Invalid[0] | Should Match 'NotSigned'
    }
    It 'the real Windows check is used (Get-AuthenticodeSignature): an unsigned script is NotSigned' {
        $info = Get-UpdateSignatureInfo -Path (Join-Path $folder 'src\PCScanner.ps1')
        $info.Status | Should Be 'NotSigned'
        $info.Thumbprint | Should Be ''
    }
    It 'the download stops on it too, and keeps nothing' {
        $zip = Join-Path $TestDrive 'u.zip'
        New-TestZip -Path $zip -Files @{ 'src/PCScanner.ps1' = 'x' }
        $work = Join-Path $TestDrive 'PCScanner-update-sig'; [void][IO.Directory]::CreateDirectory($work)
        { Save-VerifiedUpdate -Url ([Uri]$zip).AbsoluteUri -Folder $work -FileName 'u.zip' -Sha256 (Get-FileSha256 $zip) -EnforceSignature $true } | Should Throw '[signature]'
        @(Get-ChildItem -LiteralPath $work -Recurse -Force).Count | Should Be 0
    }
    It 'the helper checks once more, right before copying: nothing is replaced' {
        Mock Start-AppAgain { }
        $root = New-TestInstall
        $work = Join-Path $TestDrive 'PCScanner-update-sig2'; [void][IO.Directory]::CreateDirectory($work)
        $config = Join-Path $work 'update.json'
        @{ AppPid = 0; Source = $folder; Root = $root; ViewOnly = $false; Log = (Join-Path $root 'logs\update.log'); WorkFolder = $work; EnforceSignature = $true } |
            ConvertTo-Json | Set-Content -LiteralPath $config -Encoding UTF8
        Invoke-Updater -ConfigPath $config | Should Be $false
        Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'old app'
        Get-Content (Join-Path $root 'logs\update.log') -Raw | Should Match 'Not updated, the old version stays: \[signature\]'
    }
}

Describe 'Updates: nothing is downloaded or installed without the person pressing Update' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Version = $script:AppVersion; Busy = $script:IsScanning }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Mock Write-Log { }
    BeforeEach {
        $script:UpdateState = @{ Checked = $true; Checking = $false; Release = $null; Downloading = $false; Progress = $null; Timer = $null; Dismissed = $false; Consented = $false }
        $script:AppVersion = '1.0.0'; $script:IsScanning = $false
    }
    AfterEach { $script:AppVersion = $saved.Version; $script:IsScanning = $saved.Busy }

    It 'a newer version found: only shown - no download started' {
        Mock Start-BackgroundJob { throw 'must not be called' }
        Complete-UpdateCheck -Output (New-TestRelease -Tag 'v1.2.0' -Digest "sha256:$('ab' * 32)") -ErrorText $null -Context @{}
        $script:UI.UpdateBanner.Visibility | Should Be 'Visible'
        Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
        $script:UpdateState.Consented | Should Be $false
    }
    It 'Invoke-UpdateNow without the press (-Consent): nothing downloaded' {
        Mock Start-BackgroundJob { throw 'must not be called' }
        Complete-UpdateCheck -Output (New-TestRelease -Tag 'v1.2.0' -Digest "sha256:$('ab' * 32)") -ErrorText $null -Context @{}
        Invoke-UpdateNow
        Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
    }
    It 'the helper is never started without the press: no process, PC Scanner does not close' {
        Mock Start-Process { throw 'must not be called' }
        { Start-Updater -Source $TestDrive -Folder $TestDrive } | Should Throw 'press'
        Assert-MockCalled Start-Process -Times 0 -Exactly -Scope It
    }
    It 'with the press: the verified download starts, with the SHA-256 and the signature setting' {
        Mock Start-BackgroundJob { [pscustomobject]@{ Name = 'x' } }
        Mock Start-UiTask { }
        Complete-UpdateCheck -Output (New-TestRelease -Tag 'v1.2.0' -Digest "sha256:$('ab' * 32)") -ErrorText $null -Context @{}
        Invoke-UpdateNow -Consent
        Assert-MockCalled Start-BackgroundJob -Times 1 -Exactly -Scope It -ParameterFilter {
            $Command -eq 'Save-VerifiedUpdate' -and $Parameters.Sha256 -eq ('ab' * 32) -and $Parameters.EnforceSignature -eq $true -and $Parameters.ExpectedThumbprint -eq '575453F847CA4ACDB659D93B7A8AE498028FACFA'
        }
        $script:UpdateState.Consented | Should Be $true
        Stop-UpdateProgress
    }
    It 'the release gives no SHA-256 at all: not downloaded, and the banner says why' {
        Mock Start-BackgroundJob { throw 'must not be called' }
        Complete-UpdateCheck -Output (New-TestRelease -Tag 'v1.2.0') -ErrorText $null -Context @{}
        Invoke-UpdateNow -Consent
        Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
        $script:UI.UpdateNote.Text | Should Be (Get-Text -Key 'update.noHash')
    }
    It 'the Update button is the press' {
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\PCScanner.ps1') -Raw) | Should Match 'UpdateButton\.add_Click\(\{ Invoke-UiAction \{ Invoke-UpdateNow -Consent \} \}\)'
    }
    foreach ($case in @(@{ Error = '[hash] The downloaded file is not the one the release describes'; Key = 'update.hashMismatch' }
            @{ Error = '[nohash] The release gives no SHA-256'; Key = 'update.noHash' }
            @{ Error = '[signature] 3 of 90 files in the update have no valid signature'; Key = 'update.badSignature' }
            @{ Error = 'The operation has timed out'; Key = 'update.failed' })) {
        It "a stopped download ($($case.Key)): said in the banner, nothing installed, no dialog" {
            Mock Start-Updater { throw 'must not be called' }
            Mock Show-ConfirmDialog { throw 'no dialog' }
            Complete-UpdateCheck -Output (New-TestRelease -Tag 'v1.2.0' -Digest "sha256:$('ab' * 32)") -ErrorText $null -Context @{}
            $folder = Join-Path $TestDrive "dl-$([guid]::NewGuid().ToString('N'))"; [void](New-Item -ItemType Directory -Path $folder)
            { Complete-UpdateDownload -Output $null -ErrorText $case.Error -Context @{ Folder = $folder } } | Should Not Throw
            $script:UI.UpdateNote.Text | Should Be (Get-Text -Key $case.Key)
            Assert-MockCalled Start-Updater -Times 0 -Exactly -Scope It
            Test-Path -LiteralPath $folder | Should Be $false
        }
    }
    It 'texts in both languages' {
        foreach ($key in 'hashMismatch', 'noHash', 'badSignature', 'rolledBack') {
            foreach ($language in 'en', 'uk') {
                Set-Language -Code $language
                try { Get-Text -Key "update.$key" | Should Not Be "update.$key" } finally { Set-Language -Code 'en' }
            }
        }
    }

    $script:UI = $saved.UI
}

Describe 'Updates: the old version is kept, and comes back when the new one does not start' {
    function New-Source {
        $source = Join-Path $TestDrive "src-$([guid]::NewGuid().ToString('N'))"
        foreach ($item in @(@('src\PCScanner.ps1', 'new app'), @('src\checks\Disk.ps1', 'new disk'), @('src\checks\New.ps1', 'new check'))) {
            $path = Join-Path $source $item[0]; [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path)); [IO.File]::WriteAllText($path, $item[1])
        }
        $source
    }
    function New-UpdaterConfig {
        param([string]$Root, [string]$Source)
        $work = Join-Path $TestDrive "PCScanner-update-$([guid]::NewGuid().ToString('N'))"
        [void][IO.Directory]::CreateDirectory($work)
        $config = Join-Path $work 'update.json'
        @{ AppPid = 0; Source = $Source; Root = $Root; ViewOnly = $false; Log = (Join-Path $Root 'logs\update.log'); WorkFolder = $work
            EnforceSignature = $false; FromVersion = '1.1.0'; ToVersion = '1.2.0' } | ConvertTo-Json | Set-Content -LiteralPath $config -Encoding UTF8
        $config
    }

    Context 'it starts' {
        It 'the new version starts (its window is up): kept, no note for the next start' {
            Mock Start-AppAgain { }
            Mock Wait-UpdateStarted { $true }
            $root = New-TestInstall
            Invoke-Updater -ConfigPath (New-UpdaterConfig -Root $root -Source (New-Source)) | Should Be $true
            Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'new app'
            Test-Path (Join-Path $root 'logs\update-result.json') | Should Be $false
            Assert-MockCalled Start-AppAgain -Times 1 -Exactly -Scope It -ParameterFilter { $ConfirmPath -like '*started.flag' }
            Get-Content (Join-Path $root 'logs\update.log') -Raw | Should Match 'version 1\.2\.0 started'
        }
    }
    Context 'it does not start' {
        It 'the new version does not start: the old files come back, new ones go, the old version starts and will say why' {
            Mock Start-AppAgain { }
            Mock Wait-UpdateStarted { $false }
            $root = New-TestInstall
            Invoke-Updater -ConfigPath (New-UpdaterConfig -Root $root -Source (New-Source)) | Should Be $false
            Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'old app'
            Get-Content (Join-Path $root 'src\checks\Disk.ps1') -Raw | Should Be 'old disk'
            Test-Path (Join-Path $root 'src\checks\New.ps1') | Should Be $false
            Get-Content (Join-Path $root 'settings.json') -Raw | Should Be '{"language":"uk"}'
            (Get-Content (Join-Path $root 'logs\update-result.json') -Raw | ConvertFrom-Json).Version | Should Be '1.2.0'
            Assert-MockCalled Start-AppAgain -Times 2 -Exactly -Scope It
            Assert-MockCalled Start-AppAgain -Times 1 -Exactly -Scope It -ParameterFilter { -not $ConfirmPath }
            Get-Content (Join-Path $root 'logs\update.log') -Raw | Should Match 'did not start: putting the old version back'
        }
    }
    It 'waiting for the window: the file = started; the process ending first or no window in time = not started' {
        $flag = Join-Path $TestDrive 'started.flag'
        [IO.File]::WriteAllText($flag, '')
        Wait-UpdateStarted -Process $null -ConfirmPath $flag -Seconds 5 | Should Be $true
        Remove-Item -LiteralPath $flag
        Wait-UpdateStarted -Process ([pscustomobject]@{ HasExited = $true }) -ConfirmPath $flag -Seconds 30 | Should Be $false
        $clock = [Diagnostics.Stopwatch]::StartNew()
        Wait-UpdateStarted -Process ([pscustomobject]@{ HasExited = $false }) -ConfirmPath $flag -Seconds 1 | Should Be $false
        $clock.Elapsed.TotalSeconds | Should BeLessThan 5
    }
    It 'the new version says it started: only into an update folder''s started.flag, from the environment' {
        $good = Join-Path $TestDrive "PCScanner-update-$('a' * 32)"
        [void][IO.Directory]::CreateDirectory($good)
        $env:PCS_UPDATE_CONFIRM = Join-Path $good 'started.flag'
        try { Confirm-UpdateStarted } finally { $env:PCS_UPDATE_CONFIRM = $null }
        Test-Path (Join-Path $good 'started.flag') | Should Be $true
        $env:PCS_UPDATE_CONFIRM | Should BeNullOrEmpty

        $env:PCS_UPDATE_CONFIRM = Join-Path $TestDrive 'elsewhere.txt'
        try { Confirm-UpdateStarted } finally { $env:PCS_UPDATE_CONFIRM = $null }
        Test-Path (Join-Path $TestDrive 'elsewhere.txt') | Should Be $false
    }
    It 'back on the old version: its banner says the new one did not start, once' {
        Add-Type -AssemblyName PresentationFramework
        $savedUi = $script:UI; $savedLogs = $script:Paths.Logs
        $script:UI = Import-Xaml -Path $script:Paths.MainXaml
        $root = Join-Path $TestDrive 'rolled-back'
        $script:Paths.Logs = Join-Path $root 'logs'
        try {
            Write-UpdateResult -Root $root -Version '1.2.0'
            Show-UpdateRollbackNote | Should Be $true
            $script:UI.UpdateBanner.Visibility | Should Be 'Visible'
            $script:UI.UpdateText.Text | Should Be (Get-Text -Key 'update.rolledBack' -Arguments @{ version = '1.2.0'; current = (Get-AppVersionText) })
            $script:UI.UpdateButton.Visibility | Should Be 'Collapsed'
            Test-Path (Join-Path $script:Paths.Logs 'update-result.json') | Should Be $false
            Show-UpdateRollbackNote | Should Be $false
        }
        finally { $script:UI = $savedUi; $script:Paths.Logs = $savedLogs }
    }
}

Describe 'Updates: the signer certificate (update.expectedCertThumbprint)' {
    $mine = 'A1B2C3D4E5F60718293A4B5C6D7E8F9012345678'
    $other = '0000111122223333444455556666777788889999'
    $folder = Join-Path $TestDrive 'signed'
    foreach ($item in @(@('src\PCScanner.ps1', 'Write-Output 1'), @('src\checks\Disk.ps1', 'Write-Output 2'), @('src\lang\en.json', '{}'))) {
        $path = Join-Path $folder $item[0]; [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path)); [IO.File]::WriteAllText($path, $item[1])
    }

    It 'in thresholds.json: the Certum certificate''s thumbprint (1.2 item 3e)' {
        $json = Get-Content -LiteralPath $script:Paths.Thresholds -Raw -Encoding UTF8 | ConvertFrom-Json
        $json.update.expectedCertThumbprint.value | Should Be '575453F847CA4ACDB659D93B7A8AE498028FACFA'
        $json.update.expectedCertThumbprint.description | Should Not BeNullOrEmpty
        $json.update.expectedCertThumbprint.source | Should Not BeNullOrEmpty
        Get-UpdateSetting 'expectedCertThumbprint' | Should Be '575453F847CA4ACDB659D93B7A8AE498028FACFA'
    }
    It 'spaces, case and the invisible marks Windows copies along do not matter' {
        $pasted = [string][char]0x200E + 'a1 b2 c3 d4 e5 f6 07 18 29 3a 4b 5c 6d 7e 8f 90 12 34 56 78' + [char]0x00A0
        ConvertTo-CertThumbprint -Text $pasted | Should Be $mine
        ConvertTo-UpdateThumbprint -Text $pasted | Should Be $mine
    }
    Context 'from the file' {
        It 'a pasted thumbprint is read as one; one that is not a thumbprint stays (no signature matches it), with a line in the log' {
            Mock Write-Log { }
            Import-UpdateSettings -Json ([pscustomobject]@{ update = [pscustomobject]@{ expectedCertThumbprint = [pscustomobject]@{ value = 'a1 b2 c3 d4 e5 f6 07 18 29 3a 4b 5c 6d 7e 8f 90 12 34 56 78' } } })
            Get-UpdateSetting 'expectedCertThumbprint' | Should Be $mine
            Import-UpdateSettings -Json ([pscustomobject]@{ update = [pscustomobject]@{ expectedCertThumbprint = [pscustomobject]@{ value = 'not a thumbprint' } } })
            Get-UpdateSetting 'expectedCertThumbprint' | Should Be 'NOTATHUMBPRINT'
            Assert-MockCalled Write-Log -Scope It -ParameterFilter { $Message -match "expectedCertThumbprint' is not a 40-character" }
            Import-Thresholds
        }
    }
    Context 'set, and every file signed with it' {
        It 'goes on (any spelling of the same thumbprint)' {
            Mock Get-UpdateSignatureInfo { [pscustomobject]@{ Status = 'Valid'; Thumbprint = 'A1B2C3D4E5F60718293A4B5C6D7E8F9012345678' } }
            $report = Test-UpdateSignatures -Folder $folder -Enforce -Thumbprint 'a1b2 c3d4 e5f6 0718 293a 4b5c 6d7e 8f90 1234 5678'
            $report.Valid | Should Be 2
            $report.Pinned | Should Be $true
        }
    }
    Context 'set, and a valid signature by another certificate' {
        It 'stopped with [signer], naming the files; the banner says it is not the author''s certificate' {
            Mock Get-UpdateSignatureInfo { [pscustomobject]@{ Status = 'Valid'; Thumbprint = '0000111122223333444455556666777788889999' } }
            { Test-UpdateSignatures -Folder $folder -Enforce -Thumbprint $mine } | Should Throw '[signer] 2 of 2 files'
            { Test-UpdateSignatures -Folder $folder -Enforce -Thumbprint $mine } | Should Throw "another signer $other"
            Get-UpdateFailureKey -ErrorText '[signer] 2 of 2 files in the update are signed with another certificate' | Should Be 'update.wrongSigner'
        }
    }
    Context 'set, one file from another signer and one not valid' {
        It 'stopped as [signature] (not only another signer)' {
            Mock Get-UpdateSignatureInfo { if ($Path -like '*Disk.ps1') { [pscustomobject]@{ Status = 'HashMismatch'; Thumbprint = 'A1B2C3D4E5F60718293A4B5C6D7E8F9012345678' } } else { [pscustomobject]@{ Status = 'Valid'; Thumbprint = '0000111122223333444455556666777788889999' } } }
            { Test-UpdateSignatures -Folder $folder -Enforce -Thumbprint $mine } | Should Throw '[signature] 2 of 2'
        }
    }
    Context 'set, and the right certificate on a file that was changed after signing' {
        It 'stopped: the thumbprint alone is not enough' {
            Mock Get-UpdateSignatureInfo { [pscustomobject]@{ Status = 'HashMismatch'; Thumbprint = 'A1B2C3D4E5F60718293A4B5C6D7E8F9012345678' } }
            { Test-UpdateSignatures -Folder $folder -Enforce -Thumbprint $mine } | Should Throw '[signature]'
        }
    }
    Context 'empty: any valid signature, as before' {
        It 'another certificate''s valid signature goes on' {
            Mock Get-UpdateSignatureInfo { [pscustomobject]@{ Status = 'Valid'; Thumbprint = '0000111122223333444455556666777788889999' } }
            $report = Test-UpdateSignatures -Folder $folder -Enforce -Thumbprint ''
            $report.Valid | Should Be 2
            $report.Pinned | Should Be $false
        }
    }
    Context 'enforceSignature = false: only the log' {
        It 'another signer and unsigned files go on, and the report lists them' {
            Mock Get-UpdateSignatureInfo { if ($Path -like '*Disk.ps1') { [pscustomobject]@{ Status = 'NotSigned'; Thumbprint = '' } } else { [pscustomobject]@{ Status = 'Valid'; Thumbprint = '0000111122223333444455556666777788889999' } } }
            $report = Test-UpdateSignatures -Folder $folder -Thumbprint $mine
            $report.Enforced | Should Be $false
            @($report.Invalid).Count | Should Be 2
        }
    }
    Context 'the helper, right before copying' {
        It 'another signer: nothing is replaced' {
            Mock Start-AppAgain { }
            Mock Get-UpdateSignatureInfo { [pscustomobject]@{ Status = 'Valid'; Thumbprint = '0000111122223333444455556666777788889999' } }
            $root = New-TestInstall
            $work = Join-Path $TestDrive 'PCScanner-update-signer'; [void][IO.Directory]::CreateDirectory($work)
            $config = Join-Path $work 'update.json'
            @{ AppPid = 0; Source = $folder; Root = $root; ViewOnly = $false; Log = (Join-Path $root 'logs\update.log'); WorkFolder = $work
                EnforceSignature = $true; ExpectedThumbprint = $mine } | ConvertTo-Json | Set-Content -LiteralPath $config -Encoding UTF8
            Invoke-Updater -ConfigPath $config | Should Be $false
            Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'old app'
            Get-Content (Join-Path $root 'logs\update.log') -Raw | Should Match 'Not updated, the old version stays: \[signer\]'
        }
        It 'no thumbprint set: any valid signature, and the log says the thumbprint is not set' {
            Mock Start-AppAgain { }
            Mock Wait-UpdateStarted { $true }
            Mock Get-UpdateSignatureInfo { [pscustomobject]@{ Status = 'Valid'; Thumbprint = '0000111122223333444455556666777788889999' } }
            $root = New-TestInstall
            $work = Join-Path $TestDrive 'PCScanner-update-nopin'; [void][IO.Directory]::CreateDirectory($work)
            $config = Join-Path $work 'update.json'
            @{ AppPid = 0; Source = $folder; Root = $root; ViewOnly = $false; Log = (Join-Path $root 'logs\update.log'); WorkFolder = $work
                EnforceSignature = $true; ExpectedThumbprint = '' } | ConvertTo-Json | Set-Content -LiteralPath $config -Encoding UTF8
            Invoke-Updater -ConfigPath $config | Should Be $true
            Get-Content (Join-Path $root 'logs\update.log') -Raw | Should Match 'no certificate thumbprint set'
        }
    }
    Context 'the app passes it on' {
        Add-Type -AssemblyName PresentationFramework
        $saved = @{ UI = $script:UI; Version = $script:AppVersion }
        $script:UI = Import-Xaml -Path $script:Paths.MainXaml
        It 'enforceSignature = true: the download gets the thumbprint; empty = a line in the log' {
            Mock Write-Log { }
            Mock Start-BackgroundJob { [pscustomobject]@{ Name = 'x' } }
            Mock Start-UiTask { }
            $script:AppVersion = '1.0.0'
            $script:UpdateState = @{ Checked = $true; Checking = $false; Release = $null; Downloading = $false; Progress = $null; Timer = $null; Dismissed = $false; Consented = $false }
            $script:UpdateSettings = @{ updateRepo = '1Bohdan1-rgb/pc-scanner'; checkOnLaunch = $true; enforceSignature = $true; expectedCertThumbprint = $mine }
            try {
                Complete-UpdateCheck -Output (New-TestRelease -Tag 'v1.2.0' -Digest "sha256:$('ab' * 32)") -ErrorText $null -Context @{}
                Invoke-UpdateNow -Consent
                Stop-UpdateProgress
                Assert-MockCalled Start-BackgroundJob -Times 1 -Exactly -Scope It -ParameterFilter { $Parameters.EnforceSignature -eq $true -and $Parameters.ExpectedThumbprint -eq $mine }
                Assert-MockCalled Write-Log -Times 0 -Exactly -Scope It -ParameterFilter { $Message -match 'no certificate thumbprint set' }

                $script:UpdateState.Downloading = $false
                $script:UpdateSettings.expectedCertThumbprint = ''
                Invoke-UpdateNow -Consent
                Stop-UpdateProgress
                Assert-MockCalled Write-Log -Times 1 -Exactly -Scope It -ParameterFilter { $Message -match 'no certificate thumbprint set' }
            }
            finally { $script:AppVersion = $saved.Version; $script:UpdateState.Downloading = $false; Import-Thresholds }
        }
        It 'texts in both languages' {
            foreach ($language in 'en', 'uk') {
                Set-Language -Code $language
                try { Get-Text -Key 'update.wrongSigner' | Should Not Be 'update.wrongSigner' } finally { Set-Language -Code 'en' }
            }
        }
        $script:UI = $saved.UI
    }
}

Describe 'Updates: files the new version no longer has are removed - only those of the old version''s list' {
    # an installed old version with its files.manifest, plus files that are not on that list (private module, own notes)
    function New-ManifestInstall {
        param([string[]]$Extra = @())
        $root = New-TestInstall      # src\PCScanner.ps1, src\checks\Disk.ps1, settings, logs, reports, src\remote\Remote.ps1
        foreach ($item in @(@('src\checks\Old.ps1', 'old check'), @('src\old\Gone.ps1', 'old module'), @('src\config\thresholds.json', '{"mine":1}'),
                @('my-notes.txt', 'the person''s own file'))) {
            $path = Join-Path $root $item[0]; [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path)); [IO.File]::WriteAllText($path, $item[1])
        }
        $list = @('src\PCScanner.ps1', 'src\checks\Disk.ps1', 'src\checks\Old.ps1', 'src\old\Gone.ps1', 'src\config\thresholds.json') + $Extra
        [IO.File]::WriteAllLines((Join-Path $root 'files.manifest'), [string[]](@('# old release') + $list))
        $root
    }
    function New-ManifestSource {
        param([string]$Name, [switch]$NoManifest)
        $source = Join-Path $TestDrive $Name
        foreach ($item in @(@('src\PCScanner.ps1', 'new app'), @('src\checks\Disk.ps1', 'new disk'))) {
            $path = Join-Path $source $item[0]; [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path)); [IO.File]::WriteAllText($path, $item[1])
        }
        if (-not $NoManifest) { [void](Write-UpdateManifest -Folder $source) }
        $source
    }

    It 'the release list: every file, not settings / logs / reports, not itself; read back the same' {
        $folder = Join-Path $TestDrive 'm1'
        foreach ($p in 'src\PCScanner.ps1', 'src\a\b.ps1', 'Start.bat', 'settings.json', 'logs\x.log', 'reports\r.html') {
            $path = Join-Path $folder $p; [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path)); [IO.File]::WriteAllText($path, 'x')
        }
        Write-UpdateManifest -Folder $folder | Should Be 3
        (@(Read-UpdateManifest -Folder $folder) -join ',') | Should Be 'src\a\b.ps1,src\PCScanner.ps1,Start.bat'
        Write-UpdateManifest -Folder $folder | Should Be 3      # written again: it does not list itself
    }
    It 'a file the old version had and the new one has not is removed (in the backup), with its folder once empty' {
        $root = New-ManifestInstall
        $backup = Join-Path $TestDrive 'mb2'
        $copied = Install-UpdateFiles -Source (New-ManifestSource 'ms2') -Root $root -Backup $backup
        (@($copied.Removed) -join ',') | Should Be 'src\checks\Old.ps1,src\old\Gone.ps1'
        Test-Path (Join-Path $root 'src\checks\Old.ps1') | Should Be $false
        Test-Path (Join-Path $root 'src\old') | Should Be $false
        Get-Content (Join-Path $backup 'src\checks\Old.ps1') -Raw | Should Be 'old check'
        Get-Content (Join-Path $backup 'src\old\Gone.ps1') -Raw | Should Be 'old module'
        Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'new app'
        (@(Read-UpdateManifest -Folder $root) -join ',') | Should Be 'src\checks\Disk.ps1,src\PCScanner.ps1'      # the new list is in place
    }
    It 'never removed: files not on the old list (private module, own files), settings, logs, reports, src\config' {
        $root = New-ManifestInstall -Extra @('settings.json', 'logs\pcscanner.log', 'reports\r.html')
        [void](Install-UpdateFiles -Source (New-ManifestSource 'ms3') -Root $root -Backup (Join-Path $TestDrive 'mb3'))
        Get-Content (Join-Path $root 'src\remote\Remote.ps1') -Raw | Should Be 'private, not in a public release'
        Get-Content (Join-Path $root 'my-notes.txt') -Raw | Should Be 'the person''s own file'
        Get-Content (Join-Path $root 'src\config\thresholds.json') -Raw | Should Be '{"mine":1}'
        Get-Content (Join-Path $root 'settings.json') -Raw | Should Be '{"language":"uk"}'
        Get-Content (Join-Path $root 'logs\pcscanner.log') -Raw | Should Be 'my log'
        Get-Content (Join-Path $root 'reports\r.html') -Raw | Should Be 'my report'
    }
    It 'no list of the old version (an older install), or none in the new version: nothing is removed, as before' {
        $root = New-ManifestInstall
        Remove-Item (Join-Path $root 'files.manifest')
        (@((Install-UpdateFiles -Source (New-ManifestSource 'ms4') -Root $root -Backup (Join-Path $TestDrive 'mb4')).Removed)).Count | Should Be 0
        Test-Path (Join-Path $root 'src\checks\Old.ps1') | Should Be $true
        $root = New-ManifestInstall
        (@((Install-UpdateFiles -Source (New-ManifestSource 'ms5' -NoManifest) -Root $root -Backup (Join-Path $TestDrive 'mb5')).Removed)).Count | Should Be 0
        Test-Path (Join-Path $root 'src\checks\Old.ps1') | Should Be $true
    }
    It 'a list that is not of PC Scanner (no src\PCScanner.ps1) counts as none' {
        $folder = Join-Path $TestDrive 'm6'; [void][IO.Directory]::CreateDirectory($folder)
        [IO.File]::WriteAllLines((Join-Path $folder 'files.manifest'), [string[]]@('C:\Windows\System32\x.dll', 'my-notes.txt'))
        Read-UpdateManifest -Folder $folder | Should BeNullOrEmpty
    }
    It 'entries that leave the folder or name a drive are ignored: nothing outside is touched' {
        $outside = Join-Path $TestDrive 'outside.txt'; [IO.File]::WriteAllText($outside, 'keep me')
        $root = New-ManifestInstall -Extra @('..\outside.txt', $outside, '\outside.txt', 'src\..\..\outside.txt')
        $copied = Install-UpdateFiles -Source (New-ManifestSource 'ms7') -Root $root -Backup (Join-Path $TestDrive 'mb7')
        Get-Content $outside -Raw | Should Be 'keep me'
        (@($copied.Removed) -join ',') | Should Be 'src\checks\Old.ps1,src\old\Gone.ps1'
    }
    It 'a file the new list forgot but the new version has is not removed' {
        $root = New-ManifestInstall
        $source = New-ManifestSource 'ms8'
        [IO.File]::WriteAllText((Join-Path $source 'src\checks\Old.ps1'), 'still here in the new version')      # not on its list
        [void](Install-UpdateFiles -Source $source -Root $root -Backup (Join-Path $TestDrive 'mb8'))
        Get-Content (Join-Path $root 'src\checks\Old.ps1') -Raw | Should Be 'still here in the new version'
    }
    It 'a removal that fails halfway puts everything back: the replaced files and the files already removed' {
        $root = New-ManifestInstall -Extra @('src\zz-locked.ps1')
        $locked = Join-Path $root 'src\zz-locked.ps1'; [IO.File]::WriteAllText($locked, 'in use')
        $handle = [IO.File]::Open($locked, 'Open', 'Read', 'None')
        try { { Install-UpdateFiles -Source (New-ManifestSource 'ms9') -Root $root -Backup (Join-Path $TestDrive 'mb9') } | Should Throw }
        finally { $handle.Dispose() }
        Get-Content (Join-Path $root 'src\checks\Old.ps1') -Raw | Should Be 'old check'
        Get-Content (Join-Path $root 'src\old\Gone.ps1') -Raw | Should Be 'old module'
        Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'old app'
        Get-Content $locked -Raw | Should Be 'in use'
    }
    It 'the new version does not start: the rollback brings the removed files back too' {
        Mock Start-AppAgain { }
        Mock Wait-UpdateStarted { $false }
        Mock Write-UpdateResult { }
        $root = New-ManifestInstall
        $work = Join-Path $TestDrive 'PCScanner-update-manifest'
        [void][IO.Directory]::CreateDirectory($work)
        $config = Join-Path $work 'update.json'
        @{ AppPid = 0; Source = (New-ManifestSource 'ms10'); Root = $root; ViewOnly = $false; Log = (Join-Path $root 'logs\update.log'); WorkFolder = $work; FromVersion = '1.1.0'; ToVersion = '1.2.0' } |
            ConvertTo-Json | Set-Content -LiteralPath $config -Encoding UTF8
        Invoke-Updater -ConfigPath $config | Should Be $false
        Get-Content (Join-Path $root 'src\checks\Old.ps1') -Raw | Should Be 'old check'
        Get-Content (Join-Path $root 'src\old\Gone.ps1') -Raw | Should Be 'old module'
        Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'old app'
        Get-Content (Join-Path $root 'logs\update.log') -Raw | Should Match '2 old file\(s\) the new version no longer has removed'
    }
    It 'every public release gets its list: tools\Export-Public.ps1 writes it' {
        $export = Join-Path $script:RepoRoot 'tools\Export-Public.ps1'
        if (-not (Test-Path -LiteralPath $export)) { Set-TestInconclusive 'tools\ is not in the public edition'; return }
        (Get-Content -LiteralPath $export -Raw) | Should Match ([regex]::Escape('Write-UpdateManifest -Folder $OutDir'))
    }
}
