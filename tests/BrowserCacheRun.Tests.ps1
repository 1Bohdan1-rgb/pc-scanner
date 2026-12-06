. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# "Clear browser cache": a ticked browser that is still open is named BEFORE the run - close it and check again,
# go on without it, or cancel. PC Scanner never closes a browser.

Describe 'Browser cache: the check before the run (Confirm-BrowsersClosed)' {
    It 'no ticked browser is open: no dialog, everything ticked runs' {
        Mock Show-ConfirmDialog { $true }
        $kept = Confirm-BrowsersClosed -Chosen @('edge', 'chrome') -GetRunning { @() }
        @($kept) -join ',' | Should Be 'edge,chrome'
        Assert-MockCalled Show-ConfirmDialog -Exactly 0 -Scope It
    }
    It 'an open browser that is NOT ticked does not matter' {
        Mock Show-ConfirmDialog { $true }
        @(Confirm-BrowsersClosed -Chosen @('edge') -GetRunning { @('chrome') }) -join ',' | Should Be 'edge'
        Assert-MockCalled Show-ConfirmDialog -Exactly 0 -Scope It
    }
    It 'Chrome open: the dialog says "close it", the person closes it and checks again - then it runs' {
        $script:Calls = 0
        $script:Seen = $null
        Mock Show-ConfirmDialog { $script:Seen = @{ Title = $Title; Message = $Message; Options = @($Choice.Options.Keys) }; $true }
        $running = { $script:Calls++; if ($script:Calls -eq 1) { @('chrome') } else { @() } }
        $kept = Confirm-BrowsersClosed -Chosen @('chrome') -GetRunning $running
        @($kept) -join ',' | Should Be 'chrome'
        Assert-MockCalled Show-ConfirmDialog -Exactly 1 -Scope It
        $script:Seen.Title | Should Be 'Close the browser first'
        $script:Seen.Message | Should Match '^Open right now: Google Chrome\. While a browser is running'
        $script:Seen.Message | Should Match 'never closes a browser'
        $script:Seen.Options -join ',' | Should Be 'recheck'          # nothing else ticked: no "continue without"
    }
    It 'still open after "check again": asked again, not run behind the person''s back' {
        Mock Show-ConfirmDialog { $script:Asked++; $script:Asked -lt 3 }      # checks again twice, then cancels
        $script:Asked = 0
        Confirm-BrowsersClosed -Chosen @('chrome') -GetRunning { @('chrome') } | Should BeNullOrEmpty
        $script:Asked | Should Be 3
    }
    It 'several open: one dialog names them all; "continue without" cleans the closed one only' {
        $script:Seen = $null
        Mock Show-ConfirmDialog { $script:Seen = @{ Message = $Message; Options = @($Choice.Options.Keys); Without = $Choice.Options['without'] }; $Choice.Selected = 'without'; $true }
        $kept = Confirm-BrowsersClosed -Chosen @('edge', 'chrome', 'other') -GetRunning { @('edge', 'chrome') }
        @($kept) -join ',' | Should Be 'other'
        $script:Seen.Message | Should Match 'Open right now: Microsoft Edge, Google Chrome\.'
        $script:Seen.Options -join ',' | Should Be 'recheck,without'
        $script:Seen.Without | Should Be 'Continue without: Microsoft Edge, Google Chrome'
    }
    It 'cancel = nothing runs' {
        Mock Show-ConfirmDialog { $false }
        Confirm-BrowsersClosed -Chosen @('chrome', 'edge') -GetRunning { @('chrome') } | Should BeNullOrEmpty
    }
    It 'the texts exist in both languages' {
        Set-Language -Code 'uk'
        try {
            Get-Text -Key 'fixes.clearBrowserCache.running.title' | Should Match '^Спершу закрийте браузер$'
            Get-Text -Key 'fixes.clearBrowserCache.running.text' -Arguments @{ browsers = 'Google Chrome' } | Should Match '^Зараз відкрито: Google Chrome\.'
            foreach ($key in 'caption', 'recheck', 'without', 'continue') { $script:Strings.ContainsKey("fixes.clearBrowserCache.running.$key") | Should Be $true }
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Browser cache: through the fix dialog' {
    $fix = $script:FixRegistry['clearBrowserCache']
    Mock Get-LastBrowserCaches { @([pscustomobject]@{ Kind = 'edge'; CacheBytes = 1GB }, [pscustomobject]@{ Kind = 'chrome'; CacheBytes = 3GB }) }
    Mock Write-ActionLog { }
    Mock Set-ToolsResult { }
    Mock Set-FixBusy { }
    Mock Start-FixRun { $script:Ran = $Context }
    Mock Start-RestorePoint { $script:Ran = $Context }
    $saved = @{ Handled = $script:RestorePointHandled; Banner = $script:FixBannerState }
    $start = {
        param([string[]]$Running, [string]$Answer)
        $script:Ran = $null
        $script:RunningNow = $Running
        $script:Answer = $Answer
        Mock Get-RunningBrowserKinds { @($script:RunningNow) }
        Mock Show-ConfirmDialog {
            if ($Checks) { foreach ($c in $Checks) { $c.IsChecked = $true }; return $true }      # the person ticks both
            if ($Choice) {
                if ($script:Answer -eq 'cancel') { return $false }
                if ($script:Answer -eq 'closed') { $script:RunningNow = @() }                   # closed it, checks again
                $Choice.Selected = $(if ($script:Answer -eq 'without') { 'without' } else { 'recheck' })
                return $true
            }
            $true
        }
        $script:RestorePointHandled = $false
        Confirm-FixStart -Context @{ Fix = $fix; ResultId = 'brw-cache'; Command = '' }
    }
    try {
        It 'not running: cleans both, with a restore point first' {
            & $start @() ''
            @($script:Ran.Chosen) -join ',' | Should Be 'edge,chrome'
            @($script:Ran.Steps | ForEach-Object { $_.Arguments.Kind }) -join ',' | Should Be 'edge,chrome'
            Assert-MockCalled Start-RestorePoint -Exactly 1 -Scope It
        }
        It 'Chrome open, closed, checked again: cleans both' {
            & $start @('chrome') 'closed'
            @($script:Ran.Chosen) -join ',' | Should Be 'edge,chrome'
        }
        It 'Chrome open, "continue without": cleans Edge only' {
            & $start @('chrome') 'without'
            @($script:Ran.Chosen) -join ',' | Should Be 'edge'
            @($script:Ran.Steps | ForEach-Object { $_.Arguments.Kind }) -join ',' | Should Be 'edge'
        }
        It 'Chrome open, cancel: nothing runs, no restore point' {
            & $start @('chrome') 'cancel'
            $script:Ran | Should BeNullOrEmpty
            Assert-MockCalled Start-RestorePoint -Exactly 0 -Scope It
        }
    }
    finally { $script:RestorePointHandled = $saved.Handled; $script:FixBannerState = $saved.Banner }
}

Describe 'Browser cache: one explanation after a failed run, not two' {
    $fix = $script:FixRegistry['clearBrowserCache']
    Mock Save-FixOutput { $null }
    Mock Write-ActionLog { }
    Mock Set-ToolsResult { }
    Mock Set-SystemHeader { }
    Mock Get-SystemInfo { [pscustomobject]@{} }
    Mock Update-CategoryResults { }
    Mock Set-FixCompare { }
    Mock Complete-FixFlow { $script:Flow = @{ Outcome = $OutcomeKey; Reason = $Reason } }
    Mock Show-FixFailure { $script:Generic++ }
    Mock Show-ConfirmDialog { $script:Dialogs++; $script:Last = $Message }
    $saved = $script:FixHistory.Count
    try {
        It 'the browser was opened again just before the run: the summary says so, no second dialog' {
            $script:Generic = 0; $script:Dialogs = 0
            $step = [pscustomobject]@{ Command = 'Clear-BrowserCache'; ExitCode = $null; TimedOut = $false; Output = ''; Error = 'Google Chrome is still running'
                Skipped = $false; Item = 'chrome'; Reason = 'browserRunning'; ErrorCode = $null; NativeCode = $null; RebootNeeded = $false }
            $context = @{ Fix = $fix; Run = [pscustomobject]@{ Steps = @($step); Success = $false; RebootNeeded = $false }; RunError = $null
                Started = (Get-Date); Command = 'Clear-BrowserCache'; ResultId = $null; Chosen = @('chrome') }
            Complete-FixRecheck -Output $null -ErrorText 'no facts in a test' -Context $context
            $script:Flow.Reason | Should Be 'browserRunning'          # the banner still names the reason
            $script:Generic | Should Be 0
            $script:Dialogs | Should Be 1
            $script:Last | Should Match 'still running'
        }
    }
    finally { while ($script:FixHistory.Count -gt $saved) { $script:FixHistory.RemoveAt($script:FixHistory.Count - 1) } }
}
