. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Updates through GitHub Releases (src\update). Nothing here goes to the internet: "offline" is a real connection to a
# closed port on this PC, and a download is a file:// address.

. (Join-Path $script:RepoRoot 'src\update\Update.Fetch.ps1')
. (Join-Path $script:RepoRoot 'src\update\Updater.ps1')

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
    It 'the repository is one constant, next to the version' {
        $script:UpdateRepo | Should Be '1Bohdan1-rgb/pc-scanner'
        $files = Get-ChildItem (Join-Path $script:RepoRoot 'src') -Recurse -Include *.ps1
        (@($files | Select-String -Pattern '\$script:UpdateRepo\s*=' | ForEach-Object { "$($_.Filename):$($_.LineNumber)" }) -join ', ') | Should Be 'PCScanner.ps1:43'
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
        Invoke-UpdateNow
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
    It 'a finished download starts the helper, which then has PC Scanner close' {
        Mock Start-Updater { }
        Complete-UpdateCheck -Output (New-TestRelease) -ErrorText $null -Context @{}
        $zip = Join-Path $TestDrive 'release.zip'; [IO.File]::WriteAllText($zip, 'x')
        Complete-UpdateDownload -Output ('ab' * 32) -ErrorText $null -Context @{ Zip = $zip; Folder = $TestDrive }
        Assert-MockCalled Start-Updater -Times 1 -Exactly -Scope It -ParameterFilter { $Zip -eq (Join-Path $TestDrive 'release.zip') }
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
        { Save-ReleaseZip -Url $url -Path (Join-Path $TestDrive 'c.zip') -ExpectedBytes 1GB } | Should Throw 'too large'
        $saved = $script:UpdateMaxZipBytes
        $script:UpdateMaxZipBytes = 100
        try { { Save-ReleaseZip -Url $url -Path (Join-Path $TestDrive 'd.zip') } | Should Throw 'too large' }
        finally { $script:UpdateMaxZipBytes = $saved }
        Test-Path -LiteralPath (Join-Path $TestDrive 'd.zip') | Should Be $false
    }
}

Describe 'Updates: the helper puts the new version over the folder' {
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
        Install-UpdateFiles -Source $source -Root $root -Backup (Join-Path $work 'backup') | Should Be 3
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
        $root = New-TestInstall
        $work = Join-Path $TestDrive 'PCScanner-update-test'
        [void][IO.Directory]::CreateDirectory($work)
        $zip = Join-Path $work 'release.zip'; New-TestZip -Path $zip -Files $release
        $config = Join-Path $work 'update.json'
        @{ AppPid = 0; Zip = $zip; Root = $root; ViewOnly = $true; Log = (Join-Path $root 'logs\update.log'); WorkFolder = $work } | ConvertTo-Json | Set-Content -LiteralPath $config -Encoding UTF8
        Invoke-Updater -ConfigPath $config | Should Be $true
        Get-Content (Join-Path $root 'src\PCScanner.ps1') -Raw | Should Be 'new app'
        Assert-MockCalled Start-AppAgain -Times 1 -Exactly -Scope It -ParameterFilter { $Root -eq $root -and $ViewOnly -eq $true }
        Get-Content (Join-Path $root 'logs\update.log') -Raw | Should Match 'Done: 3 files'
    }
    It 'when it cannot update, the old version stays and still starts again' {
        Mock Start-AppAgain { }
        $root = New-TestInstall
        $work = Join-Path $TestDrive 'PCScanner-update-bad'
        [void][IO.Directory]::CreateDirectory($work)
        $zip = Join-Path $work 'release.zip'; [IO.File]::WriteAllText($zip, 'not a zip')
        $config = Join-Path $work 'update.json'
        @{ AppPid = 0; Zip = $zip; Root = $root; ViewOnly = $false; Log = (Join-Path $root 'logs\update.log'); WorkFolder = $work } | ConvertTo-Json | Set-Content -LiteralPath $config -Encoding UTF8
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
