<#
.SYNOPSIS
    PC Scanner - portable Windows diagnostic & repair tool (WPF UI).

.DESCRIPTION
    Every check is REAL and read-only (src\checks): scanning changes nothing. Changes happen only
    through allowlisted fixes after confirmation (src\fixes). Its own files (settings, logs, reports, ...) are written
    next to it when it runs from anywhere but Program Files (portable), or to %ProgramData% / %LOCALAPPDATA% when it is
    installed there (src\setup\DataPaths.ps1) - never into Program Files.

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
    Opening Windows' own settings pages and creating reports still work. "PC Scanner.exe"
    passes this when the Administrator (UAC) prompt is declined.

.PARAMETER Demo
    Hidden screenshot mode: sample data from src\mock\demo-data.json instead of this PC
    (header and results, cards marked DEMO). Fix tools are hidden. Start.bat /demo.

.PARAMETER FromTask
    Started by the task "Start without prompt" (src\setup\ElevatedTask.ps1, 1.2 item 3c): with Administrator rights and
    no UAC prompt. Before ANYTHING else is loaded it checks, with .NET only, that its folder is still one only
    Administrators can change and that no variable could have loaded code into it; anything wrong = its task is removed
    and it does not start.
#>
[CmdletBinding()]
param(
    [switch]$HideConsole,
    [switch]$Demo,
    [switch]$ViewOnly,
    [switch]$FromTask
)
# ============================================================================
#  The start never dies silently (1.2)
# ============================================================================
# "PC Scanner.exe" starts this file hidden. Whatever stops the start - an antivirus (ESET, ...) blocking a script, a
# script policy of the organisation, a security policy that restricts PowerShell, a missing or damaged file - ends in
# a message in English and Ukrainian that says what and, as far as it can be seen here, why (the trap below), and in the
# log. Everything here is written into this file and uses .NET only: no other file (it may be the one that is blocked),
# no Get-Text (the language files may not be loaded), and no cmdlet before -FromTask has set PSModulePath.
#
# The sign of life for the launcher (src\launcher\Launcher.cs, Launcher.ReadySignalName): set when the window is on the
# screen, or right before PC Scanner shows its own error message - the launcher then does not add a second one.
$script:ReadySignalName = 'Local\PCScanner.Ready'
$script:BootDotSourced = ($MyInvocation.InvocationName -eq '.')      # tests load the functions: no log, no window

# Where the log goes before src\setup\DataPaths.ps1 is loaded - the same folder: portable = <app>\logs, installed
# (inside Program Files) = %LOCALAPPDATA%\PCScanner\logs.
function Get-BootLogFolder {
    param([Parameter(Mandatory)][string]$AppRoot, [string[]]$ProgramFiles, [string]$LocalAppData)
    if ($null -eq $ProgramFiles) { $ProgramFiles = @([Environment]::GetFolderPath('ProgramFiles'), [Environment]::GetFolderPath('ProgramFilesX86')) }
    if (-not $LocalAppData) { $LocalAppData = [Environment]::GetFolderPath('LocalApplicationData') }
    $full = $AppRoot.TrimEnd('\') + '\'
    foreach ($root in @($ProgramFiles | Where-Object { $_ })) {
        $base = $root.TrimEnd('\') + '\'
        if ($full.Length -gt $base.Length -and $full.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) {
            return [IO.Path]::Combine($LocalAppData, 'PCScanner\logs')
        }
    }
    [IO.Path]::Combine($AppRoot, 'logs')
}

# One line in the log of today (the same file and format as Write-Log). Never throws.
function Write-BootLog {
    param([Parameter(Mandatory)][string]$Message, [string]$Level = 'INFO')
    try {
        [void][IO.Directory]::CreateDirectory($script:BootLogFolder)
        $now = [DateTime]::Now
        $file = [IO.Path]::Combine($script:BootLogFolder, ('pcscanner-{0}.log' -f $now.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)))
        $line = '{0} [{1}] {2}{3}' -f $now.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture), $Level, $Message, [Environment]::NewLine
        [IO.File]::AppendAllText($file, $line, [Text.Encoding]::UTF8)
    }
    catch { }      # a write-protected USB stick: the message still comes
}

# The sign of life for the launcher (only when the launcher made it; started any other way there is none). Never throws.
function Send-ReadySignal {
    try {
        $signal = $null
        if ([Threading.EventWaitHandle]::TryOpenExisting($script:ReadySignalName, [Security.AccessControl.EventWaitHandleRights]::Modify, [ref]$signal)) {
            [void]$signal.Set()
            $signal.Dispose()
        }
    }
    catch { }
}

<#
    Why the start was stopped, as far as it can be seen (pure: tests\StartFailure.Tests.ps1). Each reason is a key,
    some with a value after ':':
      language:<mode>        PowerShell runs in a restricted language mode (WDAC / AppLocker): scripts like this cannot run
      policy:<scope>=<value> the organisation sets the script policy (Group Policy); -ExecutionPolicy Bypass cannot change it
      antivirus              an antivirus (AMSI) refused a script as malicious
      scriptBlocked          the script policy refused a script (its signature, or a downloaded unsigned file)
      unknown                none of these could be seen
#>
function Get-BootDiagnosis {
    param($ErrorRecord, [string]$LanguageMode, $Policies)
    $reasons = @()
    if ($LanguageMode -and $LanguageMode -ne 'FullLanguage') { $reasons += "language:$LanguageMode" }
    foreach ($policy in @($Policies | Where-Object { $_ })) {
        $scope = [string]$policy.Scope
        $value = [string]$policy.ExecutionPolicy
        if (@('MachinePolicy', 'UserPolicy') -contains $scope -and @('', 'Undefined', 'Bypass', 'Unrestricted') -notcontains $value) { $reasons += "policy:$scope=$value" }
    }
    $id = ''
    $message = ''
    if ($ErrorRecord) {
        $id = [string]$ErrorRecord.FullyQualifiedErrorId
        if ($ErrorRecord.Exception) { $message = [string]$ErrorRecord.Exception.Message }
    }
    if ($id -match 'ScriptContainedMaliciousContent' -or $message -match 'malicious content|antivirus software') { $reasons += 'antivirus' }
    elseif ($id -match 'UnauthorizedAccess' -or ($ErrorRecord -and $ErrorRecord.Exception -is [Management.Automation.PSSecurityException])) { $reasons += 'scriptBlocked' }
    if (-not $reasons.Count) { $reasons += 'unknown' }
    $reasons
}

# The message: English, then Ukrainian. Its texts are here, not in src\lang (see above).
function Get-BootFailureText {
    param([string]$Message, [string[]]$Reasons, [string]$LogFolder, [string]$AppRoot)
    $nl = [Environment]::NewLine
    if ($Message.Length -gt 600) { $Message = $Message.Substring(0, 600) + '...' }
    $lines = @{ en = @(); uk = @() }
    foreach ($reason in @($Reasons)) {
        $key, $value = ([string]$reason).Split([char[]]':', 2)
        $scope, $setting = ([string]$value).Split([char[]]'=', 2)
        switch ($key) {
            'language' {
                $lines.en += "PowerShell runs here in $value mode: a security policy of this PC (WDAC or AppLocker) restricts scripts, and PC Scanner cannot work like that."
                $lines.uk += "PowerShell тут працює в режимі ${value}: політика безпеки цього ПК (WDAC або AppLocker) обмежує скрипти, і PC Scanner так працювати не може."
            }
            'policy' {
                $lines.en += "The PowerShell script policy is set by the organisation (Group Policy: $scope = $setting). It is stronger than -ExecutionPolicy Bypass; with AllSigned only scripts of a publisher this PC trusts may run."
                $lines.uk += "Політику скриптів PowerShell задала організація (групова політика: $scope = $setting). Вона сильніша за -ExecutionPolicy Bypass; з AllSigned працюють лише скрипти видавця, якому цей ПК довіряє."
            }
            'antivirus' {
                $lines.en += 'An antivirus (for example ESET) blocked a script of PC Scanner as dangerous.'
                $lines.uk += 'Антивірус (наприклад ESET) заблокував скрипт PC Scanner як небезпечний.'
            }
            'scriptBlocked' {
                $lines.en += 'The PowerShell script policy refused a script of PC Scanner (for example its signature was not accepted, or the file was changed).'
                $lines.uk += 'Політика скриптів PowerShell не дозволила скрипт PC Scanner (наприклад, його підпис не прийнято або файл змінено).'
            }
            default {
                $lines.en += 'Most likely an antivirus or a security policy of this PC blocked a file of PC Scanner, or this copy is incomplete or damaged.'
                $lines.uk += 'Найімовірніше, антивірус або політика безпеки цього ПК заблокували файл PC Scanner, або ця копія неповна чи пошкоджена.'
            }
        }
    }
    $bullet = { param($Items) ($Items | ForEach-Object { ' - ' + $_ }) -join $nl }
    ('PC Scanner could not start.' + $nl + $nl + 'What stopped it:' + $nl + $Message + $nl + $nl + 'Why:' + $nl + (& $bullet $lines.en) + $nl + $nl +
        'What to do: ask the administrator of this PC to allow PC Scanner (' + $AppRoot + '), or start "PC Scanner.exe" /debug to see more.' + $nl +
        'Log: ' + $LogFolder + $nl + $nl + '----------' + $nl + $nl +
        'PC Scanner не вдалося запустити.' + $nl + $nl + 'Що зупинило:' + $nl + $Message + $nl + $nl + 'Чому:' + $nl + (& $bullet $lines.uk) + $nl + $nl +
        'Що зробити: попросіть адміністратора цього ПК дозволити PC Scanner (' + $AppRoot + ') або запустіть "PC Scanner.exe" /debug, щоб побачити більше.' + $nl +
        'Лог: ' + $LogFolder)
}

# Shows the message, on top of other windows; $false when no window is possible here (a restricted PowerShell, no
# desktop) - the launcher then says it. The sign of life goes only when a window will really come.
function Show-BootFailure {
    param([Parameter(Mandatory)][string]$Text)
    $show = $null
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $show = { param($Message) [void][System.Windows.Forms.MessageBox]::Show($owner, $Message, 'PC Scanner', 'OK', 'Error') }
    }
    catch {
        try {
            $shell = New-Object -ComObject WScript.Shell -ErrorAction Stop
            $show = { param($Message) [void]$shell.Popup($Message, 0, 'PC Scanner', 0x10 + 0x40000) }      # error icon, topmost
        }
        catch { }
    }
    if (-not $show) { return $false }
    Send-ReadySignal
    try { & $show $Text; $true } catch { $false }
}

# The end of a start that was stopped: in the log, on the screen (English and Ukrainian), exit code 1.
function Stop-BootFailure {
    param($ErrorRecord)
    $message = if ($ErrorRecord -and $ErrorRecord.Exception) { [string]$ErrorRecord.Exception.Message } else { [string]$ErrorRecord }
    $mode = try { [string]$ExecutionContext.SessionState.LanguageMode } catch { '' }
    $policies = try { @(Get-ExecutionPolicy -List -ErrorAction Stop) } catch { @() }
    $reasons = @(Get-BootDiagnosis -ErrorRecord $ErrorRecord -LanguageMode $mode -Policies $policies)
    $stack = if ($ErrorRecord) { [string]$ErrorRecord.ScriptStackTrace } else { '' }
    Write-BootLog -Level ERROR -Message ("Start stopped ({0}): {1}`n{2}" -f ($reasons -join ', '), $message, $stack)
    $text = Get-BootFailureText -Message $message -Reasons $reasons -LogFolder $script:BootLogFolder -AppRoot ([IO.Path]::GetDirectoryName($PSScriptRoot))
    if (-not (Show-BootFailure -Text $text)) { Write-BootLog -Level ERROR -Message 'No window could be shown for this.' }
}

# Every error the start does not handle itself ends here (a trap covers the whole file: the dot-sourced files, Add-Type
# of WPF, Resolve-DataPaths, ProUnlock, ElevatedTask, ... and the error message of the app itself, if that fails).
trap {
    if ($script:BootDotSourced) { break }      # tests: the error goes to them, as before
    Stop-BootFailure -ErrorRecord $_
    exit 1
}

if (-not $script:BootDotSourced) {
    $script:BootLogFolder = Get-BootLogFolder -AppRoot ([IO.Path]::GetDirectoryName($PSScriptRoot))
    Write-BootLog ('Boot: PowerShell {0}, {1}, {2}' -f $PSVersionTable.PSVersion, $ExecutionContext.SessionState.LanguageMode, $PSCommandPath)
}

if ($FromTask) {
    $env:PSModulePath = [IO.Path]::Combine([Environment]::GetFolderPath('System'), 'WindowsPowerShell\v1.0\Modules')      # before any cmdlet
    . ([IO.Path]::Combine($PSScriptRoot, 'setup\DataPaths.ps1'))
    . ([IO.Path]::Combine($PSScriptRoot, 'setup\ElevatedTask.ps1'))
    if (-not (Confirm-ElevatedStart -AppRoot ([IO.Path]::GetDirectoryName($PSScriptRoot)))) { exit 4 }
}
$script:DemoMode = [bool]$Demo
$script:ViewOnlyMode = [bool]$ViewOnly

# Windows 10 or newer, checked before anything else (src\setup\Requirements.ps1): on Windows 7 / 8 / 8.1 a clear
# message in English and Ukrainian and exit code 3, not a silent failure later. Not when dot-sourced (tests).
. (Join-Path $PSScriptRoot 'setup\Requirements.ps1')
if ($MyInvocation.InvocationName -ne '.' -and -not (Assert-WindowsSupported)) { exit 3 }

# The ONE place the version is written: window title, the header next to "PC Scanner" and "About" read it here.
$script:AppVersion = '1.2.0'
# Updates (src\update\Update.ps1): built-in copy of thresholds.json "update", used when the file or a value is missing
# or broken. updateRepo = GitHub Releases of this repository, empty = no update check at all.
# expectedCertThumbprint = the SHA-1 thumbprint of the code-signing certificate updates must be signed with (empty = any
# valid signature).
# Strict since 1.2 (item 3e): a broken thresholds.json never turns the signature check off.
$script:UpdateDefaults = [ordered]@{ updateRepo = '1Bohdan1-rgb/pc-scanner'; checkOnLaunch = $true; enforceSignature = $true; expectedCertThumbprint = '575453F847CA4ACDB659D93B7A8AE498028FACFA' }
# "Send feedback" opens this form in the browser - this address only, and nothing about the PC goes with it.
$script:FeedbackUrl = 'https://docs.google.com/forms/d/e/1FAIpQLScabu27T_X_SnZ576Tiy42REU6wVhLsfEDHr-TPoPXLlrTvhg/viewform'

# Modules only from Windows' own folders: a module planted in the user's Documents\WindowsPowerShell\Modules
# could otherwise replace an allowlisted cmdlet (Update-MpSignature, Stop-Service, ...) and run elevated.
# Program Files from Windows itself, never from the environment (a user may set %ProgramFiles% for an elevated process too).
$env:PSModulePath = @((Join-Path $PSHOME 'Modules'), (Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'WindowsPowerShell\Modules')) -join ';'

$ErrorActionPreference = 'Stop'

# WPF needs a single-threaded apartment; relaunch with -STA if started without it.
# Not when dot-sourced (tests): that would start the app instead of only loading the functions.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA' -and $MyInvocation.InvocationName -ne '.') {
    $relaunchArgs = '-NoProfile -ExecutionPolicy Bypass -STA -File "{0}"' -f $PSCommandPath
    if ($HideConsole) { $relaunchArgs += ' -HideConsole' }
    if ($Demo) { $relaunchArgs += ' -Demo' }
    if ($ViewOnly) { $relaunchArgs += ' -ViewOnly' }
    if ($FromTask) { $relaunchArgs += ' -FromTask' }
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $relaunchArgs     # full path, never a planted copy
    return
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms

