<#
    REAL check: Search and browser. Read-only. Facts: Get-SearchFacts (Search.Collect.ps1), per-user parts read for
    the user signed in at the screen.
      srch-1-service  Windows Search (WSearch): disabled or not running = Warning (Outlook and Start search find
                      little or nothing); still starting (Start Pending, or set to start automatically and Windows
                      started less than search.startGraceMinutes ago) = Info; the index is being built anew = Info; Search errors in the last 7 days = Info;
                      running = OK; no such service (some Windows Server editions) = Info
      srch-2-outlook  only with classic Outlook and a mail profile, while the service runs: no e-mail at all in the
                      index = Warning ("Outlook search finds nothing"); Outlook kept out by a policy = Info; not checked
                      when PC Scanner runs as another account = Info; mail in the index = OK
      srch-3-index    index size (Administrator rights needed): larger than search.indexWarningGB = Warning
      brw-1-default   default browser of the user = Info
      brw-2-cache     ONE card for the cache of every browser this user has used (Edge, Chrome, Firefox, Opera,
                      Opera GX, Brave), each with its size: one or more larger than browser.cacheWarningGB = Warning
                      (naming those), otherwise OK
    "Rebuild Windows Search index" and "Clear browser cache" need your decision; neither is in "Fix all safe issues".
    PRIVACY: states, counts, sizes and browser names only - no search results, file names, paths or URLs.
#>

$script:SearchLimits = @{
    IndexGB = Get-Threshold 'search.indexWarningGB'
    StartGraceMinutes = Get-Threshold 'search.startGraceMinutes'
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
        # right after Windows started an automatic (often delayed) service is not running yet: not a fault
        $uptime = if ($service.PSObject.Properties['UptimeMinutes'] -and $null -ne $service.UptimeMinutes) { [double]$service.UptimeMinutes } else { $null }
        # "Start Pending" counts as starting only right after Windows started (or when that time is not known): hours or
        # days after the start it is a service that hangs
        $justStarted = $null -ne $uptime -and $uptime -le $script:SearchLimits.StartGraceMinutes
        $starting = ($service.State -eq 'Start Pending' -and ($null -eq $uptime -or $justStarted)) -or ($service.StartMode -eq 'Auto' -and $justStarted)
        $serviceArgs.minutes = $(if ($null -ne $uptime) { [double][math]::Round($uptime) } else { '@srch.minutesUnknown' })
        if ($disabled) { & $new 'srch-1-service' 'Warning' 'srchServiceDisabled' $cmd.Service $serviceArgs }
        elseif (-not $running -and $starting) { & $new 'srch-1-service' 'Info' 'srchServiceStarting' $cmd.Service $serviceArgs }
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
        if ($null -eq $bytes) { & $new 'srch-3-index' 'Info' (Get-RightsTextKey 'srchIndexUnknown') $cmd.Index $indexArgs }
        else {
            $indexArgs.size = [scriptblock]::Create("Format-OfficeSize -Bytes $([long]$bytes)")
            if ([double]$bytes -gt [double]$script:SearchLimits.IndexGB * 1GB) { & $new 'srch-3-index' 'Warning' 'srchIndexLarge' $cmd.Index $indexArgs }
            else { & $new 'srch-3-index' 'OK' 'srchIndexOK' $cmd.Index $indexArgs }
        }
    }

    # 4. browser: default browser, the cache of each browser this user has used
    if ($Facts.Errors['browser']) { & $failed 'browser' 'brw-1' $cmd.Default; return }
    $browser = $Facts.Browser
    if ($browser.Default) { & $new 'brw-1-default' 'Info' 'brwDefault' $cmd.Default @{ browser = "@srch.browser.$($browser.Default)"; who = $who } }
    else { & $new 'brw-1-default' 'Info' 'brwDefaultNone' $cmd.Default @{ who = $who } }
    # one card for all browsers (not six): the large ones named, every browser with its size in the details
    $order = @('edge', 'chrome', 'firefox', 'opera', 'operagx', 'brave')
    $browsers = @($browser.Browsers | Where-Object { $_ -and [string]$_.Kind -match '^[a-z]+$' } | Sort-Object { [array]::IndexOf($order, [string]$_.Kind) })
    if ($browsers.Count) {
        $large = @($browsers | Where-Object { [double]$_.CacheBytes -gt [double]$script:SearchLimits.CacheGB * 1GB })
        $named = if ($large.Count) { $large } else { $browsers }
        $sizeOf = { param($List) [long](@($List | ForEach-Object { [long]$_.CacheBytes }) | Measure-Object -Sum).Sum }
        $each = @($browsers | ForEach-Object { "((Get-Text -Key 'srch.browser.$($_.Kind)') + ' ' + (Format-OfficeSize -Bytes $([long]$_.CacheBytes)))" })
        $cacheArgs = @{
            browser = New-JoinedTextArg -Keys @($named | ForEach-Object { "srch.browser.$($_.Kind)" })
            kinds   = (@($named | ForEach-Object { [string]$_.Kind }) -join ',')
            size    = [scriptblock]::Create("Format-OfficeSize -Bytes $(& $sizeOf $named)")
            all     = [scriptblock]::Create("@($($each -join ', ')) -join ', '")
            limit   = [double]$script:SearchLimits.CacheGB
            running = $(if (@($named | Where-Object { $_.Running }).Count) { '@srch.runningYes' } else { '@srch.runningNo' })
            who     = $who
        }
        if ($large.Count) { & $new 'brw-2-cache' 'Warning' 'brwCacheLarge' $cmd.Cache $cacheArgs }
        else { & $new 'brw-2-cache' 'OK' 'brwCacheOK' $cmd.Cache $cacheArgs }
    }
}

# Browsers whose cache the last scan measured (for "Clear browser cache"): @{ Kind; CacheBytes; Running }.
function Get-LastBrowserCaches {
    $facts = if ($script:CheckFacts) { $script:CheckFacts['search'] } else { $null }
    if (-not $facts -or -not $facts.Browser) { return @() }
    @($facts.Browser.Browsers)
}
