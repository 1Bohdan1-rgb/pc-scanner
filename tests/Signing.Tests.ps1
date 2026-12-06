. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
if (-not (Test-DevFile 'tools\Signing.ps1')) {          # tools\ is not in this edition
    Describe 'Signing (3e): tools\Signing.ps1' { It 'tools\Signing.ps1 is not in this edition' { Set-TestInconclusive -Message 'no tools\ in this edition' } }
    return
}
. (Join-Path $script:RepoRoot 'tools\Signing.ps1')

# Signing (1.2, item 3e): the app checks every update against PC Scanner's own certificate, and the release build signs
# every script and program with it (tools\Signing.ps1, tools\Export-Public.ps1, tools\Installer.ps1). Nothing is really
# signed here: signtool, SimplySign and the signature that is read are stand-ins.

$script:Thumb = '575453F847CA4ACDB659D93B7A8AE498028FACFA'
function New-Signature { param([string]$Status = 'Valid', [string]$By = $script:Thumb, [bool]$Stamped = $true)
    [pscustomobject]@{ Status = $Status; SignerCertificate = $(if ($By) { [pscustomobject]@{ Thumbprint = $By } }); TimeStamperCertificate = $(if ($Stamped) { [pscustomobject]@{ Subject = 'CN=Certum Timestamp 2026' } }) } }
function New-Cert { param([bool]$Key = $true, [datetime]$NotAfter = (Get-Date '2027-11-19')) [pscustomobject]@{ HasPrivateKey = $Key; NotAfter = $NotAfter } }

Describe 'Signing (3e): the app checks updates against PC Scanner''s own certificate' {
    It 'thresholds.json: the signature required, the Certum certificate''s thumbprint' {
        $json = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\config\thresholds.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $json.update.enforceSignature.value | Should Be $true
        $json.update.expectedCertThumbprint.value | Should Be $script:Thumb
        Get-UpdateSetting 'enforceSignature' | Should Be $true
        Get-UpdateSetting 'expectedCertThumbprint' | Should Be $script:Thumb
    }
    It 'the built-in defaults are just as strict: a broken thresholds.json never turns the check off' {
        $script:UpdateDefaults.enforceSignature | Should Be $true
        $script:UpdateDefaults.expectedCertThumbprint | Should Be $script:Thumb
    }
    It 'the release build signs with the same thumbprint the app checks against' {
        Get-ReleaseThumbprint -Root $script:RepoRoot | Should Be $script:Thumb
    }
    It 'an installed copy with rights and a trusted data folder now updates itself (3d), a portable one checks the signer' {
        (Get-UpdateMode -Kind installed -IsAdmin $true -Enforce (Get-UpdateSetting 'enforceSignature') -Thumbprint (Get-UpdateSetting 'expectedCertThumbprint') -MachineTrusted $true).Mode | Should Be 'installed'
    }
}

