. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

function New-Card { param($Id, $CheckId, $TextKey, $Severity = 'Warning', $TextArgs = @{}, $Source = 'Live')
    New-ScanResult -Id $Id -CheckId $CheckId -Severity $Severity -TextKey $TextKey -TextArgs $TextArgs -Source $Source }

Describe 'Fix all safe issues: which fixes are "safe"' {
    It 'exactly these allowlisted fixes are safe' {
        $safe = @($script:FixRegistry.Values | Where-Object { Test-FixBatchSafe -Fix $_ } | ForEach-Object Id | Sort-Object)
        ($safe -join ',') | Should Be 'clearPrintQueue,defenderQuickScan,defenderRealtime,defenderSignatures,flushDns,refreshPolicy,restartAudio,restartWuService,scanHardware,syncTime'
    }
    $never = @(
        @{ Id = 'repairSystem';  Why = 'DISM + SFC: too long, needs a restart' }
        @{ Id = 'renewIp';       Why = 'drops the connection' }
        @{ Id = 'freeDiskSpace'; Why = 'needs a choice of what to delete' }
        @{ Id = 'openDeviceManager'; Why = 'Open tool, fixes nothing' }
        @{ Id = 'batteryReport'; Why = 'Report tool, fixes nothing' }
        @{ Id = 'clearTeamsCache'; Why = 'closes Teams, needs a choice of what to delete' }
        @{ Id = 'outlookSafeMode'; Why = 'Open tool, starts Outlook' }
        @{ Id = 'openMailProfiles'; Why = 'Open tool, fixes nothing' }
        @{ Id = 'enableFirewall'; Why = 'can block Remote Desktop, printers and business apps' }
        @{ Id = 'disableSmb1'; Why = 'can break old NAS / scanners, needs a restart' }
        @{ Id = 'disableBuiltinAdmin'; Why = 'changes accounts (lockout risk)' }
        @{ Id = 'resetNetworkStack'; Why = 'Winsock / TCP-IP reset: the network drops, needs a restart' }
        @{ Id = 'resetWinHttpProxy'; Why = 'proxy reset: Windows services may lose the internet on a company network' }
        @{ Id = 'resetUserProxy'; Why = 'proxy off: websites / Outlook may stop on a company network' }
        @{ Id = 'reconnectDrives'; Why = 'opens File Explorer windows, may ask for a password' }
        @{ Id = 'setNetworkPrivate'; Why = 'Public -> Private: needs a choice, unsafe on public Wi-Fi' }
    )
    foreach ($n in $never) {
        It "$($n.Id) is never in the batch ($($n.Why))" { Test-FixBatchSafe -Fix $script:FixRegistry[$n.Id] | Should Be $false }
    }
    It 'the -BatchSafe flag alone is not enough: a restart / network drop / medium risk / encryption fix is refused' {
        $base = $script:FixRegistry['flushDns']
        foreach ($change in @({ param($f) $f.NeedsReboot = $true }, { param($f) $f.MayDropNetwork = $true }, { param($f) $f.Risk = 'medium' }, { param($f) $f.CheckId = 'bitlocker' }, { param($f) $f.Id = 'renewIp' })) {
            $copy = $base.PSObject.Copy()
            & $change $copy
            Test-FixBatchSafe -Fix $copy | Should Be $false
        }
    }
}

Describe 'Fix all safe issues: the plan' {
    $script:SystemInfo = [pscustomobject]@{ Computer = [pscustomobject]@{ Domain = 'contoso.local' } }
    $results = @(
        (New-Card 'def-2-signatures' 'defender' 'defSigOld')
        (New-Card 'net-5-dns' 'dns' 'netDnsBroken' 'Critical')
        (New-Card 'net-2-ip' 'network' 'netIpApipa' 'Critical')
        (New-Card 'sys-1' 'integrity' 'sysRepairable')
        (New-Card 'disk-space-C' 'disk' 'diskSpaceWarning' -TextArgs @{ drive = $env:SystemDrive })
        (New-Card 'time-1-offset' 'time' 'timeOffsetWarn')
        (New-Card 'def-3-scan' 'defender' 'defScanOld')
        (New-Card 'wu-1-last' 'updates' 'wuLastOld' 'OK')                    # OK card: nothing to fix
        (New-Card 'demo-1' 'defender' 'defSigOld' -Source 'Mock')             # demo data never counts
        (New-Card 'join-1' 'identity' 'joinChannelBroken' 'Critical')
    )
    It 'Work PC: safe fixes in the batch, the rest under "Needs your decision"' {
        $plan = Get-FixPlan -Results $results
        (@($plan.Safe | ForEach-Object { $_.Fix.Id } | Sort-Object) -join ',') | Should Be 'defenderQuickScan,defenderSignatures,flushDns,refreshPolicy,syncTime'
        (@($plan.Decide | ForEach-Object { $_.Fix.Id } | Sort-Object) -join ',') | Should Be 'freeDiskSpace,renewIp,repairSystem,resetNetworkStack'
    }
    It 'order follows the cards (in the app: most severe first)' {
        $sorted = Sort-ScanResults -Results $results
        $plan = Get-FixPlan -Results $sorted
        $critical = @($sorted | Where-Object { $_.Severity -eq 'Critical' } | ForEach-Object Id)
        $isCritical = @($plan.Safe | ForEach-Object { [bool](@($_.ResultIds | Where-Object { $critical -contains $_ }).Count) })
        # every fix for a Critical card comes before every fix that only serves Warning cards
        $lastCritical = [array]::LastIndexOf($isCritical, $true)
        $firstWarning = [array]::IndexOf($isCritical, $false)
        $lastCritical -lt $firstWarning | Should Be $true
    }
    It 'a fix offered by two cards appears once, with both cards' {
        $plan = Get-FixPlan -Results $results
        $flush = @($plan.Safe | Where-Object { $_.Fix.Id -eq 'flushDns' })
        $flush.Count | Should Be 1
        ($flush[0].ResultIds -join ',') | Should Be 'net-5-dns'
        $renew = @($plan.Decide | Where-Object { $_.Fix.Id -eq 'renewIp' })[0]
        ($renew.ResultIds -join ',') | Should Be 'net-5-dns,net-2-ip'
    }
    It 'Home PC: group policy (gpupdate) is never offered' {
        $script:Profile = 'home'
        try {
            $plan = Get-FixPlan -Results $results
            @($plan.Safe + $plan.Decide | Where-Object { $_.Fix.Id -eq 'refreshPolicy' }).Count | Should Be 0
        }
        finally { $script:Profile = 'work' }
    }
    It 'nothing to fix = empty plan (the button stays hidden)' {
        $plan = Get-FixPlan -Results @((New-Card 'def-2-signatures' 'defender' 'defSigOK' 'OK'))
        @($plan.Safe).Count | Should Be 0
        @($plan.Decide).Count | Should Be 0
    }
    $script:SystemInfo = $null
}

