. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The PRO lock and the owner's unlock (src\setup\ProUnlock.ps1): without it Guardian and the three driver installs are
# locked; a signed owner key (any copy) or PCSCANNER_DEMO_UNLOCK=yes (the owner's private working copy only) opens them.
# Signatures here are stand-ins: nothing is signed, no real key is read.

$script:OwnerThumb = '575453F847CA4ACDB659D93B7A8AE498028FACFA'
$script:KeyText = "# PCSCANNER-OWNER-UNLOCK v1`r`n# PC Scanner owner unlock`r`n# made: 2026-11-29`r`n"
$script:SigBlock = "# SIG # Begin signature block`r`n# MIIA1234`r`n# SIG # End signature block`r`n"

function New-UnlockTestRoot {
    param([switch]$Git, [string]$Key)
    $root = Join-Path $script:TestTemp ('unlock-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    if ($Git) { New-Item -ItemType Directory -Path (Join-Path $root '.git') -Force | Out-Null }
    if ($null -ne $Key) { [IO.File]::WriteAllText((Join-Path $root 'owner-unlock.ps1'), $Key) }
    $root
}

Describe 'PRO unlock: what counts as a key (its text)' {
    It 'the marker line and comment lines only (with or without its signature block): a key' {
        Test-ProUnlockText -Text $script:KeyText | Should Be $true
        Test-ProUnlockText -Text ($script:KeyText + $script:SigBlock) | Should Be $true
        Test-ProUnlockText -Text "# PCSCANNER-OWNER-UNLOCK v1`n#`n" | Should Be $true
    }
    It 'anything that could run, another marker, or the marker not first: not a key' {
        foreach ($text in @('', "# PCSCANNER-OWNER-UNLOCK v1`r`nWrite-Host 1`r`n", "# PCSCANNER-OWNER-UNLOCK v2`r`n", "# note`r`n# PCSCANNER-OWNER-UNLOCK v1`r`n",
                "# PCSCANNER-OWNER-UNLOCK v1`r`n#x`r`n", "# PCSCANNER-OWNER-UNLOCK v1`r`n# a`r`n`$x = 1 # b`r`n")) {
            Test-ProUnlockText -Text $text | Should Be $false
        }
    }
    It 'no signed file of PC Scanner itself works as a key (each has code; ProUnlock.ps1 holds the marker, but not first)' {
        foreach ($file in Get-ChildItem (Join-Path $script:RepoRoot 'src') -Recurse -Filter '*.ps1') {
            Test-ProUnlockText -Text ([IO.File]::ReadAllText($file.FullName)) | Should Be $false
        }
    }
}

Describe 'PRO unlock: a key file needs a valid signature by exactly the owner''s certificate' {
    $root = New-UnlockTestRoot -Key $script:KeyText
    $file = Join-Path $root 'owner-unlock.ps1'
    $sig = { param([string]$Status = 'Valid', [string]$Thumb = $script:OwnerThumb) $global:UnlockSig = [pscustomobject]@{ Status = $Status; SignerCertificate = [pscustomobject]@{ Thumbprint = $Thumb } } }
    Mock Get-ProUnlockSignature { $global:UnlockSig }
    It 'valid, by the owner''s certificate: unlocks' {
        & $sig
        (Test-ProUnlockFile -Path $file -Thumbprint $script:OwnerThumb).Ok | Should Be $true
    }
    It 'not signed, changed after signing, expired chain, another certificate, no thumbprint set: never' {
        foreach ($status in 'NotSigned', 'HashMismatch', 'UnknownError', 'NotTrusted') {
            & $sig -Status $status
            $r = Test-ProUnlockFile -Path $file -Thumbprint $script:OwnerThumb
            $r.Ok | Should Be $false
            $r.Reason | Should Match 'not valid'
        }
        & $sig -Thumb ('A' * 40)
        (Test-ProUnlockFile -Path $file -Thumbprint $script:OwnerThumb).Reason | Should Match 'another certificate'
        & $sig
        (Test-ProUnlockFile -Path $file -Thumbprint '').Reason | Should Match 'no certificate thumbprint'
    }
    It 'not a key''s text: its signature is not even read' {
        [IO.File]::WriteAllText($file, "# PCSCANNER-OWNER-UNLOCK v1`r`nStart-Process calc`r`n")
        & $sig
        (Test-ProUnlockFile -Path $file -Thumbprint $script:OwnerThumb).Reason | Should Match 'not a key file'
        Assert-MockCalled Get-ProUnlockSignature -Times 0 -Exactly -Scope It
    }
    It 'no file: no key' {
        (Test-ProUnlockFile -Path (Join-Path $root 'none.ps1') -Thumbprint $script:OwnerThumb).Reason | Should Be 'no key file'
    }
    It 'the real check is Authenticode, the thumbprint the one updates are checked against' {
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\setup\ProUnlock.ps1') -Raw) | Should Match ([regex]::Escape('Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop'))
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\setup\ProUnlock.ps1') -Raw) | Should Match ([regex]::Escape('(Get-UpdateSetting -Name expectedCertThumbprint)'))
        Get-UpdateSetting -Name expectedCertThumbprint | Should Be $script:OwnerThumb
    }
}

Describe 'PRO unlock: without a flag locked, with one unlocked (Resolve-ProUnlock)' {
    Mock Get-ProUnlockSignature { [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Thumbprint = '575453F847CA4ACDB659D93B7A8AE498028FACFA' } } }
    It 'nothing (the build people get): LOCKED' {
        $root = New-UnlockTestRoot
        Mock Get-ProUnlockFilePaths { @(Join-Path $global:UnlockRoot 'owner-unlock.ps1') }
        $global:UnlockRoot = $root
        $r = Resolve-ProUnlock -AppRoot $root -Edition 'Public' -EnvValue $null
        $r.Unlocked | Should Be $false
    }
    It 'PCSCANNER_DEMO_UNLOCK=yes in the owner''s private working copy (full edition + .git): unlocked' {
        $global:UnlockRoot = New-UnlockTestRoot -Git
        Mock Get-ProUnlockFilePaths { @(Join-Path $global:UnlockRoot 'owner-unlock.ps1') }
        $r = Resolve-ProUnlock -AppRoot $global:UnlockRoot -Edition 'Full' -EnvValue 'yes'
        $r.Unlocked | Should Be $true
        $r.Source | Should Be 'env'
    }
    It 'PCSCANNER_DEMO_UNLOCK=yes in a public or installed copy (no src\remote, or no .git): ignored, LOCKED' {
        foreach ($case in @(@{ Git = $true; Edition = 'Public' }, @{ Git = $false; Edition = 'Full' }, @{ Git = $false; Edition = 'Public' })) {
            $global:UnlockRoot = New-UnlockTestRoot -Git:$case.Git
            Mock Get-ProUnlockFilePaths { @(Join-Path $global:UnlockRoot 'owner-unlock.ps1') }
            $r = Resolve-ProUnlock -AppRoot $global:UnlockRoot -Edition $case.Edition -EnvValue 'yes'
            $r.Unlocked | Should Be $false
            $r.Detail | Should Match 'ignored outside the owner''s private working copy'
        }
    }
    It 'only "yes" counts' {
        $global:UnlockRoot = New-UnlockTestRoot -Git
        Mock Get-ProUnlockFilePaths { @(Join-Path $global:UnlockRoot 'owner-unlock.ps1') }
        foreach ($value in '1', 'true', 'YES ', 'y', '') { (Resolve-ProUnlock -AppRoot $global:UnlockRoot -Edition 'Full' -EnvValue $value).Unlocked | Should Be $false }
    }
    It 'a signed owner key next to any copy (also public, also installed): unlocked' {
        $global:UnlockRoot = New-UnlockTestRoot -Key $script:KeyText
        Mock Get-ProUnlockFilePaths { @(Join-Path $global:UnlockRoot 'owner-unlock.ps1') }
        $r = Resolve-ProUnlock -AppRoot $global:UnlockRoot -Edition 'Public' -EnvValue $null
        $r.Unlocked | Should Be $true
        $r.Source | Should Be 'file'
    }
    It 'the key is looked for next to a portable copy and in %ProgramData%\PCScanner (an installed copy)' {
        $paths = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\setup\ProUnlock.ps1') -Raw
        $paths -join '' | Should Match ([regex]::Escape("[IO.Path]::Combine([Environment]::GetFolderPath('CommonApplicationData'), 'PCScanner', `$script:ProUnlockFileName)"))
        $paths -join '' | Should Match ([regex]::Escape('[IO.Path]::Combine($AppRoot, $script:ProUnlockFileName)'))
    }
}

