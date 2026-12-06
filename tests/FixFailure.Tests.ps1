. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')      # Invoke-FixSteps, New-FixFailure, Get-StepFailureFacts (nothing runs on load)

# A failed fix says why - only when the run really says so - and what to do.

function New-Step { param([string]$Error, [object]$ExitCode = $null, [bool]$TimedOut = $false, [string]$Reason, [object]$ErrorCode = $null, [object]$NativeCode = $null, [bool]$RebootNeeded = $false)
    [pscustomobject]@{ Command = 'x'; ExitCode = $ExitCode; TimedOut = $TimedOut; Output = ''; Error = $Error; Skipped = $false
        Reason = $Reason; ErrorCode = $ErrorCode; NativeCode = $NativeCode; RebootNeeded = $RebootNeeded } }
function New-Run { param([object[]]$Steps) [pscustomobject]@{ Steps = @($Steps); Success = $false; RebootNeeded = $false } }

Describe 'Fix failures: the reason, only from what the run says' {
    $cases = @(
        @{ Name = 'sharing violation (0x80070020) = file in use';    Step = (New-Step -Error 'x' -ErrorCode -2147024864);   Expected = 'inUse' }
        @{ Name = 'lock violation (Windows error 33) = file in use'; Step = (New-Step -Error 'x' -NativeCode 33);           Expected = 'inUse' }
        @{ Name = 'access denied (0x80070005) = administrator';      Step = (New-Step -Error 'x' -ErrorCode -2147024891);   Expected = 'admin' }
        @{ Name = 'a program exits with 5 (access denied)';          Step = (New-Step -ExitCode 5);                         Expected = 'admin' }
        @{ Name = 'elevation required (740)';                        Step = (New-Step -ExitCode 740);                       Expected = 'admin' }
        @{ Name = 'blocked by group policy (0x800704EC)';            Step = (New-Step -Error 'x' -ErrorCode -2147023636);   Expected = 'policy' }
        @{ Name = 'an action that knows: still open';                Step = (New-Step -Error 'x' -Reason 'inUse');          Expected = 'inUse' }
        @{ Name = 'an action that knows: set by a policy';           Step = (New-Step -Error 'x' -Reason 'policy');         Expected = 'policy' }
        @{ Name = 'time ran out';                                    Step = (New-Step -TimedOut $true);                     Expected = 'timeout' }
        @{ Name = 'any other exit code';                             Step = (New-Step -ExitCode 2);                         Expected = 'unknown' }
        @{ Name = 'a generic error code';                            Step = (New-Step -Error 'x' -ErrorCode -2146233088);   Expected = 'unknown' }
    )
    foreach ($c in $cases) {
        It $c.Name { Get-FixFailureReason -Run (New-Run @($c.Step)) -IsAdmin $false | Should Be $c.Expected }
    }
    It 'never guessed from the message: "Access is denied" without a code = unknown' {
        Get-FixFailureReason -Run (New-Run @(New-Step -Error 'Access is denied.' -ErrorCode -2146233088)) | Should Be 'unknown'
        Get-FixFailureReason -Run (New-Run @(New-Step -Error 'The process cannot access the file because it is being used by another process.')) | Should Be 'unknown'
    }
    It 'the first failed step that says something decides; steps that worked are ignored' {
        $run = New-Run @((New-Step -ExitCode 0), (New-Step -ExitCode 3010 -RebootNeeded $true), (New-Step -Error 'x' -ErrorCode -2147024864))
        Get-FixFailureReason -Run $run | Should Be 'inUse'
    }
    It 'the job itself failed (no step result) = unknown' {
        Get-FixFailureReason -Run (New-Run @()) -RunError 'Timeout' | Should Be 'unknown'
    }
}