# ============================================================================
#  Settings
# ============================================================================
$script:AppRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'setup\DataPaths.ps1')        # where its data lives: portable = next to it, installed = out of Program Files
. (Join-Path $PSScriptRoot 'premium\Freemius.ps1')       # Freemius: activate / check / deactivate a licence key (no network until asked)
. (Join-Path $PSScriptRoot 'premium\License.ps1')        # the Premium licence on this PC: kept activation, its state, the checks, "Enter code"
. (Join-Path $PSScriptRoot 'premium\GuardianConsent.ps1')  # Guardian 24/7: its start with Windows follows PRO (one UAC)
. (Join-Path $PSScriptRoot 'setup\ProUnlock.ps1')        # the PRO lock: the owner's key, the demo switch, the Premium licence
. (Join-Path $PSScriptRoot 'setup\ElevatedTask.ps1')     # an installed copy's elevated tasks: start without prompt, the disk reader
$script:Paths = @{
    MainXaml = Join-Path $PSScriptRoot 'ui\MainWindow.xaml'
    SpaceXaml = Join-Path $PSScriptRoot 'ui\SpaceDialog.xaml'
    DiskUsageXaml = Join-Path $PSScriptRoot 'ui\DiskUsageDialog.xaml'
    AboutXaml = Join-Path $PSScriptRoot 'ui\AboutDialog.xaml'
    PremiumXaml = Join-Path $PSScriptRoot 'ui\PremiumDialog.xaml'
    PremiumActivateXaml = Join-Path $PSScriptRoot 'ui\PremiumActivateDialog.xaml'
    WhatsNewXaml = Join-Path $PSScriptRoot 'ui\WhatsNewDialog.xaml'
    FreemiusClient = Join-Path $PSScriptRoot 'premium\Freemius.ps1'
    DetailsXaml = Join-Path $PSScriptRoot 'ui\DetailsDialog.xaml'
    DetailsCollect = Join-Path $PSScriptRoot 'details\CardDetails.Collect.ps1'
    SpaceCollect = Join-Path $PSScriptRoot 'space\SpaceUsage.Collect.ps1'
    CardXaml = Join-Path $PSScriptRoot 'ui\ResultCard.xaml'
    DemoData = Join-Path $PSScriptRoot 'mock\demo-data.json'      # only for the hidden -Demo mode
    LangDir  = Join-Path $PSScriptRoot 'lang'
    AppIcon = Join-Path $script:AppRoot 'assets\pcscanner.ico'      # the window, the dialogs and the desktop shortcut
    Thresholds = Join-Path $PSScriptRoot 'config\thresholds.json'
}
# The data (Resolve-DataPaths): Settings, StartupChanges (startup items PC Scanner switched off, per PC), Acknowledged
# (findings accepted as "my setting", per PC), GuardianRequest (the guardian asks PC Scanner to open one of its tools;
# read once, then deleted), GuardianState (what the guardian told / muted, when its levels ran), Logs, Reports.
Set-DataPaths -Paths (Resolve-DataPaths)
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
$script:ProfileRerating    = $false   # Switch-Profile is re-rating the cards (the scan button waits)
$script:LanguageSwitching  = $false   # Switch-Language is putting the cards into the new language, a few at a time
$script:LanguageCardStep   = 6        # cards per dispatcher turn (~0.2 s): the window answers between the steps

# Info cards are counted and filtered together with OK (they are not problems).
function Get-CounterSeverity {
    param([string]$Severity)
    if ($Severity -eq 'Info') { return 'OK' }
    return $Severity
}

# PC health score 0-100: one number a non-technical user can read at a glance.
# Pure: takes the counters (or the scan results and counts them) and returns the number - nothing on screen.
# OK / Info / Unknown (check could not run) cost nothing.
#  - Warnings are not serious one by one: together they take at most $warningCap points, so a working PC with many
#    small findings lands in "room for improvement" (yellow), never in red on warnings alone.
#  - One fault, one penalty: a card "related" to another one (the same disk, crash, service, device - see
#    src\engine\Related.ps1) costs nothing; the most serious card of that fault carries the penalty.
#  - A PC that started and was scanned is never 0: the score stops at $minScore. Critical findings still take it
#    down into the red band (below 50) as before, so a really troubled PC still reads "Needs attention".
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
    $warningCap      = 40      # all warnings together take at most this (100 - 40 = 60, yellow)
    $minScore        = 15      # floor for a scanned, running PC: "0 of 100" is not believable and reads as scareware

    if ($PSCmdlet.ParameterSetName -eq 'Results') {
        $related = Get-RelatedFindings -Results $Results
        $counted = @($Results | Where-Object { $_ -and -not $related.ContainsKey([string]$_.Id) })
        $Critical = @($counted | Where-Object { $_.Severity -eq 'Critical' }).Count
        $Warning = @($counted | Where-Object { $_.Severity -eq 'Warning' }).Count
    }
    $penalty = [math]::Max(0, $Critical) * $criticalPenalty + [math]::Min($warningCap, [math]::Max(0, $Warning) * $warningPenalty)
    [int][math]::Max($minScore, $startScore - $penalty)
}

# Is the score only approximate? Yes when some checks could not run (Unknown cards: timeout, error, no rights)
# or the scan ran without Administrator rights (some facts are then not readable). Outputs the reasons; none = complete.
# Demo mode (screenshots, sample data) never reports gaps: its cards are not read from this PC, so no "~" there.
# 'failed' (a check is failed when it gave nothing but "could not check" cards): at least $HealthFailedShare of the
# checks, or no check gave anything - then there is no score at all (Update-HealthScore): a scan that mostly did not
# run must never look like a healthy PC.
$script:HealthFailedShare = 0.3
function Get-HealthScoreGaps {
    param([AllowEmptyCollection()][AllowNull()][object[]]$Results, $Context, [bool]$Demo = $script:DemoMode)
    if ($Demo) { return }
    # a step of its own (driver updates) that could not ask Windows Update does not make the scan's score approximate
    $onDemand = @(Get-OnDemandCheckIds)
    $main = @($Results | Where-Object { $_ -and $onDemand -notcontains [string]$_.CheckId })
    $unknown = @($main | Where-Object { $_.Severity -eq 'Unknown' }).Count
    $checks = @($main | Group-Object { [string]$_.CheckId })
    $failed = @($checks | Where-Object { -not @($_.Group | Where-Object { $_.Severity -ne 'Unknown' }).Count }).Count
    if ($checks.Count -and $failed -ge [math]::Max(1, [math]::Ceiling($checks.Count * $script:HealthFailedShare))) {
        [pscustomobject]@{ Reason = 'failed'; Count = $failed; Total = $checks.Count }
    }
    if ($unknown -gt 0) { [pscustomobject]@{ Reason = 'unknown'; Count = $unknown } }
    if ($Context -and $Context.PSObject.Properties['Elevated'] -and $Context.Elevated -eq $false) {
        [pscustomobject]@{ Reason = 'notAdmin'; Count = 0 }
    }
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
    'disk.wearWarningPercent' = 80; 'disk.temperatureWarningC' = 70; 'disk.minDataDriveGB' = 8; 'disk.maxPowerOnHours' = 175000
    'battery.warningHealthPercent' = 70; 'battery.criticalHealthPercent' = 50
    'defender.signatureWarningDays' = 7; 'defender.signatureCriticalDays' = 14
    'defender.quickScanWarningDays' = 30; 'defender.threatHistoryDays' = 30
    'updates.warningDays' = 40; 'updates.criticalDays' = 70
    'network.latencyWarningMs' = 150; 'network.packetLossWarningPercent' = 15; 'network.pingsPerTarget' = 4
    'network.wifiSignalWarningPercent' = 40
    'network.pingTimeoutMs' = 1000; 'network.dnsTimeoutMs' = 4000; 'network.checkTimeoutMs' = 20000
    'time.offsetWarningSec' = 60; 'time.offsetCriticalSec' = 300
    'stability.periodDays' = 30; 'stability.bsodRecentDays' = 7; 'stability.bsodCriticalCount' = 2
    'stability.shutdownWarningCount' = 3; 'stability.shutdownMergeMinutes' = 2; 'stability.bsodMatchMinutes' = 30
    'drivers.maxDeviceCards' = 10; 'drivers.maxCriticalCards' = 2; 'drivers.maxWarningCards' = 3
    'repair.minFreeGB' = 10
    'printers.stuckJobMinutes' = 60; 'printers.offlineWarningHome' = 0; 'printers.offlineWarningWork' = 0
    'updates.downloadCacheOfferGB' = 1
    'performance.uptimeWarningDays' = 7; 'performance.ramWarningPercent' = 85; 'performance.ramCriticalPercent' = 95
    'performance.cpuWarningPercent' = 85; 'performance.cpuSampleSeconds' = 5; 'performance.lowMemoryEventDays' = 7; 'performance.startupWarningCount' = 25
    'performance.smallRamGB' = 8; 'performance.minPagefileMB' = 2048
    'audio.silentVolumePercent' = 1
    'office.dataFileWarningGB' = 40; 'office.teamsCacheWarningGB' = 2
    'security.screenLockMaxMinutes' = 15
    'support.warnDaysBefore' = 90
    'account.tempProfileEventDays' = 30; 'account.passwordWarningDays' = 14; 'account.passwordCriticalDays' = 3
    'account.oldProfileDays' = 90; 'account.oldProfilesWarningGB' = 20
    'access.connectTimeoutMs' = 1500
    'hardware.recentDays' = 7; 'hardware.diskErrorCriticalCount' = 10; 'hardware.diskIncidentGapMinutes' = 10; 'hardware.throttleEventSeconds' = 600
    'hardware.throttleLoadPercent' = 50; 'hardware.throttleBelowBasePercent' = 80; 'hardware.clockSampleSeconds' = 3
    'hardware.biosWarningYears' = 3
    'hardware.wheaBurstCount' = 5; 'hardware.wheaBurstHours' = 24; 'hardware.wheaRepeatDays' = 3; 'hardware.wheaFloodDays' = 3
    'hardware.memoryTestRecentDays' = 30; 'hardware.diskSeriousRecentCount' = 2; 'hardware.externalDiskWarningIncidents' = 2
    'onedrive.longPathChars' = 400; 'onedrive.conflictWarningCount' = 10; 'onedrive.scanBudgetMs' = 5000
    'search.indexWarningGB' = 20; 'search.errorDays' = 7; 'search.startGraceMinutes' = 10; 'browser.cacheWarningGB' = 2
    'updates.workPatchDays' = 14; 'updates.failedDays' = 30
    'stability.crashDays' = 7; 'stability.crashWarningCount' = 5
    'hygiene.eventDays' = 7; 'hygiene.certWarningDays' = 30; 'hygiene.certExpiredIgnoreDays' = 90
    'driverUpdates.searchTimeoutMs' = 90000; 'driverUpdates.maxCards' = 10; 'driverUpdates.installTimeoutMs' = 1800000
    'integrity.deadEndDays' = 30; 'integrity.minMissingCoreServices' = 2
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
    Import-UpdateSettings -Json $json
    Import-VendorUtilities -Json $json
    Import-DriverUpdateTexts -Json $json
    Import-SystemFilesConfig -Json $json
    if (Get-Command Import-GuardianConfig -ErrorAction SilentlyContinue) { Import-GuardianConfig -Json $json }      # src\guardian\Guardian.ps1
}

# thresholds.json "systemFiles": not numbers. The codes of the component store dead end, the core services whose removal
# marks a stripped-down build, the names of such builds, the editions Windows itself has, and the words of those cards.
# Each list that is missing or not a list of texts falls back to the built-in copy below (logged).
$script:SystemFilesDefaults = @{
    DeadEndCodes  = @('0x800F0915')
    CoreServices  = @('TrustedInstaller', 'wuauserv', 'WinDefend', 'msiserver', 'BITS')
    Markers       = @('Tiny10', 'Tiny11', 'ReviOS', 'AtlasOS', 'Ghost Spectre', 'GhostSpectre', 'Superlite', 'X-Lite', 'XLite', 'KernelOS')
    KnownEditions = @('Core', 'CoreN', 'CoreSingleLanguage', 'CoreCountrySpecific', 'Professional', 'ProfessionalN', 'ProfessionalEducation',
        'ProfessionalEducationN', 'ProfessionalWorkstation', 'ProfessionalWorkstationN', 'ProfessionalSingleLanguage', 'ProfessionalCountrySpecific',
        'Education', 'EducationN', 'Enterprise', 'EnterpriseN', 'EnterpriseS', 'EnterpriseSN', 'EnterpriseG', 'EnterpriseGN', 'IoTEnterprise',
        'IoTEnterpriseS', 'IoTEnterpriseK', 'IoTEnterpriseSK', 'ServerRdsh', 'Cloud', 'CloudN', 'CloudEdition', 'CloudEditionN', 'Team', 'PPIPro',
        'ServerStandard', 'ServerDatacenter', 'ServerStandardEval', 'ServerDatacenterEval', 'ServerAzureEdition', 'ServerEssentials', 'ServerSolution')
}
$script:SystemFilesListNames = @{ DeadEndCodes = 'deadEndCodes'; CoreServices = 'coreServices'; Markers = 'modifiedMarkers'; KnownEditions = 'knownEditions' }
$script:SystemFilesTextKeys = @{
    deadEndWhy  = @('result.sysDeadEnd.whyLine', 'result.sysDeadEnd.why')
    deadEndNext = @('result.sysDeadEnd.next')
    modifiedWhy = @('result.sysModifiedBuild.whyLine', 'result.sysModifiedBuild.why')
    modifiedNext = @('result.sysModifiedBuild.next')
    unsureWhy   = @('result.sysBuildUnsure.whyLine', 'result.sysBuildUnsure.why')
    isoButton   = @('fixes.repairFromIso.title')
    isoConfirm  = @('fixes.repairFromIso.what')
    isoNote     = @('fixes.repairFromIso.note')
}

function Import-SystemFilesConfig {
    param($Json)
    $section = if ($Json) { $Json.systemFiles } else { $null }
    $config = @{}
    foreach ($name in $script:SystemFilesDefaults.Keys) {
        # assigned directly, not through "if": an if-expression unrolls a one-item list (["0x800F0915"]) into a plain text
        $node = $null
        if ($section) { $node = $section.($script:SystemFilesListNames[$name]) }
        $values = @($node | Where-Object { $_ -is [string] -and $_.Trim() } | ForEach-Object { $_.Trim() })
        if ($node -is [array] -and $values.Count -eq @($node).Count -and ($name -ne 'DeadEndCodes' -or -not @($values | Where-Object { $_ -notmatch '^0x[0-9A-Fa-f]{8}$' }).Count)) { $config[$name] = $values }
        else {
            $config[$name] = $script:SystemFilesDefaults[$name]
            if ($Json) { Write-Log -Level WARN -Message "thresholds.json: 'systemFiles.$($script:SystemFilesListNames[$name])' is missing or not a list of texts - using the built-in one" }
        }
    }
    $script:SystemFilesConfig = $config
    $script:SystemFilesTexts = Read-ConfigTexts -Node $(if ($section) { $section.texts } else { $null }) -KeyMap $script:SystemFilesTextKeys
}