Describe 'Signing (3e): signtool and what signing needs' {
    It 'the newest signtool of the Windows SDK / the NuGet package; the one given; none = $null' {
        $base = Join-Path $script:TestTemp ('sdk-' + [guid]::NewGuid().ToString('N'))
        foreach ($v in '10.0.22621.0', '10.0.28000.0', '10.0.9.0') { [void](New-Item -ItemType Directory -Path (Join-Path $base "bin\$v\x64") -Force); [IO.File]::WriteAllText((Join-Path $base "bin\$v\x64\signtool.exe"), '') }
        [void](New-Item -ItemType Directory -Path (Join-Path $base 'bin\notaversion\x64') -Force); [IO.File]::WriteAllText((Join-Path $base 'bin\notaversion\x64\signtool.exe'), '')
        try {
            $c = @(Get-SignToolCandidates -Roots @((Join-Path $base 'bin'), 'C:\nowhere'))
            $c.Count | Should Be 3
            $c[0] | Should Match '10\.0\.28000\.0'
            Find-SignTool -Candidates $c | Should Be $c[0]
            Find-SignTool -Path $c[2] -Candidates $c | Should Be $c[2]
            Find-SignTool -Path 'C:\nowhere\signtool.exe' -Candidates $c | Should Be $null
            Find-SignTool -Candidates @() | Should Be $null
        }
        finally { Remove-Item -LiteralPath $base -Recurse -Force }
    }
    It 'where it looks: the Windows SDK and the NuGet package unpacked outside the repository' {
        ($script:SignToolRoots -join '|') | Should Match 'Windows Kits\\10\\bin'
        ($script:SignToolRoots -join '|') | Should Match 'PCScanner-build\\sdk-buildtools\\bin'
        foreach ($r in $script:SignToolRoots) { $r.StartsWith($script:RepoRoot, [StringComparison]::OrdinalIgnoreCase) | Should Be $false }
    }
    It 'all there: nothing stops it' {
        @(Get-SigningProblems -SignTool 'C:\x\signtool.exe' -Thumbprint $script:Thumb -Certificate (New-Cert) -SimplySign $true -Now (Get-Date '2026-11-28')).Count | Should Be 0
    }
    It 'each missing part is named: signtool, the certificate, its key, an expired one, SimplySign, a broken thumbprint' {
        (Get-SigningProblems -SignTool '' -Thumbprint $script:Thumb -Certificate (New-Cert) -SimplySign $true) -join ' ' | Should Match 'signtool\.exe was not found'
        (Get-SigningProblems -SignTool 'x' -Thumbprint $script:Thumb -Certificate $null -SimplySign $true) -join ' ' | Should Match 'is not in CurrentUser\\My'
        (Get-SigningProblems -SignTool 'x' -Thumbprint $script:Thumb -Certificate (New-Cert -Key $false) -SimplySign $true) -join ' ' | Should Match 'no private key'
        (Get-SigningProblems -SignTool 'x' -Thumbprint $script:Thumb -Certificate (New-Cert -NotAfter (Get-Date '2026-01-01')) -SimplySign $true -Now (Get-Date '2026-11-28')) -join ' ' | Should Match 'expired on 2026-01-01'
        (Get-SigningProblems -SignTool 'x' -Thumbprint $script:Thumb -Certificate (New-Cert) -SimplySign $false) -join ' ' | Should Match 'SimplySign Desktop is not running'
        (Get-SigningProblems -SignTool 'x' -Thumbprint 'ABC' -Certificate (New-Cert) -SimplySign $true) -join ' ' | Should Match 'not 40 hex'
    }
}

