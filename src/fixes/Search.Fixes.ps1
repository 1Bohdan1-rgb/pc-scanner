<#
    ALLOWLIST - Search and browser fixes (category 'search'). Texts: src\lang\*.json under fixes.<Id>.
    BOTH need your decision: neither has -BatchSafe, and the category is on the batch never-list (Batch.ps1).

      rebuildSearchIndex  Stop-Service WSearch -Force; Reset-SearchIndex (SetupCompletedSuccessfully = 0, only when
                          the service really stopped); Start-Service WSearch (always, with the services that depend on
                          it). Windows deletes the index and builds it again: search is incomplete for hours
      clearBrowserCache   you tick the browsers; ONLY the cache folders (Cache, Code Cache, GPUCache) of each profile
                          of the user at the screen are emptied, and only while that browser is closed - PC Scanner
                          never closes a browser. Cookies, passwords, history and bookmarks are never touched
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

# Result: a browser that was still running kept its cache (its step failed); the size left comes from the re-check.
function Get-BrowserCacheSummary {
    param([Parameter(Mandatory)]$Context, $After = $(if ($script:CheckFacts) { $script:CheckFacts['search'] }))
    $notCleared = @(@($Context.Run.Steps) | Where-Object { $_.Error -or $_.TimedOut -or $_.ExitCode -ne 0 } | ForEach-Object { [string]$_.Item } | Where-Object { $_ })
    $left = [double]0
    if ($After -and $After.Browser) {
        foreach ($b in @($After.Browser.Browsers | Where-Object { @($Context.Chosen) -contains [string]$_.Kind })) { $left += [double]$b.CacheBytes }
    }
    $names = (@($notCleared | ForEach-Object { Get-Text -Key "srch.browser.$_" }) -join ', ')
    @{
        Key       = $(if ($notCleared.Count) { 'fixes.clearBrowserCache.result.running' } else { 'fixes.clearBrowserCache.result.done' })
        Arguments = @{ left = (Format-OfficeSize -Bytes $left); browsers = $names }
        Notes     = @('fixes.clearBrowserCache.result.signIn')
        Log       = $(if ($notCleared.Count) { 'still running, cache not cleared: {0}' -f ($notCleared -join ', ') } else { 'cleared: {0}' -f (@($Context.Chosen) -join ', ') })
    }
}

# Same names and session rule as Get-BrowserProcesses in Fix.Run.ps1 (UI thread, milliseconds).
function Get-RunningBrowserKinds {
    $session = (Get-Process -Id $PID).SessionId
    foreach ($pair in @(@('edge', 'msedge'), @('chrome', 'chrome'))) {
        if (@(Get-Process -Name $pair[1] -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session }).Count) { $pair[0] }
    }
}

# ============================================================================
#  The fixes
# ============================================================================
# Not offered while Windows Search is disabled: a disabled service cannot be started again by the fix.
New-FixDefinition -Id 'rebuildSearchIndex' -CheckId 'search' -Risk medium -NeedsAdmin `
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

New-FixDefinition -Id 'clearBrowserCache' -CheckId 'search' -Risk low -NeedsAdmin `
    -ExpectedMs 10000 -TimeoutMs 180000 -NoteKey 'fixes.clearBrowserCache.note' -Steps @() `
    -OfferedFor @('brwCacheLarge', 'brwCacheOK') -AnySeverity `
    -AvailableWhen { @(Get-LastBrowserCaches).Count -gt 0 -and (Test-FixOfferedInLastScan -FixId 'clearBrowserCache' -AnySeverity) } `
    -DynamicItems { Get-BrowserCacheChoices -Browsers @(Get-LastBrowserCaches) -RunningKinds @(Get-RunningBrowserKinds) } `
    -StepsForItems {
        param($Chosen)
        foreach ($kind in @($Chosen | Where-Object { $_ -in 'edge', 'chrome' })) { @{ Item = $kind; Action = 'Clear-BrowserCache'; Arguments = @{ Kind = $kind } } }
    } `
    -Summarize { param($Context, $Results) Get-BrowserCacheSummary -Context $Context }
