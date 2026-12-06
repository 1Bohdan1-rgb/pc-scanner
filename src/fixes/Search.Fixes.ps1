<#
    ALLOWLIST - Search and browser fixes (category 'search'). Texts: src\lang\*.json under fixes.<Id>.
    BOTH need your decision: neither has -BatchSafe, and the category is on the batch never-list (Batch.ps1).

      rebuildSearchIndex  Stop-Service WSearch -Force; Reset-SearchIndex (SetupCompletedSuccessfully = 0, only when
                          the service really stopped); Start-Service WSearch (always, with the services that depend on
                          it). Windows deletes the index and builds it again: search is incomplete for hours
      clearBrowserCache   you tick the browsers (Edge, Chrome, Firefox, Opera, Opera GX, Brave); ONLY the cache
                          folders of each profile ($BrowserInfo in src\engine\Reads.ps1: Cache, Code Cache, GPUCache;
                          Opera also System Cache; Firefox cache2, startupCache in AppData\Local only)
                          of the user at the screen are emptied, and only while that browser is closed - PC Scanner
                          never closes a browser. Cookies, passwords, history and bookmarks are never touched.
                          BEFORE the run a ticked browser that is still open is named, with "I closed it - check again"
                          or "Continue without it" (Confirm-BrowsersClosed); the action itself checks once more
#>

# ============================================================================
#  Decisions (pure)
# ============================================================================
# One choice per browser the last scan measured; a running browser is not ticked (its cache is in use).
function Get-BrowserCacheChoices {
    param([object[]]$Browsers, [object[]]$RunningKinds = @())
    foreach ($b in @($Browsers | Where-Object { $_ })) {
        $running = $RunningKinds -contains [string]$b.Kind
        @{
            Value     = [string]$b.Kind
            IsChecked = -not $running
            Text      = Get-Text -Key $(if ($running) { 'fixes.clearBrowserCache.itemRunning' } else { 'fixes.clearBrowserCache.item' }) `
                -Arguments @{ browser = "@srch.browser.$($b.Kind)"; size = (Format-OfficeSize -Bytes ([double]$b.CacheBytes)) }
        }
    }
}

# One browser's result, from its own step: cleared | partial | failed | none | notRun | unverified, with its own reason.
# "still running" only when that is what its step found - never as the explanation of another error.
function Get-BrowserCacheResult {
    param([Parameter(Mandatory)][string]$Kind, $Run, $After, [bool]$IsAdmin = (Test-IsAdmin))
    $steps = @($Run.Steps | Where-Object { $_ })
    $step = @($steps | Where-Object { [string]$_.Item -eq $Kind })[0]
    $result = [pscustomobject]@{ Kind = $Kind; State = 'cleared'; Reason = $null; Left = $null }
    if ($After -and $After.Browser) {
        $now = @($After.Browser.Browsers | Where-Object { [string]$_.Kind -eq $Kind })[0]
        $result.Left = if ($now) { [double]$now.CacheBytes } else { [double]0 }
    }
    if (-not $step) {
        # no step of its own: only a run that went through says anything about it
        if (-not $Run.Success) { $result.State = 'notRun'; return $result }
    }
    elseif ($step.Skipped) { $result.State = 'notRun'; return $result }
    elseif ($step.Error -or $step.TimedOut -or $step.ExitCode -ne 0) {
        $result.State = 'failed'
        $result.Reason = Get-FixFailureReason -Run ([pscustomobject]@{ Steps = @($step) }) -IsAdmin $IsAdmin
        return $result
    }
    elseif ($step.Data -and $step.Data.None) { $result.State = 'none'; return $result }
    elseif ($step.Data -and $step.Data.Partial) {
        $result.State = 'partial'
        $left = [string]$step.Data.LeftReason
        $result.Reason = if ($left -and $script:FixFailureTexts.Contains($left)) { $left } else { 'unknown' }
        return $result
    }
    if ($null -eq $result.Left) { $result.State = 'unverified' }
    $result
}

# One line per ticked browser; the headline only adds them up.
function Get-BrowserCacheSummary {
    param([Parameter(Mandatory)]$Context, $After = $(if ($script:CheckFacts) { $script:CheckFacts['search'] }), [bool]$IsAdmin = (Test-IsAdmin))
    $results = @(foreach ($kind in @($Context.Chosen | Where-Object { $_ })) { Get-BrowserCacheResult -Kind $kind -Run $Context.Run -After $After -IsAdmin $IsAdmin })
    if (-not @($results | Where-Object { $_.State -ne 'unverified' }).Count) {
        return @{ Key = 'fix.summaryNotVerified'; Arguments = @{}; Notes = @(); Log = 'result not verified: the cache could not be read again' }
    }
    $bullet = [string][char]0x2022
    $lines = @(foreach ($result in $results) {
            $arguments = @{ browser = "@srch.browser.$($result.Kind)" }
            $arguments.reason = if ($result.Reason) { '@' + $script:FixFailureTexts[$result.Reason][0] } else { '' }
            $arguments.left = if ($null -ne $result.Left) { Format-OfficeSize -Bytes $result.Left } else { Get-Text -Key 'fixes.clearBrowserCache.result.leftUnknown' }
            "$bullet " + (Get-Text -Key "fixes.clearBrowserCache.line.$($result.State)" -Arguments $arguments)
        })
    $count = { param([string[]]$States) @($results | Where-Object { $States -contains $_.State }).Count }
    $key = if ((& $count 'cleared') -and (& $count 'cleared', 'none') -eq $results.Count) { 'done' }
    elseif ((& $count 'none') -eq $results.Count) { 'none' }
    elseif (& $count 'cleared', 'partial') { 'mixed' }
    elseif ((& $count 'failed', 'notRun') -eq $results.Count) { 'failed' }
    else { 'mixed' }
    @{
        Key       = "fixes.clearBrowserCache.result.$key"
        Arguments = @{
            list     = $lines -join "`n"
            browsers = (@($results | Where-Object { $_.State -in 'failed', 'notRun' } | ForEach-Object { Get-Text -Key "srch.browser.$($_.Kind)" }) -join ', ')
        }
        Notes     = $(if (& $count 'cleared', 'partial') { @('fixes.clearBrowserCache.result.signIn') } else { @() })
        Log       = (@($results | ForEach-Object {
                    $word = @{ cleared = 'cleared'; partial = 'PARTLY'; failed = 'FAILED'; none = 'no cache'; notRun = 'not run'; unverified = 'not verified' }[$_.State]
                    '{0}: {1}{2}' -f $_.Kind, $word, $(if ($_.Reason) { " ($($_.Reason))" })
                }) -join '; ')
    }
}