# Texts a thresholds.json section holds in both languages ({ "<name>": { "en": "...", "uk": "..." } }), each for the
# language-file keys $KeyMap[<name>] lists. A text that is missing, empty, more than one line or has a {placeholder} is
# not used: the built-in copy in the language files stays. Set-Language puts the rest over the built-in copy.
function Read-ConfigTexts {
    param($Node, [Parameter(Mandatory)][hashtable]$KeyMap)
    $texts = @{}
    foreach ($name in $KeyMap.Keys) {
        $texts[$name] = @{}
        $entry = if ($Node) { $Node.$name } else { $null }
        if (-not $entry) { continue }
        foreach ($code in $script:Languages.Keys) {
            $text = $entry.$code
            if ($text -is [string] -and $text.Trim() -and $text -notmatch '[\r\n{}]') { $texts[$name][$code] = $text }
        }
    }
    $texts
}

# thresholds.json "driverUpdateTexts": the label, reasons and advice of the driver update cards (Home and Work each
# their own advice), and the words of the opt-in install: buttons, confirmation, "no restore point", report notes and
# the restart warning. The built-in copy of the words is in the language files, under these keys.
$script:DriverUpdateTextKeys = @{
    label       = @('drvUpd.label')
    why         = @('result.drvUpdAvailable.whyLine', 'result.drvUpdAvailable.why')
    nextHome    = @('drvUpd.next.home')
    nextWork    = @('drvUpd.next.work')
    vendorNote  = @('drvUpd.vendorNote')
    notChecked  = @('result.drvUpdNotChecked.whyLine', 'result.drvUpdNotChecked.why')
    installOneButton      = @('fixes.installDriverUpdate.title')
    installAllButton      = @('fixes.installAllDriverUpdates.title')
    installOneConfirm     = @('fixes.installDriverUpdate.what')
    installAllConfirm     = @('fixes.installAllDriverUpdates.what')
    installOneNote        = @('fixes.installDriverUpdate.note')
    installAllNote        = @('fixes.installAllDriverUpdates.note')
    installOneNoPoint     = @('fixes.installDriverUpdate.noRestorePoint')
    installAllNoPoint     = @('fixes.installAllDriverUpdates.noRestorePoint')
    installNothingChanged = @('drvUpd.install.nothingChanged')
    installReboot         = @('drvUpd.install.reboot')
    installRollback       = @('drvUpd.install.rollback')
}

function Import-DriverUpdateTexts {
    param($Json)
    $section = if ($Json) { $Json.driverUpdateTexts } else { $null }
    if ($Json -and -not $section) { Write-Log -Level WARN -Message "thresholds.json: 'driverUpdateTexts' is missing - using the built-in texts" }
    $script:DriverUpdateTexts = Read-ConfigTexts -Node $section -KeyMap $script:DriverUpdateTextKeys
}

# thresholds.json "vendorUtilities": harmless vendor overclocking / utility services (exact service name -> product), and
# the words of their card and button. The built-in copy of the words is in the language files, under these keys.
$script:VendorUtilityDefaults = @{ OCButtonService = 'Gigabyte EasyTune' }
$script:VendorTextKeys = @{ note = @('result.hygVendorUtility.whyLine', 'result.hygVendorUtility.why'); action = @('fixes.vendorServiceManual.title') }

function Import-VendorUtilities {
    param($Json)
    $section = if ($Json) { $Json.vendorUtilities } else { $null }
    $services = @{}
    if ($section -and $section.services -is [Management.Automation.PSCustomObject]) {
        foreach ($entry in @($section.services.PSObject.Properties)) {
            if ($entry.Name -notmatch '^[A-Za-z0-9_][A-Za-z0-9_. -]{0,255}$') {
                Write-Log -Level WARN -Message "thresholds.json: vendorUtilities.services '$($entry.Name)' is not a service name (no wildcards) - ignored"
                continue
            }
            $services[$entry.Name] = if ($entry.Value.name) { [string]$entry.Value.name } else { $entry.Name }
        }
    }
    else {
        foreach ($name in $script:VendorUtilityDefaults.Keys) { $services[$name] = $script:VendorUtilityDefaults[$name] }
        if ($Json) { Write-Log -Level WARN -Message "thresholds.json: 'vendorUtilities.services' is missing or not a list - using the built-in one" }
    }
    $script:VendorUtilities = $services
    $script:VendorTexts = Read-ConfigTexts -Node $(if ($section) { $section.texts } else { $null }) -KeyMap $script:VendorTextKeys
}

# The product of a listed service, by the exact service name; nothing for any other.
function Get-VendorUtilityName {
    param([string]$Name)
    if ($null -eq $script:VendorUtilities) { Import-Thresholds }
    if ($Name -and $script:VendorUtilities.ContainsKey($Name)) { $script:VendorUtilities[$Name] }
}

# thresholds.json "update": not numbers. updateRepo = "owner/name" or empty (no update check); checkOnLaunch and
# enforceSignature = true / false. Anything else falls back to $script:UpdateDefaults, with a line in the log.
function Import-UpdateSettings {
    param($Json)
    $values = @{}
    $section = if ($Json) { $Json.update } else { $null }
    foreach ($name in $script:UpdateDefaults.Keys) {
        $default = $script:UpdateDefaults[$name]
        $values[$name] = $default
        if (-not $section) { continue }
        $node = $section.$name
        $raw = if ($node -is [Management.Automation.PSCustomObject]) { $node.value } else { $node }
        if ($name -eq 'expectedCertThumbprint') {
            # spaces, case and the invisible marks the Windows certificate dialog copies along do not matter
            if ($null -eq $raw) { $raw = '' }
            if ($raw -isnot [string]) { $raw = '-' }
            $thumbprint = ConvertTo-CertThumbprint -Text $raw
            if ($thumbprint -and $thumbprint -notmatch '^[0-9A-F]{40}$') {
                # kept as it is, so it fails safe: no signature matches it until it is fixed
                Write-Log -Level WARN -Message "thresholds.json: 'update.$name' is not a 40-character SHA-1 thumbprint - no update signature will match it until it is fixed"
            }
            $values[$name] = $thumbprint
            continue
        }
        $ok = if ($default -is [bool]) { $raw -is [bool] } else { $raw -is [string] -and ($raw -eq '' -or $raw -match '^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$') }
        if ($ok) { $values[$name] = $raw }
        else { Write-Log -Level WARN -Message "thresholds.json: 'update.$name' is missing or not valid - using the default '$default'" }
    }
    if ($Json -and -not $section) { Write-Log -Level WARN -Message "thresholds.json: 'update' is missing - using the built-in update settings" }
    $script:UpdateSettings = $values
}

# "aa bb cc ..." / "AABBCC..." -> "AABBCC...": no white space (also no-break and invisible marks), upper case.
# The same rule as in src\update\Update.Verify.ps1, which runs where this file is not loaded.
function ConvertTo-CertThumbprint {
    param([string]$Text)
    if (-not $Text) { return '' }
    ($Text -replace '[\s\u00A0\u200B-\u200F\u202A-\u202E\u2060\uFEFF]', '').ToUpperInvariant()
}

