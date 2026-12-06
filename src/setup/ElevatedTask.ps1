<#
    The elevated tasks of an INSTALLED PC Scanner (1.2, item 3c). Both in the Task Scheduler folder \PC Scanner\:

      Start without prompt - <SID>   PC Scanner from its shortcut without the UAC prompt, for ONE account (an
                                     administrator), only after the person ticked it in "About". RunLevel Highest, on
                                     demand only (no trigger); only that account, SYSTEM and Administrators may see or run it
      Disk health reader             SYSTEM, at start-up and once a day: reads only the disks' reliability counters (wear,
                                     temperature) into %ProgramData%\PCScanner\disk-counters.json for the guardian, which
                                     runs without rights. Registered with the guardian's schedule, removed with it

    THE RULE: an elevated task runs code ONLY from a folder only Administrators can write to - else any process of the
    user replaces a script and the task runs it with Administrator rights. So a task is registered only when:
      - the copy is installed (Program Files, src\setup\DataPaths.ps1), never a portable one;
      - no folder on the way to it, and nothing in it, is a junction or a symbolic link;
      - the app folder and EVERY folder and file in it is owned by Administrators / SYSTEM / TrustedInstaller and gives
        no one else a right to change it (Users, Authenticated Users, Everyone, INTERACTIVE, the user ...). An
        inherit-only entry (CREATOR OWNER of Program Files) is not one: every child is checked by itself;
      - cmd.exe, powershell.exe and schtasks.exe are Windows' own (System32, signed by Microsoft).
    And the elevated process started by the task checks the same again first (Confirm-ElevatedStart, -FromTask in
    PCScanner.ps1) - with .NET only, before any cmdlet - and when anything changed it removes its task and stops: the
    next start asks UAC as before.

    THE ENVIRONMENT: a task gets the user's environment (HKCU\Environment, which every process of the user may write).
    The Task Scheduler expands %...% in the program, its arguments and its folder, and .NET loads a "profiler" DLL named in
    COR_* variables before the first line of a script. So: no % anywhere in the task (full paths from Windows, never from
    the environment); the task starts cmd.exe /D (no AutoRun, not .NET), which clears every variable known to load code
    into .NET or change PowerShell and sets PSModulePath to Windows' own modules, then starts powershell.exe by its full
    path; and the elevated process refuses to run while any COR_ / COMPLUS_ / CORECLR_ / DOTNET_ / APPDOMAIN_MANAGER_
    variable is still there (cmd cannot clear by prefix without %, so a variable not on the list is caught there).
#>

$script:ElevatedTaskFolder = '\PC Scanner\'
$script:ElevatedTaskPrefix = 'Start without prompt - '
$script:DiskReaderTaskName = 'Disk health reader'
$script:DiskCountersFile = 'disk-counters.json'
$script:DiskCountersMaxAgeHours = 26
# Cleared by cmd before PowerShell starts: .NET profilers, the AppDomainManager, another runtime, ETW off, compatibility
# shims, PowerShell's lockdown / execution policy override.
$script:ElevatedClearedVariables = @('COR_ENABLE_PROFILING', 'COR_PROFILER', 'COR_PROFILER_PATH', 'COR_PROFILER_PATH_32', 'COR_PROFILER_PATH_64',
    'CORECLR_ENABLE_PROFILING', 'CORECLR_PROFILER', 'CORECLR_PROFILER_PATH', 'CORECLR_PROFILER_PATH_32', 'CORECLR_PROFILER_PATH_64',
    'COMPLUS_AppDomainManagerAsm', 'COMPLUS_AppDomainManagerType', 'APPDOMAIN_MANAGER_ASM', 'APPDOMAIN_MANAGER_TYPE',
    'COMPLUS_InstallRoot', 'COMPLUS_Version', 'COMPLUS_DefaultVersion', 'COMPLUS_OnlyUseLatestCLR', 'COMPLUS_ETWEnabled',
    'COMPLUS_ProfAPI_ProfilerCompatibilitySetting', 'COMPLUS_EnableEventPipe', 'DOTNET_EnableEventPipe',
    '__COMPAT_LAYER', '__PSLockdownPolicy', 'PSExecutionPolicyPreference')
