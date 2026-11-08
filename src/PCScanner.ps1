<#
.SYNOPSIS
    PC Scanner - portable Windows diagnostic & repair tool (WPF UI).

.DESCRIPTION
    Every check is REAL and read-only (src\checks): scanning changes nothing. Changes happen only
    through allowlisted fixes after confirmation (src\fixes). Files are written only inside the
    tool's own folder: logs\, reports\ and settings.json.

    Data flow:
        Get-SystemInfo          -> header values (read in the background)
        $script:CheckRegistry   -> one entry per category: <Category>.Collect.ps1 (background) + <Category>.ps1 (rules)
        New-ScanResult          -> the result shape every check returns
        New-ResultCard          -> turns one result into a UI card

    Languages: every user-facing text lives in src\lang\<code>.json. Results carry a TextKey
    (texts under "result.<TextKey>") instead of text, so switching language re-renders everything.

.PARAMETER HideConsole
    Hide the PowerShell console window. Start.bat passes this.

.PARAMETER ViewOnly
    "View only": the scan runs as usual, but no fix that changes the PC (or restarts it) can be started.
    Opening Windows' own settings pages and creating reports still work. "Запустити PC Scanner.bat"
    passes this when the Administrator (UAC) prompt is declined.

.PARAMETER Demo
    Hidden screenshot mode: sample data from src\mock\demo-data.json instead of this PC
    (header and results, cards marked DEMO). Fix tools are hidden. Start.bat /demo.
#>
[CmdletBinding()]
param(
    [switch]$HideConsole,
    [switch]$Demo,
    [switch]$ViewOnly
)
$script:DemoMode = [bool]$Demo
$script:ViewOnlyMode = [bool]$ViewOnly

# The ONE place the version is written: window title, the header next to "PC Scanner" and "About" read it here.
$script:AppVersion = '1.0.0'
# Where new versions are published: GitHub Releases of this repository (src\update\Update.ps1). Empty = no update check.
$script:UpdateRepo = '1Bohdan1-rgb/pc-scanner'

# Modules only from Windows' own folders: a module planted in the user's Documents\WindowsPowerShell\Modules
# could otherwise replace an allowlisted cmdlet (Update-MpSignature, Stop-Service, ...) and run elevated.
$env:PSModulePath = @((Join-Path $PSHOME 'Modules'), (Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules')) -join ';'

$ErrorActionPreference = 'Stop'

# WPF needs a single-threaded apartment; relaunch with -STA if started without it.
# Not when dot-sourced (tests): that would start the app instead of only loading the functions.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA' -and $MyInvocation.InvocationName -ne '.') {
    $relaunchArgs = '-NoProfile -ExecutionPolicy Bypass -STA -File "{0}"' -f $PSCommandPath
    if ($HideConsole) { $relaunchArgs += ' -HideConsole' }
    if ($Demo) { $relaunchArgs += ' -Demo' }
    if ($ViewOnly) { $relaunchArgs += ' -ViewOnly' }
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $relaunchArgs     # full path, never a planted copy
    return
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms

# ============================================================================
#  Settings
# ============================================================================
$script:AppRoot = Split-Path -Parent $PSScriptRoot
$script:Paths = @{
    MainXaml = Join-Path $PSScriptRoot 'ui\MainWindow.xaml'
    SpaceXaml = Join-Path $PSScriptRoot 'ui\SpaceDialog.xaml'
    DiskUsageXaml = Join-Path $PSScriptRoot 'ui\DiskUsageDialog.xaml'
    AboutXaml = Join-Path $PSScriptRoot 'ui\AboutDialog.xaml'
    DetailsXaml = Join-Path $PSScriptRoot 'ui\DetailsDialog.xaml'
    DetailsCollect = Join-Path $PSScriptRoot 'details\CardDetails.Collect.ps1'
    SpaceCollect = Join-Path $PSScriptRoot 'space\SpaceUsage.Collect.ps1'
    CardXaml = Join-Path $PSScriptRoot 'ui\ResultCard.xaml'
    DemoData = Join-Path $PSScriptRoot 'mock\demo-data.json'      # only for the hidden -Demo mode
    LangDir  = Join-Path $PSScriptRoot 'lang'
    Settings = Join-Path $script:AppRoot 'settings.json'
    AppIcon = Join-Path $script:AppRoot 'assets\pcscanner.ico'      # the window, the dialogs and the desktop shortcut
    Thresholds = Join-Path $PSScriptRoot 'config\thresholds.json'
    StartupChanges = Join-Path $script:AppRoot 'startup-changes.json'     # startup items PC Scanner switched off (per PC)
    Logs     = Join-Path $script:AppRoot 'logs'
    Reports  = Join-Path $script:AppRoot 'reports'
}
$script:XamlNs             = 'http://schemas.microsoft.com/winfx/2006/xaml'
$script:Languages          = @{ en = 'LangEn'; uk = 'LangUk' }   # language code -> toggle button
$script:DefaultLanguage    = 'en'
# Counters / filters use the first three. 'Info' = for information, not a problem (blue; counted and
# filtered together with OK). 'Unknown' = could not check (grey).
$script:Severities         = @('Critical', 'Warning', 'OK')
$script:SeverityRank       = @{ Critical = 0; Warning = 1; Info = 2; OK = 3; Unknown = 4 }
$script:WheelLinePixels    = 32      # 3 lines (Windows' default) = 96 px per wheel notch, about one card
$script:SingleColumnBelow  = 900     # window width: below this the scan panel sits on top of the results
$script:CompactHeaderBelow = 1150    # window width: below this the overview tiles take more rows
$script:SeverityGlyph      = @{ Critical = [string][char]0xEA39; Warning = [string][char]0xE7BA; Info = [string][char]0xE946; OK = [string][char]0xE73E; Unknown = [string][char]0xE9CE }
$script:Profiles           = @{ home = 'ProfileHome'; work = 'ProfileWork' }   # PC profile -> toggle button
$script:Profile            = 'work'

# Info cards are counted and filtered together with OK (they are not problems).
function Get-CounterSeverity {
    param([string]$Severity)
    if ($Severity -eq 'Info') { return 'OK' }
    return $Severity
}

# PC health score 0-100: one number a non-technical user can read at a glance.
# Pure: takes the counters (or the scan results and counts them) and returns the number - nothing on screen.
# OK / Info / Unknown (check could not run) cost nothing.
function Get-HealthScore {
    [CmdletBinding(DefaultParameterSetName = 'Counts')]
    param(
        [Parameter(ParameterSetName = 'Counts')][int]$Critical = 0,
        [Parameter(ParameterSetName = 'Counts')][int]$Warning = 0,
        [Parameter(ParameterSetName = 'Results', Mandatory)][AllowEmptyCollection()][AllowNull()][object[]]$Results
    )
    $startScore      = 100
    $criticalPenalty = 15      # per "Critical" finding
    $warningPenalty  = 4       # per "Warning" finding
    $minScore        = 0

    if ($PSCmdlet.ParameterSetName -eq 'Results') {
        $Critical = @($Results | Where-Object { $_ -and $_.Severity -eq 'Critical' }).Count
        $Warning = @($Results | Where-Object { $_ -and $_.Severity -eq 'Warning' }).Count
    }
    [int][math]::Max($minScore, $startScore - $Critical * $criticalPenalty - $Warning * $warningPenalty)
}

# Score -> colour band: Level (Good / Fair / Poor), emoji, brush and the verdict's text key.
function Get-HealthGrade {
    param([Parameter(Mandatory)][int]$Score)
    $goodFrom = 80      # 80-100 green
    $fairFrom = 50      # 50-79 yellow, below that red

    if ($Score -ge $goodFrom) { $level = 'Good'; $emoji = 0x1F7E2; $brush = 'OKBrush' }
    elseif ($Score -ge $fairFrom) { $level = 'Fair'; $emoji = 0x1F7E1; $brush = 'WarningBrush' }
    else { $level = 'Poor'; $emoji = 0x1F534; $brush = 'CriticalBrush' }
    [pscustomobject]@{
        Level   = $level
        Emoji   = [char]::ConvertFromUtf32($emoji)
        Brush   = $brush
        TextKey = "health.$($level.ToLower())"
    }
}
$script:SmallScreenHeight  = 900    # screens shorter than this (in DIPs) start maximized
$script:MockScanDurationMs = 5000
$script:ScanTickMs         = 50

# ============================================================================
#  Logging and errors
# ============================================================================
# Account SIDs (local / domain S-1-5-21-..., Entra ID S-1-12-1-...) never reach a log, a card, the report or
# "Copy for ticket": Hide-SidText replaces them (Fix.Run.ps1 does the same in the background: Hide-UserSid).
$script:SidPattern = 'S-1-(?:5-21|12-1)(?:-\d+){2,}'

function Hide-SidText {
    param([string]$Text)
    if (-not $Text) { return $Text }
    [regex]::Replace($Text, $script:SidPattern, '<user>')
}

function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO'
    )
    try {
        if (-not (Test-Path -LiteralPath $script:Paths.Logs)) {
            New-Item -ItemType Directory -Path $script:Paths.Logs -Force | Out-Null
        }
        $file = Join-Path $script:Paths.Logs ([string]::Format([Globalization.CultureInfo]::InvariantCulture, 'pcscanner-{0:yyyy-MM-dd}.log', (Get-Date)))
        $line = [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}', (Get-Date), $Level, (Hide-SidText $Message))
        Add-Content -LiteralPath $file -Value $line -Encoding UTF8
    }
    catch {
        # Logging must never break the UI (e.g. write-protected USB stick).
    }
}

function Format-ErrorText {
    param([Parameter(Mandatory)]$ErrorRecord)
    $ex = $ErrorRecord.Exception
    $text = $ex.Message
    $inner = $ex.GetBaseException()
    if ($inner -and $inner -ne $ex -and $inner.Message -ne $text) { $text += "`n" + $inner.Message }
    return $text
}

function Show-AppError {
    param([Parameter(Mandatory)]$ErrorRecord)
    $text = Format-ErrorText -ErrorRecord $ErrorRecord
    Write-Log -Level ERROR -Message ("{0}`n{1}" -f $text, $ErrorRecord.ScriptStackTrace)
    $title = Get-Text -Key 'error.title'
    $owner = if ($script:UI) { $script:UI.Root } else { $null }
    if ($owner) {
        [void][Windows.MessageBox]::Show($owner, $text, $title, 'OK', 'Error')
    }
    else {
        [void][Windows.MessageBox]::Show($text, $title, 'OK', 'Error')
    }
}

# Runs a UI event body; any error is logged and shown instead of killing the app.
function Invoke-UiAction {
    param([Parameter(Mandatory)][scriptblock]$Action)
    try { & $Action }
    catch { Show-AppError -ErrorRecord $_ }
}

# ============================================================================
#  Thresholds (src\config\thresholds.json, with built-in defaults)
# ============================================================================
# Built-in defaults: used when the file is missing / broken or a value is invalid. Same names as the file.
$script:ThresholdDefaults = [ordered]@{
    'disk.criticalFreeGB' = 10; 'disk.warningFreeGB' = 25; 'disk.warningFreePercent' = 10
    'disk.wearWarningPercent' = 80; 'disk.temperatureWarningC' = 70; 'disk.minDataDriveGB' = 8
    'battery.warningHealthPercent' = 70; 'battery.criticalHealthPercent' = 50
    'defender.signatureWarningDays' = 7; 'defender.signatureCriticalDays' = 14
    'defender.quickScanWarningDays' = 30; 'defender.threatHistoryDays' = 30
    'updates.warningDays' = 40; 'updates.criticalDays' = 70
    'network.latencyWarningMs' = 150; 'network.packetLossWarningPercent' = 15; 'network.pingsPerTarget' = 4
    'network.wifiSignalWarningPercent' = 40
    'network.pingTimeoutMs' = 1000; 'network.dnsTimeoutMs' = 4000; 'network.checkTimeoutMs' = 10000
    'time.offsetWarningSec' = 60; 'time.offsetCriticalSec' = 300
    'stability.periodDays' = 30; 'stability.bsodRecentDays' = 7; 'stability.bsodCriticalCount' = 2
    'stability.shutdownWarningCount' = 3
    'drivers.maxDeviceCards' = 10
    'repair.minFreeGB' = 10
    'printers.stuckJobMinutes' = 60
    'updates.downloadCacheOfferGB' = 1
    'performance.uptimeWarningDays' = 7; 'performance.ramWarningPercent' = 85; 'performance.ramCriticalPercent' = 95
    'performance.cpuWarningPercent' = 85; 'performance.cpuSampleSeconds' = 5; 'performance.startupWarningCount' = 25
    'performance.smallRamGB' = 8; 'performance.minPagefileMB' = 2048
    'audio.silentVolumePercent' = 1
    'office.dataFileWarningGB' = 40; 'office.teamsCacheWarningGB' = 2
    'security.screenLockMaxMinutes' = 15
    'support.warnDaysBefore' = 90
    'account.tempProfileEventDays' = 30; 'account.passwordWarningDays' = 14; 'account.passwordCriticalDays' = 3
    'account.oldProfileDays' = 90; 'account.oldProfilesWarningGB' = 20
    'access.connectTimeoutMs' = 1500
    'hardware.recentDays' = 7; 'hardware.diskErrorCriticalCount' = 10; 'hardware.throttleEventSeconds' = 600
    'hardware.throttleLoadPercent' = 50; 'hardware.throttleBelowBasePercent' = 80; 'hardware.clockSampleSeconds' = 3
    'hardware.biosWarningYears' = 3
    'onedrive.longPathChars' = 400; 'onedrive.conflictWarningCount' = 10; 'onedrive.scanBudgetMs' = 5000
    'search.indexWarningGB' = 20; 'search.errorDays' = 7; 'browser.cacheWarningGB' = 2
    'updates.workPatchDays' = 14; 'updates.failedDays' = 30
    'stability.crashDays' = 7; 'stability.crashWarningCount' = 5
    'hygiene.eventDays' = 7; 'hygiene.certWarningDays' = 30; 'hygiene.certExpiredIgnoreDays' = 90
}

# Built-in copy of thresholds.json "supportDates" (end of security updates): used when the file is missing or
# broken, or for one date in it that is not a valid yyyy-MM-dd. Entries only in the file are used as well.
#   windows: build = name, Home / Pro, Enterprise / Education, LTSC ($null = no such edition for that build)
$script:SupportDateDefaults = @{
    windows = @{
        10240 = @('Windows 10 1507 (2015 LTSB)', '2017-05-09', '2017-05-09', '2025-10-14')
        14393 = @('Windows 10 1607 (2016 LTSB)', '2018-04-10', '2019-04-09', '2026-10-13')
        17763 = @('Windows 10 1809 (LTSC 2019)', '2020-11-10', '2021-05-11', '2029-01-09')
        18362 = @('Windows 10 1903', '2020-12-08', '2020-12-08', $null)
        18363 = @('Windows 10 1909', '2021-05-11', '2022-05-10', $null)
        19041 = @('Windows 10 2004', '2021-12-14', '2021-12-14', $null)
        19042 = @('Windows 10 20H2', '2022-05-10', '2023-05-09', $null)
        19043 = @('Windows 10 21H1', '2022-12-13', '2022-12-13', $null)
        19044 = @('Windows 10 21H2 (LTSC 2021)', '2023-06-13', '2024-06-11', '2027-01-12')
        19045 = @('Windows 10 22H2', '2025-10-14', '2025-10-14', $null)
        22000 = @('Windows 11 21H2', '2023-10-10', '2024-10-08', $null)
        22621 = @('Windows 11 22H2', '2024-10-08', '2025-10-14', $null)
        22631 = @('Windows 11 23H2', '2025-11-11', '2026-11-10', $null)
        26100 = @('Windows 11 24H2 (LTSC 2024)', '2026-10-13', '2027-10-12', '2029-10-09')
        26200 = @('Windows 11 25H2', '2027-10-12', '2028-10-10', $null)
        26300 = @('Windows 11 26H2', '2028-10-10', '2029-10-09', $null)
        28000 = @('Windows 11 26H1', '2028-03-14', '2029-03-13', $null)
    }
    office  = @{
        '2010' = @('Office 2010', '2020-10-13'); '2013' = @('Office 2013', '2023-04-11'); '2016' = @('Office 2016', '2025-10-14')
        '2019' = @('Office 2019', '2025-10-14'); '2021' = @('Office 2021 / LTSC 2021', '2026-10-13'); '2024' = @('Office 2024 / LTSC 2024', '2029-10-09')
    }
}

# 'yyyy-MM-dd' -> [datetime], or $null when empty / not a valid date.
function ConvertTo-SupportDate {
    param($Text)
    $date = [datetime]::MinValue
    if ($Text -and [datetime]::TryParseExact([string]$Text, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$date)) { return $date }
    $null
}