function Get-UpdateSetting {
    param([Parameter(Mandatory)][ValidateSet('updateRepo', 'checkOnLaunch', 'enforceSignature', 'expectedCertThumbprint')][string]$Name)
    if (-not $script:UpdateSettings) { Import-Thresholds }
    $script:UpdateSettings[$Name]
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
    # the texts that the config holds (vendorUtilities.texts, driverUpdateTexts) win over their built-in copy
    if ($null -eq $script:VendorTexts -or $null -eq $script:DriverUpdateTexts -or $null -eq $script:SystemFilesTexts) { Import-Thresholds }
    foreach ($set in @(@{ Texts = $script:VendorTexts; Keys = $script:VendorTextKeys }, @{ Texts = $script:DriverUpdateTexts; Keys = $script:DriverUpdateTextKeys },
            @{ Texts = $script:SystemFilesTexts; Keys = $script:SystemFilesTextKeys })) {
        foreach ($name in $set.Keys.Keys) {
            $text = $set.Texts[$name][$Code]
            if ($text) { foreach ($key in $set.Keys[$name]) { $strings[$key] = $text } }
        }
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

# Every plain string goes into the window resources; XAML shows them with {DynamicResource key}. All of them sit in
# ONE dictionary of their own, merged into the window's resources and replaced as a whole: one change for WPF.
# Setting the ~3800 texts one by one into a window full of cards made WPF walk the whole window for each of them
# (about 40 s with 94 cards: "Not Responding", and the title showed "PC Scanner {version}" meanwhile). The dialogs
# that merge the window's resources follow the new dictionary too.
function Update-UiStrings {
    $texts = New-Object Windows.ResourceDictionary
    foreach ($key in $script:Strings.Keys) {
        $value = $script:Strings[$key]
        if ($value -is [string]) { $texts[$key] = $value }
    }
    $texts['appVersion'] = Get-AppVersionText      # computed, not a translated text
    # filled in BEFORE the window sees the dictionary: the title never shows "{version}"
    $texts['app.windowTitle'] = Get-Text -Key 'app.windowTitle' -Arguments @{ version = (Get-AppVersionText) }
    # the tip of "Send feedback" shows the versions to type into the form (shown only, never sent)
    $texts['top.feedbackTip'] = Get-Text -Key 'top.feedbackTip' -Arguments @{ versions = (Get-FeedbackVersionText) }
    $merged = $script:UI.Root.Resources.MergedDictionaries
    $old = $script:UiTextDictionary
    if ($old -and $merged.Contains($old)) { $merged[$merged.IndexOf($old)] = $texts }
    else { $merged.Add($texts) }
    $script:UiTextDictionary = $texts
}

# language and profile, plus Extra: every other value in the file, kept as it is. The remote module reads its own
# from there (Initialize-RemoteModule); without it they are saved back unchanged, so another edition loses nothing.
# The language of the very first start (settings.json has none yet): Ukrainian when Windows shows Ukrainian
# (uk, uk-UA), English otherwise. From then on the EN / UA switch decides, and settings.json keeps it.
function Get-DefaultLanguage {
    param([string]$Culture = [Globalization.CultureInfo]::CurrentUICulture.Name)
    if ($Culture -like 'uk*') { 'uk' } else { $script:DefaultLanguage }
}

function Get-Settings {
    $settings = @{ language = (Get-DefaultLanguage); profile = 'work'; extra = [ordered]@{}; existed = $false }
    try {
        if (Test-Path -LiteralPath $script:Paths.Settings) {
            $settings.existed = $true      # an earlier start wrote it ("What's new": an update, not a clean install)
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

# Switches the language and re-renders everything, including result cards already on screen. The window's texts
# change at once (one resource swap, Update-UiStrings); the result cards (~30 ms each) are put into the new language
# a few at a time on the next dispatcher turns, with "Switching the language..." shown and the language buttons off
# until it is done - the window keeps answering, also with a hundred cards.
function Switch-Language {
    param([Parameter(Mandatory)][string]$Code)
    if ($Code -eq $script:Language -or $script:LanguageSwitching) { return }
    Set-Language -Code $Code
    $cards = @(Get-ResultCards)
    Update-LocalizedUi -SkipCards
    Save-Settings
    Write-Log "Language switched to $Code."
    if (-not $cards.Count) { return }

    $ui = $script:UI
    $script:LanguageSwitching = $true
    $previousStatus = $script:ScanStatus
    Set-ScanStatus -Key 'app.switchingLanguage'
    foreach ($language in $script:Languages.Keys) { $ui[$script:Languages[$language]].IsEnabled = $false }
    $ui.Root.Cursor = [Windows.Input.Cursors]::AppStarting

    $timer = New-Object Windows.Threading.DispatcherTimer([Windows.Threading.DispatcherPriority]::Background)
    $timer.Interval = [TimeSpan]::FromMilliseconds(1)
    $timer.Tag = @{ Cards = $cards; Next = 0; Status = $previousStatus }
    $timer.add_Tick({
        param($sender, $e)
        Invoke-UiAction { Step-LanguageSwitch -Timer $sender }
    })
    $timer.Start()
}

# One step: the next $script:LanguageCardStep cards. After the last one (or a failure) everything is as before.
function Step-LanguageSwitch {
    param([Parameter(Mandatory)]$Timer)
    $state = $Timer.Tag
    $done = $true
    try {
        $end = [math]::Min($state.Next + $script:LanguageCardStep, $state.Cards.Count)
        for ($i = $state.Next; $i -lt $end; $i++) { Update-ResultCardText -Card $state.Cards[$i] }
        $state.Next = $end
        $done = $end -ge $state.Cards.Count
    }
    finally {
        if ($done) {
            $Timer.Stop()
            Complete-LanguageSwitch -PreviousStatus $state.Status
        }
    }
}

function Complete-LanguageSwitch {
    param($PreviousStatus)
    $ui = $script:UI
    $script:LanguageSwitching = $false
    $ui.Root.Cursor = $null
    foreach ($language in $script:Languages.Keys) { $ui[$script:Languages[$language]].IsEnabled = $true }
    if ($script:ScanStatus -and $script:ScanStatus.Key -eq 'app.switchingLanguage') {
        if ($PreviousStatus) { Set-ScanStatus -Key $PreviousStatus.Key -Arguments $PreviousStatus.Arguments }
        else { $script:ScanStatus = $null; Update-ScanStatusText }
    }
}

# -SkipCards: the result cards are left to the caller (Switch-Language does them in steps).
function Update-LocalizedUi {
    param([switch]$SkipCards)
    $ui = $script:UI
    Update-UiStrings
    foreach ($code in $script:Languages.Keys) {
        $ui[$script:Languages[$code]].IsChecked = ($code -eq $script:Language)
    }
    Set-SystemHeader -Info (Get-SystemInfo)
    Update-ScanHint
    Update-ProfileHint
    Update-ScanStatusText
    if (-not $SkipCards) { foreach ($card in @(Get-ResultCards)) { Update-ResultCardText -Card $card } }
    foreach ($group in @(Get-ResultGroups)) { Update-ResultGroupText -Group $group }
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
    Update-DriversSection
    if ($ui.PremiumManage -and $ui.PremiumManage.Visibility -eq 'Visible') { Update-PremiumManage }      # its lines are set from code
}

# ============================================================================
#  Native helpers (dark title bar, hide console, the window being dragged)
# ============================================================================
<#
    PCScanner.ResizeFreeze: while the person drags the window's edge (or moves it), Windows sends WM_ENTERSIZEMOVE ...
    WM_EXITSIZEMOVE. In between the width of the page content is held where it was: the result cards do not wrap their
    text again at every step of the drag (with 13 cards that took 60-90 ms per step, far over the 16 ms of a frame);
    the page is cut at the right or has room there for that moment. Released, the content takes the window's width
    again, once, and Ended goes (the page layout of that width: Set-PageLayout). A maximize, a snap from the keyboard
    or a size set by code sends no WM_ENTERSIZEMOVE: they are laid out as before, at once.
    In C#, not PowerShell: the hook sees every message of the window, and a script block for each would be slow itself.
    One compile together with PCScanner.Native (one compiler start, not two).
#>
$script:NativeSource = @'
using System;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;

namespace PCScanner {
    public class Native {
        [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
        [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
        [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    }

    public class ResizeFreeze {
        public const int WM_ENTERSIZEMOVE = 0x0231, WM_EXITSIZEMOVE = 0x0232;
        readonly FrameworkElement content;
        bool heldByUs;
        public ResizeFreeze(FrameworkElement content) { if (content == null) throw new ArgumentNullException("content"); this.content = content; }

        // A drag is going on (the page layout waits for its end).
        public bool Dragging { get; private set; }
        // The drag ended and the content has the window's width again.
        public event EventHandler Ended;

        public void Begin() {
            if (Dragging) return;
            Dragging = true;
            double width = content.ActualWidth;
            // only a width nobody else set, and only a real one
            heldByUs = width > 0 && content.ReadLocalValue(FrameworkElement.WidthProperty) == DependencyProperty.UnsetValue;
            if (heldByUs) content.Width = width;
        }

        public void End() {
            if (!Dragging) return;
            Dragging = false;
            if (heldByUs) content.ClearValue(FrameworkElement.WidthProperty);
            heldByUs = false;
            EventHandler ended = Ended;
            if (ended != null) ended(this, EventArgs.Empty);
        }

        // What the window's hook does with one message (the tests call it directly). Never handles it: Windows goes on.
        public void OnMessage(int message) {
            if (message == WM_ENTERSIZEMOVE) Begin();
            else if (message == WM_EXITSIZEMOVE) End();
        }

        public void Attach(Window window) {
            HwndSource source = HwndSource.FromHwnd(new WindowInteropHelper(window).EnsureHandle());
            if (source == null) throw new InvalidOperationException("The window has no handle.");
            source.AddHook(Hook);
        }

        IntPtr Hook(IntPtr hwnd, int message, IntPtr wParam, IntPtr lParam, ref bool handled) {
            if (message == WM_ENTERSIZEMOVE || message == WM_EXITSIZEMOVE) OnMessage(message);
            return IntPtr.Zero;
        }
    }
}
'@

function Initialize-NativeMethods {
    if ('PCScanner.Native' -as [type]) { return $true }
    try {
        $wpf = @([Windows.Window], [Windows.UIElement], [Windows.DependencyObject], [System.Xaml.XamlType]) | ForEach-Object { $_.Assembly.Location }
        Add-Type -TypeDefinition $script:NativeSource -ReferencedAssemblies $wpf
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

# Centers the window on the screen under the mouse and shrinks it to fit that screen's working area (never under the
# taskbar or off-screen). Always a normal window, never maximized at start: the person makes it larger if they want.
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

    $Window.WindowState = 'Normal'

    Write-Log ('Window placement: screen {0} {1}x{2} DIP (work area {3}x{4}), window {5}x{6}, centered' -f
        $screen.DeviceName, [int]$bounds.Width, [int]$bounds.Height, [int]$work.Width, [int]$work.Height,
        [int]$width, [int]$height)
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
        [string]$SortGroup,   # keeps related cards together (e.g. DNS next to Network); default CheckId
        [object[]]$Evidence   # what the finding is about, for "one fault, one penalty" (src\engine\Related.ps1)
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
        Evidence  = @($Evidence | Where-Object { $_ })
    }
}

function Get-ResultText {
    param([Parameter(Mandatory)]$Result, [Parameter(Mandatory)][string]$Field)
    # "my setting" is not offered for fixing: one line says how it would be, and no steps lead to a button that is hidden
    if ($Field -in 'next', 'steps' -and $Result.PSObject.Properties['Acknowledged'] -and $Result.Acknowledged) {
        if ($Field -eq 'next') { return Get-Text -Key 'card.ack.next' }
        return
    }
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
        NetworkError = $null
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

# ---------- cached results: never an old one shown as a current one ----------
# A new or an interrupted scan knows nothing yet: what the scan before it found is not "current".
# -Remote: a scan of another PC begins. It never touches what is known about this one (and no local fix runs on it).
function Reset-ScanCache {
    param([switch]$Remote)
    $script:RemoteCheckFacts = @{}
    $script:AgentFixOutcomes = @{}
    if ($Remote) { return }
    $script:CheckFacts = @{}
    $script:FixOutcomes = @{}           # "Fixed" on a card belongs to the scan it was made on (the history keeps it)
    if ($script:DemoMode) { return }    # the header is sample data
    $info = Get-SystemInfo
    foreach ($name in 'Network', 'NetworkError', 'disks', 'diskError') {
        if ($info.PSObject.Properties[$name]) { $info.$name = $null }
    }
}

# One check that timed out or failed: whatever is kept from its last good run is forgotten.
function Clear-CheckCache {
    param([Parameter(Mandatory)][string]$CheckId, [switch]$Remote)
    if ($script:RemoteCheckFacts) { $script:RemoteCheckFacts.Remove($CheckId) }
    if ($Remote) { return }             # the header and CheckFacts are this PC's
    if ($script:CheckFacts) { $script:CheckFacts.Remove($CheckId) }
    if ($script:DemoMode) { return }
    $info = Get-SystemInfo
    $reason = 'Not read: the check timed out or failed'
    $values = switch ($CheckId) {
        'disk' { @{ disks = $null; diskError = $reason } }
        'network' { @{ Network = $null; NetworkError = $reason } }
    }
    if ($values) { foreach ($name in $values.Keys) { $info | Add-Member -NotePropertyName $name -NotePropertyValue $values[$name] -Force } }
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
        [switch]$ProfileAware,    # rules depend on the Home / Work profile (re-rated on a profile switch)
        [switch]$OnDemand         # never part of the scan: a step of its own the person starts (drivers, src\drivers\DriverStep.ps1)
    )
    if (-not $Run -and -not $Background) { throw "Check '$Id' has no implementation (-Run or -Background)." }
    [pscustomobject]@{
        Id            = $Id
        Modes         = $(if ($OnDemand) { @() } elseif ($FullOnly) { @('Full') } else { @('Quick', 'Full') })
        Run           = $Run
        Background    = $Background
        Evaluate      = $Evaluate
        TimeoutMs     = $TimeoutMs
        ManualCommand = $ManualCommand
        ProfileAware  = [bool]$ProfileAware
        OnDemand      = [bool]$OnDemand
    }
}

# Real checks, one file per category. <Category>.ps1 = rules (UI thread),
# <Category>.Collect.ps1 = data collection (background worker, loaded as text per job).
# The guardian (stage 1: the engine only - it decides what to show and when; off by default, nothing runs it yet)
. (Join-Path $PSScriptRoot 'guardian\Guardian.ps1')
$script:Paths.GuardianCollect = Join-Path $PSScriptRoot 'guardian\Guardian.Collect.ps1'
# stage 2a, delivery: the runner (one tick) and the tray + toast; started only by src\guardian\Start-Guardian.ps1
. (Join-Path $PSScriptRoot 'guardian\Guardian.Run.ps1')
. (Join-Path $PSScriptRoot 'guardian\Guardian.Tray.ps1')
. (Join-Path $PSScriptRoot 'guardian\Guardian.Pet.ps1')        # stage 2b: the mascot, shown by the same delivery
. (Join-Path $PSScriptRoot 'guardian\Guardian.Actions.ps1')    # stage 3c: the action that comes with a warning (opens existing tools, on a click)
. (Join-Path $PSScriptRoot 'guardian\Guardian.Loop.ps1')       # stage 3a: the living loop (timer + Windows events) and the opt-in Task Scheduler start
Import-Thresholds     # the checks below read their limits from src\config\thresholds.json
. (Join-Path $PSScriptRoot 'engine\Facts.ps1')
. (Join-Path $PSScriptRoot 'engine\SignedInUser.ps1')
. (Join-Path $PSScriptRoot 'engine\Reads.ps1')
. (Join-Path $PSScriptRoot 'engine\Related.ps1')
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
. (Join-Path $PSScriptRoot 'checks\DriverUpdates.ps1')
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
$script:Paths.DriverUpdatesCollect = Join-Path $PSScriptRoot 'checks\DriverUpdates.Collect.ps1'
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
        -Background @{ Files = @($script:Paths.StabilityCollect, $script:Paths.HardwareCollect); Command = 'Get-StabilityFacts'; Parameters = { @{ Days = $script:StabilityLimits.PeriodDays; CrashDays = $script:StabilityLimits.CrashDays } } } `
        -Evaluate { param($Facts) ConvertTo-StabilityResults -Facts $Facts }
    # Hardware health extends the Stability check: same event-log reader (Read-SystemEvents) and period
    New-CheckDefinition -Id 'hardware' -ProfileAware -TimeoutMs 30000 -ManualCommand $script:HardwareCommands.Whea.Replace('DAYS', [string]$script:StabilityLimits.PeriodDays) `
        -Background @{ Files = @($script:Paths.StabilityCollect, $script:Paths.HardwareCollect); Command = 'Get-HardwareHealthFacts'
            Parameters = { @{ Days = $script:StabilityLimits.PeriodDays; SampleSeconds = [int]$script:HardwareLimits.ClockSampleSeconds } } } `
        -Evaluate { param($Facts) ConvertTo-HardwareResults -Facts $Facts }
    New-CheckDefinition -Id 'drivers' -TimeoutMs 20000 -ManualCommand $script:DriverCommands.All `
        -Background @{ Files = @($script:Paths.DriversCollect); Command = 'Get-DeviceFacts' } `
        -Evaluate { param($Facts) ConvertTo-DriverResults -Facts $Facts }
    # Driver updates: asks the official Windows Update which driver updates it offers (detection only, Info, no points).
    # NOT part of the scan (the online search can take a minute): the "Drivers" step after it starts it (DriverStep.ps1).
    New-CheckDefinition -Id 'driverupdates' -OnDemand -ProfileAware -TimeoutMs $script:DriverUpdateLimits.TimeoutMs -ManualCommand $script:DriverUpdateCommands.Search `
        -Background @{ Files = @($script:Paths.DriverUpdatesCollect); Command = 'Get-DriverUpdateFacts'; Parameters = { @{ Online = $true } } } `
        -Evaluate { param($Facts) ConvertTo-DriverUpdateResults -Facts $Facts }
    New-CheckDefinition -Id 'printers' -ProfileAware -TimeoutMs 20000 -ManualCommand $script:PrinterCommands.Printers `
        -Background @{ Files = @($script:Paths.PrintersCollect); Command = 'Get-PrinterFacts' } `
        -Evaluate { param($Facts) ConvertTo-PrinterResults -Facts $Facts }
    New-CheckDefinition -Id 'performance' -TimeoutMs 40000 -ManualCommand $script:PerfCommands.Memory `
        -Background @{ Files = @($script:Paths.PerformanceCollect, $script:Paths.SystemCollect); Command = 'Get-PerformanceFacts'
            Parameters = { @{ SampleSeconds = [int](Get-Threshold 'performance.cpuSampleSeconds'); LowMemoryDays = [int](Get-Threshold 'performance.lowMemoryEventDays') } } } `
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
        -Background @{ Files = @($script:Paths.StabilityCollect, $script:Paths.UpdatesCollect, $script:Paths.IntegrityCollect); Command = 'Get-IntegrityFacts'
            Parameters = { @{ DeadEndDays = $script:IntegrityLimits.DeadEndDays; DeadEndCodes = @($script:SystemFilesConfig.DeadEndCodes); CoreServices = @($script:SystemFilesConfig.CoreServices) } } } `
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
$script:Paths.FixJob = Join-Path $PSScriptRoot 'fixes\Fix.Job.ps1'
. $script:Paths.FixJob
. (Join-Path $PSScriptRoot 'fixes\Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Network.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Security.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Hardware.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\System.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Printers.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Performance.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Acknowledged.ps1')
. (Join-Path $PSScriptRoot 'fixes\Audio.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Office.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Maintenance.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\SecuritySettings.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Access.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\OneDrive.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Search.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\Hygiene.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\DriverUpdates.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\DeviceDriver.Fixes.ps1')
. (Join-Path $PSScriptRoot 'fixes\IsoRepair.Fixes.ps1')
. (Join-Path $PSScriptRoot 'drivers\DriverStep.ps1')
. (Join-Path $PSScriptRoot 'fixes\Batch.ps1')
. (Join-Path $PSScriptRoot 'fixes\Undo.ps1')
. (Join-Path $PSScriptRoot 'report\Report.ps1')
. (Join-Path $PSScriptRoot 'update\Update.ps1')
. (Join-Path $PSScriptRoot 'setup\DesktopShortcut.ps1')
. (Join-Path $PSScriptRoot 'setup\WhatsNew.ps1')        # "What's new": a card once after an update to a newer version
. (Join-Path $PSScriptRoot 'setup\Unblock.ps1')         # Windows' "downloaded" mark taken off its own files (once per version)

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
    # The code is passed as text, not as file paths, so execution policy does not apply to it. Each file without its
    # signature block (a signed release): more code after one would not run at all (Read-ScriptCode, engine\Facts.ps1).
    $read = { param($List) @($List | ForEach-Object { Read-ScriptCode -Path $_ }) -join "`n" }
    $body = & $read ($script:Paths.EngineFiles + $Files)
    $fixCode = ''
    $jobSetup = $null
    if ($Files -contains $script:Paths.FixRunner) {
        # the fix runner comes with the Job Object code, and with the code that a step's own process gets
        $fixCode = "`n" + (& $read @($script:Paths.FixJob)) + "`n" +
        '$script:FixStepSource = $args[3].Source; $script:FixGateName = $args[3].Gate; $script:FixGateMachine = $args[3].Machine'
        $jobSetup = @{ Source = $(if ($script:FixStepSource) { $script:FixStepSource } else { $body }); Gate = (Get-FixGateName); Machine = (Test-FixGateMachine) }
    }
    $code = $body + $fixCode +
    ("`n" + '$script:ViewOnlyMode = ${0}' -f $(if ($script:ViewOnlyMode) { 'true' } else { 'false' })) +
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
    [void]$ps.AddScript($code).AddArgument($state).AddArgument($Parameters).AddArgument($Command).AddArgument($jobSetup)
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
            foreach ($tile in 'Windows', 'Computer', 'Battery') { $info.$tile = $null; $info."${tile}Error" = $_.Exception.Message }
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
        foreach ($tile in 'Windows', 'Computer', 'Battery') { $info.$tile = $null; $info."${tile}Error" = 'Timeout' }      # not the values of the read before
        if (-not $info.Network) { $info | Add-Member -NotePropertyName NetworkError -NotePropertyValue 'Timeout' -Force }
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
    $severity = if ($size -gt 0 -and $isData) { Get-FreeSpaceSeverity -FreeGB $free -FreePercent (100 * $free / $size) -IsSystemDrive (Test-SystemVolume -Volume $Disk) } else { 'OK' }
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
    if (-not $facts) { return @{ Title = Get-Text -Key $(if ($Info.NetworkError) { 'header.readError' } else { 'header.loading' }); Detail = '' } }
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
    Update-ToolsSection      # Quick tools act on this PC only: never next to another PC's results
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
    $body.LineHeight = 19
    $body.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')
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
        # "This is my setting" / "Count it as a problem again" (settings only, never Critical)
        if (Test-CanAcknowledge -Result $Result) {
            [void]$fixButtons.Children.Add((New-AcknowledgeButton -Result $Result))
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
    $accepted = $Result.PSObject.Properties['Acknowledged'] -and $Result.Acknowledged
    if ($outcome) {
        $status = $card.FindName('FixStatus')
        $status.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, "fix.outcome.$outcome")
        $status.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $script:OutcomeBrush[$outcome])
    }
    elseif ($accepted) {
        $status = $card.FindName('FixStatus')
        $status.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, 'card.ack.note')
        $outcome = 'accepted'
    }
    elseif ($Result.PSObject.Properties['RelatedTo'] -and $Result.RelatedTo) {
        # same fault as a more serious card: shown with its buttons, counted once in the score
        $status = $card.FindName('FixStatus')
        $status.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, 'card.related.note')
        $outcome = 'related'
    }
    if ($accepted) { $pill.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, 'severity.acknowledged') }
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
    # findings accepted as "my setting" on this PC: Info, re-sorted; the scan keeps the same view (ticket, report, fixes)
    $Results = @(Sort-ScanResults -Results @(Apply-Acknowledgements -Results $Results))
    $Results = @(Set-RelatedFindings -Results $Results)      # one fault, one penalty: related cards are marked
    if ($script:LastScan) { $script:LastScan.Results = $Results }

    $ui.ResultsPanel.Children.Clear()
    # the cards of a step of its own (driver updates) are drawn in its block, never in the main list
    $onDemand = @(Get-OnDemandCheckIds)
    $main = @($Results | Where-Object { $onDemand -notcontains [string]$_.CheckId })
    foreach ($item in @(Get-ResultLayout -Results $main)) {
        $element = if ($item.Kind -eq 'group') { New-ResultGroup -Name $item.Name -Results $item.Results } else { New-ResultCard -Result $item.Result }
        [void]$ui.ResultsPanel.Children.Add($element)
    }
    Show-DriverStepCards -Results @(Get-DriverStepResults -Results $Results)
    foreach ($sev in $script:Severities) {
        $ui["${sev}Count"].Text = [string]@($Results | Where-Object { (Get-CounterSeverity $_.Severity) -eq $sev }).Count
    }
    Update-GuardianOffer      # the Premium slot next to the health score (the key, or the management block)
    $script:HealthScore = Get-HealthScore -Results $Results      # after a scan and after every fix (cards re-shown)
    $script:HealthScoreGaps = @(Get-HealthScoreGaps -Results $Results -Context $(if ($script:LastScan) { $script:LastScan.Context }))
    Update-HealthScore
    Set-ResultFilter -Severity ''
    Initialize-ToolsPanel      # some tools depend on scan results (e.g. the update cache size)
    Update-BatchButton
}

# ============================================================================
#  Result sections: related cards shown together under one header (presentation only)
# ============================================================================
# Checks whose cards are shown as ONE section instead of being spread over the list by severity. Severities, counters,
# the health score, the ticket and the report are not touched: they all work on the results, not on the layout.
$script:ResultGroups = [ordered]@{ stability = @('stability') }
$script:ResultGroupTitles = @{ stability = 'group.stability.title'; mine = 'group.mine.title' }
# Findings accepted as "my setting" (Acknowledged.ps1) are one more section, "Your settings", always at the END of the
# list - whatever check they come from. Not a check id: built from the results' Acknowledged flag.
$script:MineGroup = 'mine'
$script:ResultGroupExpanded = @{}      # the person's own open / close per section; emptied by a new scan

# The sorted results -> the items to draw: cards, and one section per group placed where its most serious card would
# be (the list is sorted by severity, so that is where its first card is). Pure.
function Get-ResultLayout {
    param([object[]]$Results, [System.Collections.IDictionary]$Groups = $script:ResultGroups)
    $groupOf = @{}
    foreach ($name in $Groups.Keys) { foreach ($checkId in $Groups[$name]) { $groupOf[$checkId] = $name } }
    $isMine = { param($r) [bool]($r.PSObject.Properties['Acknowledged'] -and $r.Acknowledged) }
    $all = @($Results | Where-Object { $_ })
    $mine = @($all | Where-Object { & $isMine $_ })
    $rest = @($all | Where-Object { -not (& $isMine $_) })
    $members = @{}
    foreach ($result in $rest) {
        $name = $groupOf[[string]$result.CheckId]
        if ($name) { if (-not $members[$name]) { $members[$name] = New-Object System.Collections.Generic.List[object] }; $members[$name].Add($result) }
    }
    $placed = @{}
    foreach ($result in $rest) {
        $name = $groupOf[[string]$result.CheckId]
        if (-not $name) { [pscustomobject]@{ Kind = 'card'; Result = $result }; continue }
        if ($placed[$name]) { continue }
        $placed[$name] = $true
        [pscustomobject]@{ Kind = 'group'; Name = $name; Results = $members[$name].ToArray() }
    }
    if ($mine.Count) { [pscustomobject]@{ Kind = 'group'; Name = $script:MineGroup; Results = $mine } }
}

# What the stability section says at the top, from its own cards. Pure. $null = that part was not checked.
function Get-StabilitySummary {
    param([object[]]$Results)
    $byId = @{}
    foreach ($r in @($Results | Where-Object { $_ })) { $byId[[string]$r.Id] = $r }
    $count = {
        param($Id, $NoneKey, $Field)
        $card = $byId[$Id]
        if (-not $card) { return $null }
        if ($card.TextKey -eq $NoneKey) { return 0 }
        [int]$card.TextArgs[$Field]
    }
    $bsod = $byId['stab-1-bsod']
    $crash = $byId['stab-4-crashes']
    $dumps = $byId['stab-5-dumpconfig']
    $severities = @($Results | Where-Object { $_ } | ForEach-Object { Get-CounterSeverity $_.Severity })
    $worst = @($Results | Where-Object { $_ } | Sort-Object { $script:SeverityRank[$_.Severity] })[0]
    [pscustomobject]@{
        Bsod      = & $count 'stab-1-bsod' 'stabBsodNone' 'count'
        BsodDays  = $(if ($bsod -and $bsod.TextArgs.days) { [int]$bsod.TextArgs.days } else { [int]$script:StabilityLimits.PeriodDays })
        Shutdowns = & $count 'stab-2-shutdown' 'stabShutdownsNone' 'count'
        Crashes   = $(if ($crash) { [int]$crash.TextArgs.total } else { $null })
        CrashDays = $(if ($crash -and $crash.TextArgs.days) { [int]$crash.TextArgs.days } else { [int]$script:StabilityLimits.CrashDays })
        Dumps     = $(if (-not $dumps) { $null } else { @{ stabDumpsOn = 'on'; stabDumpsOff = 'off' }[[string]$dumps.TextKey] })
        Critical  = @($severities | Where-Object { $_ -eq 'Critical' }).Count
        Warning   = @($severities | Where-Object { $_ -eq 'Warning' }).Count
        OK        = @($severities | Where-Object { $_ -eq 'OK' }).Count
        Unknown   = @($severities | Where-Object { $_ -eq 'Unknown' }).Count
        Worst     = $(if ($worst) { Get-CounterSeverity $worst.Severity } else { 'OK' })
        Problems  = @($severities | Where-Object { $_ -in 'Critical', 'Warning' }).Count -gt 0
    }
}

# One line: "Blue screens in 30 days: 2 · Unexpected shutdowns: 1 · Program crashes in 7 days: 7 · Memory dumps: on"
function Get-StabilitySummaryText {
    param([Parameter(Mandatory)]$Summary)
    $parts = @(
        $(if ($null -ne $Summary.Bsod) { Get-Text -Key 'group.stability.bsod' -Arguments @{ days = $Summary.BsodDays; count = $Summary.Bsod } } else { Get-Text -Key 'group.stability.bsodUnknown' })
        $(if ($null -ne $Summary.Shutdowns) { Get-Text -Key 'group.stability.shutdowns' -Arguments @{ count = $Summary.Shutdowns } } else { Get-Text -Key 'group.stability.shutdownsUnknown' })
        $(if ($null -ne $Summary.Crashes) { Get-Text -Key 'group.stability.crashes' -Arguments @{ days = $Summary.CrashDays; count = $Summary.Crashes } } else { Get-Text -Key 'group.stability.crashesUnknown' })
        $(switch ($Summary.Dumps) { 'on' { Get-Text -Key 'group.stability.dumpsOn' } 'off' { Get-Text -Key 'group.stability.dumpsOff' } default { Get-Text -Key 'group.stability.dumpsUnknown' } })
    )
    $parts -join '  ' + [char]0x00B7 + '  '
}

# "1 critical · 1 warning · 3 OK" - only the levels that are there.
function Get-GroupCountsText {
    param([Parameter(Mandatory)]$Summary)
    $keys = [ordered]@{ Critical = 'group.countCritical'; Warning = 'group.countWarning'; OK = 'group.countOK'; Unknown = 'group.countUnknown' }
    $parts = foreach ($sev in $keys.Keys) {
        if ($Summary.$sev) { Get-Text -Key $keys[$sev] -Arguments @{ n = $Summary.$sev } }
    }
    @($parts) -join '  ' + [char]0x00B7 + '  '
}

# Every result card on screen, also the ones inside a section.
function Get-ResultCards {
    $panel = $script:UI.ResultsPanel
    if (-not $panel) { return }
    foreach ($child in $panel.Children) {
        if ($child.Tag -is [hashtable] -and $child.Tag.Group) { foreach ($card in $child.Tag.Cards.Children) { $card } }
        else { $child }
    }
    if ($script:UI.DriversCards) { foreach ($card in $script:UI.DriversCards.Children) { $card } }      # the Drivers block
}

function Get-ResultGroups {
    @($script:UI.ResultsPanel.Children | Where-Object { $_.Tag -is [hashtable] -and $_.Tag.Group })
}

function New-ResultGroup {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][object[]]$Results)
    $border = New-Object Windows.Controls.Border
    $border.CornerRadius = [Windows.CornerRadius]::new(8)
    $border.BorderThickness = [Windows.Thickness]::new(1)
    $border.Margin = [Windows.Thickness]::new(0, 0, 0, 8)
    $border.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, 'SurfaceBrush')
    $border.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty, 'StrokeBrush')

    $grid = New-Object Windows.Controls.Grid
    foreach ($width in @([Windows.GridLength]::new(4), [Windows.GridLength]::new(1, 'Star'))) {
        $column = New-Object Windows.Controls.ColumnDefinition
        $column.Width = $width
        $grid.ColumnDefinitions.Add($column)
    }
    $stripe = New-Object Windows.Controls.Border
    $stripe.CornerRadius = [Windows.CornerRadius]::new(7, 0, 0, 7)
    [void]$grid.Children.Add($stripe)

    $content = New-Object Windows.Controls.StackPanel
    $content.Margin = [Windows.Thickness]::new(14, 12, 14, 10)
    [Windows.Controls.Grid]::SetColumn($content, 1)

    $titleRow = New-Object Windows.Controls.Grid
    foreach ($width in @([Windows.GridLength]::new(1, 'Star'), [Windows.GridLength]::Auto)) {
        $column = New-Object Windows.Controls.ColumnDefinition
        $column.Width = $width
        $titleRow.ColumnDefinitions.Add($column)
    }
    $title = New-Object Windows.Controls.TextBlock
    $title.FontSize = 15
    $title.FontWeight = [Windows.FontWeights]::SemiBold
    $title.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')
    $counts = New-Object Windows.Controls.TextBlock
    $counts.FontSize = 12
    $counts.VerticalAlignment = 'Center'
    $counts.Margin = [Windows.Thickness]::new(12, 0, 0, 0)
    $counts.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextSecondaryBrush')
    [Windows.Controls.Grid]::SetColumn($counts, 1)
    [void]$titleRow.Children.Add($title)
    [void]$titleRow.Children.Add($counts)

    $summary = New-Object Windows.Controls.TextBlock
    $summary.FontSize = 12
    $summary.TextWrapping = 'Wrap'
    $summary.Margin = [Windows.Thickness]::new(0, 4, 0, 6)
    $summary.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')

    $toggle = New-Object Windows.Controls.Button
    $toggle.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'GhostButton')
    $toggle.HorizontalAlignment = 'Left'
    $toggleText = New-Object Windows.Controls.TextBlock
    $toggle.Content = $toggleText

    $cards = New-Object Windows.Controls.StackPanel
    $cards.Margin = [Windows.Thickness]::new(0, 10, 0, 0)
    foreach ($result in $Results) { [void]$cards.Children.Add((New-ResultCard -Result $result)) }

    foreach ($element in $titleRow, $summary, $toggle, $cards) { [void]$content.Children.Add($element) }
    [void]$grid.Children.Add($content)
    $border.Child = $grid

    # "Your settings" opens closed: nothing there is a problem; stability opens when it has one
    $problems = if ($Name -eq $script:MineGroup) { $false } else { [bool](Get-StabilitySummary -Results $Results).Problems }
    $expanded = if ($script:ResultGroupExpanded.ContainsKey($Name)) { [bool]$script:ResultGroupExpanded[$Name] } else { $problems }
    $border.Tag = @{
        Group = $Name; Results = $Results; Expanded = $expanded
        Title = $title; Counts = $counts; Summary = $summary; Toggle = $toggleText; Cards = $cards; Stripe = $stripe
    }
    $toggle.Tag = $border
    $toggle.add_Click({
        param($sender, $e)
        Invoke-UiAction {
            $tag = $sender.Tag.Tag
            $tag.Expanded = -not $tag.Expanded
            $script:ResultGroupExpanded[$tag.Group] = $tag.Expanded
            Update-ResultGroupView -Group $sender.Tag
        }
    })
    Update-ResultGroupText -Group $border
    Update-ResultGroupView -Group $border
    $border
}