# Any of these still there in the elevated process: it refuses to run.
$script:ElevatedForbiddenVariable = '^(COR_|COMPLUS_|CORECLR_|DOTNET_|APPDOMAIN_MANAGER_)|^(__COMPAT_LAYER|__PSLockdownPolicy|PSExecutionPolicyPreference)$'
$script:ElevatedRefusedText = "PC Scanner was not started without the UAC prompt: {0}`r`nIts task was removed. Start PC Scanner again: it asks for Administrator rights as before.`r`n`r`n" +
    "PC Scanner не запущено без запиту UAC: {0}`r`nЙого задачу видалено. Запустіть PC Scanner знову: він попросить права адміністратора, як раніше."

# ============================================================================
#  Windows' own programs (from Windows, never from the environment)
# ============================================================================
function Get-SystemToolPaths {
    $system = [Environment]::GetFolderPath('System')
    @{
        Cmd        = [IO.Path]::Combine($system, 'cmd.exe')
        PowerShell = [IO.Path]::Combine($system, 'WindowsPowerShell\v1.0\powershell.exe')
        Schtasks   = [IO.Path]::Combine($system, 'schtasks.exe')
        Modules    = [IO.Path]::Combine($system, 'WindowsPowerShell\v1.0\Modules')
    }
}

# Signed by Microsoft (catalog or embedded) and valid.
function Test-MicrosoftSigned {
    param([Parameter(Mandatory)][string]$Path)
    try {
        $signature = Get-AuthenticodeSignature -LiteralPath $Path -ErrorAction Stop
        [bool]($signature.Status -eq 'Valid' -and $signature.SignerCertificate -and $signature.SignerCertificate.Subject -match 'O=Microsoft Corporation')
    }
    catch { $false }
}

# ============================================================================
#  The app folder: may an elevated task run it? (.NET only: also used before any cmdlet)
# ============================================================================
# Owner and rules of one folder or file as SIDs, with the inherit-only flag; $null when it cannot be read.
function Get-PathAclView {
    param([Parameter(Mandatory)][string]$Path, [bool]$IsFolder)
    try {
        $acl = if ($IsFolder) { [IO.Directory]::GetAccessControl($Path) } else { [IO.File]::GetAccessControl($Path) }
        [pscustomobject]@{
            Owner = [string]$acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
            Rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | ForEach-Object {
                    [pscustomobject]@{ Sid = [string]$_.IdentityReference.Value; Rights = [int64]$_.FileSystemRights; Allow = ($_.AccessControlType -eq 'Allow')
                        InheritOnly = (($_.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) -ne 0) }
                })
        }
    }
    catch { $null }
}

# What is wrong with one entry (pure): a link, an owner that is not an administrator, a right to change it for anyone else.
function Get-AppEntryProblem {
    param([Parameter(Mandatory)]$Entry)
    if ($Entry.IsLink) { return 'a junction or symbolic link' }
    $view = $Entry.View
    if (-not $view -or -not $view.Owner) { return 'its permissions could not be read' }
    if ($script:DataTrustedSids -notcontains [string]$view.Owner) { return "owned by $($view.Owner)" }
    foreach ($rule in @($view.Rules | Where-Object { $_ -and $_.Allow -and -not $_.InheritOnly })) {
        if ($script:DataTrustedSids -contains [string]$rule.Sid) { continue }
        if (([int64]$rule.Rights -band $script:DataWriteRights) -ne 0) { return "$($rule.Sid) may change it" }
    }
    $null
}

