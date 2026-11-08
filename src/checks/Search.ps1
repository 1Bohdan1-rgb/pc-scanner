<#
    REAL check: Search and browser. Read-only. Facts: Get-SearchFacts (Search.Collect.ps1), per-user parts read for
    the user signed in at the screen.
      srch-1-service  Windows Search (WSearch): disabled or not running = Warning (Outlook and Start search find
                      little or nothing); the index is being built anew = Info; Search errors in the last 7 days = Info;
                      running = OK; no such service (some Windows Server editions) = Info
      srch-2-outlook  only with classic Outlook and a mail profile, while the service runs: no e-mail at all in the
                      index = Warning ("Outlook search finds nothing"); Outlook kept out by a policy = Info; not checked
                      when PC Scanner runs as another account = Info; mail in the index = OK
      srch-3-index    index size (Administrator rights needed): larger than search.indexWarningGB = Warning
      brw-1-default   default browser of the user = Info
      brw-2-edge / brw-3-chrome  cache size (only for a browser this user has used): larger than
                      browser.cacheWarningGB = Warning, otherwise OK
    "Rebuild Windows Search index" and "Clear browser cache" need your decision; neither is in "Fix all safe issues".
    PRIVACY: states, counts, sizes and browser names only - no search results, file names, paths or URLs.
#>

$script:SearchLimits = @{
    IndexGB = Get-Threshold 'search.indexWarningGB'
    CacheGB = Get-Threshold 'browser.cacheWarningGB'
}

$script:SearchCommands = @{
    Service = "Get-Service WSearch | Select-Object Status, StartType; Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Microsoft-Windows-Search'; Level = 1, 2; StartTime = (Get-Date).AddDays(-7) } | Measure-Object"
    Outlook = "`$c = New-Object System.Data.OleDb.OleDbConnection ""Provider=Search.CollatorDSO;Extended Properties='Application=Windows';""; `$c.Open(); `$q = `$c.CreateCommand(); `$q.CommandText = ""SELECT TOP 1 System.ItemType FROM SystemIndex WHERE System.Kind = 'email'""; `$q.ExecuteReader().Read(); `$c.Close()"
    Index   = "(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows Search').SetupCompletedSuccessfully; Get-ChildItem ""`$env:ProgramData\Microsoft\Search\Data\Applications\Windows"" -Recurse -File | Measure-Object Length -Sum"
    Default = "(Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice').ProgId"
    Cache   = 'Get-ChildItem "$env:LOCALAPPDATA\Microsoft\Edge\User Data\*\Cache", "$env:LOCALAPPDATA\Microsoft\Edge\User Data\*\Code Cache", "$env:LOCALAPPDATA\Microsoft\Edge\User Data\*\GPUCache" -Recurse -File | Measure-Object Length -Sum'
}

