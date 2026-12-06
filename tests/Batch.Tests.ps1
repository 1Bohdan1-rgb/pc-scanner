. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

function New-Card { param($Id, $CheckId, $TextKey, $Severity = 'Warning', $TextArgs = @{}, $Source = 'Live')
    New-ScanResult -Id $Id -CheckId $CheckId -Severity $Severity -TextKey $TextKey -TextArgs $TextArgs -Source $Source }

Describe 'Fix all safe issues: which fixes are "safe"' {
    It 'exactly these allowlisted fixes are safe' {
        $safe = @($script:FixRegistry.Values | Where-Object { Test-FixBatchSafe -Fix $_ } | ForEach-Object Id | Sort-Object)
        ($safe -join ',') | Should Be 'defenderSignatures,flushDns,refreshPolicy,restartAudio,restartWuService,scanHardware,syncTime'
    }
    $never = @(
        @{ Id = 'repairSystem';  Why = 'DISM + SFC: too long, needs a restart' }
        @{ Id = 'renewIp';       Why = 'drops the connection' }
        @{ Id = 'freeDiskSpace'; Why = 'needs a choice of what to delete' }
        @{ Id = 'openDeviceManager'; Why = 'Open tool, fixes nothing' }
        @{ Id = 'batteryReport'; Why = 'Report tool, fixes nothing' }
        @{ Id = 'clearTeamsCache'; Why = 'closes Teams, needs a choice of what to delete' }
        @{ Id = 'outlookSafeMode'; Why = 'Open tool, starts Outlook' }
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
        (@($plan.Safe | ForEach-Object { $_.Fix.Id } | Sort-Object) -join ',') | Should Be 'defenderSignatures,flushDns,refreshPolicy,syncTime'
        (@($plan.Decide | ForEach-Object { $_.Fix.Id } | Sort-Object) -join ',') | Should Be 'defenderQuickScan,freeDiskSpace,renewIp,repairSystem,resetNetworkStack'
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
    It 'card gone after a re-check that read everything = Fixed' { Get-BatchItemOutcome -RunSucceeded $true -ResultIds @('zzz') -FreshResults @($fresh | Where-Object { $_.Severity -ne 'Unknown' }) | Should Be 'fixed' }
    It 'card still Critical = Still a problem' { Get-BatchItemOutcome -RunSucceeded $true -ResultIds @('b') -FreshResults $fresh | Should Be 'still' }
    It 'card could not be re-checked = Not verified (neither fixed nor still a problem)' { Get-BatchItemOutcome -RunSucceeded $true -ResultIds @('c') -FreshResults $fresh | Should Be 'unverified' }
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
            $lines[0] | Should Be 'FIX ALL SAFE ISSUES (12:00, 2 min 10 s): fixed 1, still a problem 0, failed 1, not verified 0'
            $lines[2] | Should Be '- Failed ❌ Sync time now (w32tm /resync), exit code 1'
        }
        finally { $script:BatchSummary = $null }
    }
}

Describe 'The scan''s time shows the real time' {
    foreach ($lang in 'en', 'uk') {
        It "$lang : the one scan is seconds, not minutes" {
            Set-Language -Code $lang
            try {
                foreach ($key in 'scan.time', 'scan.hint') { Get-Text -Key $key | Should Not Match 'min\b|хв|30\+|2.5' }
                Get-Text -Key 'scan.time' | Should Match '30'
                Get-Text -Key 'scan.hint' -Arguments @{ count = 24 } | Should Match '30'
            }
            finally { Set-Language -Code 'en' }
        }
    }
    It 'the window has no hard-coded scan time (it always uses the language file)' {
        $xaml = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\ui\MainWindow.xaml') -Raw -Encoding UTF8
        $xaml | Should Not Match '30\+|2.5 min|\bmin\b'
        $xaml | Should Match 'x:Name="ScanHint"'          # filled from the language file (Update-ScanHint)
    }
}

