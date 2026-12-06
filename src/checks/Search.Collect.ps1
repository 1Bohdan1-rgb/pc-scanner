<#
    Data collection for the "Search and browser" check. Read-only, BACKGROUND worker.
    Uses src\engine (Get-SignedInUser, Measure-BrowserCache - the same cache folders "Clear
    browser cache" may empty) and checks\Office.Collect.ps1 (Outlook's mail profiles of the same user).

      Windows Search   the WSearch service, the index (SetupCompletedSuccessfully, its size, Search errors in the
                       Application log) and whether Outlook mail is in the index at all ("Outlook search finds
                       nothing"). The index answers only for the account that asks, so the mail test runs only when
                       PC Scanner runs as the user at the screen.
      Browser          default browser of the signed-in user; cache size of each browser in $BrowserInfo
                       (Edge, Chrome, Firefox, Opera, Opera GX, Brave) and whether it runs.

    PRIVACY: what leaves this file are states, counts, sizes and browser KINDS. Never search results, file names,
    paths, URLs or browsing data - the index is asked "is there at least one e-mail?" and nothing is read from it.
#>

$SearchPolicyKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search'

# Default browser (UserChoice ProgId) -> 'edge' / 'chrome' / 'firefox' / 'brave' / 'opera' / 'operagx' / 'ie' / 'other'. Pure.
function ConvertTo-BrowserKind {
    param([string]$ProgId)
    switch -Regex ($ProgId) {
        '^$'          { return $null }
        '^MSEdge'     { return 'edge' }
        '^ChromeHTML' { return 'chrome' }
        '^Firefox'    { return 'firefox' }
        '^Brave'      { return 'brave' }
        '^Opera ?GX'  { return 'operagx' }
        '^Opera'      { return 'opera' }
        '^IE\.'       { return 'ie' }
        default       { return 'other' }
    }
}

function Get-SearchServiceFacts {
    $service = @(Get-CimInstance -ClassName Win32_Service -Filter "Name='WSearch'" -Property State, StartMode, DelayedAutoStart -ErrorAction Stop)[0]
    if (-not $service) { return $null }
    # minutes since Windows started: an automatic (delayed) service is not running yet in the first minutes
    $uptime = $null
    try { $uptime = [math]::Round(((Get-Date) - (Get-CimInstance -ClassName Win32_OperatingSystem -Property LastBootUpTime -ErrorAction Stop).LastBootUpTime).TotalMinutes, 1) } catch { }
    [pscustomobject]@{ State = [string]$service.State; StartMode = [string]$service.StartMode; Delayed = [bool]$service.DelayedAutoStart; UptimeMinutes = $uptime }
}

# SetupDone: $false while Windows resets / builds the index anew. Bytes: $null when the index folder cannot be read
# (it is readable by administrators only).
function Get-SearchIndexFacts {
    $key = Get-Item -LiteralPath $SearchKey -ErrorAction Stop
    $setup = $key.GetValue('SetupCompletedSuccessfully')
    $dataDir = [string]$key.GetValue('DataDirectory')
    if (-not $dataDir) { $dataDir = Join-Path $env:ProgramData 'Microsoft\Search\Data' }
    $folder = Join-Path $dataDir 'Applications\Windows'
    $bytes = $null
    try {
        [void][IO.Directory]::GetFiles($folder)            # access denied without Administrator rights
        $bytes = [long](Measure-FolderBytes -Roots @($folder))
    }
    catch { }
    [pscustomobject]@{
        SetupDone  = $(if ($null -eq $setup) { $null } else { [int]$setup -ne 0 })
        Bytes      = $bytes
        NoOutlook  = [string](Get-RegistryValue -Path $SearchPolicyKey -Name 'PreventIndexingOutlook') -eq '1'
    }
}

# Error / critical events of Windows Search in the Application log within -Days: a number.
function Get-SearchErrorCount {
    param([int]$Days = 7)
    try {
        @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Microsoft-Windows-Search'; Level = 1, 2; StartTime = (Get-Date).AddDays(-$Days) } -ErrorAction Stop).Count
    }
    catch {
        if ($_.FullyQualifiedErrorId -match 'NoMatchingEventsFound') { return 0 }
        throw
    }
}

# Is at least ONE e-mail in the index (Windows Search OLE DB provider, 5 s)? Nothing of it is read or kept.
function Test-MailIndexed {
    $connection = New-Object System.Data.OleDb.OleDbConnection "Provider=Search.CollatorDSO;Extended Properties='Application=Windows';"
    try {
        $connection.Open()
        $command = $connection.CreateCommand()
        $command.CommandText = "SELECT TOP 1 System.ItemType FROM SystemIndex WHERE System.Kind = 'email'"
        $command.CommandTimeout = 5
        $reader = $command.ExecuteReader()
        try { [bool]$reader.Read() } finally { $reader.Close() }
    }
    finally { $connection.Close() }
}

function Get-BrowserFacts {
    param([Parameter(Mandatory)]$User)
    $progId = [string](Get-UserRegValue -User $User -SubKey 'Software\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice' -Name 'ProgId')
    $sizes = Measure-BrowserCache -User $User
    [pscustomobject]@{
        Default  = ConvertTo-BrowserKind -ProgId $progId
        Browsers = @(foreach ($kind in $BrowserInfo.Keys) {
                if ($null -eq $sizes.$kind) { continue }           # never used by this user
                [pscustomobject]@{ Kind = $kind; CacheBytes = [long]$sizes.$kind; Running = [bool]@(Get-BrowserProcesses -Kind $kind).Count }
            })
    }
}

function Get-SearchFacts {
    param([int]$ErrorDays = 7)
    $user = Get-SignedInUser
    $facts = [pscustomobject]@{
        User    = [pscustomobject]@{ Source = $user.Source; OtherUser = -not $user.IsProcessUser }
        Service = $null; Index = $null; ErrorCount = $null; ErrorDays = $ErrorDays
        Outlook = [pscustomobject]@{ Installed = $false; Profiles = 0; Checked = $false; MailIndexed = $null }
        Browser = $null
        Errors  = @{}
    }
    $parts = [ordered]@{
        service = {
            $facts.Service = Get-SearchServiceFacts
            $facts.ErrorCount = Get-SearchErrorCount -Days $ErrorDays
        }
        index   = { $facts.Index = Get-SearchIndexFacts }
        outlook = {
            $facts.Outlook.Installed = [bool](Get-OutlookExePath)
            if ($facts.Outlook.Installed) { $facts.Outlook.Profiles = [int](Get-OutlookProfileCount -User $user) }
            # search results are trimmed to the account that asks: only meaningful as the user at the screen
            $running = $facts.Service -and $facts.Service.State -eq 'Running'
            if ($facts.Outlook.Profiles -gt 0 -and $user.IsProcessUser -and $running) {
                $facts.Outlook.MailIndexed = Test-MailIndexed
                $facts.Outlook.Checked = $true
            }
        }
        browser = { $facts.Browser = Get-BrowserFacts -User $user }
    }
    foreach ($name in $parts.Keys) {
        try { & $parts[$name] } catch { $facts.Errors[$name] = Hide-UserText $_.Exception.Message }
    }
    $facts
}