Describe 'PRO lock: the driver installs (Invoke-Fix)' {
    $saved = $script:ProUnlock
    Mock Test-AgentFixContext { $false }
    Mock Test-FixesAllowed { $true }
    Mock Show-PremiumPanel { }
    Mock Write-ActionLog { $global:UnlockLog = $Result }
    Mock Set-ToolsResult { throw 'proceeded' }          # the first thing a fix that runs does
    try {
        foreach ($id in 'installDeviceDriver', 'installDriverUpdate', 'installAllDriverUpdates') {
            It "${id}: locked - the Guardian panel, nothing runs, said in the log" {
                $script:FixRegistry[$id].Tier | Should Be 'pro'
                $script:ProUnlock = [pscustomobject]@{ Unlocked = $false }
                $script:FixInProgress = $false; $script:IsScanning = $false
                { Invoke-Fix -FixId $id -ResultId 'drv-0123456789' } | Should Not Throw
                Assert-MockCalled Show-PremiumPanel -Times 1 -Exactly -Scope It
                Assert-MockCalled Set-ToolsResult -Times 0 -Exactly -Scope It
                $global:UnlockLog | Should Match 'locked on this PC'
            }
            It "${id}: unlocked - no panel; on to the safe install's own switch (off in the tests: said so, nothing runs)" {
                $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
                Mock Show-SafeDriverInstallNotReady { }
                { Invoke-Fix -FixId $id -ResultId 'drv-0123456789' } | Should Not Throw
                Assert-MockCalled Show-SafeDriverInstallNotReady -Times 1 -Exactly -Scope It
                Assert-MockCalled Show-PremiumPanel -Times 0 -Exactly -Scope It
                Assert-MockCalled Set-ToolsResult -Times 0 -Exactly -Scope It
            }
        }
        It 'every other fix is never locked - also those of the ''pro'' Quick tools tier (they stay free on their cards)' {
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $false }
            $others = @($script:FixRegistry.Values | Where-Object { $_.Kind -ne 'App' -and $script:GuardianOfferFixIds -notcontains $_.Id })
            @($others | Where-Object { $_.Tier -eq 'pro' }).Count | Should BeGreaterThan 10
            foreach ($fix in $others) { Test-ProLockedFix -Fix $fix | Should Be $false }
            $one = @($others | Where-Object { $_.Tier -eq 'pro' })[0]
            { Invoke-Fix -FixId $one.Id } | Should Throw 'proceeded'
            Assert-MockCalled Show-PremiumPanel -Times 0 -Exactly -Scope It
        }
        It 'exactly the three "PRO - Guardian" driver installs are locked' {
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $false }
            @($script:FixRegistry.Values | Where-Object { Test-ProLockedFix -Fix $_ } | ForEach-Object Id | Sort-Object) -join ',' | Should Be 'installAllDriverUpdates,installDeviceDriver,installDriverUpdate'
        }
        It 'Quick tools: locked = free only; unlocked = the ''pro'' tier too, never a driver install' {
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $false }
            (Get-QuickToolsTiers) -join ',' | Should Be 'free'
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
            (Get-QuickToolsTiers) -join ',' | Should Be 'free,pro'
            (Get-Command Initialize-ToolsPanel).Definition | Should Match ([regex]::Escape('if ($script:GuardianOfferFixIds -contains $fix.Id) { continue }'))
        }
    }
    finally { $script:ProUnlock = $saved }
}