function ConvertTo-SearchResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:SearchCommands
    $who = Get-UserSourceArg -User $Facts.User
    $new = { param($Id, $Severity, $Key, $Command, $TextArgs = @{}) New-ScanResult -Id $Id -CheckId 'search' -Severity $Severity -TextKey $Key -Command $Command -TextArgs $TextArgs }
    $failed = { param($Part, $Id, $Command) New-CheckFailedResult -CheckId 'search' -Id "$Id-error" -PartKey "srch.part.$Part" -Message $Facts.Errors[$Part] -Command $Command }

    # 1. the Windows Search service
    $service = $Facts.Service
    $running = $service -and $service.State -eq 'Running'
    $disabled = $service -and $service.StartMode -eq 'Disabled'
    if ($Facts.Errors['service']) { & $failed 'service' 'srch-1' $cmd.Service }
    elseif (-not $service) { & $new 'srch-1-service' 'Info' 'srchServiceMissing' $cmd.Service }
    else {
        $serviceArgs = @{
            state    = "@srch.state.$(if ($running) { 'running' } else { 'stopped' })"
            start    = "@srch.start.$(if ($disabled) { 'disabled' } elseif ($service.StartMode -eq 'Auto') { $(if ($service.Delayed) { 'delayed' } else { 'auto' }) } else { 'manual' })"
            errors   = [double]$Facts.ErrorCount
            days     = [double]$Facts.ErrorDays
            disabled = $disabled
        }
        $rebuilding = $Facts.Index -and $Facts.Index.SetupDone -eq $false
        if ($disabled) { & $new 'srch-1-service' 'Warning' 'srchServiceDisabled' $cmd.Service $serviceArgs }
        elseif (-not $running) { & $new 'srch-1-service' 'Warning' 'srchServiceStopped' $cmd.Service $serviceArgs }
        elseif ($rebuilding) { & $new 'srch-1-service' 'Info' 'srchRebuilding' $cmd.Service $serviceArgs }
        elseif ([int]$Facts.ErrorCount -gt 0) { & $new 'srch-1-service' 'Info' 'srchServiceErrors' $cmd.Service $serviceArgs }
        else { & $new 'srch-1-service' 'OK' 'srchServiceOK' $cmd.Service $serviceArgs }
    }

    # 2. Outlook mail in the index (classic Outlook with a mail profile, while the service runs)
    $outlook = $Facts.Outlook
    if ($Facts.Errors['outlook']) { & $failed 'outlook' 'srch-2' $cmd.Outlook }
    elseif ($outlook -and $outlook.Installed -and [int]$outlook.Profiles -gt 0 -and $running) {
        $outlookArgs = @{ who = $who; disabled = $disabled }
        if ($Facts.Index -and $Facts.Index.NoOutlook) { & $new 'srch-2-outlook' 'Info' 'srchOutlookPolicy' $cmd.Outlook $outlookArgs }
        elseif (-not $outlook.Checked) { & $new 'srch-2-outlook' 'Info' 'srchOutlookNotChecked' $cmd.Outlook $outlookArgs }
        elseif (-not $outlook.MailIndexed) { & $new 'srch-2-outlook' 'Warning' 'srchOutlookMissing' $cmd.Outlook $outlookArgs }
        else { & $new 'srch-2-outlook' 'OK' 'srchOutlookOK' $cmd.Outlook $outlookArgs }
    }

    # 3. the index database
    if ($Facts.Errors['index']) { & $failed 'index' 'srch-3' $cmd.Index }
    elseif ($service) {
        $bytes = $Facts.Index.Bytes
        $indexArgs = @{ limit = [double]$script:SearchLimits.IndexGB; disabled = $disabled }
        if ($null -eq $bytes) { & $new 'srch-3-index' 'Info' 'srchIndexUnknown' $cmd.Index $indexArgs }
        else {
            $indexArgs.size = [scriptblock]::Create("Format-OfficeSize -Bytes $([long]$bytes)")
            if ([double]$bytes -gt [double]$script:SearchLimits.IndexGB * 1GB) { & $new 'srch-3-index' 'Warning' 'srchIndexLarge' $cmd.Index $indexArgs }
            else { & $new 'srch-3-index' 'OK' 'srchIndexOK' $cmd.Index $indexArgs }
        }
    }

    # 4. browser: default browser, Edge / Chrome cache
    if ($Facts.Errors['browser']) { & $failed 'browser' 'brw-1' $cmd.Default; return }
    $browser = $Facts.Browser
    if ($browser.Default) { & $new 'brw-1-default' 'Info' 'brwDefault' $cmd.Default @{ browser = "@srch.browser.$($browser.Default)"; who = $who } }
    else { & $new 'brw-1-default' 'Info' 'brwDefaultNone' $cmd.Default @{ who = $who } }
    $number = @{ edge = 2; chrome = 3 }
    foreach ($b in @($browser.Browsers)) {
        $cacheArgs = @{
            browser = "@srch.browser.$($b.Kind)"
            kind    = [string]$b.Kind
            size    = [scriptblock]::Create("Format-OfficeSize -Bytes $([long]$b.CacheBytes)")
            limit   = [double]$script:SearchLimits.CacheGB
            running = $(if ($b.Running) { '@srch.runningYes' } else { '@srch.runningNo' })
            who     = $who
        }
        $id = 'brw-{0}-{1}' -f $number[[string]$b.Kind], $b.Kind
        if ([double]$b.CacheBytes -gt [double]$script:SearchLimits.CacheGB * 1GB) { & $new $id 'Warning' 'brwCacheLarge' $cmd.Cache $cacheArgs }
        else { & $new $id 'OK' 'brwCacheOK' $cmd.Cache $cacheArgs }
    }
}

# Browsers whose cache the last scan measured (for "Clear browser cache"): @{ Kind; CacheBytes; Running }.
function Get-LastBrowserCaches {
    $facts = if ($script:CheckFacts) { $script:CheckFacts['search'] } else { $null }
    if (-not $facts -or -not $facts.Browser) { return @() }
    @($facts.Browser.Browsers)
}