# $script:SupportDates = @{ Windows = @{ <build> = @{ Name; homePro; enterprise; ltsc } }; Office = @{ <version> = @{ Name; End } } }
function Import-SupportDates {
    param($Json)
    $dates = @{ Windows = @{}; Office = @{} }
    foreach ($build in $script:SupportDateDefaults.windows.Keys) {
        $d = $script:SupportDateDefaults.windows[$build]
        $dates.Windows[[int]$build] = @{ Name = $d[0]; homePro = ConvertTo-SupportDate $d[1]; enterprise = ConvertTo-SupportDate $d[2]; ltsc = ConvertTo-SupportDate $d[3] }
    }
    foreach ($version in $script:SupportDateDefaults.office.Keys) {
        $d = $script:SupportDateDefaults.office[$version]
        $dates.Office[$version] = @{ Name = $d[0]; End = ConvertTo-SupportDate $d[1] }
    }
    $section = if ($Json) { $Json.supportDates } else { $null }
    if ($Json -and -not $section) { Write-Log -Level WARN -Message "thresholds.json: 'supportDates' is missing - using the built-in support dates" }
    if ($section) {
        foreach ($entry in @($section.windows.PSObject.Properties)) {
            $build = 0
            if (-not [int]::TryParse($entry.Name, [ref]$build)) { Write-Log -Level WARN -Message "thresholds.json: supportDates.windows '$($entry.Name)' is not a build number - ignored"; continue }
            $known = $dates.Windows[$build]
            $target = @{ Name = $(if ($entry.Value.name) { [string]$entry.Value.name } elseif ($known) { $known.Name } else { "Windows build $build" }) }
            foreach ($family in 'homePro', 'enterprise', 'ltsc') {
                $raw = $entry.Value.$family
                $date = ConvertTo-SupportDate $raw
                if ($null -eq $raw) { $target[$family] = $null }
                elseif ($date) { $target[$family] = $date }
                else {
                    $target[$family] = $(if ($known) { $known[$family] } else { $null })
                    Write-Log -Level WARN -Message "thresholds.json: supportDates.windows.$build.$family '$raw' is not a yyyy-MM-dd date - using the built-in date"
                }
            }
            $dates.Windows[$build] = $target
        }
        foreach ($entry in @($section.office.PSObject.Properties)) {
            $known = $dates.Office[$entry.Name]
            $date = ConvertTo-SupportDate $entry.Value.end
            if (-not $date) {
                Write-Log -Level WARN -Message "thresholds.json: supportDates.office.$($entry.Name).end '$($entry.Value.end)' is not a yyyy-MM-dd date - using the built-in date"
                if (-not $known) { continue }
                $date = $known.End
            }
            $dates.Office[$entry.Name] = @{ Name = $(if ($entry.Value.name) { [string]$entry.Value.name } elseif ($known) { $known.Name } else { "Office $($entry.Name)" }); End = $date }
        }
    }
    $script:SupportDates = $dates
}

function Import-Thresholds {
    $values = @{}
    foreach ($key in $script:ThresholdDefaults.Keys) { $values[$key] = $script:ThresholdDefaults[$key] }
    $json = $null
    try {
        $json = Get-Content -LiteralPath $script:Paths.Thresholds -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
    }
    catch {
        Write-Log -Level WARN -Message "thresholds.json missing or broken - using built-in defaults: $($_.Exception.Message)"
    }
    if ($json) {
        foreach ($key in $script:ThresholdDefaults.Keys) {
            $section, $name = $key -split '\.', 2
            $node = $json.$section.$name
            $raw = if ($node -is [Management.Automation.PSCustomObject]) { $node.value } else { $node }
            $number = 0.0
            if ($null -ne $raw -and [double]::TryParse([string]$raw, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$number) -and $number -ge 0) {
                $values[$key] = $number
            }
            else {
                Write-Log -Level WARN -Message "thresholds.json: '$key' is missing or not a number >= 0 - using the default $($script:ThresholdDefaults[$key])"
            }
        }
    }
    $script:Thresholds = $values
    Import-SupportDates -Json $json
}

function Get-Threshold {
    param([Parameter(Mandatory)][string]$Name)
    if (-not $script:Thresholds) { Import-Thresholds }
    return $script:Thresholds[$Name]
}

# ============================================================================
#  Localization
# ============================================================================
# Flattens nested JSON objects into "section.key" entries; arrays (e.g. steps) stay arrays.
function ConvertTo-FlatTable {
    param($Node, [string]$Prefix, [hashtable]$Table)
    foreach ($property in $Node.PSObject.Properties) {
        $key = if ($Prefix) { "$Prefix.$($property.Name)" } else { $property.Name }
        if ($property.Value -is [Management.Automation.PSCustomObject]) {
            ConvertTo-FlatTable -Node $property.Value -Prefix $key -Table $Table
        }
        else {
            $Table[$key] = $property.Value
        }
    }
}

# src\lang\<code>.json, then the same file in every folder a module added to $script:ExtraLangDirs (the remote
# module: src\remote\lang). A module's text with the same key replaces the app's.
$script:ExtraLangDirs = @()
function Import-LanguageFile {
    param([Parameter(Mandatory)][string]$Code)
    $table = @{}
    foreach ($dir in @($script:Paths.LangDir) + @($script:ExtraLangDirs)) {
        $path = Join-Path $dir "$Code.json"
        if ($dir -ne $script:Paths.LangDir -and -not (Test-Path -LiteralPath $path)) { continue }
        $json = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        ConvertTo-FlatTable -Node $json -Prefix '' -Table $table
    }
    return $table
}

# English is loaded as the base and the chosen language on top, so a missing translation shows English.
function Set-Language {
    param([Parameter(Mandatory)][string]$Code)
    if (-not $script:Languages.ContainsKey($Code)) { $Code = $script:DefaultLanguage }

    $strings = Import-LanguageFile -Code $script:DefaultLanguage
    if ($Code -ne $script:DefaultLanguage) {
        $overlay = Import-LanguageFile -Code $Code
        foreach ($key in $overlay.Keys) { $strings[$key] = $overlay[$key] }
    }
    $script:Strings = $strings
    $script:Glossary = $null
    $script:Language = $Code
    $script:Culture = [Globalization.CultureInfo]::GetCultureInfo([string]$strings['_meta.culture'])
}

# Replaces {name} placeholders. Doubles are formatted for the current language (4.1 / 4,1);
# a string starting with '@' is a text key, so it follows language switches too.
# {cfg.<section>.<name>} is a threshold from thresholds.json, so card texts always match the config.
# {tool:<fixId>} names a PC Scanner tool: '"Sync time now" below' on screen, '... in PC Scanner' in the HTML report.
function Format-Text {
    param([string]$Text, [hashtable]$Arguments)
    if (-not $Text -or $Text.IndexOf('{') -lt 0) { return $Text }
    if (-not $Arguments) { $Arguments = @{} }
    [regex]::Replace($Text, '\{([\w.:]+)\}', {
            param($match)
            $name = $match.Groups[1].Value
            if ($name.StartsWith('tool:')) {
                $key = if ($script:ReportMode) { 'report.toolRef' } else { 'card.toolBelow' }
                return Get-Text -Key $key -Arguments @{ title = "@fixes.$($name.Substring(5)).title" }
            }
            if ($name.StartsWith('cfg.')) { return ([double](Get-Threshold -Name $name.Substring(4))).ToString('#,0.#', $script:Culture) }
            if (-not $Arguments.ContainsKey($name)) { return $match.Value }
            $value = $Arguments[$name]
            if ($value -is [scriptblock]) { $value = & $value }          # computed in the current language
            if ($value -is [double]) { return $value.ToString('#,0.#', $script:Culture) }
            # '@key' = a text key - but only if it exists: names from the PC ("@Home" Wi-Fi, a printer) stay as they are
            if ($value -is [string] -and $value.StartsWith('@') -and $script:Strings -and $script:Strings.ContainsKey($value.Substring(1))) { return Get-Text -Key $value.Substring(1) }
            return [string]$value
        })
}

# A TextArgs value that lists several texts ("Domain, Private"): computed when the card is shown, so it
# follows a language switch. -Keys are text keys without '@'; nothing given = ''.
function New-JoinedTextArg {
    param([string[]]$Keys, [string]$Separator = ', ')
    if (-not @($Keys | Where-Object { $_ }).Count) { return '' }
    $code = "(@('{0}') | ForEach-Object {{ Get-Text -Key `$_ }}) -join '{1}'" -f (($Keys | Where-Object { $_ }) -join "','"), $Separator
    [scriptblock]::Create($code)
}

# Returns the text for a key in the current language. Arrays (steps) come back as several strings.
function Get-Text {
    param(
        [Parameter(Mandatory)][string]$Key,
        [hashtable]$Arguments,
        [switch]$Optional
    )
    $value = if ($script:Strings) { $script:Strings[$Key] } else { $null }
    if ($null -eq $value) {
        if ($Optional) { return $null }
        Write-Log -Level WARN -Message "Missing text: $Key"
        return $Key
    }
    foreach ($item in @($value)) { Format-Text -Text $item -Arguments $Arguments }
}

# Pushes every plain string into the window resources; XAML shows them with {DynamicResource key}.
function Update-UiStrings {
    $resources = $script:UI.Root.Resources
    foreach ($key in $script:Strings.Keys) {
        $value = $script:Strings[$key]
        if ($value -is [string]) { $resources[$key] = $value }
    }
    $resources['appVersion'] = Get-AppVersionText      # computed, not a translated text
    $resources['app.windowTitle'] = Get-Text -Key 'app.windowTitle' -Arguments @{ version = (Get-AppVersionText) }
}

# language and profile, plus Extra: every other value in the file, kept as it is. The remote module reads its own
# from there (Initialize-RemoteModule); without it they are saved back unchanged, so another edition loses nothing.
function Get-Settings {
    $settings = @{ language = $script:DefaultLanguage; profile = 'work'; extra = [ordered]@{} }
    try {
        if (Test-Path -LiteralPath $script:Paths.Settings) {
            $saved = Get-Content -LiteralPath $script:Paths.Settings -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($saved.language) { $settings.language = [string]$saved.language }
            if ($saved.profile -in 'home', 'work') { $settings.profile = [string]$saved.profile }
            foreach ($property in @($saved.PSObject.Properties | Where-Object { $_.Name -notin 'language', 'profile' })) {
                if ($property.Value -is [string]) { $settings.extra[$property.Name] = $property.Value }
            }
        }
    }
    catch {
        Write-Log -Level WARN -Message "settings.json could not be read, using defaults: $($_.Exception.Message)"
    }
    return $settings
}

function Save-Settings {
    try {
        $values = [ordered]@{ language = $script:Language; profile = $script:Profile }
        $extra = if ($script:SettingsExtra) { $script:SettingsExtra } else { @{} }
        foreach ($name in @($extra.Keys)) { if ($name -notin 'language', 'profile') { $values[$name] = $extra[$name] } }
        $own = Get-RemoteSettings
        foreach ($name in @($own.Keys)) { if ($name -notin 'language', 'profile') { $values[$name] = $own[$name] } }
        $json = $values | ConvertTo-Json
        [IO.File]::WriteAllText($script:Paths.Settings, $json, (New-Object Text.UTF8Encoding $false))
    }
    catch {
        Write-Log -Level WARN -Message "settings.json could not be saved (read-only media?): $($_.Exception.Message)"
    }
}

# Switches the language and re-renders everything, including result cards already on screen.
function Switch-Language {
    param([Parameter(Mandatory)][string]$Code)
    if ($Code -eq $script:Language) { return }
    Set-Language -Code $Code
    Update-LocalizedUi
    Save-Settings
    Write-Log "Language switched to $Code."
}

function Update-LocalizedUi {
    $ui = $script:UI
    Update-UiStrings
    foreach ($code in $script:Languages.Keys) {
        $ui[$script:Languages[$code]].IsChecked = ($code -eq $script:Language)
    }
    Set-SystemHeader -Info (Get-SystemInfo)
    Update-ModeHint
    Update-ProfileHint
    Update-ScanStatusText
    foreach ($card in $ui.ResultsPanel.Children) { Update-ResultCardText -Card $card }
    Update-HealthScore
    Update-ResultsSummary
    Update-FixBanner
    Update-ToolsResult
    Update-BatchButton
    Update-BatchResult
    Update-FixCompare
    Update-SpaceDialog
    Update-DiskUsageDialog
    Update-CardDetails
}

