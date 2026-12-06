. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The public release ZIP: tools\Export-Public.ps1 packs its copy into PC-Scanner-<version>.zip + .sha256 and checks the
# ZIP itself for anything of the private remote module. Fake release folders in TestDrive; nothing is published.
# tools\ is not in the public edition: there these tests are skipped.

$script:ReleaseTool = Join-Path $script:RepoRoot 'tools\PublicRelease.ps1'
$script:HasReleaseTool = Test-Path -LiteralPath $script:ReleaseTool
if ($script:HasReleaseTool) { . $script:ReleaseTool }

# A small release folder as Export-Public leaves it: the app's start, the stand-ins of this tree, the two text files.
function New-FakeRelease {
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Recurse -Force }
    foreach ($folder in 'src\transport', 'src\lang', 'assets', 'logs') { [void](New-Item -ItemType Directory -Path (Join-Path $Path $folder) -Force) }
    Set-Content -LiteralPath (Join-Path $Path 'src\PCScanner.ps1') -Value "`$script:AppVersion = '1.2.0'`nfunction Start-Something { Assert-OperatorAuthorized -Context `$null }" -Encoding UTF8
    Copy-Item -LiteralPath (Join-Path $script:RepoRoot 'src\transport\RemoteHooks.ps1') -Destination (Join-Path $Path 'src\transport\RemoteHooks.ps1')
    Set-Content -LiteralPath (Join-Path $Path 'src\lang\en.json') -Value '{ "app": { "title": "PC Scanner" } }' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $Path 'src\lang\uk.json') -Value '{ "app": { "title": "PC Scanner" } }' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $Path 'README.md') -Value 'PC Scanner' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $Path 'logs\.gitkeep') -Value '' -Encoding UTF8
    $Path
}

function Get-ZipNames {
    param([string]$Zip)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($Zip)
    try { @($archive.Entries | ForEach-Object FullName) } finally { $archive.Dispose() }
}

Describe 'Public release: the ZIP and its .sha256 (fake release folders)' {
    if (-not $script:HasReleaseTool) {
        It 'tools\PublicRelease.ps1 is not in this edition' { Set-TestInconclusive -Message 'no tools\ in this edition' }
        return
    }
    $names = Get-PrivateModuleNames -Root $script:RepoRoot
    $out = Join-Path $TestDrive 'zips'
    $make = { param($Source) New-PublicReleaseZip -SourceDir $Source -OutDir $out -Version '1.2.0' -Names $names }

    It 'a clean release folder: PC-Scanner-<version>.zip and its .sha256 are made, and the ZIP is clean' {
        $release = & $make (New-FakeRelease -Path (Join-Path $TestDrive 'clean'))
        Split-Path -Leaf $release.Zip | Should Be 'PC-Scanner-1.2.zip'
        Test-Path -LiteralPath $release.Zip | Should Be $true
        Test-Path -LiteralPath $release.Sha256File | Should Be $true
        $hash = (Get-FileHash -LiteralPath $release.Zip -Algorithm SHA256).Hash.ToLowerInvariant()
        [IO.File]::ReadAllText($release.Sha256File) | Should BeExactly "$hash  PC-Scanner-1.2.zip`n"
        $release.Sha256 | Should Be $hash
        @(Test-PublicReleaseZip -ZipPath $release.Zip -Names $names).Count | Should Be 0
    }
    It 'paths inside the ZIP as in the earlier releases: forward slashes, no top folder' {
        $release = & $make (New-FakeRelease -Path (Join-Path $TestDrive 'layout'))
        $entries = @(Get-ZipNames -Zip $release.Zip)
        $entries -contains 'src/PCScanner.ps1' | Should Be $true
        $entries -contains 'src/transport/RemoteHooks.ps1' | Should Be $true
        @($entries | Where-Object { $_ -match '\\' }).Count | Should Be 0
    }
    It 'the updater can read the .sha256 it writes (as sha256sum writes it)' {
        $release = & $make (New-FakeRelease -Path (Join-Path $TestDrive 'sum'))
        $line = [IO.File]::ReadAllText($release.Sha256File).Trim()
        $line -match '^([0-9a-f]{64})\s+\*?(.+?)$' | Should Be $true
        $Matches[2] | Should Be 'PC-Scanner-1.2.zip'
    }

    $planted = @(
        @{ Name = 'src\remote planted into the folder'; Plant = { param($p) [void](New-Item -ItemType Directory -Path (Join-Path $p 'src\remote\lang') -Force); Set-Content (Join-Path $p 'src\remote\lang\en.json') '{}' }; Match = 'private folder in the ZIP: src/remote/' }
        @{ Name = 'a Remote.ps1 anywhere'; Plant = { param($p) Set-Content (Join-Path $p 'src\Remote.ps1') '# x' }; Match = "Remote.ps1 in the ZIP: src/Remote.ps1" }
        @{ Name = 'a function of the remote module'; Plant = { param($p) Set-Content (Join-Path $p 'src\Extra.ps1') ("function {0} {{ 'real' }}" -f $names.ModuleOnly[0]) }; Match = 'a function of the remote module' }
        @{ Name = 'a call of a function of the remote module'; Plant = { param($p) Set-Content (Join-Path $p 'src\Extra.ps1') ("{0} -Context `$null" -f $names.ModuleOnly[0]) }; Match = 'a function of the remote module' }
        @{ Name = 'a real Invoke-AgentFix outside the stand-ins'; Plant = { param($p) Set-Content (Join-Path $p 'src\Extra.ps1') 'function Invoke-AgentFix { param($FixId) Start-Real $FixId }' }; Match = 'defines Invoke-AgentFix' }
        @{ Name = 'stand-ins that do not fail closed any more'; Plant = { param($p) $f = Join-Path $p 'src\transport\RemoteHooks.ps1'; (Get-Content $f -Raw).Replace("throw '@scan.otherPcUnavailable'", '$true') | Set-Content $f }; Match = 'not the fail-closed stand-ins' }
        @{ Name = 'a text section of the module'; Plant = { param($p) Set-Content (Join-Path $p 'src\lang\uk.json') '{ "app": { }, "consent": { "title": "x" } }' -Encoding UTF8 }; Match = "text section 'consent'" }
        @{ Name = 'the agent folder'; Plant = { param($p) [void](New-Item -ItemType Directory -Path (Join-Path $p 'agent') -Force); Set-Content (Join-Path $p 'agent\PCScannerAgent.ps1') '#' }; Match = 'private folder in the ZIP: agent/' }
    )
    foreach ($case in $planted) {
        It "$($case.Name): the script fails, and no ZIP / .sha256 is left" {
            $source = New-FakeRelease -Path (Join-Path $TestDrive 'planted')
            & $case.Plant $source
            $message = $null
            try { [void](& $make $source) } catch { $message = $_.Exception.Message }
            $message | Should Match 'NOT A VALID RELEASE'
            $message | Should Match ([regex]::Escape($case.Match))
            Test-Path -LiteralPath (Join-Path $out 'PC-Scanner-1.2.zip') | Should Be $false
            Test-Path -LiteralPath (Join-Path $out 'PC-Scanner-1.2.zip.sha256') | Should Be $false
        }
    }
    It 'the module''s names come from this tree: the module-only functions and the stand-ins' {
        $names.StandIns -contains 'Invoke-AgentFix' | Should Be $true
        $names.StandIns -contains 'Assert-OperatorAuthorized' | Should Be $true
        if (Test-Path -LiteralPath (Join-Path $script:RepoRoot 'src\remote')) { $names.ModuleOnly.Count | Should BeGreaterThan 10 }
        @($names.ModuleOnly | Where-Object { $names.StandIns -contains $_ }).Count | Should Be 0
    }
    It 'never inside the folder it packs' {
        $source = New-FakeRelease -Path (Join-Path $TestDrive 'self')
        { New-PublicReleaseZip -SourceDir $source -OutDir (Join-Path $source 'out') -Version '1.2.0' -Names $names } | Should Throw 'inside the folder it packs'
    }
    It 'the version name: 1.1.0 -> 1.1 (as the 1.1 release), 1.2.3 stays, and it is read from src\PCScanner.ps1' {
        Get-ReleaseVersionName -Version '1.1.0' | Should Be '1.1'
        Get-ReleaseVersionName -Version '1.2.3' | Should Be '1.2.3'
        { Get-ReleaseVersionName -Version 'x' } | Should Throw
        Get-SourceAppVersion -Root $script:RepoRoot | Should Be $script:AppVersion
    }
}