# Texts of a section (also on a language switch).
function Update-ResultGroupText {
    param([Parameter(Mandatory)]$Group)
    $tag = $Group.Tag
    $tag.Title.Text = Get-Text -Key $script:ResultGroupTitles[$tag.Group]
    if ($tag.Group -eq $script:MineGroup) {
        $tag.Counts.Text = Get-Text -Key 'group.mine.count' -Arguments @{ n = @($tag.Results).Count }
        $tag.Summary.Text = Get-Text -Key 'group.mine.summary'
        $tag.Stripe.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, 'InfoBrush')
    }
    else {
        $stats = Get-StabilitySummary -Results $tag.Results
        $tag.Counts.Text = Get-GroupCountsText -Summary $stats
        $tag.Summary.Text = Get-StabilitySummaryText -Summary $stats
        $tag.Stripe.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, "$($stats.Worst)Brush")
    }
    Update-ResultGroupView -Group $Group
}

# Open or closed, and which of its cards pass the severity filter. A filter opens a section that has a matching card.
function Update-ResultGroupView {
    param([Parameter(Mandatory)]$Group)
    $tag = $Group.Tag
    $filter = $script:ActiveFilter
    $visibleCards = @($tag.Cards.Children | Where-Object { $_.Visibility -eq 'Visible' }).Count
    $Group.Visibility = if (-not $filter -or $visibleCards) { 'Visible' } else { 'Collapsed' }
    $open = $tag.Expanded -or [bool]$filter
    $tag.Cards.Visibility = if ($open) { 'Visible' } else { 'Collapsed' }
    $tag.Toggle.Text = if ($open) { Get-Text -Key 'group.hide' } else { Get-Text -Key 'group.show' -Arguments @{ count = $tag.Cards.Children.Count } }
    $tag.Toggle.Parent.Visibility = if ($filter) { 'Collapsed' } else { 'Visible' }
}

# The section a card is in (for "open it and show the card" after a fix), or $null.
function Get-ResultGroupOf {
    param([Parameter(Mandatory)]$Card)
    @(Get-ResultGroups | Where-Object { $_.Tag.Cards.Children.Contains($Card) })[0]
}

function Show-ResultCard {
    param([Parameter(Mandatory)]$Card)
    $group = Get-ResultGroupOf -Card $Card
    if ($group -and -not $group.Tag.Expanded) {
        $group.Tag.Expanded = $true
        $script:ResultGroupExpanded[$group.Tag.Group] = $true
        Update-ResultGroupView -Group $group
    }
}

function Clear-ScanResults {
    $ui = $script:UI
    $ui.ResultsPanel.Children.Clear()
    if ($ui.DriversCards) { $ui.DriversCards.Children.Clear() }
    $script:ResultGroupExpanded = @{}      # a new scan: sections open again only when they have a problem
    foreach ($sev in $script:Severities) { $ui["${sev}Count"].Text = [string][char]0x2013 }
    $script:HealthScore = $null
    $script:HealthScoreGaps = @()
    Reset-BatchSelection      # a new scan: nothing is ticked in "Safe fixes"
    Update-HealthScore
    Set-ResultFilter -Severity ''
    Update-BatchButton
}