Describe 'Signing (3e): what is signed, and the command' {
    It 'exactly the files the updater demands a signature on (the same extensions): not .bat, .json, .xaml, .cs, .txt' {
        $dir = Join-Path $script:TestTemp ('copy-' + [guid]::NewGuid().ToString('N'))
        foreach ($f in 'PC Scanner.exe', 'src\PCScanner.ps1', 'src\m.psm1', 'src\d.psd1', 'src\f.ps1xml', 'src\x.dll', 'Start.bat', 'src\config\t.json', 'src\ui\W.xaml', 'src\launcher\L.cs', 'README.txt', 'src\UPPER.PS1') {
            [void](New-Item -ItemType Directory -Path (Split-Path -Parent (Join-Path $dir $f)) -Force); [IO.File]::WriteAllText((Join-Path $dir $f), 'x')
        }
        try {
            $files = @(Get-SignableFiles -Folder $dir | ForEach-Object { $_.Substring($dir.Length + 1) })
            ($files -join ',') | Should Be 'PC Scanner.exe,src\d.psd1,src\f.ps1xml,src\m.psm1,src\PCScanner.ps1,src\UPPER.PS1,src\x.dll'
            $script:UpdateSignedExtensions -join ',' | Should Be '.ps1,.psm1,.psd1,.ps1xml,.exe,.dll'
        }
        finally { Remove-Item -LiteralPath $dir -Recurse -Force }
    }
    It 'signtool: by this certificate from the user''s store, SHA-256, an RFC 3161 time stamp from Certum, quiet' {
        $b = @(Get-SignToolBatches -Thumbprint $script:Thumb.ToLowerInvariant() -Files @('C:\a\x.ps1'))
        $b.Count | Should Be 1
        ($b[0] -join ' ') | Should Be "sign /sha1 $script:Thumb /s My /fd sha256 /tr http://time.certum.pl /td sha256 /q C:\a\x.ps1"
    }
    It 'many files: in batches no longer than the limit, every file exactly once' {
        $files = @(1..300 | ForEach-Object { "C:\Program Files\PC Scanner\src\checks\Some.Long.Name.Number.$_.ps1" })
        $b = @(Get-SignToolBatches -Thumbprint $script:Thumb -Files $files -MaxChars 2000)
        $b.Count | Should BeGreaterThan 1
        foreach ($batch in $b) { ((@($batch | ForEach-Object { if ($_ -match ' ') { "`"$_`"" } else { $_ } }) -join ' ').Length) | Should BeLessThan 2001 }
        $all = @($b | ForEach-Object { @($_ | Select-Object -Skip 12) })
        $all.Count | Should Be 300
        @($all | Select-Object -Unique).Count | Should Be 300
    }
    It 'Inno Setup''s command: the same, with its $q and $f' {
        Get-InnoSignCommand -SignTool 'C:\Program Files (x86)\Windows Kits\10\bin\10.0.1.0\x64\signtool.exe' -Thumbprint $script:Thumb |
            Should Be ('$qC:\Program Files (x86)\Windows Kits\10\bin\10.0.1.0\x64\signtool.exe$q sign /sha1 ' + $script:Thumb + ' /s My /fd sha256 /tr http://time.certum.pl /td sha256 /q $f')
    }
}

Describe 'Signing (3e): signing and checking every file (stand-ins)' {
    $files = @('C:\copy\PC Scanner.exe', 'C:\copy\src\PCScanner.ps1', 'C:\copy\src\a.ps1')
    $ok = { param($Tool, $Thumb) @() }
    It 'something missing: signtool never runs, nothing claimed, the reason named' {
        $script:Ran = 0
        $r = Invoke-CodeSigning -Files $files -Thumbprint $script:Thumb -SignTool 'C:\x\signtool.exe' -Problems { param($Tool, $Thumb) @('SimplySign Desktop is not running (it holds the key in the cloud): start it and sign in') } -Run { $script:Ran++; [pscustomobject]@{ ExitCode = 0; Output = '' } }
        $r.Signed | Should Be $false
        $script:Ran | Should Be 0
        ($r.Problems -join ' ') | Should Match 'SimplySign Desktop is not running'
    }
    It 'signtool fails: not signed, with its words' {
        $r = Invoke-CodeSigning -Files $files -Thumbprint $script:Thumb -SignTool 'x' -Problems $ok -Run { [pscustomobject]@{ ExitCode = 1; Output = 'SignTool Error: No certificates were found that met all the given criteria.' } } -Read { New-Signature }
        $r.Signed | Should Be $false
        ($r.Problems -join ' ') | Should Match 'exit code 1.*No certificates were found'
    }
    It 'signtool cannot even be started: not signed, said' {
        $r = Invoke-CodeSigning -Files $files -Thumbprint $script:Thumb -SignTool 'x' -Problems $ok -Run { throw 'The system cannot find the file specified' } -Read { New-Signature }
        ($r.Problems -join ' ') | Should Match 'could not be run'
    }
    It 'after signing, one file not right (not signed / another signer / no time stamp): not signed, that file named' {
        foreach ($case in @(@{ S = (New-Signature -Status 'NotSigned'); M = 'is not signed \(NotSigned\)' }, @{ S = (New-Signature -By ('AB' * 20)); M = 'another certificate' }, @{ S = (New-Signature -Stamped $false); M = 'no time stamp' })) {
            $script:Bad = $case.S
            $r = Invoke-CodeSigning -Files $files -Thumbprint $script:Thumb -SignTool 'x' -Problems $ok -Run { [pscustomobject]@{ ExitCode = 0; Output = '' } } -Read { param($Path) if ($Path -like '*a.ps1') { $script:Bad } else { New-Signature } }
            $r.Signed | Should Be $false
            ($r.Problems -join ' ') | Should Match ([regex]::Escape('C:\copy\src\a.ps1'))
            ($r.Problems -join ' ') | Should Match $case.M
        }
    }
    It 'all signed, by this certificate, time-stamped: signed - signtool ran with the files' {
        $script:Args = @()
        $r = Invoke-CodeSigning -Files $files -Thumbprint $script:Thumb -SignTool 'C:\x\signtool.exe' -Problems $ok -Run { param($Exe, $Arguments) $script:Args += , @($Exe, $Arguments); [pscustomobject]@{ ExitCode = 0; Output = '' } } -Read { New-Signature }
        $r.Signed | Should Be $true
        $r.Count | Should Be 3
        $script:Args.Count | Should Be 1
        $script:Args[0][0] | Should Be 'C:\x\signtool.exe'
        @($script:Args[0][1] | Select-Object -Last 3) -join '|' | Should Be ($files -join '|')
    }
    It 'nothing to sign: not "signed"' {
        (Invoke-CodeSigning -Files @() -Thumbprint $script:Thumb -SignTool 'x' -Problems $ok).Signed | Should Be $false
    }
    It 'one signature as Windows reads it: this PC''s cmd.exe is Microsoft''s, not ours' {
        Get-SignedFileProblem -Path 'cmd.exe' -Thumbprint $script:Thumb -Signature (Get-AuthenticodeSignature -LiteralPath (Join-Path ([Environment]::GetFolderPath('System')) 'cmd.exe')) | Should Match 'another certificate|no time stamp|not signed'
        Get-SignedFileProblem -Path 'x' -Thumbprint $script:Thumb -Signature (New-Signature -By $script:Thumb.ToLowerInvariant()) | Should Be $null
    }
}

Describe 'Signing (3e): the release build' {
    $export = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tools\Export-Public.ps1') -Raw
    It 'signs right after the launcher is built - before the file list, the tests on the copy and the ZIP' {
        $sign = $export.IndexOf('Invoke-CodeSigning -Files @(Get-SignableFiles -Folder $OutDir)')
        $sign | Should BeGreaterThan $export.IndexOf("Build-Launcher.ps1')")
        $sign -lt $export.IndexOf('[void](Write-UpdateManifest -Folder $OutDir)') | Should Be $true
        $sign -lt $export.IndexOf('if ($RunTests) {') | Should Be $true
        $sign -lt $export.IndexOf('New-PublicReleaseZip -SourceDir') | Should Be $true
    }
    It 'signing on by default, -NoSign for a local build; not signed = every output named -UNSIGNED' {
        $export | Should Match ([regex]::Escape('[switch]$NoSign'))
        $export | Should Match ([regex]::Escape("`$suffix = if (`$signed) { '' } else { '-UNSIGNED' }"))
        $export | Should Match ([regex]::Escape('-NameSuffix $suffix'))
        ([regex]::Matches($export, [regex]::Escape('-NameSuffix $suffix'))).Count | Should Be 2          # the ZIP and the installer
    }
    It 'signing wanted but not possible: it goes on to the end, says "do not publish", exit code 3; -NoSign: exit code 0' {
        $export | Should Match 'NOT SIGNED - do not publish'
        $export | Should Match ([regex]::Escape("if (-not `$signed -and -not `$NoSign) {"))
        $export | Should Match '(?s)if \(-not \$signed -and -not \$NoSign\) \{.*?exit 3\s*\}\s*exit 0\s*$'
        $export | Should Not Match 'Invoke-CodeSigning[^\n]*\bthrow\b'
    }
    It 'the installer and its uninstaller signed by Inno Setup with the same command, only when the copy was signed' {
        $export | Should Match ([regex]::Escape("`$signCommand = if (`$signed) { Get-InnoSignCommand -SignTool `$signTool -Thumbprint `$thumbprint } else { '' }"))
        $iss = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'installer\PCScanner.iss') -Raw
        $iss | Should Match '(?s)#ifdef SignTool\r?\nSignTool=\{#SignTool\}\r?\nSignedUninstaller=yes\r?\n#endif'
        . (Join-Path $script:RepoRoot 'tools\Installer.ps1')
        (Get-Command New-PublicInstaller).Definition | Should Match ([regex]::Escape("if (`$SignCommand) { `$arguments += @(`"/Spcs=`$SignCommand`", '/DSignTool=pcs') }"))
    }
    It 'the names: -UNSIGNED and nothing else; never a release name for what was not signed' {
        . (Join-Path $script:RepoRoot 'tools\PublicRelease.ps1')
        . (Join-Path $script:RepoRoot 'tools\Installer.ps1')
        $src = Join-Path $script:TestTemp ('rel-' + [guid]::NewGuid().ToString('N'))
        [void](New-Item -ItemType Directory -Path (Join-Path $src 'src') -Force); [IO.File]::WriteAllText((Join-Path $src 'src\PCScanner.ps1'), 'x')
        $out = Join-Path $script:TestTemp ('out-' + [guid]::NewGuid().ToString('N'))
        try {
            $r = New-PublicReleaseZip -SourceDir $src -OutDir $out -Version '1.2.0' -Names (Get-PrivateModuleNames -Root $script:RepoRoot) -NameSuffix '-UNSIGNED'
            Split-Path -Leaf $r.Zip | Should Be 'PC-Scanner-1.2-UNSIGNED.zip'
            { New-PublicReleaseZip -SourceDir $src -OutDir $out -Version '1.2.0' -Names @() -NameSuffix '../x' } | Should Throw 'Not a name suffix'
            { New-PublicInstaller -SourceDir $src -OutDir $out -Version '1.2.0' -NameSuffix ' x' } | Should Throw
        }
        finally { Remove-Item -LiteralPath $src, $out -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Signing (3e): a signed release still passes its check for anything private' {
    . (Join-Path $script:RepoRoot 'tools\PublicRelease.ps1')
    $hooks = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\transport\RemoteHooks.ps1') -Raw -Encoding UTF8
    $block = "`r`n# SIG # Begin signature block`r`n# MIIq0wYJKoZIhvcNAQcCoIIqxDCCKsACAQExDzANBglghkgBZQMEAgEFADB5Bgor`r`n# BgEEAYI3AgEEoGswaTA0BgorBgEEAYI3AgEeMCYCAwEAAAQQH8w7YFlLCE63JNLG`r`n# SIG # End signature block`r`n"
    It 'the stand-ins with their signature block are the stand-ins' {
        Remove-SignatureBlock -Text ($hooks.TrimEnd() + $block) | Should BeExactly (Remove-SignatureBlock -Text $hooks)
    }
    It 'anything else added - after the block, before it, or between its lines - is not' {
        (Remove-SignatureBlock -Text ($hooks.TrimEnd() + $block + "Invoke-Remote -Now`r`n")) -ceq (Remove-SignatureBlock -Text $hooks) | Should Be $false
        (Remove-SignatureBlock -Text ($hooks.TrimEnd() + "`r`nfunction Get-Secret { }" + $block)) -ceq (Remove-SignatureBlock -Text $hooks) | Should Be $false
        $between = $block.Replace("# SIG # End signature block", "Start-Process calc`r`n# SIG # End signature block")
        (Remove-SignatureBlock -Text ($hooks.TrimEnd() + $between)) -ceq (Remove-SignatureBlock -Text $hooks) | Should Be $false
    }
    It 'in the release check itself: a ZIP with the signed stand-ins is clean' {
        $src = Join-Path $script:TestTemp ('signed-' + [guid]::NewGuid().ToString('N'))
        $file = Join-Path $src 'src\transport\RemoteHooks.ps1'
        [void](New-Item -ItemType Directory -Path (Split-Path -Parent $file) -Force)
        [IO.File]::WriteAllText($file, $hooks.TrimEnd() + $block, (New-Object Text.UTF8Encoding $true))
        [IO.File]::WriteAllText((Join-Path $src 'src\PCScanner.ps1'), 'x')
        $out = Join-Path $script:TestTemp ('signed-out-' + [guid]::NewGuid().ToString('N'))
        try {
            $r = New-PublicReleaseZip -SourceDir $src -OutDir $out -Version '1.2.0' -Names (Get-PrivateModuleNames -Root $script:RepoRoot)
            Test-Path -LiteralPath $r.Zip | Should Be $true
        }
        finally { Remove-Item -LiteralPath $src, $out -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