Describe 'PRO lock: Guardian runs only where PRO is unlocked' {
    $saved = $script:ProUnlock
    try {
        It 'locked: off, whatever thresholds.json says' {
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $false }
            $script:GuardianConfig.enabledSetting = $true
            (Get-GuardianConfig).enabled | Should Be $false
            (Register-GuardianSchedule).Tasks | Should BeNullOrEmpty
        }
        It 'unlocked: on (the tray, the loop, the Task Scheduler start may run)' {
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
            (Get-GuardianConfig).enabled | Should Be $true
        }
        It 'the guardian''s own start (Start-Guardian.ps1) asks the same config: locked = it ends at once' {
            (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\guardian\Start-Guardian.ps1') -Raw) | Should Match ([regex]::Escape('if (-not (Get-GuardianConfig).enabled) { exit 0 }'))
        }
    }
    finally { $script:ProUnlock = $saved; $script:GuardianConfig.enabled = $false; $script:GuardianConfig.enabledSetting = $false }
}

Describe 'PRO unlock: never in a release' {
    if (-not (Test-DevFile 'tools\PublicRelease.ps1')) {
        It 'tools\PublicRelease.ps1 is not in this edition' { Set-TestInconclusive -Message 'no tools\ in this edition' }
        return
    }
    . (Join-Path $script:RepoRoot 'tools\PublicRelease.ps1')
    It 'the key is not committed (.gitignore) and a ZIP with it, or with a .git folder, is refused' {
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot '.gitignore') -Raw) | Should Match '(?m)^owner-unlock\.ps1\r?$'
        $source = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tools\PublicRelease.ps1') -Raw
        $source | Should Match ([regex]::Escape("if (`$entry.Name -ieq 'owner-unlock.ps1')"))
        $source | Should Match ([regex]::Escape("if (`$path -like '.git/*' -or `$path -like '*/.git/*')"))
    }
    It 'a ZIP with an owner key: refused' {
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $zipPath = Join-Path $script:TestTemp ('unlock-' + [guid]::NewGuid().ToString('N') + '.zip')
        $zip = [IO.Compression.ZipFile]::Open($zipPath, 'Create')
        try {
            foreach ($name in 'src/PCScanner.ps1', 'owner-unlock.ps1', '.git/HEAD') {
                $writer = New-Object IO.StreamWriter ($zip.CreateEntry($name).Open())
                $writer.Write('# x'); $writer.Dispose()
            }
        }
        finally { $zip.Dispose() }
        $names = [pscustomobject]@{ ModuleOnly = @(); StandIns = @(); HooksText = '' }
        $problems = @(Test-PublicReleaseZip -ZipPath $zipPath -Names $names)
        ($problems -join "`n") | Should Match 'owner''s unlock key in the ZIP'
        ($problems -join "`n") | Should Match 'a git repository in the ZIP'
    }
    It 'tools\New-OwnerUnlock.ps1 writes exactly a key''s text (it signs only when run by the owner)' {
        . (Join-Path $script:RepoRoot 'tools\New-OwnerUnlock.ps1')
        Test-ProUnlockText -Text ((Get-OwnerUnlockText) + "`r`n") | Should Be $true
    }
    It 'the tests themselves run locked, whatever this PC has' {
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tests\TestHelpers.ps1') -Raw) | Should Match ([regex]::Escape("`$script:ProUnlock = [pscustomobject]@{ Unlocked = `$false"))
    }
}