# The health score panel above the counters; also re-run on a language switch.
function Update-HealthScore {
    $ui = $script:UI
    if (-not $ui -or -not $ui.HealthScoreText) { return }
    if ($ui.HealthCaption) { $ui.HealthCaption.Text = Get-Text -Key 'health.caption' }
    if ($null -eq $script:HealthScore) {
        $ui.HealthScoreText.Text = [string][char]0x2013
        $ui.HealthEmoji.Text = ''
        $ui.HealthVerdict.Text = Get-Text -Key 'health.none'
        $ui.HealthScoreText.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')
        return
    }
    $gaps = @($script:HealthScoreGaps | Where-Object { $_ })
    # much of the scan did not run: no number and no colour - a neutral "could not check", never "in good shape"
    $failed = @($gaps | Where-Object { $_.Reason -eq 'failed' })[0]
    if ($failed) {
        $ui.HealthScoreText.Text = [string][char]0x2013
        $ui.HealthEmoji.Text = ''
        $ui.HealthVerdict.Text = Get-Text -Key 'health.failed'
        if ($ui.HealthCaption) { $ui.HealthCaption.Text = Get-Text -Key 'health.failedText' -Arguments @{ count = [double]$failed.Count; total = [double]$failed.Total } }
        $ui.HealthScoreText.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextBrush')
        return
    }
    $grade = Get-HealthGrade -Score $script:HealthScore
    # incomplete scan: "~72" and a plain caption saying why, instead of a number that looks exact
    $ui.HealthScoreText.Text = if ($gaps.Count) { [string][char]0x2248 + $script:HealthScore } else { [string]$script:HealthScore }
    if ($gaps.Count -and $ui.HealthCaption) {
        $unknown = @($gaps | Where-Object { $_.Reason -eq 'unknown' })
        $key = if ($unknown.Count) { 'health.partialUnknown' } else { 'health.partialNotAdmin' }
        $ui.HealthCaption.Text = Get-Text -Key $key -Arguments @{ count = $(if ($unknown.Count) { $unknown[0].Count } else { 0 }) }
    }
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

    foreach ($card in @(Get-ResultCards)) {
        $visible = (-not $Severity) -or ((Get-CounterSeverity $card.Tag.Severity) -eq $Severity)
        $card.Visibility = if ($visible) { 'Visible' } else { 'Collapsed' }
    }
    foreach ($group in @(Get-ResultGroups)) { Update-ResultGroupView -Group $group }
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
    Update-HealthRow
}

<#
    The health score and the Premium block (where it is shown) in one row: next to each other (1 : 1.5) from 1150 wide,
    the block under the score below that (CompactHeader, the same switch as the overview tiles - so it also waits for
    the end of a drag). No block: the score has the whole row.
#>
function Get-HealthRowLayout {
    param([bool]$PremiumShown, [bool]$Compact)
    if (-not $PremiumShown) { return @{ PremiumStar = 0; Row = 0; Column = 1; Span = 1; Margin = @(0, 0, 0, 0) } }
    if ($Compact) { return @{ PremiumStar = 0; Row = 1; Column = 0; Span = 2; Margin = @(0, 10, 0, 0) } }
    @{ PremiumStar = 1.5; Row = 0; Column = 1; Span = 1; Margin = @(10, 0, 0, 0) }
}

function Update-HealthRow {
    $ui = $script:UI
    if (-not $ui -or -not $ui.HealthRow -or -not $ui.PremiumKey) { return }
    $compact = [bool]($script:PageLayout -and $script:PageLayout.CompactHeader)
    # the slot holds the Premium key (PRO not active) or the management block (PRO active) - one of them at most
    $slot = @($ui.PremiumKey, $ui.PremiumManage) | Where-Object { $_ }
    $shown = [bool]@($slot | Where-Object { $_.Visibility -eq 'Visible' }).Count
    $layout = Get-HealthRowLayout -PremiumShown $shown -Compact $compact
    $ui.PremiumColumn.Width = [Windows.GridLength]::new($layout.PremiumStar, 'Star')
    $m = $layout.Margin
    foreach ($element in $slot) {
        [Windows.Controls.Grid]::SetRow($element, $layout.Row)
        [Windows.Controls.Grid]::SetColumn($element, $layout.Column)
        [Windows.Controls.Grid]::SetColumnSpan($element, $layout.Span)
        $element.Margin = [Windows.Thickness]::new($m[0], $m[1], $m[2], $m[3])
    }
}

# The window's size changed. While the person drags it (PCScanner.ResizeFreeze), the page layout waits: its switches
# (one column below 900, the header below 1150) move whole panels, and are made once, when the drag ends.
function Update-PageLayoutOnResize {
    param([double]$Width)
    if ($script:ResizeFreeze -and $script:ResizeFreeze.Dragging) { return }
    Set-PageLayout -Width $Width
}

# The drag ended: the page layout of the width the window has now.
function Complete-PageResize {
    $root = $script:UI.Root
    $width = if ($root.ActualWidth -gt 0) { $root.ActualWidth } else { $root.Width }
    Set-PageLayout -Width $width
}