Describe 'Fix failures: what the steps keep' {
    It 'an exception from New-FixFailure carries its reason, also when wrapped' {
        $e = New-FixFailure -Reason inUse -Message 'Edge is still running'
        (Get-StepFailureFacts -Exception $e).Reason | Should Be 'inUse'
        $wrapped = New-Object Management.Automation.RuntimeException ('wrapped', $e)
        (Get-StepFailureFacts -Exception $wrapped).Reason | Should Be 'inUse'
    }
    It 'a Windows error keeps its number' {
        $facts = Get-StepFailureFacts -Exception (New-Object ComponentModel.Win32Exception 5)
        $facts.NativeCode | Should Be 5
        Get-FixFailureReason -Run (New-Run @(New-Step -Error 'x' -NativeCode $facts.NativeCode -ErrorCode $facts.ErrorCode)) -IsAdmin $false | Should Be 'admin'
    }
    # mocks do not reach into a step's own process: here that process's code runs in this one
    Mock Invoke-ContainedCall { Invoke-StepCall -Kind $Kind -Name $Name -Arguments $Arguments }
    It 'a real action: the browser is still open = "still running", nothing deleted' {
        Mock Get-BrowserProcesses { @([pscustomobject]@{ Id = 1 }) }
        $run = Invoke-FixSteps -Steps @(@{ Action = 'Clear-BrowserCache'; Arguments = @{ Kind = 'edge' } })
        $run.Success | Should Be $false
        $run.Steps[0].Error | Should Match 'still running'
        Get-FixFailureReason -Run $run | Should Be 'browserRunning'
    }
    It 'a real action: a policy sets Fast Startup = blocked by a policy' {
        Mock Get-RegistryValue { 0 } -ParameterFilter { $Name -eq 'HiberbootEnabled' }
        $run = Invoke-FixSteps -Steps @(@{ Action = 'Set-FastStartupOff' })
        Get-FixFailureReason -Run $run | Should Be 'policy'
    }
    It 'exit code 3010 / 1641 = done, applies after a restart: not a failure' {
        Mock Invoke-AllowedProcess { [pscustomobject]@{ Command = 'dism'; ExitCode = 3010; TimedOut = $false; Output = ''; Error = $null } }
        $run = Invoke-FixSteps -Steps @(@{ File = 'dism.exe'; Args = @('/x') })
        $run.Success | Should Be $true
        $run.RebootNeeded | Should Be $true
        $run.Steps[0].RebootNeeded | Should Be $true
        Mock Invoke-AllowedProcess { [pscustomobject]@{ Command = 'dism'; ExitCode = 1; TimedOut = $false; Output = ''; Error = $null } }
        (Invoke-FixSteps -Steps @(@{ File = 'dism.exe'; Args = @('/x') })).Success | Should Be $false
    }
}