# Before the run: the ticked browsers that are still open are named, and the person decides - close them and check
# again, go on without them, or cancel. PC Scanner never closes a browser. Returns the browsers to clean ($null =
# cancelled). -GetRunning and the dialog are replaceable for tests.
function Confirm-BrowsersClosed {
    param([string[]]$Chosen, [scriptblock]$GetRunning = { @(Get-RunningBrowserKinds) })
    $chosen = @($Chosen | Where-Object { $_ })
    while ($true) {
        $open = @(& $GetRunning | Where-Object { $chosen -contains $_ })
        if (-not $open.Count) { return $chosen }
        $others = @($chosen | Where-Object { $open -notcontains $_ })
        $names = New-JoinedTextArg -Keys @($open | ForEach-Object { "srch.browser.$_" })
        $options = [ordered]@{ recheck = Get-Text -Key 'fixes.clearBrowserCache.running.recheck' }
        if ($others.Count) { $options['without'] = Get-Text -Key 'fixes.clearBrowserCache.running.without' -Arguments @{ browsers = $names } }
        $choice = @{ Caption = Get-Text -Key 'fixes.clearBrowserCache.running.caption'; Options = $options; Selected = 'recheck' }
        $go = Show-ConfirmDialog -Title (Get-Text -Key 'fixes.clearBrowserCache.running.title') `
            -Message (Get-Text -Key 'fixes.clearBrowserCache.running.text' -Arguments @{ browsers = $names }) `
            -ConfirmText (Get-Text -Key 'fixes.clearBrowserCache.running.continue') -CancelText (Get-Text -Key 'dialog.cancel') -Choice $choice
        if (-not $go) { return $null }
        if ($choice.Selected -eq 'without' -and $others.Count) { return $others }
    }
}

# ============================================================================
#  The fixes
# ============================================================================
# Not offered while Windows Search is disabled: a disabled service cannot be started again by the fix.
New-FixDefinition -Id 'rebuildSearchIndex' -Tier 'pro' -Reversal deletes -CheckId 'search' -Risk medium -NeedsAdmin `
    -ExpectedMs 20000 -TimeoutMs 120000 -RecheckDelayMs 5000 `
    -Steps @(
        @{ Cmdlet = 'Stop-Service'; Parameters = @{ Name = 'WSearch'; Force = $true } }
        @{ Action = 'Reset-SearchIndex'; RequiresPrevious = $true }
        @{ Cmdlet = 'Start-Service'; Parameters = @{ Name = 'WSearch' } }
    ) `
    -OfferedFor @('srchServiceErrors', 'srchOutlookMissing', 'srchOutlookOK', 'srchIndexLarge') -AnySeverity `
    -OfferedWhen { param($Result) -not $Result.TextArgs.disabled } `
    -AvailableWhen { Test-FixOfferedInLastScan -FixId 'rebuildSearchIndex' -AnySeverity } `
    -NoteKey 'fixes.rebuildSearchIndex.note' -StillExplainKey 'fixes.rebuildSearchIndex.still'

New-FixDefinition -Id 'clearBrowserCache' -Tier 'free' -Reversal deletes -CheckId 'search' -Risk low -NeedsAdmin `
    -ExpectedMs 10000 -TimeoutMs 180000 -NoteKey 'fixes.clearBrowserCache.note' -Steps @() `
    -OfferedFor @('brwCacheLarge', 'brwCacheOK') -AnySeverity `
    -AvailableWhen { @(Get-LastBrowserCaches).Count -gt 0 -and (Test-FixOfferedInLastScan -FixId 'clearBrowserCache' -AnySeverity) } `
    -DynamicItems { Get-BrowserCacheChoices -Browsers @(Get-LastBrowserCaches) -RunningKinds @(Get-RunningBrowserKinds) } `
    -BeforeRun { param($Chosen) Confirm-BrowsersClosed -Chosen $Chosen } `
    -StepsForItems {
        param($Chosen)
        foreach ($kind in @($Chosen | Where-Object { $BrowserInfo.Contains([string]$_) })) { @{ Item = $kind; Action = 'Clear-BrowserCache'; Arguments = @{ Kind = $kind } } }
    } `
    -Summarize { param($Context, $Results) Get-BrowserCacheSummary -Context $Context }