# ============================================================================
#  Native helpers (dark title bar, hide console)
# ============================================================================
function Initialize-NativeMethods {
    if ('PCScanner.Native' -as [type]) { return $true }
    try {
        Add-Type -Namespace PCScanner -Name Native -MemberDefinition @'
[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
'@
        return $true
    }
    catch {
        Write-Log -Level WARN -Message "Native helpers unavailable: $($_.Exception.Message)"
        return $false
    }
}

function Hide-ConsoleWindow {
    $handle = [PCScanner.Native]::GetConsoleWindow()
    if ($handle -ne [IntPtr]::Zero) { [void][PCScanner.Native]::ShowWindow($handle, 0) }
}

function Set-DarkTitleBar {
    param([Parameter(Mandatory)][Windows.Window]$Window)
    try {
        $hwnd = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $dark = 1
        [void][PCScanner.Native]::DwmSetWindowAttribute($hwnd, 20, [ref]$dark, 4)      # DWMWA_USE_IMMERSIVE_DARK_MODE
        $caption = 0x00202020                                                          # COLORREF 0x00BBGGRR = #202020
        [void][PCScanner.Native]::DwmSetWindowAttribute($hwnd, 35, [ref]$caption, 4)   # DWMWA_CAPTION_COLOR (Win11 only)
    }
    catch {
        Write-Log -Level WARN -Message "Dark title bar not applied: $($_.Exception.Message)"
    }
}

# Centers the window on the screen under the mouse, shrinks it to fit that screen's working area
# (never under the taskbar or off-screen) and maximizes it on small screens.
# Maximize/restore keeps working: restoring returns to the fitted, centered size.
function Set-StartupWindowPlacement {
    param([Parameter(Mandatory)][Windows.Window]$Window)

    $screen = [Windows.Forms.Screen]::FromPoint([Windows.Forms.Cursor]::Position)

    # Screen gives device pixels; WPF sizes are DIPs. Convert with the window's own DPI transform.
    $hwnd = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
    $toDip = [Windows.Interop.HwndSource]::FromHwnd($hwnd).CompositionTarget.TransformFromDevice
    $wa = $screen.WorkingArea
    $sb = $screen.Bounds
    $work = [Windows.Rect]::Transform([Windows.Rect]::new($wa.X, $wa.Y, $wa.Width, $wa.Height), $toDip)
    $bounds = [Windows.Rect]::Transform([Windows.Rect]::new($sb.X, $sb.Y, $sb.Width, $sb.Height), $toDip)

    # The XAML minimum size must not force the window past the working area.
    $Window.MinWidth = [math]::Min($Window.MinWidth, $work.Width)
    $Window.MinHeight = [math]::Min($Window.MinHeight, $work.Height)
    $width = [math]::Min($Window.Width, $work.Width)
    $height = [math]::Min($Window.Height, $work.Height)

    $Window.WindowStartupLocation = 'Manual'
    $Window.Width = $width
    $Window.Height = $height
    $Window.Left = $work.Left + ($work.Width - $width) / 2
    $Window.Top = $work.Top + ($work.Height - $height) / 2

    $maximize = $bounds.Height -lt $script:SmallScreenHeight
    if ($maximize) { $Window.WindowState = 'Maximized' }

    Write-Log ('Window placement: screen {0} {1}x{2} DIP (work area {3}x{4}), window {5}x{6}, maximized={7}' -f
        $screen.DeviceName, [int]$bounds.Width, [int]$bounds.Height, [int]$work.Width, [int]$work.Height,
        [int]$width, [int]$height, $maximize)
}

function Test-IsAdmin {
    $principal = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ============================================================================
#  XAML loading
# ============================================================================
# Loads a XAML file and returns a hashtable: Root = the element, plus every x:Name'd element by name.
function Import-Xaml {
    param([Parameter(Mandatory)][string]$Path)

    [xml]$xml = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    $xml.DocumentElement.RemoveAttribute('Class', $script:XamlNs)

    $reader = New-Object System.Xml.XmlNodeReader $xml
    try { $root = [Windows.Markup.XamlReader]::Load($reader) }
    finally { $reader.Close() }

    # every window of the app has its icon: the main one, and each dialog
    if ($root -is [Windows.Window]) {
        $icon = Get-AppIconImage
        if ($icon) { $root.Icon = $icon }
    }
    $elements = @{ Root = $root }
    foreach ($node in $xml.SelectNodes('//*[@*[local-name()="Name"]]')) {
        $name = $node.GetAttribute('Name', $script:XamlNs)
        if (-not $name) { $name = $node.GetAttribute('Name') }
        # Names inside templates are not reachable from the root - skip them.
        $element = $root.FindName($name)
        if ($element) { $elements[$name] = $element }
    }
    return $elements
}

# ============================================================================
#  Results model
# ============================================================================
# The one result shape every check (mock or real) must return.
# Texts are looked up in the language files under "result.<TextKey>.title|summary|whyLine|next|details|why|steps";
# TextArgs fill {placeholders} in those texts (numbers as [double] get language-specific formatting).
# Severity 'Unknown' = the check could not run (grey card). Source: Live = read from this PC, Mock = sample data, Remote = read from another PC over WinRM, Agent = reserved for v3.
function New-ScanResult {
    param(
        [Parameter(Mandatory)][string]$CheckId,
        [Parameter(Mandatory)][string]$Severity,
        [Parameter(Mandatory)][string]$TextKey,
        [hashtable]$TextArgs = @{},
        [string]$Id,
        [string]$Command,
        [bool]$CanFix,
        [ValidateSet('Live', 'Mock', 'Remote', 'Agent')][string]$Source = 'Live',
        [string]$SortGroup    # keeps related cards together (e.g. DNS next to Network); default CheckId
    )
    $normalized = switch ($Severity) {
        'Critical' { 'Critical' }
        'Warning'  { 'Warning' }
        'OK'       { 'OK' }
        'Unknown'  { 'Unknown' }
        'Info'     { 'Info' }
        default    { Write-Log -Level WARN -Message "Unknown severity '$Severity' for '$TextKey' - shown as Warning."; 'Warning' }
    }
    [pscustomobject]@{
        Id       = $(if ($Id) { $Id } else { [guid]::NewGuid().ToString('N') })
        CheckId  = $CheckId
        Severity = $normalized
        TextKey  = $TextKey
        TextArgs = $TextArgs
        Command  = $Command
        CanFix   = $CanFix -and [bool]$Command
        Source    = $Source
        SortGroup = $(if ($SortGroup) { $SortGroup } else { $CheckId })
    }
}

function Get-ResultText {
    param([Parameter(Mandatory)]$Result, [Parameter(Mandatory)][string]$Field)
    Get-Text -Key "result.$($Result.TextKey).$Field" -Arguments $Result.TextArgs -Optional
}

function Get-CategoryText {
    param([Parameter(Mandatory)]$Result)
    Get-Text -Key "category.$($Result.CheckId)"
}

# Grey "Not checked" card for a check (or part of one) that could not run. $Message may be a '@text.key'.
function New-CheckFailedResult {
    param([string]$CheckId, [string]$Id, [string]$PartKey, [string]$Message, [string]$Command)
    $Message = Hide-SidText ($Message -replace '\s+', ' ').Trim()
    Write-Log -Level ERROR -Message "Check '$Id' could not run: $Message"
    New-ScanResult -Id $Id -CheckId $CheckId -Severity Unknown -TextKey 'checkFailed' -Command $Command `
        -TextArgs @{ check = "@$PartKey"; message = $Message }
}

# Order does not depend on the language, so switching never reshuffles the list.
function Sort-ScanResults {
    param([object[]]$Results)
    @($Results | Sort-Object -Property @{ Expression = { $script:SeverityRank[$_.Severity] } }, SortGroup, Id)
}

# ============================================================================
#  Demo mode (hidden, for screenshots): sample header + results, never used in a normal scan
# ============================================================================
function Get-DemoData {
    if (-not $script:DemoCache) {
        $script:DemoCache = Get-Content -LiteralPath $script:Paths.DemoData -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    return $script:DemoCache
}

function ConvertTo-Hashtable {
    param($Object)
    $table = @{}
    if ($Object) { foreach ($p in $Object.PSObject.Properties) { $table[$p.Name] = $p.Value } }
    return $table
}

# Demo results use the REAL result texts (textKey + args), so no separate demo wording exists.
function Get-DemoResults {
    param([Parameter(Mandatory)][string]$CheckId)
    # producedBy: the check that makes the card when it differs from its category (DNS comes from Network)
    foreach ($raw in @((Get-DemoData).results | Where-Object { $(if ($_.producedBy) { $_.producedBy } else { $_.checkId }) -eq $CheckId })) {
        New-ScanResult -Id $raw.id -CheckId $raw.checkId -Severity $raw.severity -TextKey $raw.textKey `
            -TextArgs (ConvertTo-Hashtable $raw.args) -Command $raw.command -Source Mock `
            -SortGroup $(if ($raw.sortGroup) { $raw.sortGroup } else { $raw.checkId })
    }
}

# Header data: read in the background (Start-HeaderJob, at start-up and after each scan);
# Disk / Network checks refresh their tiles too. $null until read = "Reading...".
function Initialize-SystemInfo {
    $script:SystemInfo = [pscustomobject]@{
        Computer = $null; ComputerError = $null
        Windows  = $null; WindowsError = $null
        Battery  = $null; BatteryError = $null
        Network  = $null
        disks    = $null; diskError = $null
    }
    if ($script:DemoMode) {
        $sample = (Get-DemoData).system
        $info = $script:SystemInfo
        $info.Computer = $sample.computer; $info.Windows = $sample.windows; $info.Battery = $sample.battery
        $info.disks = @($sample.disks)
        $info.Network = [pscustomobject]@{ Primary = $sample.network.primary; Wifi = $sample.network.wifi; Errors = @{} }
    }
}

function Get-SystemInfo {
    if (-not $script:SystemInfo) { Initialize-SystemInfo }
    return $script:SystemInfo
}

# Display names come from the language files: "category.<Id>" and "checks.<Id>" (scan step text).
#   -Run         quick check, runs on the UI thread
#   -Background  slow check: @{ Files = ...; Command = ...; Parameters = @{} } runs in the background
#                worker; its output (facts) goes to -Evaluate on the UI thread, which returns results.
#                Stopped and reported as "Not checked" after -TimeoutMs.
function New-CheckDefinition {
    param(
        [Parameter(Mandatory)][string]$Id,
        [switch]$FullOnly,
        [scriptblock]$Run,
        [hashtable]$Background,
        [scriptblock]$Evaluate,
        [int]$TimeoutMs = 10000,
        [string]$ManualCommand,   # shown on the grey card when the whole check fails or times out
        [switch]$ProfileAware     # rules depend on the Home / Work profile (re-rated on a profile switch)
    )
    if (-not $Run -and -not $Background) { throw "Check '$Id' has no implementation (-Run or -Background)." }
    [pscustomobject]@{
        Id            = $Id
        Modes         = $(if ($FullOnly) { @('Full') } else { @('Quick', 'Full') })
        Run           = $Run
        Background    = $Background
        Evaluate      = $Evaluate
        TimeoutMs     = $TimeoutMs
        ManualCommand = $ManualCommand
        ProfileAware  = [bool]$ProfileAware
    }
}

# Real checks, one file per category. <Category>.ps1 = rules (UI thread),
# <Category>.Collect.ps1 = data collection (background worker, loaded as text per job).
Import-Thresholds     # the checks below read their limits from src\config\thresholds.json
. (Join-Path $PSScriptRoot 'engine\Facts.ps1')
. (Join-Path $PSScriptRoot 'engine\SignedInUser.ps1')
. (Join-Path $PSScriptRoot 'engine\Reads.ps1')
. (Join-Path $PSScriptRoot 'transport\ScanContext.ps1')
. (Join-Path $PSScriptRoot 'transport\Transport.ps1')
. (Join-Path $PSScriptRoot 'transport\Transport.Local.ps1')
. (Join-Path $PSScriptRoot 'transport\RemoteHooks.ps1')      # stand-ins that refuse; the remote module redefines them
. (Join-Path $PSScriptRoot 'space\SpaceUsage.ps1')
. (Join-Path $PSScriptRoot 'space\DiskUsage.ps1')
. (Join-Path $PSScriptRoot 'details\CardDetails.ps1')
. (Join-Path $PSScriptRoot 'checks\Disk.ps1')
. (Join-Path $PSScriptRoot 'checks\Network.ps1')
. (Join-Path $PSScriptRoot 'checks\Defender.ps1')
. (Join-Path $PSScriptRoot 'checks\Updates.ps1')
. (Join-Path $PSScriptRoot 'checks\Battery.ps1')
. (Join-Path $PSScriptRoot 'checks\Stability.ps1')
. (Join-Path $PSScriptRoot 'checks\Drivers.ps1')
. (Join-Path $PSScriptRoot 'checks\Encryption.ps1')
. (Join-Path $PSScriptRoot 'checks\Time.ps1')
. (Join-Path $PSScriptRoot 'checks\Join.ps1')
. (Join-Path $PSScriptRoot 'checks\Integrity.ps1')
. (Join-Path $PSScriptRoot 'checks\Printers.ps1')
. (Join-Path $PSScriptRoot 'checks\Performance.ps1')
. (Join-Path $PSScriptRoot 'checks\Audio.ps1')
. (Join-Path $PSScriptRoot 'checks\Office.ps1')
. (Join-Path $PSScriptRoot 'checks\Security.ps1')
. (Join-Path $PSScriptRoot 'checks\Support.ps1')
. (Join-Path $PSScriptRoot 'checks\Access.ps1')
. (Join-Path $PSScriptRoot 'checks\Account.ps1')
. (Join-Path $PSScriptRoot 'checks\Hardware.ps1')
. (Join-Path $PSScriptRoot 'checks\OneDrive.ps1')
. (Join-Path $PSScriptRoot 'checks\Search.ps1')
. (Join-Path $PSScriptRoot 'checks\Hygiene.ps1')
# Fix.Run.ps1 also feeds the Office check: the Teams cache it measures is exactly what "Clear Teams cache" may empty
$script:Paths.FixRunner = Join-Path $PSScriptRoot 'fixes\Fix.Run.ps1'
$script:Paths.EngineFiles = @('Facts.ps1', 'SignedInUser.ps1', 'Reads.ps1' | ForEach-Object { Join-Path $PSScriptRoot "engine\$_" })
$script:Paths.OfficeCollect = Join-Path $PSScriptRoot 'checks\Office.Collect.ps1'
$script:Paths.SecurityCollect = Join-Path $PSScriptRoot 'checks\Security.Collect.ps1'
$script:Paths.SupportCollect = Join-Path $PSScriptRoot 'checks\Support.Collect.ps1'
$script:Paths.AccessCollect = Join-Path $PSScriptRoot 'checks\Access.Collect.ps1'
$script:Paths.AccountCollect = Join-Path $PSScriptRoot 'checks\Account.Collect.ps1'
$script:Paths.AudioCollect = Join-Path $PSScriptRoot 'checks\Audio.Collect.ps1'
$script:Paths.PerformanceCollect = Join-Path $PSScriptRoot 'checks\Performance.Collect.ps1'
$script:Paths.PrintersCollect = Join-Path $PSScriptRoot 'checks\Printers.Collect.ps1'
$script:Paths.EncryptionCollect = Join-Path $PSScriptRoot 'checks\Encryption.Collect.ps1'
$script:Paths.TimeCollect = Join-Path $PSScriptRoot 'checks\Time.Collect.ps1'
$script:Paths.JoinCollect = Join-Path $PSScriptRoot 'checks\Join.Collect.ps1'
$script:Paths.IntegrityCollect = Join-Path $PSScriptRoot 'checks\Integrity.Collect.ps1'
$script:Paths.BatteryCollect = Join-Path $PSScriptRoot 'checks\Battery.Collect.ps1'
$script:Paths.StabilityCollect = Join-Path $PSScriptRoot 'checks\Stability.Collect.ps1'
$script:Paths.HardwareCollect = Join-Path $PSScriptRoot 'checks\Hardware.Collect.ps1'
$script:Paths.OneDriveCollect = Join-Path $PSScriptRoot 'checks\OneDrive.Collect.ps1'
$script:Paths.SearchCollect = Join-Path $PSScriptRoot 'checks\Search.Collect.ps1'
$script:Paths.HygieneCollect = Join-Path $PSScriptRoot 'checks\Hygiene.Collect.ps1'
$script:Paths.DriversCollect = Join-Path $PSScriptRoot 'checks\Drivers.Collect.ps1'
$script:Paths.DefenderCollect = Join-Path $PSScriptRoot 'checks\Defender.Collect.ps1'
$script:Paths.UpdatesCollect = Join-Path $PSScriptRoot 'checks\Updates.Collect.ps1'
$script:Paths.DiskCollect = Join-Path $PSScriptRoot 'checks\Disk.Collect.ps1'
$script:Paths.NetworkCollect = Join-Path $PSScriptRoot 'checks\Network.Collect.ps1'
$script:Paths.SystemCollect = Join-Path $PSScriptRoot 'checks\System.Collect.ps1'

# One entry per category, in scan order. Add -Run { ... } to switch a category from mock to real.
$script:CheckRegistry = @(
    New-CheckDefinition -Id 'disk' -TimeoutMs 20000 -ManualCommand $script:DiskCommands.SpaceAll `
        -Background @{ Files = @($script:Paths.DiskCollect); Command = 'Get-DiskFacts'; Parameters = { @{ MinDataGB = [double](Get-Threshold 'disk.minDataDriveGB') } } } `
        -Evaluate {
            param($Facts)
            Update-HeaderDisks -Facts $Facts
            ConvertTo-DiskResults -Facts $Facts
        }
    New-CheckDefinition -Id 'stability' -TimeoutMs 20000 -ManualCommand $script:StabilityCommands.Shutdown.Replace('DAYS', [string]$script:StabilityLimits.PeriodDays) `
        -Background @{ Files = @($script:Paths.StabilityCollect); Command = 'Get-StabilityFacts'; Parameters = { @{ Days = $script:StabilityLimits.PeriodDays; CrashDays = $script:StabilityLimits.CrashDays } } } `
        -Evaluate { param($Facts) ConvertTo-StabilityResults -Facts $Facts }
    # Hardware health extends the Stability check: same event-log reader (Read-SystemEvents) and period
    New-CheckDefinition -Id 'hardware' -ProfileAware -TimeoutMs 30000 -ManualCommand $script:HardwareCommands.Whea.Replace('DAYS', [string]$script:StabilityLimits.PeriodDays) `
        -Background @{ Files = @($script:Paths.StabilityCollect, $script:Paths.HardwareCollect); Command = 'Get-HardwareHealthFacts'
            Parameters = { @{ Days = $script:StabilityLimits.PeriodDays; SampleSeconds = [int]$script:HardwareLimits.ClockSampleSeconds } } } `
        -Evaluate { param($Facts) ConvertTo-HardwareResults -Facts $Facts }
    New-CheckDefinition -Id 'drivers' -TimeoutMs 20000 -ManualCommand $script:DriverCommands.All `
        -Background @{ Files = @($script:Paths.DriversCollect); Command = 'Get-DeviceFacts' } `
        -Evaluate { param($Facts) ConvertTo-DriverResults -Facts $Facts }
    New-CheckDefinition -Id 'printers' -TimeoutMs 20000 -ManualCommand $script:PrinterCommands.Printers `
        -Background @{ Files = @($script:Paths.PrintersCollect); Command = 'Get-PrinterFacts' } `
        -Evaluate { param($Facts) ConvertTo-PrinterResults -Facts $Facts }
    New-CheckDefinition -Id 'performance' -TimeoutMs 40000 -ManualCommand $script:PerfCommands.Memory `
        -Background @{ Files = @($script:Paths.PerformanceCollect, $script:Paths.SystemCollect); Command = 'Get-PerformanceFacts'
            Parameters = { @{ SampleSeconds = [int](Get-Threshold 'performance.cpuSampleSeconds') } } } `
        -Evaluate { param($Facts) ConvertTo-PerformanceResults -Facts $Facts }
    New-CheckDefinition -Id 'audio' -TimeoutMs 30000 -ManualCommand $script:AudioCommands.Services `
        -Background @{ Files = @($script:Paths.AudioCollect); Command = 'Get-AudioFacts' } `
        -Evaluate { param($Facts) ConvertTo-AudioResults -Facts $Facts }
    New-CheckDefinition -Id 'office' -ProfileAware -TimeoutMs 30000 -ManualCommand $script:OfficeCommands.Office `
        -Background @{ Files = @($script:Paths.OfficeCollect); Command = 'Get-OfficeFacts' } `
        -Evaluate { param($Facts) ConvertTo-OfficeResults -Facts $Facts }
    # OneDrive and files, Search and browser: read for the user signed in at the screen (Get-SignedInUser in Fix.Run.ps1)
    New-CheckDefinition -Id 'onedrive' -ProfileAware -TimeoutMs 30000 -ManualCommand $script:OneDriveCommands.App `
        -Background @{ Files = @($script:Paths.OneDriveCollect); Command = 'Get-OneDriveFacts'
            Parameters = { @{ LongPathChars = [int]$script:OneDriveLimits.LongPathChars; BudgetMs = [int]$script:OneDriveLimits.BudgetMs } } } `
        -Evaluate { param($Facts) ConvertTo-OneDriveResults -Facts $Facts }
    New-CheckDefinition -Id 'search' -TimeoutMs 30000 -ManualCommand $script:SearchCommands.Service `
        -Background @{ Files = @($script:Paths.OfficeCollect, $script:Paths.SearchCollect); Command = 'Get-SearchFacts'
            Parameters = { @{ ErrorDays = [int](Get-Threshold 'search.errorDays') } } } `
        -Evaluate { param($Facts) ConvertTo-SearchResults -Facts $Facts }
    New-CheckDefinition -Id 'security' -ProfileAware -TimeoutMs 30000 -ManualCommand $script:SecurityCommands.Firewall `
        -Background @{ Files = @($script:Paths.SecurityCollect); Command = 'Get-SecurityFacts' } `
        -Evaluate { param($Facts) ConvertTo-SecurityResults -Facts $Facts }
    New-CheckDefinition -Id 'support' -TimeoutMs 30000 -ManualCommand $script:SupportCommands.Windows `
        -Background @{ Files = @($script:Paths.OfficeCollect, $script:Paths.SupportCollect); Command = 'Get-SupportFacts' } `
        -Evaluate { param($Facts) ConvertTo-SupportResults -Facts $Facts }
    New-CheckDefinition -Id 'defender' -TimeoutMs 20000 -ManualCommand $script:DefenderCommands.Status `
        -Background @{ Files = @($script:Paths.DefenderCollect); Command = 'Get-DefenderFacts'; Parameters = { @{ ThreatDays = [int]$script:DefenderLimits.ThreatDays } } } `
        -Evaluate { param($Facts) ConvertTo-DefenderResults -Facts $Facts }
    New-CheckDefinition -Id 'updates' -ProfileAware -TimeoutMs 30000 -ManualCommand $script:UpdateCommands.Last `
        -Background @{ Files = @($script:Paths.StabilityCollect, $script:Paths.UpdatesCollect); Command = 'Get-UpdateFacts'; Parameters = { @{ FailedDays = [int]$script:UpdateLimits.FailedDays } } } `
        -Evaluate { param($Facts) ConvertTo-UpdateResults -Facts $Facts }
    New-CheckDefinition -Id 'battery' -TimeoutMs 20000 -ManualCommand $script:BatteryCommands.Wmi `
        -Background @{ Files = @($script:Paths.BatteryCollect, $script:Paths.SystemCollect); Command = 'Get-BatteryHealthFacts'; Parameters = { @{ ReportDir = (Get-ScanTransport).ReportDir } } } `
        -Evaluate { param($Facts) ConvertTo-BatteryResults -Facts $Facts }
    New-CheckDefinition -Id 'network' -TimeoutMs $script:NetLimits.TimeoutMs -ManualCommand $script:NetCommands.IpAll `
        -Background @{ Files = @($script:Paths.NetworkCollect); Command = 'Get-NetworkFacts'
            Parameters = { @{ PingCount = [int]$script:NetLimits.PingCount; PingTimeoutMs = [int]$script:NetLimits.PingTimeoutMs; DnsTimeoutMs = [int]$script:NetLimits.DnsTimeoutMs } } } `
        -Evaluate {
            param($Facts)
            Update-HeaderNetwork -Facts $Facts
            ConvertTo-NetworkResults -Facts $Facts
        }
    New-CheckDefinition -Id 'access' -ProfileAware -TimeoutMs 20000 -ManualCommand $script:AccessCommands.Proxy `
        -Background @{ Files = @($script:Paths.AccessCollect); Command = 'Get-AccessFacts'
            Parameters = { @{ ConnectTimeoutMs = [int](Get-Threshold 'access.connectTimeoutMs') } } } `
        -Evaluate { param($Facts) ConvertTo-AccessResults -Facts $Facts }
    New-CheckDefinition -Id 'time' -TimeoutMs 20000 -ManualCommand $script:TimeCommands.Service `
        -Background @{ Files = @($script:Paths.TimeCollect); Command = 'Get-TimeFacts' } `
        -Evaluate { param($Facts) ConvertTo-TimeResults -Facts $Facts }
    New-CheckDefinition -Id 'bitlocker' -ProfileAware -TimeoutMs 20000 -ManualCommand $script:EncryptionCommands.State.Replace('DRIVE', $env:SystemDrive) `
        -Background @{ Files = @($script:Paths.EncryptionCollect); Command = 'Get-EncryptionFacts' } `
        -Evaluate { param($Facts) ConvertTo-EncryptionResults -Facts $Facts }
    New-CheckDefinition -Id 'identity' -ProfileAware -TimeoutMs 30000 -ManualCommand $script:JoinCommands.State `
        -Background @{ Files = @($script:Paths.JoinCollect); Command = 'Get-JoinFacts' } `
        -Evaluate { param($Facts) ConvertTo-JoinResults -Facts $Facts }
    New-CheckDefinition -Id 'account' -ProfileAware -TimeoutMs 30000 -ManualCommand $script:AccountCommands.Temp `
        -Background @{ Files = @($script:Paths.AccountCollect); Command = 'Get-AccountFacts'
            Parameters = { @{ TempEventDays = [int]$script:AccountLimits.TempEventDays; OldProfileDays = [int]$script:AccountLimits.OldProfileDays } } } `
        -Evaluate { param($Facts) ConvertTo-AccountResults -Facts $Facts }
    New-CheckDefinition -Id 'hygiene' -TimeoutMs 30000 -ManualCommand $script:HygieneCommands.Services `
        -Background @{ Files = @($script:Paths.StabilityCollect, $script:Paths.HygieneCollect); Command = 'Get-HygieneFacts'
            Parameters = { @{ EventDays = $script:HygieneLimits.EventDays; CertWarningDays = $script:HygieneLimits.CertWarningDays; CertIgnoreDays = $script:HygieneLimits.CertIgnoreDays } } } `
        -Evaluate { param($Facts) ConvertTo-HygieneResults -Facts $Facts }
    New-CheckDefinition -Id 'integrity' -FullOnly -TimeoutMs 120000 -ManualCommand $script:IntegrityCommands.Check `
        -Background @{ Files = @($script:Paths.IntegrityCollect); Command = 'Get-IntegrityFacts' } `
        -Evaluate { param($Facts) ConvertTo-IntegrityResults -Facts $Facts }
)

# Demo mode swaps every check for its sample results (shown quickly, nothing is read from the PC).
function Get-ScanChecks {
    param([Parameter(Mandatory)][ValidateSet('Quick', 'Full')][string]$Mode)
    $checks = @($script:CheckRegistry | Where-Object { $_.Modes -contains $Mode })
    if (-not $script:DemoMode) { return $checks }
    foreach ($check in $checks) {
        [pscustomobject]@{
            Id = $check.Id; Modes = $check.Modes; Background = $null; Evaluate = $null; TimeoutMs = $check.TimeoutMs
            ManualCommand = $check.ManualCommand; Run = [scriptblock]::Create("Get-DemoResults -CheckId '$($check.Id)'")
        }
    }
}

# Fixes: the safety framework, then the allowlist (one *.Fixes.ps1 file per category).
$script:Paths.ConfirmXaml = Join-Path $PSScriptRoot 'ui\ConfirmDialog.xaml'
. (Join-Path $PSScriptRoot 'fixes\Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Network.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Security.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Hardware.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\System.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Printers.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Performance.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Audio.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Office.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Maintenance.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\SecuritySettings.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Access.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\OneDrive.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Search.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Hygiene.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Batch.ps1')
. (Join-Path $PSScriptRoot 'fixes\Undo.ps1')
. (Join-Path $PSScriptRoot 'report\Report.ps1')
. (Join-Path $PSScriptRoot 'update\Update.ps1')
. (Join-Path $PSScriptRoot 'setup\DesktopShortcut.ps1')

# The edition is decided by what is there, not by a setting: the public edition has no src\remote folder at all, so
# it cannot contain the remote module by mistake, and the stand-ins of transport\RemoteHooks.ps1 stay. The full
# edition loads the module last, so it can use everything above and redefine those stand-ins.
$script:Paths.RemoteDir = Join-Path $PSScriptRoot 'remote'
$script:Edition = if (Test-Path -LiteralPath $script:Paths.RemoteDir -PathType Container) { 'Full' } else { 'Public' }
if ($script:Edition -eq 'Full') { . (Join-Path $script:Paths.RemoteDir 'Remote.ps1') }

# ============================================================================
#  Background worker: one runspace that is reused, so slow-loading modules (network
#  cmdlets need ~2 s each the first time) load once - by the header job at start-up.
#  Jobs queue up in it; each job notes when it really started, timeouts count from there.
# ============================================================================
function Initialize-BackgroundWorker {
    $script:WorkerPool = [RunspaceFactory]::CreateRunspacePool(1, 1)
    $script:WorkerPool.Open()
}

# -Dedicated: own runspace instead of the shared worker (fixes: can take a minute, must not queue
# behind checks, and the re-check after a fix needs the worker).
function Start-BackgroundJob {
    param([Parameter(Mandatory)][string[]]$Files, [Parameter(Mandatory)][string]$Command, [hashtable]$Parameters = @{}, [switch]$Dedicated)
    # The code is passed as text, not as file paths, so execution policy does not apply to it.
    $code = (@($script:Paths.EngineFiles + $Files | ForEach-Object { Get-Content -LiteralPath $_ -Raw -Encoding UTF8 }) -join "`n") +
    "`n" + '$args[0].Started = Get-Date; $p = $args[1]; & $args[2] @p'
    $state = [hashtable]::Synchronized(@{ Started = $null })
    $ps = [PowerShell]::Create()
    if ($Dedicated) {
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.Open()
    }
    else {
        $ps.RunspacePool = $script:WorkerPool
    }
    [void]$ps.AddScript($code).AddArgument($state).AddArgument($Parameters).AddArgument($Command)
    [pscustomobject]@{ Name = $Command; PowerShell = $ps; Handle = $ps.BeginInvoke(); State = $state; Submitted = Get-Date; Dedicated = [bool]$Dedicated }
}

# Background check parameters: a hashtable, or a scriptblock evaluated when the job starts
# (e.g. Stability's period depends on Quick / Full scan).
function Get-BackgroundParameters {
    param([Parameter(Mandatory)][hashtable]$Background)
    $p = $Background.Parameters
    if ($p -is [scriptblock]) { return (& $p) }
    if ($p) { return $p }
    return @{}
}

# Milliseconds the job has really been running (0 while it waits in the queue).
function Get-BackgroundJobRunningMs {
    param([Parameter(Mandatory)]$Job)
    if ($Job.PollJob) { & $Job.PollJob $Job }      # a job that is not a runspace (a fix on another PC): polling moves it on
    if ($Job.State.Started) { return ((Get-Date) - $Job.State.Started).TotalMilliseconds }
    return 0
}

function Receive-BackgroundJob {
    param([Parameter(Mandatory)]$Job)
    if ($Job.ReceiveJob) { return (& $Job.ReceiveJob $Job) }
    try {
        $output = @($Job.PowerShell.EndInvoke($Job.Handle))
        foreach ($record in $Job.PowerShell.Streams.Error) {
            Write-Log -Level WARN -Message "Background $($Job.Name): $($record.Exception.Message)"
        }
        return $output | Select-Object -Last 1
    }
    finally {
        if ($Job.Dedicated) { $Job.PowerShell.Runspace.Dispose() }
        $Job.PowerShell.Dispose()
    }
}

function Stop-BackgroundJob {
    param([Parameter(Mandatory)]$Job)
    if ($Job.StopJob) { & $Job.StopJob $Job; return }
    try { [void]$Job.PowerShell.BeginStop($null, $null) } catch { }
    Write-Log -Level WARN -Message "Background $($Job.Name) stopped (timeout)."
    # A command stuck in a .NET / COM call (unreachable domain controller, dead print server) ignores
    # BeginStop and would keep the shared worker busy for every later check: give the next ones a new worker.
    if (-not $Job.Dedicated) {
        $old = $script:WorkerPool
        $script:WorkerPool = [RunspaceFactory]::CreateRunspacePool(1, 1)
        $script:WorkerPool.Open()
        try { [void]$old.BeginClose($null, $null) } catch { }
        Write-Log -Level WARN -Message 'Shared background worker replaced after the timeout.'
    }
}

# Header Windows + Network tiles: read once at start-up, without holding up the window.
function Start-HeaderJob {
    $script:HeaderJob = Start-BackgroundJob -Command 'Get-HeaderFacts' `
        -Files @($script:Paths.DiskCollect, $script:Paths.NetworkCollect, $script:Paths.SystemCollect)
    $script:JobTimer.Start()
}

# Polled by $script:JobTimer.
function Receive-HeaderJob {
    $job = $script:HeaderJob
    if (-not $job) { $script:JobTimer.Stop(); return }
    $info = Get-SystemInfo
    if ($job.Handle.IsCompleted) {
        $script:HeaderJob = $null
        $script:JobTimer.Stop()
        try {
            $facts = Receive-BackgroundJob -Job $job
            $info.Windows = $facts.Windows
            $info.WindowsError = $facts.WindowsError
            $info.Computer = $facts.Computer
            $info.ComputerError = $facts.ComputerError
            $info.Battery = $facts.Battery
            $info.BatteryError = $facts.BatteryError
            if (-not $info.Network) { $info.Network = $facts.Network }   # a finished scan is newer
            if ($facts.ComputerError) { Write-Log -Level ERROR -Message "Header: computer info could not be read: $($facts.ComputerError)" }
            if ($facts.BatteryError) { Write-Log -Level ERROR -Message "Header: battery could not be read: $($facts.BatteryError)" }
            if ($null -eq $info.disks) {
                $info.disks = $facts.Disks
                $info.diskError = $facts.DisksError
            }
            foreach ($warning in $facts.Warnings) { Write-Log $warning }
            if ($facts.WindowsError) { Write-Log -Level ERROR -Message "Header: Windows version could not be read: $($facts.WindowsError)" }
            if ($facts.DisksError) { Write-Log -Level ERROR -Message "Header: local drives could not be read: $($facts.DisksError)" }
            foreach ($e in $facts.Network.Errors.GetEnumerator()) { Write-Log -Level ERROR -Message "Header: network $($e.Key) could not be read: $($e.Value)" }
        }
        catch {
            # every tile leaves "Reading..." - not only Windows
            foreach ($tile in 'Windows', 'Computer', 'Battery') { if (-not $info.$tile) { $info."${tile}Error" = $_.Exception.Message } }
            if ($null -eq $info.disks) { $info.diskError = $_.Exception.Message }
            Write-Log -Level ERROR -Message "Header: background read failed: $($_.Exception.Message)"
        }
        Set-SystemHeader -Info $info
        Initialize-ToolsPanel       # some tools depend on the PC (e.g. group policy only on domain members)
    }
    elseif ((Get-BackgroundJobRunningMs -Job $job) -gt 20000) {
        $script:HeaderJob = $null
        $script:JobTimer.Stop()
        Stop-BackgroundJob -Job $job
        foreach ($tile in 'Windows', 'Computer', 'Battery') { if (-not $info.$tile) { $info."${tile}Error" = 'Timeout' } }
        if ($null -eq $info.disks) { $info.diskError = 'Timeout' }
        Set-SystemHeader -Info $info
    }
}

# ============================================================================
#  Header
# ============================================================================
function Set-TextWithTooltip {
    param($Element, [string]$Text)
    $Element.Text = $Text
    $Element.ToolTip = $Text
}

function New-DiskRow {
    param([Parameter(Mandatory)]$Disk)

    $size = [double]$Disk.sizeGB
    $free = [double]$Disk.freeGB
    $pct  = if ($size -gt 0) { [math]::Round(100 * ($size - $free) / $size) } else { 0 }
    # same limits as the Disk check (thresholds.json), so the header and the card agree
    $isData = -not $Disk.kind -or $Disk.kind -eq 'data'      # recovery / virtual / small drives are never coloured
    $severity = if ($size -gt 0 -and $isData) { Get-FreeSpaceSeverity -FreeGB $free -FreePercent (100 * $free / $size) } else { 'OK' }
    $barBrush = if ($severity -eq 'OK') { 'AccentBrush' } else { "${severity}Brush" }

    $grid = New-Object Windows.Controls.Grid
    $grid.Margin = [Windows.Thickness]::new(0, 0, 0, 5)
    $label = if ($Disk.label) { $Disk.label } else { '@disk.noLabel' }
    $grid.ToolTip = Get-Text -Key 'header.diskTip' -Arguments @{ drive = $Disk.drive; label = $label; free = $free; size = $size; pct = $pct }
    foreach ($width in @([Windows.GridLength]::new(26), [Windows.GridLength]::new(1, 'Star'), [Windows.GridLength]::new(92))) {
        $column = New-Object Windows.Controls.ColumnDefinition
        $column.Width = $width
        $grid.ColumnDefinitions.Add($column)
    }

    $name = New-Object Windows.Controls.TextBlock
    $name.Text = $Disk.drive
    $name.FontWeight = [Windows.FontWeights]::SemiBold
    $name.FontSize = 12

    $bar = New-Object Windows.Controls.ProgressBar
    $bar.Maximum = 100
    $bar.Value = $pct
    $bar.VerticalAlignment = 'Center'
    $bar.SetResourceReference([Windows.Controls.Control]::ForegroundProperty, $barBrush)
    [Windows.Controls.Grid]::SetColumn($bar, 1)

    $freeText = New-Object Windows.Controls.TextBlock
    $freeText.Text = Get-Text -Key 'header.diskFree' -Arguments @{ free = $free }
    $freeText.FontSize = 12
    $freeText.HorizontalAlignment = 'Right'
    $freeText.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $(if ($severity -eq 'OK') { 'TextSecondaryBrush' } else { "${severity}Brush" }))
    [Windows.Controls.Grid]::SetColumn($freeText, 2)

    [void]$grid.Children.Add($name)
    [void]$grid.Children.Add($bar)
    [void]$grid.Children.Add($freeText)
    return $grid
}

# Header tile texts (also used by the ticket summary). Title + Detail; "Reading..." until loaded.
function Get-WindowsHeaderText {
    param([Parameter(Mandatory)]$Info)
    if ($Info.Windows) {
        return @{
            Title  = ('{0} {1}' -f $Info.Windows.Name, $Info.Windows.Version).Trim()
            Detail = Get-Text -Key 'header.build' -Arguments @{ build = $Info.Windows.Build }
        }
    }
    if ($Info.WindowsError) { return @{ Title = 'Windows'; Detail = Get-Text -Key 'header.readError' } }
    return @{ Title = Get-Text -Key 'header.loading'; Detail = '' }
}

function Get-ConnectionText {
    param([Parameter(Mandatory)]$Facts)
    $primary = $Facts.Primary
    if ($primary.Type -eq 'wifi' -and $Facts.Wifi -and $Facts.Wifi.Ssid) { return Get-Text -Key 'header.connWifi' -Arguments @{ ssid = $Facts.Wifi.Ssid } }
    if ($primary.Type -in 'wifi', 'ethernet') { return Get-Text -Key "net.type.$($primary.Type)" }
    return $primary.Name
}

function Get-NetworkHeaderText {
    param([Parameter(Mandatory)]$Info)
    $facts = $Info.Network
    if (-not $facts) { return @{ Title = Get-Text -Key 'header.loading'; Detail = '' } }
    if ($facts.Errors['adapter']) { return @{ Title = Get-Text -Key 'header.readError'; Detail = '' } }
    if (-not $facts.Primary) { return @{ Title = Get-Text -Key 'header.netNone'; Detail = '' } }
    $primary = $facts.Primary
    $none = Get-Text -Key 'net.none'
    return @{
        Title   = $(if ($primary.IPv4) { $primary.IPv4 } else { $none })
        Detail  = Get-Text -Key 'header.gateway' -Arguments @{ gateway = $(if ($primary.Gateway) { $primary.Gateway } else { $none }); adapter = Get-ConnectionText -Facts $facts }
        Gateway = $(if ($primary.Gateway) { $primary.Gateway } else { $none })
    }
}

# Computer tile (also used by the ticket): name / user + maker model / how it is joined.
function Get-ComputerHeaderText {
    param([Parameter(Mandatory)]$Info)
    $c = $Info.Computer
    if (-not $c) {
        return @{ Title = $(if ($Info.ComputerError) { if ($Info.TargetHost) { $Info.TargetHost } else { $env:COMPUTERNAME } } else { Get-Text -Key 'header.loading' })
            Detail = $(if ($Info.ComputerError) { Get-Text -Key 'header.readError' } else { '' }); Join = '' }
    }
    $base = if ($c.EntraJoined -and $c.Domain) { Get-Text -Key 'header.joinHybrid' -Arguments @{ domain = $c.Domain } }
    elseif ($c.EntraJoined) { Get-Text -Key 'header.joinEntra' }
    elseif ($c.Domain) { Get-Text -Key 'header.joinDomain' -Arguments @{ domain = $c.Domain } }
    else { Get-Text -Key 'header.joinWorkgroup' -Arguments @{ name = $c.Workgroup } }
    if ($c.EntraJoined -and $c.Tenant) { $base = Get-Text -Key 'header.joinWithTenant' -Arguments @{ join = $base; tenant = $c.Tenant } }
    elseif ($c.EntraRegistered) { $base = Get-Text -Key 'header.joinRegistered' -Arguments @{ join = $base; tenant = $(if ($c.Tenant) { $c.Tenant } else { '@disk.unknown' }) } }
    # Local accounts read "PC\user" - the PC name is already the title, so show just "user".
    $user = if ($c.User -like "$($c.Name)\*") { $c.User.Substring($c.Name.Length + 1) } else { $c.User }
    return @{
        Title  = $c.Name
        Detail = Get-Text -Key 'header.computerDetail' -Arguments @{ user = $user; maker = $c.Manufacturer; model = $c.Model }
        Join   = $base
    }
}

# What the header shows: this PC's values, or the target's while another PC's scan is on screen. Never a mix.
function Get-HeaderInfo {
    param([Parameter(Mandatory)]$Info)
    $context = Get-ActiveScanContext
    if (Test-ScanIsThisPc -Context $context) { return $Info }
    $target = (Get-TargetSystemInfo).PSObject.Copy()
    $target | Add-Member -NotePropertyName TargetHost -NotePropertyValue $context.TargetHost -Force
    if ($target.Computer) {
        $computer = $target.Computer.PSObject.Copy()
        $computer.Name = $context.TargetHost
        $target.Computer = $computer
    }
    $target
}

# Which PC is on screen: the indicator in the top bar, and Quick tools, which only ever act on this PC.
function Update-RemoteView {
    $ui = $script:UI
    $context = Get-ActiveScanContext
    $remote = -not (Test-ScanIsThisPc -Context $context)
    $script:HeaderShowsTarget = $remote
    $ui.RemoteBadge.Visibility = if ($remote) { 'Visible' } else { 'Collapsed' }
    $ui.ToolsSection.Visibility = if ($remote -or $script:DemoMode) { 'Collapsed' } else { 'Visible' }
    $ui.DiskUsageHeaderButton.Visibility = if (Get-DiskUsageHeaderDrive) { 'Visible' } else { 'Collapsed' }
    Update-UndoButton      # "Undo changes" only for this PC's own results
    if ($remote) {
        $ui.RemoteBadgeText.Text = Get-Text -Key $(if ($context.Source -eq 'Agent') { 'top.agent' } else { 'top.remote' }) -Arguments @{ name = $context.TargetHost }
        $ui.RemoteBadge.ToolTip = Get-Text -Key 'top.remoteTip' -Arguments @{ target = $(if ($context.TargetIP) { '{0} ({1})' -f $context.TargetHost, $context.TargetIP } else { $context.TargetHost }) }
    }
}

function Set-SystemHeader {
    param([Parameter(Mandatory)]$Info)
    $ui = $script:UI
    Update-RemoteView
    $Info = Get-HeaderInfo -Info $Info

    $computer = Get-ComputerHeaderText -Info $Info
    Set-TextWithTooltip $ui.ComputerNameText $computer.Title
    Set-TextWithTooltip $ui.ComputerSubText $computer.Detail
    Set-TextWithTooltip $ui.ComputerJoinText $computer.Join
    $windows = Get-WindowsHeaderText -Info $Info
    Set-TextWithTooltip $ui.WindowsText $windows.Title
    Set-TextWithTooltip $ui.WindowsSubText $windows.Detail
    $network = Get-NetworkHeaderText -Info $Info
    Set-TextWithTooltip $ui.IpText $network.Title
    Set-TextWithTooltip $ui.GatewayText $network.Detail

    # Battery: charge + power state only (health comes with the battery check later)
    $battery = $Info.Battery
    if ($battery -and $battery.Present) {
        $ui.BatteryText.Text = '{0}%' -f $battery.Percent
        Set-TextWithTooltip $ui.BatterySubText $(if ($battery.State) { Get-Text -Key "battery.$($battery.State)" } else { '' })
    }
    elseif ($battery) {
        $ui.BatteryText.Text = Get-Text -Key 'header.batteryNone'
        $ui.BatterySubText.Text = Get-Text -Key 'header.batteryNoneDetail'
    }
    elseif ($Info.BatteryError) {
        $ui.BatteryText.Text = Get-Text -Key 'header.readError'
        $ui.BatterySubText.Text = ''
    }
    else {
        $ui.BatteryText.Text = Get-Text -Key 'header.loading'
        $ui.BatterySubText.Text = ''
    }

    $ui.DisksPanel.Children.Clear()
    foreach ($disk in @($Info.disks | Where-Object { $_ })) {    # $null while still reading
        [void]$ui.DisksPanel.Children.Add((New-DiskRow -Disk $disk))
    }
    if ($ui.DisksPanel.Children.Count -eq 0) {
        $note = New-Object Windows.Controls.TextBlock
        $note.FontSize = 12
        $note.TextWrapping = 'Wrap'
        $note.Text = Get-Text -Key $(if ($Info.diskError) { 'header.diskError' } elseif ($null -eq $Info.disks) { 'header.loading' } else { 'header.diskNone' })
        if ($Info.diskError) { $note.ToolTip = $Info.diskError }
        $note.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextSecondaryBrush')
        [void]$ui.DisksPanel.Children.Add($note)
    }
}

function Set-AdminBadge {
    $ui = $script:UI
    $isAdmin = Test-IsAdmin
    $key = if ($isAdmin -and -not $script:ViewOnlyMode) { 'OK' } else { 'Warning' }
    $textKey = if ($script:ViewOnlyMode) { 'top.viewOnly' } elseif ($isAdmin) { 'top.admin' } else { 'top.notAdmin' }
    $ui.AdminText.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, $textKey)
    $ui.AdminBadge.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, "${key}SoftBrush")
    $ui.AdminText.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, "${key}Brush")
    $ui.AdminIcon.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, "${key}Brush")
}

# ============================================================================
#  Result cards
# ============================================================================
# The terms of the current language (glossary.<id>.terms) as one regex, and their tooltips (glossary.<id>.tip).
function Get-Glossary {
    if ($script:Glossary) { return $script:Glossary }
    $ids = @{}
    foreach ($key in @($script:Strings.Keys)) {
        if ($key -notmatch '^glossary\.(.+)\.terms$') { continue }
        $id = $Matches[1]
        foreach ($term in @($script:Strings[$key])) { $ids[$term.ToLowerInvariant()] = @{ Id = $id; Term = $term } }
    }
    # Longest first ("Windows Firewall" before "firewall"). Acronyms keep their case: BITS is a service, bits are not.
    $patterns = foreach ($entry in @($ids.Values | Sort-Object { $_.Term.Length } -Descending)) {
        $escaped = [regex]::Escape($entry.Term)
        if ($entry.Term -ceq $entry.Term.ToUpperInvariant()) { "(?-i:$escaped)" } else { $escaped }
    }
    $script:Glossary = @{
        Ids   = $ids
        Regex = [regex]::new('(?<![\p{L}\p{N}_])(?:' + ($patterns -join '|') + ')(?![\p{L}\p{N}_])', 'IgnoreCase, CultureInvariant')
    }
    return $script:Glossary
}

# Cuts a text into parts; a technical term becomes a part with its Tip. Each term only the first time, to keep it calm.
function Split-TermText {
    param([string]$Text)
    if (-not $Text) { return }
    $glossary = Get-Glossary
    $seen = @{}
    $position = 0
    foreach ($match in $glossary.Regex.Matches($Text)) {
        $id = $glossary.Ids[$match.Value.ToLowerInvariant()].Id
        if ($seen[$id]) { continue }
        $seen[$id] = $true
        if ($match.Index -gt $position) { [pscustomobject]@{ Text = $Text.Substring($position, $match.Index - $position); Tip = $null } }
        [pscustomobject]@{ Text = $match.Value; Tip = Get-Text -Key "glossary.$id.tip" }
        $position = $match.Index + $match.Length
    }
    if ($position -lt $Text.Length) { [pscustomobject]@{ Text = $Text.Substring($position); Tip = $null } }
}

function Get-TermUnderline {
    if (-not $script:TermUnderline) {
        $pen = New-Object Windows.Media.Pen ([Windows.Media.SolidColorBrush][Windows.Media.Color]::FromRgb(0x80, 0x80, 0x80)), 1
        $pen.DashStyle = [Windows.Media.DashStyles]::Dot
        $line = New-Object Windows.TextDecoration
        $line.Location = 'Underline'
        $line.Pen = $pen
        $script:TermUnderline = New-Object Windows.TextDecorationCollection
        $script:TermUnderline.Add($line)
    }
    return , $script:TermUnderline      # the comma: PowerShell would otherwise unroll the one-item collection
}

# Fills a TextBlock or Span: plain text, with a dotted underline and a tooltip on every technical term.
function Set-TermInlines {
    param([Parameter(Mandatory)]$Inlines, [string]$Text)
    $Inlines.Clear()
    foreach ($part in @(Split-TermText -Text $Text)) {
        $run = New-Object Windows.Documents.Run $part.Text
        if ($part.Tip) {
            $run.ToolTip = $part.Tip
            $run.TextDecorations = Get-TermUnderline
            $run.Cursor = [Windows.Input.Cursors]::Help
        }
        [void]$Inlines.Add([Windows.Documents.Inline]$run)
    }
}

# Problem cards always show "Why it matters" / "What to do next"; a passed or Info card when it is expanded,
# so a long list of OK cards stays short.
function Set-CardHintsVisible {
    param([Parameter(Mandatory)]$Card, [bool]$Expanded)
    $show = $Expanded -or $Card.Tag.Severity -in 'Critical', 'Warning', 'Unknown'
    $Card.FindName('HintPanel').Visibility = if ($show) { 'Visible' } else { 'Collapsed' }
}

function New-StepRow {
    param([int]$Number, [string]$Text)

    $grid = New-Object Windows.Controls.Grid
    $grid.Margin = [Windows.Thickness]::new(0, 0, 0, 7)
    foreach ($width in @([Windows.GridLength]::Auto, [Windows.GridLength]::new(1, 'Star'))) {
        $column = New-Object Windows.Controls.ColumnDefinition
        $column.Width = $width
        $grid.ColumnDefinitions.Add($column)
    }

    $badge = New-Object Windows.Controls.Border
    $badge.Width = 22
    $badge.Height = 22
    $badge.CornerRadius = [Windows.CornerRadius]::new(11)
    $badge.VerticalAlignment = 'Top'
    $badge.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, 'Surface2Brush')

    $num = New-Object Windows.Controls.TextBlock
    $num.Text = [string]$Number
    $num.FontSize = 11
    $num.FontWeight = [Windows.FontWeights]::SemiBold
    $num.HorizontalAlignment = 'Center'
    $num.VerticalAlignment = 'Center'
    $badge.Child = $num

    $body = New-Object Windows.Controls.TextBlock
    Set-TermInlines -Inlines $body.Inlines -Text $Text
    $body.TextWrapping = 'Wrap'
    $body.Margin = [Windows.Thickness]::new(10, 2, 0, 0)
    [Windows.Controls.Grid]::SetColumn($body, 1)

    [void]$grid.Children.Add($badge)
    [void]$grid.Children.Add($body)
    return $grid
}

function New-ResultCard {
    param([Parameter(Mandatory)]$Result)

    $card = [Windows.Markup.XamlReader]::Parse($script:CardXamlText)
    $card.Tag = $Result
    $sev = $Result.Severity

    # Severity colouring and label
    $card.FindName('Stripe').SetResourceReference([Windows.Controls.Border]::BackgroundProperty, "${sev}Brush")
    $card.FindName('IconHost').SetResourceReference([Windows.Controls.Border]::BackgroundProperty, "${sev}SoftBrush")
    $card.FindName('SeverityPill').SetResourceReference([Windows.Controls.Border]::BackgroundProperty, "${sev}SoftBrush")
    $icon = $card.FindName('SeverityIcon')
    $icon.Text = $script:SeverityGlyph[$sev]
    $icon.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, "${sev}Brush")
    $pill = $card.FindName('SeverityText')
    $pill.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, "severity.$sev")
    $pill.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, "${sev}Brush")

    # "What's wrong" reads oddly on a passed check
    if ($sev -in 'OK', 'Info') {
        $card.FindName('DetailsCaption').SetResourceReference([Windows.Controls.TextBlock]::TextProperty, 'card.whatChecked')
    }

    # LIVE / MOCK badge
    $source = $Result.Source.ToLower()
    $sourceBrush = if ($Result.Source -eq 'Live') { 'AccentBrush' } else { 'TextTertiaryBrush' }
    $badge = $card.FindName('SourceBadge')
    $badge.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty, $sourceBrush)
    $badge.SetResourceReference([Windows.FrameworkElement]::ToolTipProperty, "badge.${source}Tip")
    $badgeText = $card.FindName('SourceText')
    $badgeText.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, "badge.$source")
    $badgeText.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $sourceBrush)

    # Command + Copy (the command itself is the same in every language)
    if ($Result.Command) {
        $card.FindName('CommandText').Text = $Result.Command
        if (-not $Result.CanFix) {
            $card.FindName('CommandCaption').SetResourceReference([Windows.Controls.TextBlock]::TextProperty, 'card.commandCheck')
        }
        $copy = $card.FindName('CopyButton')
        $copy.Tag = @{ Text = $Result.Command; Label = $card.FindName('CopyLabel') }
        $copy.add_Click({
            param($sender, $e)
            Invoke-UiAction {
                Set-ClipboardText -Text $sender.Tag.Text
                Show-CopiedFeedback -Label $sender.Tag.Label -TextKey 'card.copy'
            }
        })
    }
    else {
        $card.FindName('CommandSection').Visibility = 'Collapsed'
    }

    # Fixes: real ones from the allowlist (src\fixes), only on LIVE cards with a problem they apply to.
    # Demo cards (hidden -Demo mode) never get fix buttons.
    $fixButtons = $card.FindName('FixButtons')
    $fixButtons.Children.Remove($card.FindName('FixButton'))     # template placeholder
    $hasButtons = $false
    if ($Result.Source -eq 'Live') {
        $first = $true
        foreach ($fix in @(Get-OfferedFixes -Result $Result)) {
            [void]$fixButtons.Children.Add((New-FixButton -Fix $fix -ResultId $Result.Id -Accent:$first))
            $first = $false
            $hasButtons = $true
        }
        # "Drive C: is filling up": the panel with programs and cleanup; any other drive: the read-only folder list
        if (Test-DiskUsageOffered -Result $Result) {
            [void]$fixButtons.Children.Add((New-DiskUsageButton -Drive $Result.TextArgs.drive))
            $hasButtons = $true
        }
        elseif (Test-SpaceOffered -Result $Result) {
            [void]$fixButtons.Children.Add((New-SpaceButton -Drive $Result.TextArgs.drive))
            $hasButtons = $true
        }
        $detailsKind = Get-DetailsKind -Result $Result
        if ($detailsKind) {
            [void]$fixButtons.Children.Add((New-DetailsButton -Kind $detailsKind))
            $hasButtons = $true
        }
    }
    elseif ($Result.Source -eq 'Agent') {
        # only the fixes: "What's using space" and the details lists read this PC
        $first = $true
        foreach ($fix in @(Get-OfferedFixes -Result $Result)) {
            [void]$fixButtons.Children.Add((New-FixButton -Fix $fix -ResultId $Result.Id -Accent:$first))
            $first = $false
            $hasButtons = $true
        }
    }
    # another PC's "Drive C: is filling up": the sizes that scan brought along, without any button that acts
    if ($Result.Source -in 'Remote', 'Agent' -and (Test-DiskUsageOffered -Result $Result)) {
        [void]$fixButtons.Children.Add((New-DiskUsageButton -Drive $Result.TextArgs.drive))
        $hasButtons = $true
    }
    $outcome = if ($Result.Source -in 'Live', 'Mock') { $script:FixOutcomes[$Result.Id] } elseif ($Result.Source -eq 'Agent') { $script:AgentFixOutcomes[$Result.Id] }
    if ($outcome) {
        $status = $card.FindName('FixStatus')
        $status.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, "fix.outcome.$outcome")
        $status.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $script:OutcomeBrush[$outcome])
    }
    if (-not $hasButtons) { $fixButtons.Visibility = 'Collapsed' }
    if (-not $hasButtons -and -not $outcome) { $card.FindName('FixRow').Visibility = 'Collapsed' }

    # Expand / collapse on header click
    $header = $card.FindName('HeaderArea')
    $header.Tag = $card
    $header.add_MouseLeftButtonUp({
        param($sender, $e)
        Invoke-UiAction { Switch-CardExpanded -Card $sender.Tag }
    })

    Update-ResultCardText -Card $card
    Set-CardHintsVisible -Card $card -Expanded $false
    return $card
}

# Fills the language-dependent texts of a card; called again on every language switch.
function Update-ResultCardText {
    param([Parameter(Mandatory)]$Card)
    $result = $Card.Tag

    Set-TermInlines -Inlines $Card.FindName('TitleText').Inlines -Text (Get-ResultText -Result $result -Field 'title')
    $Card.FindName('CategoryRun').Text = Get-CategoryText -Result $result
    Set-TermInlines -Inlines $Card.FindName('SummarySpan').Inlines -Text (Get-ResultText -Result $result -Field 'summary')
    Set-TermInlines -Inlines $Card.FindName('HintWhySpan').Inlines -Text (Get-ResultText -Result $result -Field 'whyLine')
    Set-TermInlines -Inlines $Card.FindName('HintNextSpan').Inlines -Text (Get-ResultText -Result $result -Field 'next')
    Set-TermInlines -Inlines $Card.FindName('DetailsText').Inlines -Text (Get-ResultText -Result $result -Field 'details')
    $why = Get-ResultText -Result $result -Field 'why'
    Set-TermInlines -Inlines $Card.FindName('WhyText').Inlines -Text $why
    $Card.FindName('WhySection').Visibility = if ($why) { 'Visible' } else { 'Collapsed' }

    $stepsPanel = $Card.FindName('StepsPanel')
    $stepsPanel.Children.Clear()
    $n = 0
    foreach ($step in @(Get-ResultText -Result $result -Field 'steps' | Where-Object { $_ })) {
        $n++
        [void]$stepsPanel.Children.Add((New-StepRow -Number $n -Text $step))
    }
    $Card.FindName('StepsSection').Visibility = if ($n -gt 0) { 'Visible' } else { 'Collapsed' }
}

function Switch-CardExpanded {
    param([Parameter(Mandatory)]$Card)

    $details = $Card.FindName('Details')
    $expand = $details.Visibility -ne 'Visible'
    $duration = [Windows.Duration]::new([TimeSpan]::FromMilliseconds(180))
    $ease = New-Object Windows.Media.Animation.CubicEase
    $ease.EasingMode = 'EaseOut'

    $rotate = [Windows.Media.Animation.DoubleAnimation]::new($(if ($expand) { 180 } else { 0 }), $duration)
    $rotate.EasingFunction = $ease
    $Card.FindName('Chevron').RenderTransform.BeginAnimation([Windows.Media.RotateTransform]::AngleProperty, $rotate)
    Set-CardHintsVisible -Card $Card -Expanded $expand

    if ($expand) {
        $details.Visibility = 'Visible'
        $fade = [Windows.Media.Animation.DoubleAnimation]::new(0, 1, $duration)
        $fade.EasingFunction = $ease
        $details.BeginAnimation([Windows.UIElement]::OpacityProperty, $fade)
    }
    else {
        $details.Visibility = 'Collapsed'
    }
}

# ============================================================================
#  Results list, counters and filter
# ============================================================================
function Set-EmptyState {
    param([bool]$Visible, [string]$State, [hashtable]$Arguments)
    $ui = $script:UI
    $ui.EmptyState.Visibility = if ($Visible) { 'Visible' } else { 'Collapsed' }
    if ($State) {
        $ui.EmptyTitle.Text = Get-Text -Key "list.${State}Title" -Arguments $Arguments
        $ui.EmptyText.Text = Get-Text -Key "list.${State}Text" -Arguments $Arguments
    }
}

function Show-ScanResults {
    param([object[]]$Results)
    $ui = $script:UI

    $ui.ResultsPanel.Children.Clear()
    foreach ($result in $Results) {
        [void]$ui.ResultsPanel.Children.Add((New-ResultCard -Result $result))
    }
    foreach ($sev in $script:Severities) {
        $ui["${sev}Count"].Text = [string]@($Results | Where-Object { (Get-CounterSeverity $_.Severity) -eq $sev }).Count
    }
    $script:HealthScore = Get-HealthScore -Results $Results      # after a scan and after every fix (cards re-shown)
    Update-HealthScore
    Set-ResultFilter -Severity ''
    Initialize-ToolsPanel      # some tools depend on scan results (e.g. the update cache size)
    Update-BatchButton
}

function Clear-ScanResults {
    $ui = $script:UI
    $ui.ResultsPanel.Children.Clear()
    foreach ($sev in $script:Severities) { $ui["${sev}Count"].Text = [string][char]0x2013 }
    $script:HealthScore = $null
    Update-HealthScore
    Set-ResultFilter -Severity ''
    Update-BatchButton
}

# The health score panel above the counters; also re-run on a language switch.
function Update-HealthScore {
    $ui = $script:UI
    if (-not $ui -or -not $ui.HealthScoreText) { return }
    if ($null -eq $script:HealthScore) {
        $ui.HealthScoreText.Text = [string][char]0x2013
        $ui.HealthEmoji.Text = ''
        $ui.HealthVerdict.Text = Get-Text -Key 'health.none'
        $ui.HealthScoreText.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')
        return
    }
    $grade = Get-HealthGrade -Score $script:HealthScore
    $ui.HealthScoreText.Text = [string]$script:HealthScore
    $ui.HealthEmoji.Text = $grade.Emoji
    $ui.HealthVerdict.Text = Get-Text -Key $grade.TextKey
    foreach ($element in $ui.HealthScoreText, $ui.HealthEmoji) {
        $element.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $grade.Brush)
    }
}

function Set-ResultFilter {
    param([string]$Severity = '')
    $ui = $script:UI
    $script:ActiveFilter = $Severity

    foreach ($card in $ui.ResultsPanel.Children) {
        $visible = (-not $Severity) -or ((Get-CounterSeverity $card.Tag.Severity) -eq $Severity)
        $card.Visibility = if ($visible) { 'Visible' } else { 'Collapsed' }
    }
    foreach ($sev in $script:Severities) {
        $button = $ui["Filter$sev"]
        $active = $sev -eq $Severity
        $button.SetResourceReference([Windows.Controls.Control]::BorderBrushProperty, $(if ($active) { "${sev}Brush" } else { 'StrokeBrush' }))
        $button.SetResourceReference([Windows.Controls.Control]::BackgroundProperty, $(if ($active) { 'Surface2Brush' } else { 'SurfaceBrush' }))
    }
    Update-ResultsSummary
    Show-ResultsTop
}

# ============================================================================
#  Page layout and scrolling
# ============================================================================
# The window width decides the layout: scan panel next to the page or on top of it, overview tiles in one row or more.
function Get-PageLayout {
    param([double]$Width)
    @{ SingleColumn = $Width -lt $script:SingleColumnBelow; CompactHeader = $Width -lt $script:CompactHeaderBelow }
}

function Set-PageLayout {
    param([double]$Width)
    $layout = Get-PageLayout -Width $Width
    $ui = $script:UI
    $old = $script:PageLayout
    if (-not $old -or $old.SingleColumn -ne $layout.SingleColumn) {
        $panel = $ui.ScanPanel
        if ($layout.SingleColumn) {
            [void]$ui.MainArea.Children.Remove($panel)
            $panel.Margin = [Windows.Thickness]::new(0)
            $ui.NarrowScanHost.Child = $panel
            $ui.NarrowScanHost.Visibility = 'Visible'
        }
        elseif ($old) {
            $ui.NarrowScanHost.Child = $null
            $ui.NarrowScanHost.Visibility = 'Collapsed'
            $panel.Margin = [Windows.Thickness]::new(0, 0, 0, 20)
            [void]$ui.MainArea.Children.Add($panel)
        }
        $ui.ScanColumn.Width = [Windows.GridLength]::new($(if ($layout.SingleColumn) { 0 } else { 310 }))
        $ui.GapColumn.Width = [Windows.GridLength]::new($(if ($layout.SingleColumn) { 0 } else { 14 }))
        # the buttons of the top bar go under the title
        [Windows.Controls.Grid]::SetRow($ui.TopActions, $(if ($layout.SingleColumn) { 1 } else { 0 }))
        [Windows.Controls.Grid]::SetColumn($ui.TopActions, $(if ($layout.SingleColumn) { 0 } else { 2 }))
        [Windows.Controls.Grid]::SetColumnSpan($ui.TopActions, $(if ($layout.SingleColumn) { 3 } else { 1 }))
        $ui.TopActions.Margin = [Windows.Thickness]::new(0, $(if ($layout.SingleColumn) { 10 } else { 0 }), 0, 0)
    }
    if (-not $old -or $old.CompactHeader -ne $layout.CompactHeader) {
        $widths = if ($layout.CompactHeader) { 1, 1, 0, 0, 0 } else { 1, 1, 1, 0.8, 1.5 }
        for ($i = 0; $i -lt 5; $i++) { $ui.HeaderGrid.ColumnDefinitions[$i].Width = [Windows.GridLength]::new($widths[$i], 'Star') }
        # name, row, column, span
        $tiles = if ($layout.CompactHeader) {
            @(@('TileComputer', 0, 0, 1), @('TileWindows', 0, 1, 1), @('TileNetwork', 1, 0, 1), @('TileBattery', 1, 1, 1), @('TileDisks', 2, 0, 2))
        }
        else {
            @(@('TileComputer', 0, 0, 1), @('TileWindows', 0, 1, 1), @('TileNetwork', 0, 2, 1), @('TileBattery', 0, 3, 1), @('TileDisks', 0, 4, 1))
        }
        foreach ($tile in $tiles) {
            $element = $ui[$tile[0]]
            [Windows.Controls.Grid]::SetRow($element, $tile[1])
            [Windows.Controls.Grid]::SetColumn($element, $tile[2])
            [Windows.Controls.Grid]::SetColumnSpan($element, $tile[3])
            $top = if ($tile[1] -gt 0) { 12 } else { 0 }
            if ($element -is [Windows.Controls.Border]) {
                $element.BorderThickness = [Windows.Thickness]::new($(if ($tile[2] -gt 0) { 1 } else { 0 }), 0, 0, 0)
                $element.Margin = [Windows.Thickness]::new(0, $top, 0, 0)
            }
        }
    }
    $script:PageLayout = $layout
}

# After a filter or "Fix all": the start of the results. With one column the scan panel comes first, so past it.
function Show-ResultsTop {
    $ui = $script:UI
    if ($script:PageLayout -and $script:PageLayout.SingleColumn) {
        $ui.PageScroll.UpdateLayout()
        $ui.PageScroll.ScrollToVerticalOffset($ui.FilterCritical.TransformToAncestor($ui.PageContent).Transform([Windows.Point]::new(0, 0)).Y)
    }
    else { $ui.PageScroll.ScrollToTop() }
}

# The wheel moves the page from anywhere. Only over a scan panel whose content does not fit it moves that content.
function Get-WheelViewer {
    $ui = $script:UI
    if ($ui.ScanScroll -and $ui.ScanScroll.IsMouseOver -and $ui.ScanScroll.ScrollableHeight -gt 0) { return $ui.ScanScroll }
    $ui.PageScroll
}

# Where one wheel movement should take the page. A notch is 120; Windows' setting is in lines, -1 = one screen at a time.
function Get-WheelScrollTarget {
    param([double]$From, [int]$Delta, [double]$Max, [double]$Viewport, [int]$Lines = [Windows.SystemParameters]::WheelScrollLines)
    $notch = if ($Lines -lt 0) { $Viewport } else { $Lines * $script:WheelLinePixels }
    [math]::Max([double]0, [math]::Min($Max, $From - $notch * $Delta / 120))
}

# One animation step towards the target: a part of the way, and the last pixel exactly.
function Get-NextScrollOffset {
    param([double]$Current, [double]$Target)
    if ([math]::Abs($Target - $Current) -lt 1) { return $Target }
    $Current + ($Target - $Current) * 0.35
}

# Taken on the way down (Preview): a card's command box has a scroll area of its own that would keep the wheel.
function Invoke-PageWheel {
    param([int]$Delta)
    $page = Get-WheelViewer
    $running = $script:PageScrollTimer.IsEnabled -and $script:PageScrollViewer -eq $page
    $from = if ($running) { $script:PageScrollTarget } else { $page.VerticalOffset }
    $script:PageScrollTarget = Get-WheelScrollTarget -From $from -Delta $Delta -Max $page.ScrollableHeight -Viewport $page.ViewportHeight
    if (-not $running) {
        $script:PageScrollViewer = $page
        $script:PageScrollLast = $page.VerticalOffset
        $script:PageScrollBefore = $page.VerticalOffset
        $script:PageScrollTimer.Start()
    }
}

# Counts on from the position it asked for, not from the page's own value, which can be a step behind.
function Step-PageScroll {
    $page = $script:PageScrollViewer
    # The scrollbar, the keyboard or the program moved the page in the meantime: they win. The page may still be one step behind.
    $now = $page.VerticalOffset
    if ([math]::Abs($now - $script:PageScrollLast) -gt 2 -and [math]::Abs($now - $script:PageScrollBefore) -gt 2) { $script:PageScrollTimer.Stop(); return }
    $target = [math]::Min($script:PageScrollTarget, $page.ScrollableHeight)       # a card may have collapsed meanwhile
    $next = Get-NextScrollOffset -Current $script:PageScrollLast -Target $target
    $page.ScrollToVerticalOffset($next)
    $script:PageScrollBefore = $script:PageScrollLast
    $script:PageScrollLast = $next
    if ($next -eq $target) { $script:PageScrollTimer.Stop() }
}

# Subtitle, "Show all" and the empty-state panel for the current list and filter.
function Update-ResultsSummary {
    $ui = $script:UI
    $severity = $script:ActiveFilter
    $total = $ui.ResultsPanel.Children.Count
    $shown = @($ui.ResultsPanel.Children | Where-Object { $_.Visibility -eq 'Visible' }).Count
    $severityArgs = @{ severity = "@severity.$severity"; shown = $shown; total = $total }

    $ui.ShowAllButton.Visibility = if ($severity) { 'Visible' } else { 'Collapsed' }
    if ($script:IsScanning) {
        $ui.ResultsSubtitle.Text = ''
        Set-EmptyState -Visible $true -State 'scanning'
    }
    elseif ($total -eq 0) {
        $ui.ResultsSubtitle.Text = ''
        Set-EmptyState -Visible $true -State 'noResults'
    }
    elseif ($severity) {
        $ui.ResultsSubtitle.Text = Get-Text -Key 'list.filtered' -Arguments $severityArgs
        Set-EmptyState -Visible ($shown -eq 0) -State 'filterEmpty' -Arguments $severityArgs
    }
    else {
        $ui.ResultsSubtitle.Text = Get-Text -Key 'list.count' -Arguments @{ total = $total }
        $context = if ($script:LastScan) { $script:LastScan.Context }
        if ($context -and $context.Source -ne 'Local') { $ui.ResultsSubtitle.Text = Get-Text -Key 'list.remote' -Arguments @{ total = $total; name = $context.TargetHost; ip = [string]$context.TargetIP } }
        Set-EmptyState -Visible $false
    }
}

function Switch-ResultFilter {
    param([Parameter(Mandatory)][string]$Severity)
    if (-not $script:LastScan) { return }
    if ($script:ActiveFilter -eq $Severity) { Set-ResultFilter -Severity '' }
    else { Set-ResultFilter -Severity $Severity }
}

# ============================================================================
#  Scan (simulated, driven by a DispatcherTimer so the UI never blocks)
# ============================================================================
function Get-SelectedScanMode {
    if ($script:UI.FullRadio.IsChecked) { 'Full' } else { 'Quick' }
}

function Update-ModeHint {
    $mode = Get-SelectedScanMode
    $count = @(Get-ScanChecks -Mode $mode).Count
    $script:UI.ModeHint.Text = Get-Text -Key "scan.hint$mode" -Arguments @{ count = $count }
}

function Update-ProfileHint {
    $script:UI.ProfileHint.Text = Get-Text -Key "profile.hint.$script:Profile"
}

# Home / Work changes only how some findings are rated (encryption, domain / Entra) and which tools
# are offered (group policy). Results already on screen are re-rated from the facts of the last scan.
function Switch-Profile {
    param([Parameter(Mandatory)][ValidateSet('home', 'work')][string]$Name)
    if ($Name -eq $script:Profile) { return }
    $script:Profile = $Name
    Save-Settings
    Write-Log "PC profile switched to $Name."
    Update-ProfileHint
    Initialize-ToolsPanel
    if ($script:LastScan -and -not $script:IsScanning) {
        $remote = $script:LastScan.Context -and $script:LastScan.Context.Source -ne 'Local'
        $store = if ($remote) { $script:RemoteCheckFacts } else { $script:CheckFacts }
        foreach ($check in @($script:CheckRegistry | Where-Object { $_.ProfileAware })) {
            if (-not $store.ContainsKey($check.Id)) { continue }
            $evaluate = $check.Evaluate
            $facts = $store[$check.Id]
            $results = @(& $evaluate $facts)
            foreach ($result in $results) {
                $result | Add-Member -NotePropertyName ProducedBy -NotePropertyValue $check.Id -Force
                if ($remote) { $result.Source = $script:LastScan.Context.Source }
            }
            Update-CategoryResults -CheckId $check.Id -Results $results
        }
        $script:LastScan.Profile = $Name
    }
}

# A button under the scan panel, from a module (the remote module adds two). It looks like the window's own, follows
# the language, can be found by name ($script:UI.<Name>), and is enabled only while nothing is scanning or fixing.
function Add-ScanPanelButton {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][int]$Glyph, [Parameter(Mandatory)][string]$TextKey, [Parameter(Mandatory)][scriptblock]$OnClick)
    $ui = $script:UI
    $icon = New-Object Windows.Controls.TextBlock
    $icon.Text = [string][char]$Glyph
    $icon.Style = $ui.Root.FindResource('IconText')
    $icon.Margin = '0,0,8,0'
    $label = New-Object Windows.Controls.TextBlock
    $label.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, $TextKey)
    $content = New-Object Windows.Controls.StackPanel
    $content.Orientation = 'Horizontal'
    [void]$content.Children.Add($icon)
    [void]$content.Children.Add($label)
    $button = New-Object Windows.Controls.Button
    $button.Name = $Name
    $button.Margin = '0,8,0,0'
    $button.HorizontalContentAlignment = 'Center'
    $button.Content = $content
    $button.add_Click($OnClick)
    [void]$ui.ExtraActionsPanel.Children.Add($button)
    $ui[$Name] = $button
    Update-ScanButton
    $button
}

function Update-ScanButton {
    $ui = $script:UI
    $permitted = [bool]$ui.PermissionCheck.IsChecked
    $ui.ScanButton.IsEnabled = $permitted -and -not $script:IsScanning -and -not $script:FixInProgress
    foreach ($button in @($ui.ExtraActionsPanel.Children)) { $button.IsEnabled = -not $script:IsScanning -and -not $script:FixInProgress }
    $ui.PermissionHint.Visibility = if ($permitted) { 'Collapsed' } else { 'Visible' }
}

function Update-CopyTicketButton {
    $ui = $script:UI
    $hasContent = ($null -ne $script:LastScan) -or $script:FixHistory.Count -gt 0
    $ui.CopyTicketButton.IsEnabled = $hasContent -and -not $script:IsScanning -and -not $script:FixInProgress
    $ui.SaveReportButton.IsEnabled = $ui.CopyTicketButton.IsEnabled
}

# The progress line under the scan button; kept as key + arguments so it can be re-rendered.
function Set-ScanStatus {
    param([string]$Key, [hashtable]$Arguments)
    $script:ScanStatus = @{ Key = $Key; Arguments = $Arguments }
    Update-ScanStatusText
}

function Update-ScanStatusText {
    $status = $script:ScanStatus
    $script:UI.ScanStepText.Text = if ($status) { Get-Text -Key $status.Key -Arguments $status.Arguments } else { '' }
}

function Set-ScanUiState {
    param([bool]$Scanning)
    $ui = $script:UI
    $script:IsScanning = $Scanning
    # the scan on screen now describes another PC than before
    if ((-not (Test-ScanIsThisPc)) -ne [bool]$script:HeaderShowsTarget) {
        Set-SystemHeader -Info (Get-SystemInfo)
        Initialize-ToolsPanel
    }

    $ui.PermissionCheck.IsEnabled = -not $Scanning
    $ui.QuickRadio.IsEnabled = -not $Scanning
    $ui.FullRadio.IsEnabled = -not $Scanning
    $ui.ProfileHome.IsEnabled = -not $Scanning
    $ui.ProfileWork.IsEnabled = -not $Scanning
    $buttonKey = if ($Scanning) { 'scan.scanning' } elseif ($script:LastScan) { 'scan.again' } else { 'scan.button' }
    $ui.ScanButtonText.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, $buttonKey)
    if ($Scanning) { $ui.ProgressArea.Visibility = 'Visible' }
    Update-ScanButton
    Update-CopyTicketButton
    Update-FixButtonsEnabled
}

function Start-Scan {
    if ($script:IsScanning) { return }
    $transport = Get-ScanTransport
    if ($transport.Source -eq 'Local' -and -not $script:UI.PermissionCheck.IsChecked) { return }
    $context = & $transport.Open
    # Whatever made the transport: a scan of another PC never starts without this check. A local scan never comes here.
    if ($transport.Source -ne 'Local' -or $context.Source -ne 'Local') {
        try {
            Assert-OperatorAuthorized -Context $context | Out-Null
            Assert-TargetConsent -Context $context
        }
        catch { $script:ScanTransport = New-LocalTransport; & $transport.Close; throw }
    }

    $mode = Get-SelectedScanMode
    $checks = Get-ScanChecks -Mode $mode
    $script:ScanState = @{
        Transport    = $transport
        Context      = $context
        Mode         = $mode
        Checks       = $checks
        Index        = 0
        SlotMs       = $script:MockScanDurationMs / $checks.Count   # time shown per quick check
        CheckStarted = $null
        Job          = $null
        Results      = New-Object System.Collections.Generic.List[object]
        Started      = Get-Date
    }
    $script:LastScan = $null
    $script:RemoteCheckFacts = @{}
    $script:AgentFixOutcomes = @{}

    Set-ScanUiState -Scanning $true
    Clear-ScanResults
    $script:UI.ScanProgress.Value = 0
    $script:UI.ScanPercentText.Text = '0%'
    Set-ScanStatus -Key 'scan.preparing'
    Set-ToolsResult      # a scan is a new action: the old Quick tools result goes away
    if ($script:BatchSummary) { $script:BatchSummary.Hidden = $true; Update-BatchResult }   # still in the ticket / report
    Hide-FixCompare      # before / after belongs to the scan it was made on

    Write-Log "Scan started: mode=$mode, checks=$($checks.Count), owner permission confirmed."
    $script:ScanTimer.Start()
}

function Add-CheckResults {
    param([Parameter(Mandatory)]$Check, [Parameter(Mandatory)][scriptblock]$Produce)
    $s = $script:ScanState
    try {
        foreach ($result in @(& $Produce)) {
            if ($null -eq $result) { continue }
            # which check made it: a re-check after a fix replaces exactly these cards
            $result | Add-Member -NotePropertyName ProducedBy -NotePropertyValue $Check.Id -Force
            if ($s.Context.Source -ne 'Local') { $result.Source = $s.Context.Source }
            $s.Results.Add($result)
        }
    }
    catch {
        $s.Results.Add((New-CheckFailedResult -CheckId $Check.Id -Id "$($Check.Id)-error" -PartKey "category.$($Check.Id)" -Message $_.Exception.Message -Command $Check.ManualCommand))
    }
}

# One timer tick (UI thread, must stay short). Quick checks run when their time slot is over;
# background checks are started, then polled until they finish or time out.
function Step-Scan {
    $s = $script:ScanState
    $ui = $script:UI
    $now = Get-Date
    $fraction = 0.0

    if ($s.Index -lt $s.Checks.Count) {
        $check = $s.Checks[$s.Index]
        if (-not $s.CheckStarted) {
            $s.CheckStarted = $now
            if ($check.Background) {
                $bg = $check.Background
                $s.Job = & $s.Transport.StartCheck $bg.Files $bg.Command (Get-BackgroundParameters -Background $bg)
            }
        }
        $checkMs = ($now - $s.CheckStarted).TotalMilliseconds
        $done = $false

        if ($check.Background) {
            $job = $s.Job
            $runningMs = & $s.Transport.GetRunningMs $job
            if ($job.Handle.IsCompleted) {
                $evaluate = $check.Evaluate
                $checkId = $check.Id
                $transport = $s.Transport
                Add-CheckResults -Check $check -Produce {
                    $facts = & $transport.Receive $job
                    # the local fixes read CheckFacts: another PC's facts must never reach them
                    if ($s.Context.Source -eq 'Local') { $script:CheckFacts[$checkId] = $facts } else { $script:RemoteCheckFacts[$checkId] = $facts }
                    & $evaluate $facts
                }
                Write-Log "Check '$($check.Id)' finished in $([int]$runningMs) ms (queued $([int]($checkMs - $runningMs)) ms)."
                $done = $true
            }
            elseif ($runningMs -gt $check.TimeoutMs -or $checkMs -gt $check.TimeoutMs + 30000) {
                & $s.Transport.Stop $job
                $s.Results.Add((New-CheckFailedResult -CheckId $check.Id -Id "$($check.Id)-timeout" -PartKey "category.$($check.Id)" -Message '@scan.timeout' -Command $check.ManualCommand))
                $done = $true
            }
            else {
                $fraction = [math]::Min(0.95, $runningMs / $check.TimeoutMs * 2)   # most finish in under half the limit
            }
        }
        elseif ($checkMs -ge $s.SlotMs) {
            $run = $check.Run
            Add-CheckResults -Check $check -Produce { & $run }
            $done = $true
        }
        else {
            $fraction = $checkMs / $s.SlotMs
        }

        if ($done) {
            $s.Index++
            $s.CheckStarted = $null
            $s.Job = $null
        }
    }

    if ($s.Index -ge $s.Checks.Count) {
        $script:ScanTimer.Stop()
        Complete-Scan
        return
    }

    $pct = [math]::Min(99, [math]::Floor(100 * ($s.Index + $fraction) / $s.Checks.Count))
    $ui.ScanProgress.Value = $pct
    $ui.ScanPercentText.Text = "$pct%"
    # A background check can wait in the worker queue behind the start-up header read (cold modules).
    $queued = $s.Job -and -not $s.Job.State.Started -and ($now - $s.Job.Submitted).TotalMilliseconds -gt 500
    $statusKey = if ($queued) { 'scan.waiting' } else { 'scan.step' }
    Set-ScanStatus -Key $statusKey -Arguments @{ current = $s.Index + 1; total = $s.Checks.Count; check = "@checks.$($s.Checks[$s.Index].Id)" }
}

function Complete-Scan {
    $s = $script:ScanState
    $ui = $script:UI
    $sorted = Sort-ScanResults -Results $s.Results.ToArray()
    $finished = Get-Date
    & $s.Transport.Close

    $script:LastScan = [pscustomobject]@{
        Context  = $s.Context
        Mode     = $s.Mode
        Started  = $s.Started
        Finished = $finished
        Results  = $sorted
        Profile  = $script:Profile
    }

    $ui.ScanProgress.Value = 100
    $ui.ScanPercentText.Text = '100%'
    Set-ScanStatus -Key 'scan.done' -Arguments @{ checks = $s.Checks.Count; findings = $sorted.Count; seconds = [math]::Round(($finished - $s.Started).TotalSeconds, 1) }

    $script:IsScanning = $false
    if ($s.Context.Source -ne 'Local') {
        Complete-RemoteScan -State $s -Results $sorted
        $script:ScanTransport = New-LocalTransport        # the next scan is of this PC again
    }
    Set-SystemHeader -Info (Get-SystemInfo)   # the Disk / Network checks refreshed the live values
    Show-ScanResults -Results $sorted
    if (-not $script:HeaderJob -and -not $script:DemoMode) { Start-HeaderJob }     # refresh computer / Windows / battery tiles
    Set-ScanUiState -Scanning $false

    $counts = foreach ($sev in $script:Severities + 'Info', 'Unknown') { '{0}={1}' -f $sev, @($sorted | Where-Object { $_.Severity -eq $sev }).Count }
    Write-Log "Scan finished: $($counts -join ', ')"
}

# ============================================================================
#  Actions: clipboard, ticket summary, fix, logs folder
# ============================================================================
function Set-ClipboardText {
    param([Parameter(Mandatory)][string]$Text)
    # The clipboard can be briefly locked by another app - retry a few times.
    for ($i = 1; $i -le 5; $i++) {
        try { [Windows.Clipboard]::SetText($Text); return }
        catch {
            if ($i -eq 5) { throw (Get-Text -Key 'error.clipboard' -Arguments @{ message = $_.Exception.Message }) }
            Start-Sleep -Milliseconds 60
        }
    }
}

# Shows "Copied!" for 1.5 s, then puts the label back on its (language-following) resource.
function Show-CopiedFeedback {
    param([Parameter(Mandatory)]$Label, [Parameter(Mandatory)][string]$TextKey)
    $Label.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, 'card.copied')
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(1500)
    $timer.Tag = @{ Label = $Label; TextKey = $TextKey }
    $timer.add_Tick({
        param($sender, $e)
        $sender.Stop()
        $sender.Tag.Label.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, $sender.Tag.TextKey)
    })
    $timer.Start()
}

function Get-TicketSummary {
    $info = Get-ContextInfo -Info (Get-SystemInfo)
    $scan = $script:LastScan
    $results = if ($scan) { @($scan.Results) } else { @() }
    $count = @{}
    foreach ($sev in $script:Severities) { $count[$sev] = @($results | Where-Object { (Get-CounterSeverity $_.Severity) -eq $sev }).Count }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add((Get-Text -Key 'ticket.header'))
    $scanContext = if ($scan) { $scan.Context }
    $isRemote = $scanContext -and $scanContext.Source -ne 'Local'
    if ($isRemote) { $lines.Add((Get-Text -Key 'ticket.remote' -Arguments @{ name = $scanContext.TargetHost; ip = [string]$scanContext.TargetIP; operator = $scanContext.OperatorUser; operatorPc = $scanContext.OperatorHost })) }
    $computer = Get-ComputerHeaderText -Info $info
    $lines.Add((Get-Text -Key 'ticket.computer' -Arguments @{ name = $computer.Title; detail = $computer.Detail; join = $computer.Join }))
    $windows = Get-WindowsHeaderText -Info $info
    $lines.Add((Get-Text -Key 'ticket.windows' -Arguments @{ windows = $(if ($windows.Detail) { '{0} ({1})' -f $windows.Title, $windows.Detail } else { $windows.Title }) }))
    $network = Get-NetworkHeaderText -Info $info
    $networkText = if ($network.Gateway) {
        Get-Text -Key 'ticket.networkValue' -Arguments @{ ip = $network.Title; gateway = $network.Gateway; conn = Get-ConnectionText -Facts $info.Network }
    }
    else { $network.Title }
    $lines.Add((Get-Text -Key 'ticket.network' -Arguments @{ network = $networkText }))
    if ($scan) {
        $lines.Add((Get-Text -Key 'ticket.scan' -Arguments @{ mode = "@mode.$($scan.Mode)"; time = $scan.Finished.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) }))
        $lines.Add((Get-Text -Key 'ticket.profile' -Arguments @{ profile = "@profile.$script:Profile" }))
        $lines.Add((Get-Text -Key 'ticket.result' -Arguments @{ critical = $count.Critical; warning = $count.Warning; ok = $count.OK }))
    }

    foreach ($sev in 'Critical', 'Warning', 'Unknown', 'Info') {
        $items = @($results | Where-Object { $_.Severity -eq $sev })
        if ($items.Count -eq 0) { continue }
        $lines.Add('')
        $lines.Add((Get-Text -Key "ticket.$($sev.ToLower())"))
        foreach ($r in $items) {
            $lines.Add((Get-Text -Key 'ticket.item' -Arguments @{
                        category = Get-CategoryText -Result $r
                        title    = Get-ResultText -Result $r -Field 'title'
                        summary  = Get-ResultText -Result $r -Field 'summary'
                        tag      = $(if ($r.Source -eq 'Mock') { '@ticket.mockTag' } else { '' })
                    }))
        }
    }
    $ok = @($results | Where-Object { $_.Severity -eq 'OK' } | ForEach-Object { Get-CategoryText -Result $_ } | Select-Object -Unique)
    if ($ok.Count) {
        $lines.Add('')
        $lines.Add((Get-Text -Key 'ticket.ok' -Arguments @{ list = $ok -join ', ' }))
    }

    # Fixes done in this session, with the restore point status
    $history = @(Get-ScanFixHistory -Context $scanContext)
    if ($history.Count) {
        $lines.Add('')
        $lines.Add((Get-Text -Key 'ticket.fixes'))
        $rp = $script:RestorePointStatus
        if ($rp -and -not $isRemote) {
            $lines.Add((Get-Text -Key 'ticket.restorePoint' -Arguments @{
                        status = Get-Text -Key "fix.rp.status.$($rp.Key)" -Arguments @{ time = $(if ($rp.Time) { $rp.Time.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) } else { '' }) }
                    }))
        }
        foreach ($entry in $history) {
            $lines.Add((Get-Text -Key 'ticket.fixItem' -Arguments @{
                        time    = $entry.Time.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture)
                        title   = "@fixes.$($entry.FixId).title"
                        command = $entry.Command
                        exit    = $entry.ExitCode
                        outcome = "@fix.outcome.$($entry.Outcome)"
                    }))
        }
    }
    # Summary of the last "Fix all safe issues" run
    $batchLines = @(if (-not $isRemote) { Get-BatchTicketLines })
    if ($batchLines.Count) {
        $lines.Add('')
        foreach ($line in $batchLines) { $lines.Add($line) }
    }
    # "What's using space": generic names only
    $spaceLines = @(if (-not $isRemote) { Get-SpaceTicketLines })
    if ($spaceLines.Count) {
        $lines.Add('')
        foreach ($line in $spaceLines) { $lines.Add($line) }
    }
    return ($lines -join "`r`n")
}

function Copy-TicketSummary {
    if (-not $script:LastScan -and $script:FixHistory.Count -eq 0) { return }
    # same filter as the HTML report: no e-mail addresses, GUIDs, device IDs, MAC or IPv6 addresses
    $script:ReportNames = @()
    Set-ClipboardText -Text (Protect-ReportText -Text (Get-TicketSummary))
    Show-CopiedFeedback -Label $script:UI.CopyTicketLabel -TextKey 'top.copyTicket'
    Write-Log "Ticket summary copied to clipboard ($script:Language)."
}

# ============================================================================
#  Version and "About"
# ============================================================================
# "1.0.0" -> "1.0" on screen; a patch number shows when there is one ("1.0.2").
function Get-AppVersionText {
    param([string]$Version = $script:AppVersion)
    $parts = @($Version.Split('.') | Where-Object { $_ -ne '' })
    if ($parts.Count -ge 3 -and $parts[2] -eq '0') { $parts = $parts[0..1] }
    $parts -join '.'
}

# The app's icon, assets\pcscanner.ico, read once with all its sizes: Windows picks the one it needs (title bar, taskbar,
# Alt+Tab). $null when the file is missing or cannot be read: then Get-AppIcon draws the logo instead.
function Get-AppIconImage {
    param([string]$Path = $script:Paths.AppIcon)
    if ($script:AppIconImage -and $Path -eq $script:Paths.AppIcon) { return $script:AppIconImage }
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        # from memory, not the file: the file is never held open, so an update can always replace it
        $stream = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($Path))
        $decoder = New-Object Windows.Media.Imaging.IconBitmapDecoder $stream, ([Windows.Media.Imaging.BitmapCreateOptions]::None), ([Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        $frame = $decoder.Frames | Sort-Object PixelWidth -Descending | Select-Object -First 1
        $frame.Freeze()
        if ($Path -eq $script:Paths.AppIcon) { $script:AppIconImage = $frame }
        $frame
    }
    catch {
        Write-Log -Level WARN -Message "The icon file could not be read: $($_.Exception.Message)"
        $null
    }
}

# The window / taskbar icon: assets\pcscanner.ico, or if it is missing the logo in the top left of the window (AppLogo),
# drawn once into a bitmap.
function Get-AppIcon {
    param([Windows.UIElement]$Logo = $script:UI.AppLogo, [int]$Size = 64)
    $file = Get-AppIconImage
    if ($file) { return $file }
    if (-not $Logo -or $Logo.ActualWidth -le 0) { return $null }
    $visual = New-Object Windows.Media.DrawingVisual
    $context = $visual.RenderOpen()
    $context.DrawRectangle((New-Object Windows.Media.VisualBrush $Logo), $null, [Windows.Rect]::new(0, 0, $Size, $Size))
    $context.Close()
    $bitmap = New-Object Windows.Media.Imaging.RenderTargetBitmap $Size, $Size, 96, 96, ([Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($visual)
    $bitmap.Freeze()
    $bitmap
}

function Set-AppIcon {
    try {
        $icon = Get-AppIcon
        if ($icon) { $script:UI.Root.Icon = $icon }
    }
    catch { Write-Log -Level WARN -Message "Window icon could not be set: $($_.Exception.Message)" }
}

# The "About" window, filled but not shown (so it can be checked without a click).
function New-AboutDialog {
    $ui = Import-Xaml -Path $script:Paths.AboutXaml
    $ui.Root.Resources.MergedDictionaries.Add($script:UI.Root.Resources)      # styles + texts of the main window
    $ui.Root.Title = Get-Text -Key 'about.title'
    $ui.VersionText.Text = Get-Text -Key 'about.version' -Arguments @{ version = (Get-AppVersionText) }
    foreach ($list in @(@{ Panel = $ui.DoesPanel; Key = 'about.does'; Mark = [char]0x2713 }, @{ Panel = $ui.DoesNotPanel; Key = 'about.doesNot'; Mark = [char]0x2715 })) {
        foreach ($line in @(Get-Text -Key $list.Key)) {
            $text = New-Object Windows.Controls.TextBlock
            $text.Text = '{0}  {1}' -f $list.Mark, $line
            $text.TextWrapping = 'Wrap'
            $text.Margin = [Windows.Thickness]::new(0, 2, 0, 2)
            $text.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')
            [void]$list.Panel.Children.Add($text)
        }
    }
    if ($script:UI.Root.Icon) { $ui.LogoImage.Source = $script:UI.Root.Icon; $ui.Root.Icon = $script:UI.Root.Icon }
    else { $ui.LogoImage.Visibility = 'Collapsed' }
    $ui.CloseButton.add_Click({ param($sender, $e) [Windows.Window]::GetWindow($sender).Close() })
    $ui
}

function Show-AboutDialog {
    $ui = New-AboutDialog
    if ($script:UI.Root.IsVisible) { $ui.Root.Owner = $script:UI.Root } else { $ui.Root.WindowStartupLocation = 'CenterScreen' }
    if (Initialize-NativeMethods) { Set-DarkTitleBar -Window $ui.Root }
    $script:AboutDialog = $ui
    try { [void]$ui.Root.ShowDialog() } finally { $script:AboutDialog = $null }
}

function Open-LogsFolder {
    if (-not (Test-Path -LiteralPath $script:Paths.Logs)) {
        New-Item -ItemType Directory -Path $script:Paths.Logs -Force | Out-Null
    }
    Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $script:Paths.Logs)
}

# ============================================================================
#  Wiring and entry point
# ============================================================================
function Register-UiEvents {
    $ui = $script:UI
    $ui.PermissionCheck.add_Checked({ Invoke-UiAction { Update-ScanButton; Update-FixButtonsEnabled } })
    $ui.PermissionCheck.add_Unchecked({ Invoke-UiAction { Update-ScanButton; Update-FixButtonsEnabled } })
    $ui.ToolsToggle.add_Click({ Invoke-UiAction { Switch-ToolsPanel } })
    $ui.QuickRadio.add_Checked({ Invoke-UiAction { Update-ModeHint } })
    $ui.FullRadio.add_Checked({ Invoke-UiAction { Update-ModeHint } })
    $ui.ScanButton.add_Click({ Invoke-UiAction { Start-Scan } })
    $ui.UpdateButton.add_Click({ Invoke-UiAction { Invoke-UpdateNow } })
    $ui.UpdateCloseButton.add_Click({ Invoke-UiAction { Hide-UpdateBanner } })
    foreach ($sev in $script:Severities) {
        $ui["Filter$sev"].add_Click({
            param($sender, $e)
            Invoke-UiAction { Switch-ResultFilter -Severity $sender.Tag }
        })
    }
    foreach ($name in $script:Profiles.Keys) {
        $toggle = $ui[$script:Profiles[$name]]
        $toggle.Tag = $name
        $toggle.add_Checked({
            param($sender, $e)
            Invoke-UiAction { Switch-Profile -Name $sender.Tag }
        })
    }
    foreach ($code in $script:Languages.Keys) {
        $toggle = $ui[$script:Languages[$code]]
        $toggle.Tag = $code
        $toggle.add_Checked({
            param($sender, $e)
            Invoke-UiAction { Switch-Language -Code $sender.Tag }
        })
    }
    $ui.ShowAllButton.add_Click({ Invoke-UiAction { Set-ResultFilter -Severity '' } })
    $ui.CopyTicketButton.add_Click({ Invoke-UiAction { Copy-TicketSummary } })
    $ui.SaveReportButton.add_Click({ Invoke-UiAction { Invoke-SaveReport } })
    $ui.BatchButton.add_Click({ Invoke-UiAction { Invoke-FixAll } })
    $ui.FixCompareClose.add_Click({ Invoke-UiAction { Hide-FixCompare } })
    $ui.UndoButton.add_Click({ Invoke-UiAction { Invoke-UndoChanges } })
    $ui.OpenLogsButton.add_Click({ Invoke-UiAction { Open-LogsFolder } })
    $ui.AboutButton.add_Click({ Invoke-UiAction { Show-AboutDialog } })
    $ui.Root.add_ContentRendered({ Invoke-UiAction { Set-AppIcon } })      # the logo has its size only once the window is drawn
    $ui.DiskUsageHeaderButton.add_Click({ Invoke-UiAction { Open-DiskUsageFromHeader } })
    $ui.Root.add_SizeChanged({
        param($sender, $e)
        Invoke-UiAction { Set-PageLayout -Width $e.NewSize.Width }
    })
    $ui.Root.add_PreviewMouseWheel({
        param($sender, $e)
        Invoke-UiAction { Invoke-PageWheel -Delta $e.Delta }
        $e.Handled = $true
    })
    $script:PageScrollTimer.add_Tick({
        try { Step-PageScroll }
        catch { $script:PageScrollTimer.Stop(); Write-Log -Level WARN -Message "Page scroll: $($_.Exception.Message)" }
    })

    $script:ScanTimer.add_Tick({
        try { Step-Scan }
        catch {
            $script:ScanTimer.Stop()
            Set-ScanUiState -Scanning $false
            Show-AppError -ErrorRecord $_
        }
    })
    $script:JobTimer.add_Tick({
        try { Receive-HeaderJob }
        catch { $script:JobTimer.Stop(); Write-Log -Level ERROR -Message "Header job: $($_.Exception.Message)" }
    })
    $script:TaskTimer.add_Tick({
        try { Step-UiTasks }
        catch {
            $script:UiTasks.Clear()
            $script:TaskTimer.Stop()
            if ($script:FixInProgress) { Set-FixBusy $false }
            Show-AppError -ErrorRecord $_
        }
    })
    $ui.Root.add_Closing({
        param($sender, $e)
        if (-not (Confirm-CloseDuringFix)) { $e.Cancel = $true; return }
        $script:ScanTimer.Stop()
        $script:JobTimer.Stop()
        $script:TaskTimer.Stop()
        $script:PageScrollTimer.Stop()
        Stop-SpaceWork
        Stop-DiskUsageWork
        Stop-RemoteWork
    })
}

function Initialize-App {
    $settings = Get-Settings
    Set-Language -Code $settings.language
    $script:Profile = $settings.profile
    $script:SettingsExtra = $settings.extra
    $script:CheckFacts = @{}    # last facts per check: a profile switch re-evaluates without scanning again
    $script:RemoteCheckFacts = @{}
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:CardXamlText = Get-Content -LiteralPath $script:Paths.CardXaml -Raw -Encoding UTF8
    $script:LastScan = $null
    $script:IsScanning = $false
    $script:ActiveFilter = ''
    $script:ScanStatus = $null

    $script:ScanTimer = New-Object Windows.Threading.DispatcherTimer
    $script:ScanTimer.Interval = [TimeSpan]::FromMilliseconds($script:ScanTickMs)
    $script:JobTimer = New-Object Windows.Threading.DispatcherTimer
    $script:JobTimer.Interval = [TimeSpan]::FromMilliseconds(150)
    $script:TaskTimer = New-Object Windows.Threading.DispatcherTimer
    $script:TaskTimer.Interval = [TimeSpan]::FromMilliseconds(200)
    $script:PageScrollTimer = New-Object Windows.Threading.DispatcherTimer
    $script:PageScrollTimer.Interval = [TimeSpan]::FromMilliseconds(15)

    $script:UI[$script:Profiles[$script:Profile]].IsChecked = $true
    Initialize-SystemInfo
    Initialize-BackgroundWorker
    Initialize-ToolsPanel
    Set-AdminBadge
    Update-LocalizedUi
    Update-ScanButton
    Register-UiEvents
    Initialize-RemoteModule -Settings $settings
    if ($script:DemoMode) {
        # screenshots: sample data only, no fix tools, DEMO badge
        $script:UI.MockBadge.Visibility = 'Visible'
        $script:UI.ToolsSection.Visibility = 'Collapsed'
        $script:UI.ExtraActionsPanel.Visibility = 'Collapsed'
        Write-Log 'Demo mode: sample data from demo-data.json, nothing is read from this PC.'
    }
    else {
        Start-HeaderJob
        Start-RestorePointProbe      # "Undo changes" also shows when this PC already has restore points
        [void](Start-UpdateCheck)    # one quiet request to GitHub: a banner only if there is a newer version
        [void](Initialize-DesktopShortcut)      # once, at the first start: a "PC Scanner" shortcut on the desktop
    }

    if (Initialize-NativeMethods) { Set-DarkTitleBar -Window $script:UI.Root }
    try { Set-StartupWindowPlacement -Window $script:UI.Root }
    catch { Write-Log -Level WARN -Message "Window placement failed, using XAML defaults: $($_.Exception.Message)" }
}

# Dot-sourcing (". .\PCScanner.ps1") only loads the functions - handy for tests.
if ($MyInvocation.InvocationName -ne '.') {
    try {
        Write-Log "PC Scanner started. PowerShell $($PSVersionTable.PSVersion), admin=$(Test-IsAdmin), viewOnly=$($script:ViewOnlyMode), edition=$($script:Edition), root=$($script:AppRoot)"
        if ($HideConsole -and (Initialize-NativeMethods)) { Hide-ConsoleWindow }
        Initialize-App
        [void]$script:UI.Root.ShowDialog()
        Write-Log 'PC Scanner closed.'
    }
    catch {
        $text = Format-ErrorText -ErrorRecord $_
        Write-Log -Level ERROR -Message ("Fatal: {0}`n{1}" -f $text, $_.ScriptStackTrace)
        [void][Windows.MessageBox]::Show((Get-Text -Key 'error.startFailed' -Arguments @{ message = $text }), (Get-Text -Key 'error.title'), 'OK', 'Error')
        exit 1
    }
}