Describe 'Fix all safe issues: result per fix' {
    $fresh = @(
        (New-Card 'a' 'defender' 'defSigOK' 'OK')
        (New-Card 'b' 'network' 'netDnsBroken' 'Critical')
        (New-Card 'c' 'time' 'checkFailed' 'Unknown')
    )
    It 'command failed = Failed (even if the card looks fine now)' { Get-BatchItemOutcome -RunSucceeded $false -ResultIds @('a') -FreshResults $fresh | Should Be 'failed' }
    It 'card now OK = Fixed' { Get-BatchItemOutcome -RunSucceeded $true -ResultIds @('a') -FreshResults $fresh | Should Be 'fixed' }
    It 'card gone after the re-check = Fixed' { Get-BatchItemOutcome -RunSucceeded $true -ResultIds @('zzz') -FreshResults $fresh | Should Be 'fixed' }
    It 'card still Critical = Still a problem' { Get-BatchItemOutcome -RunSucceeded $true -ResultIds @('b') -FreshResults $fresh | Should Be 'still' }
    It 'card could not be re-checked = Still a problem (not claimed as fixed)' { Get-BatchItemOutcome -RunSucceeded $true -ResultIds @('c') -FreshResults $fresh | Should Be 'still' }
    It 'one of two cards still bad = Still a problem' { Get-BatchItemOutcome -RunSucceeded $true -ResultIds @('a', 'b') -FreshResults $fresh | Should Be 'still' }
    It 'totals count each outcome' {
        $t = Get-BatchTotals -Items @([pscustomobject]@{ Outcome = 'fixed' }, [pscustomobject]@{ Outcome = 'fixed' }, [pscustomobject]@{ Outcome = 'still' }, [pscustomobject]@{ Outcome = 'failed' })
        "$($t.Fixed)/$($t.Still)/$($t.Failed)/$($t.Total)" | Should Be '2/1/1/4'
    }
    It 'expected times read "about 2 s" / "about 4 min"' {
        Format-ExpectedTime -Milliseconds 1500 | Should Be 'about 2 s'
        Format-ExpectedTime -Milliseconds 240000 | Should Be 'about 4 min'
    }
    It 'ticket lines: title with totals + one line per fix' {
        $script:BatchSummary = [pscustomobject]@{ Started = $script:FixedNow; DurationMs = 130000; Hidden = $false
            Items = @([pscustomobject]@{ FixId = 'flushDns'; Outcome = 'fixed'; Command = 'ipconfig /flushdns'; ExitCode = '0' }, [pscustomobject]@{ FixId = 'syncTime'; Outcome = 'failed'; Command = 'w32tm /resync'; ExitCode = '1' }) }
        try {
            $lines = @(Get-BatchTicketLines)
            $lines.Count | Should Be 3
            $lines[0] | Should Be 'FIX ALL SAFE ISSUES (12:00, 2 min 10 s): fixed 1, still a problem 0, failed 1'
            $lines[2] | Should Be '- Failed ❌ Sync time now (w32tm /resync), exit code 1'
        }
        finally { $script:BatchSummary = $null }
    }
}

Describe 'Scan type labels show the real time' {
    foreach ($lang in 'en', 'uk') {
        It "$lang : Quick and Full are seconds, not minutes" {
            Set-Language -Code $lang
            try {
                foreach ($key in 'scan.quickTime', 'scan.fullTime') { Get-Text -Key $key | Should Not Match 'min|хв|30\+|2.5' }
                Get-Text -Key 'scan.quickTime' | Should Match '20'
                Get-Text -Key 'scan.fullTime' | Should Match '30'
            }
            finally { Set-Language -Code 'en' }
        }
    }
    It 'the window has no hard-coded scan time (it always uses the language file)' {
        $xaml = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\ui\MainWindow.xaml') -Raw -Encoding UTF8
        $xaml | Should Not Match '30\+|2.5 min|\bmin\b'
        $xaml | Should Match 'DynamicResource scan.quickTime'
    }
}