# The folders on the way to the app folder (not the drive's root) and every folder and file in it, as entries:
# Path, IsFolder, IsLink, View. A link is listed but never followed.
function Get-AppTreeEntries {
    param([Parameter(Mandatory)][string]$Root)
    $full = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    $entry = {
        param([string]$Path, [bool]$IsFolder)
        $attributes = [IO.File]::GetAttributes($Path)
        [pscustomobject]@{ Path = $Path; IsFolder = $IsFolder; IsLink = (($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
            View = (Get-PathAclView -Path $Path -IsFolder $IsFolder); OnTheWay = $false }
    }
    $list = New-Object Collections.Generic.List[object]
    $ancestor = [IO.Path]::GetDirectoryName($full)
    while ($ancestor -and [IO.Path]::GetPathRoot($ancestor).TrimEnd('\') -ne $ancestor.TrimEnd('\')) {
        $a = & $entry $ancestor $true
        $a.OnTheWay = $true
        $list.Add($a)
        $ancestor = [IO.Path]::GetDirectoryName($ancestor)
    }
    $stack = New-Object Collections.Generic.Stack[string]
    $stack.Push($full)
    while ($stack.Count) {
        $folder = $stack.Pop()
        $e = & $entry $folder $true
        $list.Add($e)
        if ($e.IsLink) { continue }
        foreach ($file in [IO.Directory]::GetFiles($folder)) { $list.Add((& $entry $file $false)) }
        foreach ($sub in [IO.Directory]::GetDirectories($folder)) { $stack.Push($sub) }
    }
    $list.ToArray()
}

<#
    What stops an elevated task from running this copy (empty = nothing). The folders on the way only must not be links
    (Program Files itself has its own Windows permissions); the app folder and everything in it must also be owned and
    writable by administrators only. At most -Max problems are named.
#>
function Get-AppTreeProblems {
    param([Parameter(Mandatory)][string]$Root, [object[]]$Entries, [int]$Max = 5, [string[]]$ProgramFiles)
    $problems = New-Object Collections.Generic.List[string]
    $kind = if ($ProgramFiles) { Get-AppInstallKind -AppRoot $Root -ProgramFiles $ProgramFiles } else { Get-AppInstallKind -AppRoot $Root }
    if ($kind -ne 'installed') { $problems.Add('PC Scanner is not installed in Program Files'); return $problems.ToArray() }
    if ($Root.Contains('%')) { $problems.Add('its folder name has a % in it'); return $problems.ToArray() }
    if (-not $PSBoundParameters.ContainsKey('Entries')) {
        try { $Entries = @(Get-AppTreeEntries -Root $Root) } catch { $problems.Add("its folder could not be read: $($_.Exception.Message)"); return $problems.ToArray() }
    }
    foreach ($e in @($Entries)) {
        $problem = if ($e.OnTheWay) { if ($e.IsLink) { 'a junction or symbolic link' } } else { Get-AppEntryProblem -Entry $e }
        if ($problem) {
            $problems.Add(('{0}: {1}' -f $e.Path, $problem))
            if ($problems.Count -ge $Max) { break }
        }
    }
    $problems.ToArray()
}

# Variables that must not reach an elevated PowerShell (names only).
function Get-ForbiddenVariables {
    param([Collections.IDictionary]$Environment = [Environment]::GetEnvironmentVariables())
    @($Environment.Keys | ForEach-Object { [string]$_ } | Where-Object { $_ -match $script:ElevatedForbiddenVariable } | Sort-Object)
}

# ============================================================================
#  The tasks (their definitions are pure: every path is given)
# ============================================================================
function Get-ElevatedTaskName { param([Parameter(Mandatory)][string]$Sid) $script:ElevatedTaskPrefix + $Sid }

<#
    The command of "Start without prompt": cmd.exe /D /S /C "<clear the variables> & <powershell.exe> <fixed arguments>".
    No % anywhere (the Task Scheduler would expand it). Throws when a path has a % or a quote.
#>
function Get-ElevatedStartCommand {
    param([Parameter(Mandatory)][string]$AppRoot, [hashtable]$Tools = (Get-SystemToolPaths))
    foreach ($path in @($AppRoot, $Tools.Cmd, $Tools.PowerShell, $Tools.Modules)) {
        if ($path -match '[%"]') { throw "Not usable in a task (a % or a quote in it): $path" }
    }
    $script = [IO.Path]::Combine($AppRoot, 'src\PCScanner.ps1')
    $clear = @($script:ElevatedClearedVariables | ForEach-Object { 'set "{0}="' -f $_ }) + @(('set "PSModulePath={0}"' -f $Tools.Modules))
    $powershell = '"{0}" -NoProfile -NonInteractive -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "{1}" -HideConsole -FromTask' -f $Tools.PowerShell, $script
    @{ Execute = $Tools.Cmd; Arguments = ('/D /S /C "{0} & {1}"' -f ($clear -join ' & '), $powershell); WorkingDirectory = $AppRoot }
}

function ConvertTo-TaskXmlText { param([string]$Text) [Security.SecurityElement]::Escape($Text) }

<#
    "Start without prompt" for one account: that account, interactive, highest rights; no trigger (on demand); one at a
    time is enough; only the account, SYSTEM and Administrators may see or run it (its security descriptor).
#>
function Get-ElevatedStartTaskXml {
    param([Parameter(Mandatory)][string]$Sid, [Parameter(Mandatory)][hashtable]$Command)
    if ($Sid -notmatch '^S-1-5-21-\d+-\d+-\d+-\d+$') { throw "Not the SID of an account: $Sid" }
    $x = { param($t) ConvertTo-TaskXmlText $t }
    @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>PC Scanner, started from its shortcut without the UAC prompt (ticked in About). Runs only PC Scanner from Program Files.</Description>
    <SecurityDescriptor>D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;GRGX;;;$Sid)</SecurityDescriptor>
  </RegistrationInfo>
  <Principals>
    <Principal id="Author">
      <UserId>$Sid</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>Parallel</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <AllowHardTerminate>true</AllowHardTerminate>
    <Enabled>true</Enabled>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>$(& $x $Command.Execute)</Command>
      <Arguments>$(& $x $Command.Arguments)</Arguments>
      <WorkingDirectory>$(& $x $Command.WorkingDirectory)</WorkingDirectory>
    </Exec>
  </Actions>
</Task>
"@
}

<#
    The disk reader: SYSTEM (no user environment), at start-up (after 5 minutes) and once a day, at most 10 minutes.
    No window at all (1.2): "PC Scanner.exe" /disk-reader of the app folder (a window program; it starts PowerShell with
    no console and waits for it, src\launcher\Launcher.cs) - it is in the app folder, so Get-AppTreeProblems checks it
    like every script. Without the .exe: powershell.exe directly, as before.
#>
function Get-DiskReaderTaskXml {
    param([Parameter(Mandatory)][string]$AppRoot, [hashtable]$Tools = (Get-SystemToolPaths),
        [string]$Launcher = $(if ([IO.File]::Exists([IO.Path]::Combine($AppRoot, 'PC Scanner.exe'))) { [IO.Path]::Combine($AppRoot, 'PC Scanner.exe') }))
    foreach ($path in @($AppRoot, $Tools.PowerShell, $Launcher)) { if ($path -match '[%"]') { throw "Not usable in a task (a % or a quote in it): $path" } }
    $x = { param($t) ConvertTo-TaskXmlText $t }
    $command = $Tools.PowerShell
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f [IO.Path]::Combine($AppRoot, 'src\guardian\DiskCounters.ps1')
    if ($Launcher) { $command = $Launcher; $arguments = '/disk-reader' }
    @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>PC Scanner: reads the disks' reliability counters (wear, temperature) for the guardian. Reads only.</Description>
    <SecurityDescriptor>D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;GR;;;AU)</SecurityDescriptor>
  </RegistrationInfo>
  <Triggers>
    <BootTrigger><Delay>PT5M</Delay><Enabled>true</Enabled></BootTrigger>
    <CalendarTrigger><StartBoundary>2026-01-01T03:00:00</StartBoundary><ScheduleByDay><DaysInterval>1</DaysInterval></ScheduleByDay><Enabled>true</Enabled></CalendarTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>S-1-5-18</UserId>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <StartWhenAvailable>true</StartWhenAvailable>
    <ExecutionTimeLimit>PT10M</ExecutionTimeLimit>
    <Priority>7</Priority>
    <Enabled>true</Enabled>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>$(& $x $command)</Command>
      <Arguments>$(& $x $arguments)</Arguments>
    </Exec>
  </Actions>
</Task>
"@
}

# ============================================================================
#  "Start without prompt": offered, on, off (UI thread)
# ============================================================================
function Get-CurrentUserSid { [Security.Principal.WindowsIdentity]::GetCurrent().User.Value }

# The checkbox is there only where it can work: installed, with Administrator rights of the person at the screen
# (not another account's), not view-only, not the demo.
function Test-ElevatedStartOffered {
    param([string]$Kind = $script:InstallKind, [bool]$IsAdmin = (Test-IsAdmin), [bool]$ViewOnly = $script:ViewOnlyMode, [bool]$Demo = $script:DemoMode,
        [bool]$SameUser = $(try { [bool](Get-SignedInUser).IsProcessUser } catch { $false }))
    [bool]($Kind -eq 'installed' -and $IsAdmin -and -not $ViewOnly -and -not $Demo -and $SameUser)
}

function Get-ElevatedStartTask {
    param([string]$Sid = (Get-CurrentUserSid))
    Get-ScheduledTask -TaskPath $script:ElevatedTaskFolder -TaskName (Get-ElevatedTaskName -Sid $Sid) -ErrorAction SilentlyContinue
}

<#
    Ticked: every check, then the task. Returns @{ On; Problems }. Nothing registered when anything is wrong: the
    problems are said and logged. Windows' own programs are checked to be Microsoft's.
#>
function Enable-ElevatedStart {
    param([string]$AppRoot = $script:AppRoot, [string]$Sid = (Get-CurrentUserSid), [hashtable]$Tools = (Get-SystemToolPaths))
    $problems = @()
    if (-not (Test-ElevatedStartOffered)) { $problems += 'needs an installed PC Scanner, started with your own Administrator rights' }
    else {
        $problems += @(Get-AppTreeProblems -Root $AppRoot)
        foreach ($tool in $Tools.Cmd, $Tools.PowerShell, $Tools.Schtasks) {
            if (-not (Test-MicrosoftSigned -Path $tool)) { $problems += "$tool is not Windows' own (not signed by Microsoft)" }
        }
    }
    if ($problems.Count) {
        Write-Log -Level WARN -Message "Start without prompt not turned on: $($problems -join '; ')"
        return @{ On = $false; Problems = $problems }
    }
    try {
        $xml = Get-ElevatedStartTaskXml -Sid $Sid -Command (Get-ElevatedStartCommand -AppRoot $AppRoot -Tools $Tools)
        [void](Register-ScheduledTask -Xml $xml -TaskPath $script:ElevatedTaskFolder -TaskName (Get-ElevatedTaskName -Sid $Sid) -Force -ErrorAction Stop)
        Write-ActionLog -FixId 'startWithoutPrompt' -Result 'on: PC Scanner starts from its shortcut without the UAC prompt (this account)'
        @{ On = $true; Problems = @() }
    }
    catch {
        Write-Log -Level WARN -Message "Start without prompt: the Task Scheduler refused it: $($_.Exception.Message)"
        @{ On = $false; Problems = @("the Task Scheduler refused it: $($_.Exception.Message)") }
    }
}

function Disable-ElevatedStart {
    param([string]$Sid = (Get-CurrentUserSid))
    try {
        if (Get-ElevatedStartTask -Sid $Sid) { Unregister-ScheduledTask -TaskPath $script:ElevatedTaskFolder -TaskName (Get-ElevatedTaskName -Sid $Sid) -Confirm:$false -ErrorAction Stop }
        Write-ActionLog -FixId 'startWithoutPrompt' -Result 'off: PC Scanner asks for Administrator rights at start again'
        $true
    }
    catch { Write-Log -Level WARN -Message "Start without prompt could not be turned off: $($_.Exception.Message)"; $false }
}

# ============================================================================
#  The elevated process itself, started by the task (-FromTask): checked first, before anything else is loaded
# ============================================================================
<#
    $true = go on. Otherwise: its own task is removed (fail-safe: the next start asks UAC), the reason is written into
    the user's log and shown, and PC Scanner does not start. -Remove / -Say are replaceable for tests.
#>
function Confirm-ElevatedStart {
    param([Parameter(Mandatory)][string]$AppRoot, [Collections.IDictionary]$Environment = [Environment]::GetEnvironmentVariables(),
        [scriptblock]$Problems = { param($Root) Get-AppTreeProblems -Root $Root },
        [scriptblock]$Remove = { param($Sid) Unregister-ScheduledTask -TaskPath $script:ElevatedTaskFolder -TaskName (Get-ElevatedTaskName -Sid $Sid) -Confirm:$false -ErrorAction Stop },
        [scriptblock]$Say = { param($Text) Write-ElevatedRefusal -Text $Text })
    $reasons = @()
    $variables = @(Get-ForbiddenVariables -Environment $Environment)
    if ($variables.Count) { $reasons += "variables that could load code into it are set: $($variables -join ', ')" }
    $reasons += @(& $Problems $AppRoot)
    if (-not $reasons.Count) { return $true }
    $text = $reasons -join '; '
    try { & $Remove (Get-CurrentUserSid) } catch { $text += " (the task could not be removed: $($_.Exception.Message))" }
    & $Say $text
    $false
}

# Into the user's own log (no Write-Log yet: nothing else is loaded) and on screen.
function Write-ElevatedRefusal {
    param([Parameter(Mandatory)][string]$Text)
    try {
        $logs = [IO.Path]::Combine([Environment]::GetFolderPath('LocalApplicationData'), 'PCScanner\logs')
        [void][IO.Directory]::CreateDirectory($logs)
        $now = [DateTime]::Now
        [IO.File]::AppendAllText([IO.Path]::Combine($logs, ('pcscanner-{0}.log' -f $now.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture))),
            ('{0} [WARN] Start without prompt refused, its task removed: {1}{2}' -f $now.ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture), $Text, [Environment]::NewLine))
    }
    catch { }
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [void][Windows.Forms.MessageBox]::Show(($script:ElevatedRefusedText -f $Text), 'PC Scanner', 'OK', 'Warning')
    }
    catch { }
}