Describe 'Fix failures: what the person sees' {
    It 'the banner line names the reason' {
        Get-FixOutcomeText -Outcome 'failed' -Reason 'inUse' | Should Be 'Fix failed ❌ - a file is in use by another program'
        Get-FixOutcomeText -Outcome 'failed' -Reason 'unknown' | Should Be 'Fix failed ❌ - reason unknown'
        Get-FixOutcomeText -Outcome 'failed' | Should Be 'Fix failed ❌ - see the log'
        Get-FixOutcomeText -Outcome 'restart' | Should Be 'Applied ✅ - takes effect after a restart'
    }
    It 'the dialog: why, what to do, and where the exact error is' {
        Mock Show-ConfirmDialog { $script:Dialog = @{ Title = $Title; Message = $Message; Notes = @($Notes) } }
        Show-FixFailure -FixId 'flushDns' -Reason 'admin'
        $script:Dialog.Title | Should Be ('Not done: ' + (Get-Text -Key 'fixes.flushDns.title'))
        $script:Dialog.Message | Should Match 'Run as administrator'
        $script:Dialog.Notes -join ' ' | Should Match 'action log'
        Show-FixFailure -FixId 'flushDns' -Reason 'inUse'
        $script:Dialog.Message | Should Match 'Close that program and click the button again'
        Show-FixFailure -FixId 'flushDns' -Reason 'unknown'
        $script:Dialog.Message | Should Match 'restart the PC and try once more'
    }
    It '"Fix all safe issues": one dialog at the end, one line per failed fix' {
        Mock Show-ConfirmDialog { $script:Dialog = @{ Title = $Title; Notes = @($Notes) } }
        $script:Dialog = $null
        Show-BatchFailures -Items @(
            [pscustomobject]@{ FixId = 'flushDns'; Outcome = 'failed'; Reason = 'policy' }
            [pscustomobject]@{ FixId = 'syncTime'; Outcome = 'fixed'; Reason = $null }
            [pscustomobject]@{ FixId = 'clearPrintQueue'; Outcome = 'failed'; Reason = 'inUse' })
        $script:Dialog.Title | Should Be 'Some fixes did not work'
        @($script:Dialog.Notes).Count | Should Be 3          # two fixes + where the log is
        $script:Dialog.Notes[0] | Should Match ('^' + [regex]::Escape((Get-Text -Key 'fixes.flushDns.title')) + ': .*policy')
        Assert-MockCalled Show-ConfirmDialog -Exactly 1 -Scope It
        $script:Dialog = $null
        Show-BatchFailures -Items @([pscustomobject]@{ FixId = 'syncTime'; Outcome = 'fixed'; Reason = $null })
        $script:Dialog | Should BeNullOrEmpty
    }
    It 'the texts exist in both languages' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($kind in $script:FixFailureTexts.Keys) { foreach ($key in $script:FixFailureTexts[$kind]) { $script:Strings.ContainsKey($key) | Should Be $true } }
                foreach ($key in 'fix.outcome.failedReason', 'fix.outcome.restart', 'fix.failedTitle', 'fix.failedLog', 'batch.failedTitle', 'batch.failedItem') { $script:Strings.ContainsKey($key) | Should Be $true }
            }
            finally { Set-Language -Code 'en' }
        }
        Set-Language -Code 'uk'
        try { Get-FixOutcomeText -Outcome 'failed' -Reason 'inUse' | Should Match 'файл зайнятий іншою програмою$' }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Fix failures: after the re-check' {
    $fix = $script:FixRegistry['flushDns']
    Mock Save-FixOutput { $null }
    Mock Write-ActionLog { $script:LogResult = $Result }
    Mock Set-ToolsResult { }
    Mock Set-SystemHeader { }
    Mock Get-SystemInfo { [pscustomobject]@{} }
    Mock Update-CategoryResults { }
    Mock Set-FixCompare { }
    Mock Complete-FixFlow { $script:Flow = @{ Outcome = $OutcomeKey; Reason = $Reason } }
    Mock Show-FixFailure { $script:Shown = $Reason }
    Mock Show-ConfirmDialog { }
    $saved = $script:FixHistory.Count
    $recheck = {
        param($Run)
        $script:Flow = $null; $script:Shown = $null
        $context = @{ Fix = $fix; Run = $Run; RunError = $null; Started = (Get-Date); Command = 'ipconfig /flushdns'; ResultId = $null }
        Complete-FixRecheck -Output $null -ErrorText 'no facts in a test' -Context $context
    }
    try {
        It 'a failed fix: the banner gets the reason, the dialog is shown, the log and history keep it' {
            & $recheck ([pscustomobject]@{ Steps = @(New-Step -Error 'x' -ErrorCode -2147024864); Success = $false; RebootNeeded = $false })
            $script:Flow.Outcome | Should Be 'failed'
            $script:Flow.Reason | Should Be 'inUse'
            $script:Shown | Should Be 'inUse'
            $script:LogResult | Should Match 'reason: inUse'
            $script:FixHistory[$script:FixHistory.Count - 1].Reason | Should Be 'inUse'
        }
        It 'unknown reason: still explained honestly' {
            & $recheck ([pscustomobject]@{ Steps = @(New-Step -ExitCode 2); Success = $false; RebootNeeded = $false })
            $script:Shown | Should Be 'unknown'
        }
        It 'done but needs a restart (3010): "applies after a restart", no failure dialog' {
            & $recheck ([pscustomobject]@{ Steps = @(New-Step -ExitCode 3010 -RebootNeeded $true); Success = $true; RebootNeeded = $true })
            $script:Flow.Outcome | Should Be 'restart'
            $script:Shown | Should BeNullOrEmpty
        }
    }
    finally { while ($script:FixHistory.Count -gt $saved) { $script:FixHistory.RemoveAt($script:FixHistory.Count - 1) } }
}