Describe '"Needs your decision": people are told plainly that no reinstall is needed' {
    It 'the reassurance exists in both languages and says Windows need not be reinstalled' {
        Get-Text -Key 'batch.decideCalm' | Should Match 'no need to reinstall Windows'
        Get-Text -Key 'batch.noteDecide' -Arguments @{ list = 'X' } | Should Match 'no need to reinstall Windows'
        Set-Language -Code 'uk'
        try {
            Get-Text -Key 'batch.decideCalm' | Should Match 'Перевстановлювати Windows не потрібно'
            Get-Text -Key 'batch.noteDecide' -Arguments @{ list = 'X' } | Should Match 'перевстановлювати Windows не потрібно'
        }
        finally { Set-Language -Code 'en' }
    }
    It 'the "Needs your decision" panel shows it, right under its title' {
        Add-Type -AssemblyName PresentationFramework
        $saved = $script:UI
        $script:UI = Import-Xaml -Path $script:Paths.MainXaml
        try {
            Update-UiStrings
            $script:UI.DecideCalm.Text | Should Match 'no need to reinstall Windows'
            $panel = $script:UI.DecidePanel.Child
            $panel.Children.IndexOf($script:UI.DecideCalm) | Should Be 1
            $panel.Children.IndexOf($script:UI.DecideButtons) | Should BeGreaterThan 1
        }
        finally { $script:UI = $saved }
    }
    It 'the "Fix all safe issues" dialog says it too when something is left for you' {
        $safe = [pscustomobject]@{ Fix = $script:FixRegistry['flushDns']; ResultIds = @('net-x') }
        $decide = [pscustomobject]@{ Fix = $script:FixRegistry['renewIp']; ResultIds = @('net-y') }
        Mock Get-CurrentFixPlan { [pscustomobject]@{ Safe = @($safe); Decide = @($decide) } }
        Mock Test-IsAdmin { $true }
        Mock Test-ViewOnlyBlocksFix { $false }
        Mock Write-ActionLog { }
        Mock Show-ConfirmDialog { $script:CapturedNotes = @($Notes); $false }
        $script:CapturedNotes = @()
        Invoke-FixAll
        ($script:CapturedNotes -join "`n") | Should Match 'You can solve them later one by one, right here; there is no need to reinstall Windows'
    }
    It 'no card with a fix that needs your decision tells you to reinstall Windows as the next step' {
        $keys = @($script:FixRegistry.Values | Where-Object { $_.Kind -eq 'Fix' -and -not (Test-FixBatchSafe -Fix $_) } | ForEach-Object { $_.OfferedFor } | Select-Object -Unique)
        $keys.Count | Should BeGreaterThan 10
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($key in $keys) {
                    $next = Get-Text -Key "result.$key.next"
                    $next | Should Not Match '(?i)reinstall|re-install|перевстанов'
                }
            }
            finally { Set-Language -Code 'en' }
        }
    }
    It 'the component store card: the repair button first, and a repair install keeps files and programs' {
        $card = New-Card 'sys-1' 'integrity' 'sysBroken' -Severity Critical -TextArgs @{ state = 'damaged' }
        Get-ResultText $card 'next' | Should Match '^First try'
        Get-ResultText $card 'next' | Should Match 'keeps files and programs'
        Get-ResultText $card 'why' | Should Match 'files, programs and settings stay'
    }
    It 'the built-in account card names a concrete step for each case' {
        $steps = @(Get-ResultText (New-Card 'sec-5-builtin' 'security' 'secBuiltinOn' -TextArgs @{ which = 'x'; blocked = '' }) 'steps')
        $steps.Count | Should Be 3
        $steps[2] | Should Match 'create another administrator account'
    }
}