# ============================================================================
#  The disk reader's file (read by the guardian, without rights)
# ============================================================================
function Get-DiskCountersPath {
    param([string]$Kind = $script:InstallKind)
    if ($Kind -ne 'installed') { return $null }
    [IO.Path]::Combine([Environment]::GetFolderPath('CommonApplicationData'), $script:DataFolderName, $script:DiskCountersFile)
}

# One disk's record (pure): its number and the counters - never a serial number or a name.
function ConvertTo-DiskCounterRecord {
    param([Parameter(Mandatory)]$Disk, $Counter)
    [ordered]@{
        Id = [string]$Disk.DeviceId
        Wear = $(if ($Counter -and $null -ne $Counter.Wear) { [double]$Counter.Wear } else { $null })
        Temperature = $(if ($Counter -and $null -ne $Counter.Temperature) { [double]$Counter.Temperature } else { $null })
        TemperatureMax = $(if ($Counter -and $null -ne $Counter.TemperatureMax) { [double]$Counter.TemperatureMax } else { $null })
        Read = [bool]$Counter
    }
}

# The file's readings, only when the machine folder is trusted and the file is fresh; $null otherwise.
function Read-DiskCounterFile {
    param([string]$Path = (Get-DiskCountersPath), [datetime]$Now = (Get-Date), [int]$MaxAgeHours = $script:DiskCountersMaxAgeHours)
    if (-not $Path -or -not (Test-MachineDataUsable) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        $data = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json
        $at = [datetime]::Parse([string]$data.ReadAt, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime()
        if (($Now - $at).TotalHours -gt $MaxAgeHours -or ($at - $Now).TotalHours -gt 1) { return $null }
        @($data.Disks | Where-Object { $_ -and $_.Read })
    }
    catch { $null }
}

# Fills the counters of disks the guardian could not read itself from the reader's readings (same disk number). Pure.
function Add-DiskCounterReadings {
    param($Facts, [object[]]$Readings)
    if (-not $Facts -or -not $Readings -or -not $Facts.PSObject.Properties['Disks'] -or $null -eq $Facts.Disks) { return $Facts }
    foreach ($disk in @($Facts.Disks | Where-Object { $_ -and $_.Counters -eq $false })) {
        $reading = @($Readings | Where-Object { [string]$_.Id -eq [string]$disk.Id })[0]
        if (-not $reading) { continue }
        $disk.Wear = $reading.Wear
        $disk.Temperature = $reading.Temperature
        $disk.TemperatureMax = $reading.TemperatureMax
        $disk.Counters = $true
    }
    $Facts
}