Describe 'Public release: Export-Public makes and checks the ZIP' {
    if (-not $script:HasReleaseTool) {
        It 'tools\Export-Public.ps1 is not in this edition' { Set-TestInconclusive -Message 'no tools\ in this edition' }
        return
    }
    $exportText = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tools\Export-Public.ps1') -Raw
    It 'packs only after its own check of the copy (and after the tests, with -RunTests), and fails without a ZIP otherwise' {
        $exportText.IndexOf('New-PublicReleaseZip') | Should BeGreaterThan $exportText.IndexOf("Checked: nothing private in the copy.")
        $exportText.IndexOf('New-PublicReleaseZip') | Should BeGreaterThan $exportText.IndexOf('if ($RunTests) {')
        $exportText | Should Match 'catch \{\s+Write-Host \$_\.Exception\.Message -ForegroundColor Red\s+exit 1'
        $exportText | Should Match "Tests failed \(\{0\}\): no release ZIP"
        $exportText | Should Not Match 'gh release|git push|Invoke-RestMethod|Invoke-WebRequest'          # nothing is published
    }
    It 'the whole run on this tree (-NoSign: a test never signs for real): exit 0, PC-Scanner-<version>-UNSIGNED.zip + .sha256 next to the copy, the ZIP clean' {
        $copy = Join-Path $TestDrive 'export\PC-Scanner-public'
        $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $log = & $powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $script:RepoRoot 'tools\Export-Public.ps1') -OutDir $copy -NoSign 2>&1
        $exit = $LASTEXITCODE
        ($log | Out-String) | Should Match 'Checked in the ZIP itself'
        ($log | Out-String) | Should Match 'Not signed \(-NoSign\)'
        $exit | Should Be 0
        $zip = Join-Path $TestDrive ('export\PC-Scanner-{0}-UNSIGNED.zip' -f (Get-ReleaseVersionName -Version $script:AppVersion))
        Test-Path -LiteralPath $zip | Should Be $true
        Test-Path -LiteralPath "$zip.sha256" | Should Be $true
        @(Test-PublicReleaseZip -ZipPath $zip -Names (Get-PrivateModuleNames -Root $script:RepoRoot)).Count | Should Be 0
        @(Get-ZipNames -Zip $zip | Where-Object { $_ -match '(?i)^src/remote/|(^|/)Remote\.ps1$|^(agent|server|tools|tests|docs|dist)/' }).Count | Should Be 0
    }
}