# Holds the page content's width while the window is dragged (see $script:NativeSource). No helper (it could not be
# compiled): the window is laid out at every step, as before.
function Initialize-ResizeFreeze {
    param([Parameter(Mandatory)]$UI)
    $script:ResizeFreeze = $null
    if (-not (Initialize-NativeMethods) -or -not ('PCScanner.ResizeFreeze' -as [type])) { return $false }
    $freeze = New-Object PCScanner.ResizeFreeze $UI.PageContent
    $freeze.add_Ended({ Invoke-UiAction { Complete-PageResize } })
    $UI.Root.add_SourceInitialized({ Invoke-UiAction { $script:ResizeFreeze.Attach($script:UI.Root) } })      # its handle exists from here
    $script:ResizeFreeze = $freeze
    $true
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
    $cards = @(Get-ResultCards)
    $total = $cards.Count
    $shown = @($cards | Where-Object { $_.Visibility -eq 'Visible' }).Count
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
# ONE scan (1.2): there is no scan type to choose any more, neither in the window nor in settings.json. It runs every
# check except the steps of their own (driver updates: the "Drivers" block after the scan). An agent runs its own,
# shorter list (agent\Agent.Checks.ps1, without the component store check): asked for more, each of its scans would end
# with a grey "not run" card.
function Get-SelectedScanMode {
    param([string]$Source = 'Local')
    if ($Source -eq 'Agent') { return 'Quick' }
    'Full'
}

# What the one scan covers and how long it takes (the scan panel).
function Update-ScanHint {
    $script:UI.ScanHint.Text = Get-Text -Key 'scan.hint' -Arguments @{ count = @(Get-ScanChecks -Mode (Get-SelectedScanMode)).Count }
}

function Update-ProfileHint {
    $script:UI.ProfileHint.Text = Get-Text -Key "profile.hint.$script:Profile"
}

# The results of a scan, re-rated for the current profile from the facts that scan kept. Pure (no screen): every
# profile-aware check with kept facts is evaluated again and its cards replaced; all other cards stay as they are.
# Returns the new sorted list, or $null when nothing could be re-rated.
function Get-ProfileReratedResults {
    param([Parameter(Mandatory)]$Scan, [Parameter(Mandatory)][hashtable]$Store, [object[]]$Checks = $script:CheckRegistry)
    $remote = $Scan.Context -and $Scan.Context.Source -ne 'Local'
    $replaced = @{}
    $fresh = New-Object System.Collections.Generic.List[object]
    foreach ($check in @($Checks | Where-Object { $_.ProfileAware })) {
        if (-not $Store.ContainsKey($check.Id)) { continue }
        $evaluate = $check.Evaluate
        $facts = $Store[$check.Id]
        foreach ($result in @(& $evaluate $facts)) {
            $result | Add-Member -NotePropertyName ProducedBy -NotePropertyValue $check.Id -Force
            if ($remote) { $result.Source = $Scan.Context.Source }
            $fresh.Add($result)
        }
        $replaced[$check.Id] = $true
    }
    if (-not $replaced.Count) { return $null }
    $kept = @($Scan.Results | Where-Object { -not $replaced.ContainsKey([string]$_.ProducedBy) })
    , @(Sort-ScanResults -Results ($kept + $fresh.ToArray()))
}

# Home / Work changes only how some findings are rated (encryption, domain / Entra) and which tools
# are offered (group policy). Results already on screen are re-rated from the facts of the last scan.
# The cards are rebuilt ONCE (each card is parsed from XAML; rebuilding the whole list once per profile-aware check
# froze the window for seconds). The work runs on the next dispatcher turn, so "Re-rating..." is drawn first and
# the profile buttons are off until it is done.
function Switch-Profile {
    param([Parameter(Mandatory)][ValidateSet('home', 'work')][string]$Name)
    if ($Name -eq $script:Profile) { return }
    $script:Profile = $Name
    Save-Settings
    Write-Log "PC profile switched to $Name."
    Update-ProfileHint
    if (-not $script:LastScan -or $script:IsScanning) {
        Initialize-ToolsPanel
        return
    }
    $ui = $script:UI
    $script:ProfileRerating = $true
    $previousStatus = $script:ScanStatus
    Set-ScanStatus -Key 'profile.rerating' -Arguments @{ profile = "@profile.$Name" }
    $ui.ProfileHome.IsEnabled = $false
    $ui.ProfileWork.IsEnabled = $false
    $ui.Root.Cursor = [Windows.Input.Cursors]::AppStarting

    $timer = New-Object Windows.Threading.DispatcherTimer([Windows.Threading.DispatcherPriority]::Background)
    $timer.Interval = [TimeSpan]::FromMilliseconds(30)
    $timer.Tag = @{ Name = $Name; Status = $previousStatus }
    $timer.add_Tick({
        param($sender, $e)
        $sender.Stop()
        Invoke-UiAction { Complete-ProfileRerating -Name $sender.Tag.Name -PreviousStatus $sender.Tag.Status }
    })
    $timer.Start()
}

function Complete-ProfileRerating {
    param([string]$Name, $PreviousStatus)
    $ui = $script:UI
    try {
        $scan = $script:LastScan
        if ($scan -and -not $script:IsScanning -and $script:Profile -eq $Name) {
            $remote = $scan.Context -and $scan.Context.Source -ne 'Local'
            $store = if ($remote) { $script:RemoteCheckFacts } else { $script:CheckFacts }
            $results = if ($store) { Get-ProfileReratedResults -Scan $scan -Store $store }
            if ($null -ne $results) {
                $scan.Results = $results
                Show-ScanResults -Results $scan.Results      # also refreshes the tools panel
            }
            else { Initialize-ToolsPanel }
            $scan.Profile = $Name
        }
        else { Initialize-ToolsPanel }
    }
    finally {
        $script:ProfileRerating = $false
        $ui.Root.Cursor = $null
        $ui.ProfileHome.IsEnabled = -not $script:IsScanning
        $ui.ProfileWork.IsEnabled = -not $script:IsScanning
        if ($script:ScanStatus -and $script:ScanStatus.Key -eq 'profile.rerating') {
            if ($PreviousStatus) { Set-ScanStatus -Key $PreviousStatus.Key -Arguments $PreviousStatus.Arguments }
            else { $script:ScanStatus = $null; Update-ScanStatusText }
        }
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

    Update-ToolsSection      # Quick tools: only once the scan has finished
    $ui.PermissionCheck.IsEnabled = -not $Scanning
    $ui.ProfileHome.IsEnabled = -not $Scanning
    $ui.ProfileWork.IsEnabled = -not $Scanning
    $buttonKey = if ($Scanning) { 'scan.scanning' } elseif ($script:LastScan) { 'scan.again' } else { 'scan.button' }
    $ui.ScanButtonText.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, $buttonKey)
    if ($Scanning) { $ui.ProgressArea.Visibility = 'Visible' }
    Update-DriversSection      # the Drivers block: only after a scan of this PC
    Update-ScanButton
    Update-CopyTicketButton
    Update-FixButtonsEnabled
}

function Start-Scan {
    if ($script:IsScanning -or $script:ProfileRerating -or $script:LanguageSwitching) { return }      # a profile re-rating / language switch finishes first (a moment)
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

    $mode = Get-SelectedScanMode -Source $context.Source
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
    Reset-ScanCache -Remote:($context.Source -ne 'Local')
    Reset-DriverStep      # what the Drivers step found belongs to the scan it was run on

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
        Clear-CheckCache -CheckId $Check.Id -Remote:($s.Context.Source -ne 'Local')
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
                Clear-CheckCache -CheckId $check.Id -Remote:($s.Context.Source -ne 'Local')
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

# The scan broke off: nothing of it, and nothing of the scan before it, stays as a result.
function Stop-ScanAfterError {
    param([string]$Message)
    Write-Log -Level ERROR -Message "Scan interrupted, cached results cleared: $Message"
    $script:ScanTimer.Stop()
    $s = $script:ScanState
    if ($s -and $s.Transport) {
        if ($s.Job) { try { & $s.Transport.Stop $s.Job } catch { Write-Log -Level WARN -Message "Scan job not stopped: $($_.Exception.Message)" } }
        try { & $s.Transport.Close } catch { Write-Log -Level WARN -Message "Scan transport not closed: $($_.Exception.Message)" }
        if ($s.Context -and $s.Context.Source -ne 'Local') { $script:ScanTransport = New-LocalTransport }
    }
    $script:ScanState = $null
    $script:LastScan = $null
    $script:IsScanning = $false
    Reset-ScanCache
    try { Reset-DriverStep } catch { Write-Log -Level ERROR -Message "After the interrupted scan: $($_.Exception.Message)" }
    # each on its own: the window part that broke the scan must not keep the rest from being cleared
    foreach ($update in @(
            { Clear-ScanResults },
            { Set-ScanStatus -Key 'scan.interrupted' },
            { Set-ScanUiState -Scanning $false },
            { Initialize-ToolsPanel },
            { if (-not $script:DemoMode) { Set-SystemHeader -Info (Get-SystemInfo); if (-not $script:HeaderJob) { Start-HeaderJob } } })) {
        try { & $update } catch { Write-Log -Level ERROR -Message "After the interrupted scan: $($_.Exception.Message)" }
    }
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
                        tag      = $(if ($r.Source -eq 'Mock') { '@ticket.mockTag' } elseif ($r.PSObject.Properties['Acknowledged'] -and $r.Acknowledged) { '@ticket.ackTag' } else { '' })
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
                        outcome = $(if ($entry.PSObject.Properties['Reason'] -and $entry.Reason) { New-JoinedTextArg -Keys @("fix.outcome.$($entry.Outcome)", $script:FixFailureTexts[$entry.Reason][0]) -Separator ' - ' } else { "@fix.outcome.$($entry.Outcome)" })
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
    # no updates in demo mode or without a repository (thresholds.json update.updateRepo = "")
    $ui.CheckUpdatesButton.IsEnabled = -not $script:DemoMode -and [bool](Get-UpdateSetting 'updateRepo')
    $ui.CheckUpdatesButton.add_Click({ Invoke-UiAction { Invoke-ManualUpdateCheck } })
    # "Start without the UAC prompt": only where it can work (Test-ElevatedStartOffered); ticked = this account's task is there
    if (Test-ElevatedStartOffered) {
        $ui.NoPromptCheck.IsChecked = [bool](Get-ElevatedStartTask)
        $ui.NoPromptCheck.Visibility = 'Visible'
        Set-NoPromptNote -Note $ui.NoPromptNote -Text (Get-Text -Key 'about.noPrompt.note')
        $ui.NoPromptCheck.add_Click({ param($sender, $e) Invoke-UiAction { Switch-ElevatedStart -Check $sender -Note ([Windows.Window]::GetWindow($sender).FindName('NoPromptNote')) } })
    }
    $ui
}

function Set-NoPromptNote {
    param($Note, [string]$Text)
    if (-not $Note) { return }
    $Note.Text = $Text
    $Note.Visibility = if ($Text) { 'Visible' } else { 'Collapsed' }
}

# The person ticked / unticked "Start without the UAC prompt". Ticked but refused: unticked again, and why.
function Switch-ElevatedStart {
    param([Parameter(Mandatory)]$Check, $Note)
    if ($Check.IsChecked) {
        $result = Enable-ElevatedStart
        if ($result.On) { Set-NoPromptNote -Note $Note -Text (Get-Text -Key 'about.noPrompt.on') }
        else {
            $Check.IsChecked = $false
            Set-NoPromptNote -Note $Note -Text (Get-Text -Key 'about.noPrompt.refused' -Arguments @{ reasons = (@($result.Problems | Select-Object -First 3) -join '; ') })
        }
    }
    else {
        if (Disable-ElevatedStart) { Set-NoPromptNote -Note $Note -Text (Get-Text -Key 'about.noPrompt.off') }
        else { $Check.IsChecked = $true; Set-NoPromptNote -Note $Note -Text (Get-Text -Key 'about.noPrompt.offFailed') }
    }
}

# ============================================================================
#  Premium (Guardian + safe drivers): the paid subscription - shown, not sold (no payment is wired)
# ============================================================================
<#
    Guardian (Вартовий) - the 24/7 watch in the background, which tells early about what shows warning signs - plus the
    safe driver installation. Next to the health score once a scan of THIS PC is on screen (not another PC's): the
    Premium key where PRO is not active (its description panel, Show-PremiumPanel), the management block where it is.
    Nothing is bought, nothing of the free scan is hidden. The driver installs carry a "PRO - Guardian" tag
    ($script:GuardianOfferFixIds, New-FixButton); locked, they open the description panel instead of running.
#>
$script:GuardianOfferFixIds = @('installDeviceDriver', 'installDriverUpdate', 'installAllDriverUpdates')

function Test-GuardianOfferShown {
    param($Scan = $script:LastScan)
    [bool]($Scan -and (Test-ScanIsThisPc))
}

# The mascot's calm green frame (guardian.pet.idleFrameIndex) - $null when it is not there.
function Get-GuardianOfferImagePath {
    param([string]$Root = $script:AppRoot)
    $index = 44
    try { $configured = (Get-GuardianConfig).pet.idleFrameIndex['green']; if ($null -ne $configured) { $index = [int]$configured } } catch { }
    $path = Join-Path $Root ('assets\guardian\green_march\f_{0:D3}.png' -f $index)
    if (Test-Path -LiteralPath $path -PathType Leaf) { $path } else { $null }
}

<#
    Guardian on this PC, read (never assumed): 'running' = its process holds its mutex now (Enter-GuardianInstance);
    'scheduled' = not running, but its Task Scheduler start is registered; 'ready' = neither. Only asked where PRO is
    unlocked - a locked copy shows the Premium key.
#>
function Get-GuardianLiveState {
    param([scriptblock]$Running = { $m = $null; if ([Threading.Mutex]::TryOpenExisting('Local\PCScanner.Guardian', [ref]$m)) { $m.Dispose(); $true } else { $false } },
        [scriptblock]$Scheduled = { Test-GuardianScheduled })
    try { if (& $Running) { return 'running' } } catch { }
    try { if (& $Scheduled) { return 'scheduled' } } catch { }
    'ready'
}

<#
    The Premium slot next to the health score, once a scan of this PC is on screen: PRO not active = the Premium key
    (step 1); PRO active = the management block (step 3, Update-PremiumManage).
#>
function Update-GuardianOffer {
    $ui = $script:UI
    if (-not $ui -or -not $ui.PremiumKey) { return }
    $shown = Test-GuardianOfferShown
    $unlocked = [bool]($shown -and (Test-ProUnlocked))
    if ($ui.PremiumKey) {
        $key = $shown -and -not $unlocked
        $ui.PremiumKey.Visibility = if ($key) { 'Visible' } else { 'Collapsed' }
        if ($key -and -not $ui.PremiumKeyImage.Source) {
            $image = Get-GuardianOfferBitmap
            if ($image) { $ui.PremiumKeyImage.Source = $image } else { $ui.PremiumKeyImage.Visibility = 'Collapsed' }
        }
    }
    if ($ui.PremiumManage) {
        $ui.PremiumManage.Visibility = if ($unlocked) { 'Visible' } else { 'Collapsed' }
        if ($unlocked) { Update-PremiumManage }
    }
    Update-HealthRow
}

# The mascot's calm green frame as an image for the window; $null when it is not there or cannot be read.
function Get-GuardianOfferBitmap {
    $path = Get-GuardianOfferImagePath
    if (-not $path) { return $null }
    try {
        $image = New-Object Windows.Media.Imaging.BitmapImage
        $image.BeginInit(); $image.CacheOption = 'OnLoad'; $image.UriSource = [Uri]$path; $image.EndInit(); $image.Freeze()
        $image
    }
    catch { $null }
}

<#
    Premium, the full description (step 2 of the premium screen; src\ui\PremiumDialog.xaml): opened by the Premium key.
    What it holds, how it is turned on, "Try 7 days free" and "Close". "Try 7 days free" opens Freemius' own secure page
    in the default browser (Open-PremiumCheckout, step 4b); the code from the e-mail is entered in "Enter code".
#>
# The panel, filled but not shown (so it can be checked without a click).
function New-PremiumDialog {
    $ui = Import-Xaml -Path $script:Paths.PremiumXaml
    $ui.Root.Resources.MergedDictionaries.Add($script:UI.Root.Resources)      # styles + texts of the main window
    $ui.Root.Title = Get-Text -Key 'premium.panel.windowTitle'
    $ui.Root.MaxHeight = [Windows.SystemParameters]::WorkArea.Height      # never taller than the screen: its body scrolls instead
    $image = Get-GuardianOfferBitmap
    if ($image) { $ui.PremiumPanelImage.Source = $image } else { $ui.PremiumPanelImage.Visibility = 'Collapsed' }
    $ui.PremiumTrialButton.Tag = $ui.PremiumTrialNotice
    $ui.PremiumTrialButton.add_Click({ param($sender, $e) Invoke-UiAction { Open-PremiumCheckout -Notice $sender.Tag } })
    $ui.PremiumCloseButton.add_Click({ param($sender, $e) [Windows.Window]::GetWindow($sender).Close() })
    $ui.PremiumEnterCodeLink.add_Click({ param($sender, $e) Invoke-UiAction { Show-PremiumActivateDialog -Owner ([Windows.Window]::GetWindow($sender)) } })
    $ui
}

<#
    "Try 7 days free": Freemius' secure page in the default browser (Get-FreemiusCheckoutUrl - its link built from
    src\config\freemius.json, sandbox or production). Only Freemius' own https checkout is ever opened. The panel says
    what happened: opened (then the code comes by e-mail: "Enter code" just below), or not configured in this build, or
    the browser could not be opened (with the link to copy). Nothing is paid or entered in PC Scanner.
#>
function Open-PremiumCheckout {
    param([Parameter(Mandatory)]$Notice, [string]$ConfigPath = $script:PremiumConfigPath, [scriptblock]$Open = { param($Url) Start-Process -FilePath $Url })
    $url = Get-FreemiusCheckoutUrl -Config (Read-FreemiusConfig -Path $ConfigPath)
    if (-not (Test-FreemiusCheckoutUrl -Url $url)) {
        Write-Log -Level WARN -Message 'Premium: "Try 7 days" - the payment page is not configured in this build (src\config\freemius.json).'
        Set-PremiumNotice -Notice $Notice -Text (Get-Text -Key 'premium.panel.notConfigured')
        return $null
    }
    try {
        & $Open $url
        Write-Log 'Premium: "Try 7 days" - Freemius'' payment page was opened in the browser.'
        Set-PremiumNotice -Notice $Notice -Text (Get-Text -Key 'premium.panel.opened')
    }
    catch {
        Write-Log -Level WARN -Message "Premium: the browser could not be opened: $($_.Exception.Message)"
        Set-PremiumNotice -Notice $Notice -Text (Get-Text -Key 'premium.panel.browserFailed' -Arguments @{ url = $url })
    }
    $url
}

function Set-PremiumNotice {
    param([Parameter(Mandatory)]$Notice, [string]$Text)
    $Notice.Text = $Text
    $Notice.Visibility = 'Visible'
}

<#
    Premium active: the management block (step 3 of the premium screen; MainWindow.xaml PremiumManage), where PRO is
    active. "PRO ACTIVATED"; what is known of the subscription; the 24/7 watch's live state; "Safe drivers - active";
    "Manage subscription" / "Cancel subscription" (both lead to the person's Freemius account: Show-PremiumManageNotice).
      The watch   follows PRO: its start with Windows is registered by itself, one UAC (premium\GuardianConsent.ps1),
                  and the app starts its process now (Invoke-GuardianAutoStart) - no start / stop button. Its line
                  says what the Task Scheduler really has: "on - starts with Windows" only when registered; else "not
                  on" with "Turn on 24/7 protection" (the same call), "Turning on..." while Windows asks, and for a
                  working copy (not in Program Files) that it needs the installed version. Never "on guard" for a
                  watch that would not survive a restart.
    The subscription line says only what is known: trial / renewing / cancelled where the kind is known, else neutral
    "Active until <date>" - never a renewal it cannot vouch for (the licence answer has no such fields: License.ps1,
    Set-PremiumSubscriptionFromLicence). The owner key (setup\ProUnlock.ps1) has no end date and says so.
#>
$script:PremiumSubscription = $null      # @{ ActiveUntil = [datetime]; Price = '$2.90'; Licence; Kind = 'trial' | 'renewing' | 'cancelled' | $null }
$script:PremiumPrice = '$2.90'

# What the block shows. Pure: the subscription; Guardian's start with Windows - registered (-Scheduled), this copy
# installed (-Installed), the registration of this session (-ScheduleState: 'registering' / 'failed' / ... or none).
function Get-PremiumManageView {
    param($Subscription, [bool]$Scheduled, [bool]$Installed = $true, [string]$ScheduleState)
    # Kind (Set-PremiumSubscriptionFromLicence): trial / renewing / cancelled only where it is really known; else
    # neutral - a date, never a renewal it cannot vouch for
    $kind = if ($Subscription) { [string]$Subscription.Kind } else { '' }
    $price = if ($Subscription -and $Subscription.Price) { [string]$Subscription.Price } else { $script:PremiumPrice }
    $date = if ($Subscription -and $Subscription.ActiveUntil) { ([datetime]$Subscription.ActiveUntil).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) } else { $null }
    if ($kind -eq 'renewing') { $lineKey = 'premium.manage.renewing'; $lineArgs = @{ price = $price } }
    elseif ($kind -eq 'trial' -and $date) { $lineKey = 'premium.manage.trialUntil'; $lineArgs = @{ date = $date } }
    elseif ($kind -eq 'cancelled' -and $date) { $lineKey = 'premium.manage.cancelledUntil'; $lineArgs = @{ date = $date } }
    elseif ($date) { $lineKey = 'premium.manage.activeUntil'; $lineArgs = @{ date = $date } }
    elseif ($Subscription -and $Subscription.Licence) { $lineKey = 'premium.manage.activeLicence'; $lineArgs = @{} }
    else { $lineKey = 'premium.manage.activeOwner'; $lineArgs = @{} }
    # "on" only where the Task Scheduler has it (it survives a restart); then Windows asking now; a working copy cannot
    # have it; else "not on" - with the button (and amber where Windows refused)
    $monitor = if ($Scheduled) { 'on' }
    elseif ($ScheduleState -eq 'registering') { 'registering' }
    elseif (-not $Installed) { 'portable' }
    elseif ($ScheduleState -eq 'failed') { 'failed' }
    else { 'off' }
    $keys = @{ on = 'premium.manage.monitorOn'; registering = 'premium.manage.monitorRegistering'; portable = 'premium.manage.monitorPortable'
        failed = 'premium.manage.monitorFailed'; off = 'premium.manage.monitorOff' }
    $dots = @{ on = '#3FD7C5'; registering = '#7F9C98'; portable = '#7F9C98'; failed = '#FFB938'; off = '#7F9C98' }
    [pscustomobject]@{
        LineKey = $lineKey; LineArgs = $lineArgs
        Monitor = $monitor; MonitorKey = $keys[$monitor]; MonitorDot = $dots[$monitor]
        EnableButton = ($monitor -in 'off', 'failed')
        DriversActive = $true
    }
}

function Update-PremiumManage {
    $ui = $script:UI
    if (-not $ui -or -not $ui.PremiumManage) { return }
    $view = Get-PremiumManageView -Subscription $script:PremiumSubscription -Scheduled (Test-GuardianScheduled) -Installed ($script:InstallKind -eq 'installed') `
        -ScheduleState ([string]$script:GuardianScheduleState)
    $ui.PremiumManageLine.Text = Get-Text -Key $view.LineKey -Arguments $view.LineArgs
    $ui.PremiumMonitorStatus.Text = Get-Text -Key $view.MonitorKey
    # turquoise only for what really is on; neutral while not on / Windows asks; amber where Windows refused
    $ui.PremiumMonitorDot.Fill = [Windows.Media.SolidColorBrush]([Windows.Media.ColorConverter]::ConvertFromString($view.MonitorDot))
    $ui.PremiumScheduleButton.Visibility = if ($view.EnableButton) { 'Visible' } else { 'Collapsed' }
    $ui.PremiumDriversStatus.Visibility = if ($view.DriversActive) { 'Visible' } else { 'Collapsed' }
    if (-not $ui.PremiumManageImage.Source) {
        $image = Get-GuardianOfferBitmap
        if ($image) { $ui.PremiumManageImage.Source = $image } else { $ui.PremiumManageImage.Visibility = 'Collapsed' }
    }
}

<#
    The watch follows PRO: while PRO is active (a subscription or the owner key), the app itself makes sure Guardian
    runs - when PC Scanner starts, and once per session. It starts Guardian's PROCESS only: its start with Windows (the
    Task Scheduler) is registered by premium\GuardianConsent.ps1 (one UAC), not from here. After a few seconds its state
    is read again: running = ok; otherwise 'failed' - logged. The Premium block shows the start with Windows, not this
    process. One try per session: no start loop if something stops it. Not in demo mode.
#>
$script:GuardianAutoStart = $null      # @{ State = 'starting' | 'ok' | 'failed'; At = [datetime]; Reason }

# What to do. Pure.
function Get-GuardianAutoStartAction {
    param([bool]$Unlocked, [bool]$Demo, [string]$LiveState, $Attempt)
    if (-not $Unlocked -or $Demo) { return 'none' }
    if ($LiveState -eq 'running') { return 'none' }
    if ($Attempt) { return 'none' }      # once per session
    'start'
}

function Invoke-GuardianAutoStart {
    param([int]$CheckAfterMs = 8000)
    $action = Get-GuardianAutoStartAction -Unlocked (Test-ProUnlocked) -Demo ([bool]$script:DemoMode) -LiveState (Get-GuardianLiveState) -Attempt $script:GuardianAutoStart
    if ($action -ne 'start') { return $false }
    $script:GuardianAutoStart = @{ State = 'starting'; At = (Get-Date); Reason = $null }
    Write-Log 'Guardian: PRO is active and Guardian does not run - starting it.'
    try { Start-GuardianProcess }
    catch {
        $script:GuardianAutoStart.State = 'failed'
        $script:GuardianAutoStart.Reason = $_.Exception.Message
        Write-Log -Level WARN -Message "Guardian: could not be started: $($_.Exception.Message)"
        Update-GuardianOffer
        return $true
    }
    Update-GuardianOffer
    # its process needs a moment to take its mutex: then read what really is
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds($CheckAfterMs)
    $timer.add_Tick({ param($sender, $e) $sender.Stop(); Invoke-UiAction { Complete-GuardianAutoStart } })
    $timer.Start()
    $true
}

function Complete-GuardianAutoStart {
    param([string]$LiveState = (Get-GuardianLiveState))
    if (-not $script:GuardianAutoStart) { return }
    if ($LiveState -eq 'running') { $script:GuardianAutoStart.State = 'ok'; Write-Log 'Guardian: started - on guard.' }
    else {
        $script:GuardianAutoStart.State = 'failed'
        Write-Log -Level WARN -Message "Guardian: started, but it does not run ($LiveState) - see Guardian's own lines above in this log."
    }
    Update-GuardianOffer
}

<#
    "Manage subscription" / "Cancel subscription": the subscription lives in the person's own Freemius account
    (Get-FreemiusPortalUrl - its login by e-mail; PC Scanner cannot sign anyone in: a one-time login link needs the
    product's secret key, which the app never has). The box says where and how, honestly; "Open" opens that page in
    the browser, nothing else. PC Scanner itself changes and cancels nothing.
#>
function Show-PremiumManageNotice {
    param([Parameter(Mandatory)][ValidateSet('manage', 'cancel')][string]$Kind, [scriptblock]$Open = { param($Url) Start-Process -FilePath $Url -ErrorAction Stop })
    Write-Log "Premium: '$Kind subscription' was pressed."
    $go = Show-ConfirmDialog -Title (Get-Text -Key "premium.manage.${Kind}Title") -Message (Get-Text -Key "premium.manage.${Kind}Text") `
        -ConfirmText (Get-Text -Key 'premium.manage.openPortal') -CancelText (Get-Text -Key 'premium.close')
    if (-not $go) { return $null }
    $url = Get-FreemiusPortalUrl
    try { & $Open $url; Write-Log 'Premium: the Freemius account page was opened in the browser.' }
    catch {
        Write-Log -Level WARN -Message "Premium: the browser could not be opened: $($_.Exception.Message)"
        [void](Show-ConfirmDialog -Title (Get-Text -Key "premium.manage.${Kind}Title") -Message (Get-Text -Key 'premium.panel.browserFailed' -Arguments @{ url = $url }) -ConfirmText (Get-Text -Key 'premium.close'))
    }
    $url
}

function Show-PremiumPanel {
    $ui = New-PremiumDialog
    if ($script:UI.Root.IsVisible) { $ui.Root.Owner = $script:UI.Root } else { $ui.Root.WindowStartupLocation = 'CenterScreen' }
    if (Initialize-NativeMethods) { Set-DarkTitleBar -Window $ui.Root }
    Write-Log 'Premium: the description panel was opened.'
    $script:PremiumPanel = $ui
    try { [void]$ui.Root.ShowDialog() } finally { $script:PremiumPanel = $null }
}

# Guardian's own process, now: hidden, STA, its own Start-Guardian.ps1 (one per signed-in user - a second start ends at
# once). Throws when Windows does not start it.
function Start-GuardianProcess {
    param([string]$Script = (Join-Path $PSScriptRoot 'guardian\Start-Guardian.ps1'))
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -WindowStyle Hidden -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "{0}"' -f $Script)
}

function Show-AboutDialog {
    $ui = New-AboutDialog
    if ($script:UI.Root.IsVisible) { $ui.Root.Owner = $script:UI.Root } else { $ui.Root.WindowStartupLocation = 'CenterScreen' }
    if (Initialize-NativeMethods) { Set-DarkTitleBar -Window $ui.Root }
    $script:AboutDialog = $ui
    try { [void]$ui.Root.ShowDialog() } finally { $script:AboutDialog = $null }
}

# "Windows 11 Pro 24H2 (26100.2033)" from the CurrentVersion values. Pure. Windows 11 still says "Windows 10" in
# ProductName: build 22000 and later is Windows 11.
function ConvertTo-WindowsVersionText {
    param([string]$ProductName, [string]$DisplayVersion, [string]$Build, [string]$Ubr)
    if (-not $ProductName) { return $null }
    $name = $ProductName.Trim()
    if ([int]('0' + ($Build -replace '\D', '')) -ge 22000) { $name = $name -replace '^Windows 10\b', 'Windows 11' }
    $text = if ($DisplayVersion) { "$name $DisplayVersion" } else { $name }
    if ($Build) { $text += ' ({0}{1})' -f $Build, $(if ($Ubr) { ".$Ubr" } else { '' }) }
    $text
}

# The versions shown next to "Send feedback" so the person can type them into the form if they like. Only SHOWN:
# nothing is put into the address or sent. "PC Scanner 1.1 · Windows 11 Pro 24H2 (26100.2033)"
function Get-FeedbackVersionText {
    $windows = $null
    try {
        $cv = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        $windows = ConvertTo-WindowsVersionText -ProductName $cv.ProductName -DisplayVersion $cv.DisplayVersion -Build $cv.CurrentBuild -Ubr ([string]$cv.UBR)
    }
    catch { }
    if (-not $windows) { $windows = 'Windows ' + [Environment]::OSVersion.Version.ToString() }
    'PC Scanner {0} {1} {2}' -f (Get-AppVersionText), [char]0x00B7, $windows
}

# The feedback form in the default browser. Only the fixed address above: an empty form, no data from this PC.
# When it cannot be opened (no browser, blocked by a policy): no error box - a plain message with the address to
# copy. Returns $true when the browser was asked to open it. -Open is replaceable for tests.
function Open-FeedbackForm {
    param([scriptblock]$Open = { param($Url) Start-Process -FilePath $Url -ErrorAction Stop })
    try { & $Open $script:FeedbackUrl; return $true }
    catch {
        Write-Log -Level WARN -Message "The feedback form could not be opened: $($_.Exception.Message)"
        $copy = Show-ConfirmDialog -Title (Get-Text -Key 'feedback.failedTitle') -Message (Get-Text -Key 'feedback.failedText') `
            -Command $script:FeedbackUrl -Notes @(Get-Text -Key 'feedback.versions' -Arguments @{ versions = (Get-FeedbackVersionText) }) `
            -ConfirmText (Get-Text -Key 'feedback.copyLink') -CancelText (Get-Text -Key 'feedback.close')
        if ($copy) {
            try { Set-ClipboardText -Text $script:FeedbackUrl } catch { Write-Log -Level WARN -Message "Feedback link not copied: $($_.Exception.Message)" }
        }
        return $false
    }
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
    $ui.PermissionCheck.add_Checked({ Invoke-UiAction { Update-ScanButton; Update-FixButtonsEnabled; [void](Invoke-GuardianPendingTool) } })
    $ui.PermissionCheck.add_Unchecked({ Invoke-UiAction { Update-ScanButton; Update-FixButtonsEnabled } })
    $ui.ToolsToggle.add_Click({ Invoke-UiAction { Switch-ToolsPanel } })
    $ui.ToolsList.add_SizeChanged({ Invoke-UiAction { Update-ToolsGrid } })      # 3 / 2 / 1 columns by width
    $ui.ScanButton.add_Click({ Invoke-UiAction { Start-Scan } })
    $ui.DriversCheckButton.add_Click({ Invoke-UiAction { Start-DriverStep } })
    $ui.UpdateButton.add_Click({ Invoke-UiAction { Invoke-UpdateNow -Consent } })      # the press IS the consent
    # the window is on screen: after an update, tell the helper this version started (else it puts the old one back)
    $ui.Root.add_ContentRendered({ Invoke-UiAction { [void](Confirm-UpdateStarted) } })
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
    $ui.FixSelectedButton.add_Click({ Invoke-UiAction { Invoke-FixAll -Only (Get-BatchSelectedIds) } })
    $ui.SafeFixesAll.add_Click({ Invoke-UiAction { Switch-AllSafeFixes } })
    $ui.FixCompareClose.add_Click({ Invoke-UiAction { Hide-FixCompare } })
    $ui.UndoButton.add_Click({ Invoke-UiAction { Invoke-UndoChanges } })
    $ui.FixBlockedRestart.add_Click({ Invoke-UiAction { Invoke-PcRestart } })
    $ui.OpenLogsButton.add_Click({ Invoke-UiAction { Open-LogsFolder } })
    $ui.FeedbackButton.add_Click({ Invoke-UiAction { Open-FeedbackForm } })
    $ui.AboutButton.add_Click({ Invoke-UiAction { Show-AboutDialog } })
    $ui.PremiumKey.add_Click({ Invoke-UiAction { Show-PremiumPanel } })
    # the management block (PRO active): the subscription placeholders (the watch has no button: it follows PRO)
    $ui.PremiumManageButton.add_Click({ Invoke-UiAction { Show-PremiumManageNotice -Kind 'manage' } })
    $ui.PremiumCancelLink.add_Click({ Invoke-UiAction { Show-PremiumManageNotice -Kind 'cancel' } })
    # "Turn on 24/7 protection" (only where it is not on): the same registration as the automatic one - one UAC
    $ui.PremiumScheduleButton.add_Click({ Invoke-UiAction { [void](Invoke-GuardianScheduleRegister -Trigger button) } })
    $ui.Root.add_ContentRendered({ Invoke-UiAction { Set-AppIcon } })      # the logo has its size only once the window is drawn
    # the guardian's request (a tool it recommends, src\guardian\Guardian.Actions.ps1): asked about once the window is up
    $ui.Root.add_ContentRendered({ Invoke-UiAction { [void](Show-GuardianToolRequest) } })
    $ui.Root.add_ContentRendered({ Invoke-UiAction { Start-WhatsNewCard } })      # once after an update: "What's new"
    $ui.DiskUsageHeaderButton.add_Click({ Invoke-UiAction { Open-DiskUsageFromHeader } })
    $ui.Root.add_SizeChanged({
        param($sender, $e)
        Invoke-UiAction { Update-PageLayoutOnResize -Width $e.NewSize.Width }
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
            $failure = $_
            Stop-ScanAfterError -Message $failure.Exception.Message
            Show-AppError -ErrorRecord $failure
        }
    })
    $script:JobTimer.add_Tick({
        try { Receive-HeaderJob }
        catch { $script:JobTimer.Stop(); Write-Log -Level ERROR -Message "Header job: $($_.Exception.Message)" }
    })
    $script:TaskTimer.add_Tick({
        try { Step-UiTasks }
        catch {
            # Step-UiTasks handles each task's failure itself. Whatever still gets here: the waiting tasks stay.
            $failure = $_
            Write-Log -Level ERROR -Message "Background task poll failed, $($script:UiTasks.Count) task(s) kept: $($failure.Exception.Message)"
            if ($script:UiTasks.Count) { $script:TaskTimer.Start() }
            Show-AppError -ErrorRecord $failure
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
    $script:DriverStepTimer = New-Object Windows.Threading.DispatcherTimer      # the Drivers step: its job and progress bar
    $script:DriverStepTimer.Interval = [TimeSpan]::FromMilliseconds(300)
    $script:DriverStepTimer.add_Tick({ Invoke-UiAction { Step-DriverStep } })
    Set-DriversIcon

    $script:UI[$script:Profiles[$script:Profile]].IsChecked = $true
    Initialize-SystemInfo
    Initialize-BackgroundWorker
    Initialize-ToolsPanel
    Set-AdminBadge
    Update-LocalizedUi
    Update-ScanButton
    Register-UiEvents
    [void](Initialize-ResizeFreeze -UI $script:UI)      # a drag of the window's edge stays smooth (no re-wrap at every step)
    Initialize-RemoteModule -Settings $settings
    # after the remote module: Save-Settings keeps its server address ("What's new", src\setup\WhatsNew.ps1)
    [void](Initialize-WhatsNew -SettingsExisted ([bool]$settings.existed))
    [void](Initialize-AppFilesUnblock)      # a ZIP from the internet: its own files unblocked, once per version (setup\Unblock.ps1)
    if ($script:DemoMode) {
        # screenshots: sample data only, no fix tools, DEMO badge
        $script:UI.MockBadge.Visibility = 'Visible'
        Update-ToolsSection      # demo: never shown
        $script:UI.ExtraActionsPanel.Visibility = 'Collapsed'
        Write-Log 'Demo mode: sample data from demo-data.json, nothing is read from this PC.'
    }
    else {
        Start-HeaderJob
        Start-RestorePointProbe      # "Undo changes" also shows when this PC already has restore points
        [void](Show-UpdateRollbackNote)      # a new version that did not start: the old one is back, and says so
        [void](Start-UpdateCheck)    # one quiet request to GitHub: a banner only if there is a newer version
        [void](Initialize-DesktopShortcut)      # once, at the first start: a "PC Scanner" shortcut on the desktop
        [void](Initialize-StartMenuShortcut)    # and in the Start menu (src\setup\DesktopShortcut.ps1)
        Set-PremiumSubscriptionFromLicence      # the manage block's line from the kept licence
        [void](Invoke-PremiumLicenseCheck -Force)   # the licence checked now (in the background), then once a day
        Start-PremiumLicenseSchedule
        [void](Invoke-GuardianAutoStart)        # PRO active: Guardian runs - started here if it does not
        [void](Invoke-GuardianScheduleFollowPro)    # PRO gone: its start with Windows removed (premium\GuardianConsent.ps1)
        Start-GuardianScheduleAuto -Trigger startup -DelayMs 2500      # PRO active, installed, not registered: one UAC
    }

    if (Initialize-NativeMethods) { Set-DarkTitleBar -Window $script:UI.Root }
    try { Set-StartupWindowPlacement -Window $script:UI.Root }
    catch { Write-Log -Level WARN -Message "Window placement failed, using XAML defaults: $($_.Exception.Message)" }
}

# Dot-sourcing (". .\PCScanner.ps1") only loads the functions - handy for tests.
if ($MyInvocation.InvocationName -ne '.') {
    # held while PC Scanner runs: the installer asks to close it before it replaces the files (installer\PCScanner.iss AppMutex)
    try { $script:AppInstance = New-Object Threading.Mutex($false, 'Global\PCScanner.App') } catch { $script:AppInstance = $null }
    try {
        Write-Log "PC Scanner started. PowerShell $($PSVersionTable.PSVersion), admin=$(Test-IsAdmin), viewOnly=$($script:ViewOnlyMode), edition=$($script:Edition), root=$($script:AppRoot), copy=$($script:InstallKind)"
        Initialize-DataFolders      # installed copy with rights: its folder in %ProgramData% made or repaired, old data moved
        if ($HideConsole -and (Initialize-NativeMethods)) { Hide-ConsoleWindow }
        Initialize-App
        $script:UI.Root.Add_ContentRendered({ Send-ReadySignal })      # the window is on the screen: the launcher may end
        [void]$script:UI.Root.ShowDialog()
        Write-Log 'PC Scanner closed.'
    }
    catch {
        $text = Format-ErrorText -ErrorRecord $_
        Write-Log -Level ERROR -Message ("Fatal: {0}`n{1}" -f $text, $_.ScriptStackTrace)
        $message = Get-Text -Key 'error.startFailed' -Arguments @{ message = $text }      # fails: the trap at the top says it
        Send-ReadySignal      # its own message comes: the launcher does not add one
        [void][Windows.MessageBox]::Show($message, (Get-Text -Key 'error.title'), 'OK', 'Error')
        exit 1
    }
}