Describe '"Fix selected": tick the safe fixes to apply' {
    $entry = { param($Id, $ResultId) [pscustomobject]@{ Fix = $script:FixRegistry[$Id]; ResultIds = @($ResultId) } }
    $plan = [pscustomobject]@{
        Safe   = @((& $entry 'flushDns' 'net-dns'), (& $entry 'syncTime' 'time-1'), (& $entry 'restartAudio' 'aud-1'))
        Decide = @((& $entry 'renewIp' 'net-ip'), (& $entry 'enableCrashDumps' 'stab-5'))
    }

    It 'the chosen subset only; ids outside the safe plan (decision / restart) are ignored' {
        $sub = Get-SelectedFixPlan -Plan $plan -Selected @('syncTime', 'renewIp', 'enableCrashDumps', 'nosuchfix')
        @($sub.Safe | ForEach-Object { $_.Fix.Id }) -join ',' | Should Be 'syncTime'
        @($sub.Decide).Count | Should Be 2
        @((Get-SelectedFixPlan -Plan $plan -Selected @()).Safe).Count | Should Be 0
    }
    It 'the counter and the master box: none / some / all' {
        $none = Get-FixSelectionState -Plan $plan -Selected @()
        $none.Count | Should Be 0
        $none.Master | Should Be $false
        $some = Get-FixSelectionState -Plan $plan -Selected @('flushDns', 'renewIp')
        $some.Count | Should Be 1
        $some.Total | Should Be 3
        $some.Master | Should Be $null
        $all = Get-FixSelectionState -Plan $plan -Selected @('flushDns', 'syncTime', 'restartAudio')
        $all.All | Should Be $true
        $all.Master | Should Be $true
    }

    Context 'the run: the same path as "Fix all safe issues"' {
        Mock Get-CurrentFixPlan { $plan }
        Mock Test-IsAdmin { $true }
        Mock Test-ViewOnlyBlocksFix { $false }
        Mock Write-ActionLog { }
        Mock Set-ToolsResult { }
        Mock Update-BatchResult { }
        Mock Hide-FixCompare { }
        Mock Set-FixBusy { }
        Mock Start-BatchNext { }
        Mock Show-ConfirmDialog { $script:DialogTitle = $Title; $script:DialogChecks = @($Checks | ForEach-Object { $_.Value }); $true }
        Mock Start-RestorePoint { $script:RestoreContext = $Context }
        $saved = @{ Last = $script:LastScan; Handled = $script:RestorePointHandled; Busy = $script:FixInProgress; Scanning = $script:IsScanning }
        $script:LastScan = [pscustomobject]@{ Context = $null; Results = @(); Profile = 'work' }
        $script:FixInProgress = $false
        $script:IsScanning = $false
        $run = {
            param([string[]]$Only, [switch]$All)
            $script:RestorePointHandled = $false
            $script:RestoreContext = $null
            $script:DialogChecks = @()
            $script:DialogTitle = $null
            if ($All) { Invoke-FixAll } else { Invoke-FixAll -Only $Only }
        }
        try {
            It '"Fix selected" applies only the ticked fixes, after a restore point' {
                & $run -Only @('flushDns', 'restartAudio')
                $script:DialogChecks -join ',' | Should Be 'flushDns,restartAudio'
                $script:DialogTitle | Should Be 'Fix selected (2)?'
                @($script:RestoreContext.Items | ForEach-Object { $_.Fix.Id }) -join ',' | Should Be 'flushDns,restartAudio'
                Assert-MockCalled Start-RestorePoint -Exactly 1 -Scope It
            }
            It '"Fix all safe issues" = every safe fix' {
                & $run -All
                $script:DialogChecks -join ',' | Should Be 'flushDns,syncTime,restartAudio'
                $script:DialogTitle | Should Be 'Fix all safe issues (3)?'
                @($script:RestoreContext.Items).Count | Should Be 3
                Assert-MockCalled Start-RestorePoint -Exactly 1 -Scope It
            }
            It 'a fix that needs a decision or a restart never runs, even if its id is passed' {
                & $run -Only @('renewIp', 'enableCrashDumps', 'syncTime')
                @($script:RestoreContext.Items | ForEach-Object { $_.Fix.Id }) -join ',' | Should Be 'syncTime'
                & $run -Only @('renewIp', 'enableCrashDumps')
                $script:RestoreContext | Should BeNullOrEmpty
            }
            It 'nothing ticked = nothing runs' {
                & $run -Only @()
                $script:RestoreContext | Should BeNullOrEmpty
                Assert-MockCalled Show-ConfirmDialog -Exactly 0 -Scope It
            }
        }
        finally {
            $script:LastScan = $saved.Last
            $script:RestorePointHandled = $saved.Handled
            $script:FixInProgress = $saved.Busy
            $script:IsScanning = $saved.Scanning
        }
    }

    Context 'the "Safe fixes" card on the real window' {
        Add-Type -AssemblyName PresentationFramework
        Mock Get-CurrentFixPlan { $plan }
        $saved = @{ UI = $script:UI; Last = $script:LastScan; Busy = $script:FixInProgress; Scanning = $script:IsScanning }
        $script:UI = Import-Xaml -Path $script:Paths.MainXaml
        Update-UiStrings
        $script:LastScan = [pscustomobject]@{ Context = $null; Results = @(); Profile = 'work' }
        $script:FixInProgress = $false
        $script:IsScanning = $false
        $script:UI.PermissionCheck.IsChecked = $true
        $ui = $script:UI
        try {
            It 'after a scan nothing is ticked: "Fix selected (0)" is off and the hint says what to do' {
                Reset-BatchSelection
                Update-BatchButton
                $ui.SafeFixesPanel.Visibility | Should Be 'Visible'
                @($ui.SafeFixesList.Children | ForEach-Object { $_.Tag }) -join ',' | Should Be 'flushDns,syncTime,restartAudio'
                @($ui.SafeFixesList.Children | Where-Object { $_.IsChecked }).Count | Should Be 0
                $ui.FixSelectedText.Text | Should Be 'Fix selected (0)'
                $ui.FixSelectedButton.IsEnabled | Should Be $false
                $ui.FixSelectedHint.Visibility | Should Be 'Visible'
                $ui.FixSelectedHint.Text | Should Be 'Tick the items you want to apply.'
                $ui.SafeFixesAll.IsChecked | Should Be $false
                $ui.SafeFixesAllText.Text | Should Be 'Select all'
            }
            It 'ticking a row updates N, turns the button on and hides the hint' {
                $ui.SafeFixesList.Children[1].IsChecked = $true
                $ui.FixSelectedText.Text | Should Be 'Fix selected (1)'
                $ui.FixSelectedButton.IsEnabled | Should Be $true
                $ui.FixSelectedHint.Visibility | Should Be 'Collapsed'
                $ui.SafeFixesAll.IsChecked | Should Be $null
                Get-BatchSelectedIds | Should Be 'syncTime'
            }
            It 'the master box ticks all, then clears all' {
                Switch-AllSafeFixes
                @($ui.SafeFixesList.Children | Where-Object { $_.IsChecked }).Count | Should Be 3
                $ui.FixSelectedText.Text | Should Be 'Fix selected (3)'
                $ui.SafeFixesAll.IsChecked | Should Be $true
                $ui.SafeFixesAllText.Text | Should Be 'Clear all'
                Switch-AllSafeFixes
                @($ui.SafeFixesList.Children | Where-Object { $_.IsChecked }).Count | Should Be 0
                $ui.FixSelectedButton.IsEnabled | Should Be $false
                $ui.FixSelectedHint.Visibility | Should Be 'Visible'
                $ui.SafeFixesAllText.Text | Should Be 'Select all'
            }
            It 'no fix that needs a decision or a restart gets a tick box' {
                @($ui.SafeFixesList.Children | Where-Object { $_.Tag -in 'renewIp', 'enableCrashDumps' }).Count | Should Be 0
                @($ui.DecideButtons.Children | ForEach-Object { $_.Tag.FixId }) -join ',' | Should Be 'renewIp,enableCrashDumps'
            }
            It 'each row shows what the fix does, and its exact command on hover' {
                $row = $ui.SafeFixesList.Children[0]
                $row.Content.Children[0].Text | Should Be (Get-Text -Key 'fixes.flushDns.title')
                [string]$row.ToolTip | Should Match 'ipconfig'
            }
            It 'the ticks survive a re-draw, and a new scan clears them' {
                $ui.SafeFixesList.Children[0].IsChecked = $true
                Update-BatchButton
                $ui.SafeFixesList.Children[0].IsChecked | Should Be $true
                Clear-ScanResults
                @(Get-BatchSelectedIds).Count | Should Be 0
            }
            It 'the texts exist in both languages' {
                Set-Language -Code 'uk'
                try {
                    Get-Text -Key 'batch.selectHint' | Should Match '^Відмітьте пункти, які застосувати\.$'
                    Get-Text -Key 'batch.selectAll' | Should Match '^Відмітити всі$'
                    Get-Text -Key 'batch.selectNone' | Should Match '^Зняти всі$'
                    Get-Text -Key 'batch.fixSelected' -Arguments @{ count = 2 } | Should Match '^Виправити вибране \(2\)$'
                }
                finally { Set-Language -Code 'en' }
            }
        }
        finally {
            $script:UI = $saved.UI
            $script:LastScan = $saved.Last
            $script:FixInProgress = $saved.Busy
            $script:IsScanning = $saved.Scanning
            Reset-BatchSelection
        }
    }
}
