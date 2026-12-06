<#
    Background side of the fix framework. Runs in a DEDICATED background runspace (a fix or a
    restore point can take a minute and must not block the shared check worker).

    That runspace only supervises: whatever changes the PC runs in a process of its own inside a Job Object
    (Fix.Job.ps1), so a timeout really ends it. "stopped" = 0 processes left. Not proved: a destructive step
    ($BlockingSteps) blocks fixes until Windows restarts; any other one just fails, with no block.

    Safety: it only executes the structured steps of an allowlisted fix definition:
      @{ File = 'ipconfig.exe'; Args = @(...) }                    System32 executables in $AllowedExecutables
      @{ Cmdlet = 'Update-MpSignature'; Parameters = @{ ... } }     cmdlets in $AllowedCmdlets
      @{ Action = 'Clear-TempFolders' }                             PC Scanner's own functions in $AllowedActions
    No string is ever evaluated as code; arguments and parameters come from the fix definition only.
    Step options: Progress = live % from the output, Encoding = 'Unicode' (sfc writes UTF-16),
    RequiresPrevious = skipped unless every earlier step succeeded.
#>

$AllowedExecutables = @('ipconfig.exe', 'pnputil.exe', 'powercfg.exe', 'mmc.exe', 'perfmon.exe', 'w32tm.exe', 'gpupdate.exe', 'dism.exe', 'sfc.exe', 'shutdown.exe',
    'netsh.exe', 'mdsched.exe')
$AllowedCmdlets = @('Update-MpSignature', 'Start-MpScan', 'Set-MpPreference', 'Restart-Service', 'Start-Service', 'Stop-Service', 'Delete-DeliveryOptimizationCache',
    'Set-NetFirewallProfile', 'Disable-WindowsOptionalFeature')
$AllowedActions = @('Clear-TempFolders', 'Clear-UserRecycleBin', 'Clear-SpoolFolder', 'Clear-WuDownloadCache', 'Set-StartupItemState', 'Open-SettingsPage', 'Open-WindowsSecurityPage',
    'Stop-TeamsProcesses', 'Clear-TeamsCache', 'Start-OutlookSafeMode',
    'Set-UacDefault', 'Set-RdpNla', 'Remove-AutoLogon', 'Disable-BuiltinAccount', 'Set-AutoRunOff',
    'Reset-UserProxy', 'Connect-MappedDrives', 'Set-NetworkCategoryPrivate',
    'Restart-OneDrive', 'Reset-OneDrive', 'Reset-SearchIndex', 'Clear-BrowserCache',
    'Set-FastStartupOff', 'Start-StoppedAutoService', 'Set-CrashDumpAuto', 'Set-VendorServiceManual', 'Install-SafeDriverUpdate',
    'Install-DeviceDriver')
# Never: /ResetBase makes installed updates impossible to uninstall.
$ForbiddenArguments = @('/ResetBase')

# Loaded from its file (the agent's worker, tests): the job code, and this code as a step's own process gets it - read
# once, now, so a file changed later never runs with this process's rights. As text (Start-BackgroundJob) both come with it.
if ($PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Fix.Job.ps1'))) {
    . (Join-Path $PSScriptRoot 'Fix.Job.ps1')
    if (-not $script:FixStepSource) {
        # each file without its signature block (a signed release): the same rule as Read-ScriptCode (engine\Facts.ps1),
        # here by itself, as this runs while the file is loaded, before anything else may be
        $unsigned = '\r?\n# SIG # Begin signature block\r?\n(?:# [^\r\n]*\r?\n)*?# SIG # End signature block\s*\z'
        $script:FixStepSource = @('..\engine\Facts.ps1', '..\engine\SignedInUser.ps1', '..\engine\Reads.ps1', 'Fix.Run.ps1' |
                ForEach-Object { [regex]::Replace((Get-Content -LiteralPath (Join-Path $PSScriptRoot $_) -Raw -Encoding UTF8), $unsigned, '') }) -join "`n"
    }
}

# The ONLY steps whose end is proved by "0 processes in the job": the process itself writes the files / registry values.
# Everything else hands work to Windows (TrustedInstaller, Defender, the service manager, CIM, RPC, Explorer), so a kill
# proves nothing about that work. Deny by default: a new step "cannot be confirmed" until it is listed here on purpose.
$StopConfirmableActions = @('Clear-TempFolders', 'Clear-UserRecycleBin', 'Clear-SpoolFolder', 'Clear-WuDownloadCache', 'Clear-BrowserCache', 'Clear-TeamsCache', 'Stop-TeamsProcesses',
    'Set-StartupItemState', 'Set-UacDefault', 'Set-RdpNla', 'Remove-AutoLogon', 'Set-AutoRunOff', 'Reset-UserProxy', 'Reset-SearchIndex', 'Set-FastStartupOff', 'Set-CrashDumpAuto')
# The ONLY steps that block fixes until a restart when their stop is not confirmed: the DESTRUCTIVE ones. Every other
# step fails on a timeout and asks for no restart. Each step of a fix counts by itself: stopping a service before a
# cleanup does not block, the cleanup does. A new step is put on one side on purpose (tests\HonestyFixes.Tests.ps1).
$BlockingSteps = @{
    Process  = @('dism.exe', 'sfc.exe')                     # RestoreHealth, StartComponentCleanup, the SFC after them
    Cmdlet   = @('Disable-WindowsOptionalFeature',          # DISM as a cmdlet: the same servicing of the component store
        'Delete-DeliveryOptimizationCache')                 # disk cleanup
    Function = @('Start-SystemRestore')
    # cleanups that delete files: the process does it all, so these block only if the job cannot be emptied
    Action   = @('Clear-TempFolders', 'Clear-UserRecycleBin', 'Clear-WuDownloadCache', 'Clear-BrowserCache', 'Clear-TeamsCache', 'Clear-SpoolFolder')
}

function Test-StepBlocks {
    param([ValidateSet('Action', 'Cmdlet', 'Function', 'Process')][string]$Kind, [string]$Name)
    @($BlockingSteps[$Kind]) -contains $Name
}

# Not steps of a fix, but changes all the same: contained in the same way.
$ContainedFunctions = @('New-RestorePoint', 'Start-SystemRestore')

function Test-StopConfirmable {
    param([ValidateSet('Action', 'Cmdlet', 'Function', 'Process')][string]$Kind, [string]$Name, [string[]]$Arguments)
    if ($Kind -eq 'Action') { return ($StopConfirmableActions -contains $Name) }
    if ($Kind -ne 'Process') { return $false }
    # the report is a file this program writes; shutdown only asks Windows for the restart, which is what lifts a block
    [bool](($Name -eq 'powercfg.exe' -and @($Arguments)[0] -eq '/batteryreport') -or ($Name -eq 'shutdown.exe' -and @($Arguments)[0] -in '/r', '/a'))
}

# An action's own failure whose reason it KNOWS (a program still open, a policy): the reason travels with the
# exception, so the person is told what to do; the message itself stays for the log.
function New-FixFailure {
    param([Parameter(Mandatory)][ValidateSet('inUse', 'browserRunning', 'accessDenied', 'profileUnknown', 'deleteFailed', 'mixed', 'policy', 'viewOnly')][string]$Reason, [Parameter(Mandatory)][string]$Message)
    $exception = New-Object System.InvalidOperationException $Message
    $exception.Data['FixReason'] = $Reason
    $exception
}

# ============================================================================
#  "View only": nothing here changes or deletes anything
# ============================================================================
# Start-BackgroundJob sets $script:ViewOnlyMode in this runspace. The window hides and refuses too, but this is the
# place that counts: whatever asked, the code that would change something refuses by itself.
# Deny by default: a new action, cmdlet or program is refused in view-only until it is listed here as changing nothing.
$ViewOnlyActions = @('Open-SettingsPage', 'Open-WindowsSecurityPage', 'Start-OutlookSafeMode')
$ViewOnlyWindowTools = @('mmc.exe', 'perfmon.exe', 'mdsched.exe')      # only started (-NoWait): they open a window

function Assert-ChangesAllowed {
    param([Parameter(Mandatory)][string]$What)
    if ($script:ViewOnlyMode) { throw (New-FixFailure -Reason viewOnly -Message "View-only mode: $What was refused, nothing was changed.") }
}

function Test-ViewOnlyProcessAllowed {
    param([string]$File, [string[]]$Arguments, [bool]$NoWait)
    [bool](($NoWait -and $ViewOnlyWindowTools -contains $File) -or ($File -eq 'powercfg.exe' -and @($Arguments)[0] -eq '/batteryreport'))
}

# What a failed step can say for sure about why: the reason an action gave (New-FixFailure), the HResult and the
# Windows error number. Never read from the message (it is in the language of Windows).
function Get-StepFailureFacts {
    param([Parameter(Mandatory)][Exception]$Exception)
    $reason = $null
    for ($e = $Exception; $e; $e = $e.InnerException) { if (-not $reason -and $e.Data -and $e.Data.Contains('FixReason')) { $reason = [string]$e.Data['FixReason'] } }
    $base = $Exception.GetBaseException()
    [pscustomobject]@{
        Reason     = $reason
        ErrorCode  = [long]$base.HResult
        NativeCode = $(if ($base -is [ComponentModel.Win32Exception]) { [long]$base.NativeErrorCode } else { $null })
    }
}

# Percent in a progress line: DISM "[=====  25.0%  ]", SFC "Verification 45% complete." (any language).
function Get-ProgressPercent {
    param([string]$Line)
    if ($Line -match '(\d{1,3}(?:[.,]\d+)?)\s*%') {
        $value = [double]::Parse($Matches[1].Replace(',', '.'), [Globalization.CultureInfo]::InvariantCulture)
        if ($value -ge 0 -and $value -le 100) { return $value }
    }
    return $null
}

# Native tools write in the OEM code page (850, 866, ...), not in UTF-8.
function Get-OemEncoding {
    try {
        $cp = [int](Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage' -ErrorAction Stop).OEMCP
        return [Text.Encoding]::GetEncoding($cp)
    }
    catch { return [Text.Encoding]::Default }
}

# SFC's own messages are translated, but its "[SR]" lines in CBS.log are always English: read the ones
# written since $Since (the end of the log only; shared read, the log stays in use by Windows).
function Get-CbsSrLines {
    param([datetime]$Since, [string]$Path = (Join-Path $env:windir 'Logs\CBS\CBS.log'))
    try {
        $stream = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
        try {
            $tail = [math]::Min($stream.Length, 8MB)
            [void]$stream.Seek(-$tail, 'End')
            $text = (New-Object IO.StreamReader $stream).ReadToEnd()
        }
        finally { $stream.Close() }
    }
    catch { return @() }
    $limit = $Since.AddMinutes(-1)
    @($text -split "`r?`n" | Where-Object { $_ -match '\[SR\]' } | Where-Object {
            $stamp = [datetime]::MinValue
            $_.Length -ge 19 -and [datetime]::TryParseExact($_.Substring(0, 19), 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$stamp) -and $stamp -ge $limit
        })
}

# -NoWait: a window tool (Device Manager, Reliability Monitor) - started, not waited for.
# -Progress: a synchronized hashtable; the output is read line by line and .Percent is updated live.
function Invoke-AllowedProcess {
    param([Parameter(Mandatory)][string]$File, [string[]]$Arguments = @(), [int]$TimeoutMs = 30000, [switch]$NoWait,
        [hashtable]$Progress, [ValidateSet('Oem', 'Unicode')][string]$Encoding = 'Oem', $Gate, [hashtable]$Control)
    if ($AllowedExecutables -notcontains $File) { throw "Not in the allowlist: $File" }
    foreach ($argument in $Arguments) {
        foreach ($forbidden in $ForbiddenArguments) {
            # also inside a combined argument ("/Cleanup-Image/ResetBase", "-resetbase")
            if ([string]$argument -match [regex]::Escape($forbidden.TrimStart('/'))) { throw "Argument not allowed: $argument" }
        }
    }
    if (-not (Test-ViewOnlyProcessAllowed -File $File -Arguments $Arguments -NoWait ([bool]$NoWait))) { Assert-ChangesAllowed -What $File }

    $quoted = @($Arguments | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } })
    $path = Join-Path ([Environment]::SystemDirectory) $File
    $commandLine = $quoted -join ' '
    $command = ('{0} {1}' -f ($File -replace '\.exe$', ''), $commandLine).Trim()
    if ($NoWait) {
        # a window the person works in: it changes nothing by itself and has to outlive the fix, so no job
        $psi = New-Object System.Diagnostics.ProcessStartInfo $path, $commandLine
        $psi.UseShellExecute = $false
        [void][System.Diagnostics.Process]::Start($psi)
        return [pscustomobject]@{ Command = $command; ExitCode = 0; TimedOut = $false; Output = 'started'; Error = $null }
    }
    # Line by line (DISM / SFC redraw their progress with CR, which also ends a line here).
    # Progress-only lines are not kept, so the saved output stays readable.
    $onLine = {
        param($Line, $Lines)
        $clean = $Line.Replace([string][char]0, '')
        if ($Progress) {
            $clean = $clean.Trim()
            $percent = Get-ProgressPercent -Line $clean
            if ($null -ne $percent) { $Progress.Percent = $percent }
            if (-not $clean -or $clean -match '^\[?[=\s\-]*\d{1,3}([.,]\d+)?\s*%[=\s\]]*$' -or $clean -match '^\D{0,30}\d{1,3}\s*%\D{0,30}$') { return }
        }
        $Lines.Add($clean)
    }
    $textEncoding = if ($Encoding -eq 'Unicode') { [Text.Encoding]::Unicode } else { Get-OemEncoding }
    $atRisk = -not (Test-StopConfirmable -Kind Process -Name $File -Arguments $Arguments)
    $done = Invoke-ContainedProcess -File $path -Arguments $commandLine -Encoding $textEncoding -TimeoutMs $TimeoutMs -AtRisk $atRisk -Blocks (Test-StepBlocks -Kind Process -Name $File) -Gate $Gate -Control $Control -OnLine $onLine
    $result = New-ContainedResult -Command $command -Done $done
    $result.Output = ('{0}{1}' -f (@($done.Lines) -join "`n"), $done.ErrorText).Replace([string][char]0, '').Trim()
    if ($done.Ended) { $result.ExitCode = $done.ExitCode }
    $result
}

# What a contained process says as a step's result. Words only for what is known.
function New-ContainedResult {
    param([Parameter(Mandatory)][string]$Command, [Parameter(Mandatory)]$Done)
    $result = [pscustomobject]@{
        Command = $Command; ExitCode = $null; TimedOut = [bool]$Done.TimedOut; Output = ''; Error = $null
        Reason = $null; ErrorCode = $null; NativeCode = $null; Data = $null; Skipped = $false
        Stopped = [bool]($Done.Stopped -and -not $Done.StopUnconfirmed -and -not $Done.EndUnknown -and -not $Done.Ended)
        StopUnconfirmed = [bool]$Done.StopUnconfirmed; Lingering = [bool]$Done.Lingering; Cancelled = [bool]$Done.Cancelled; RunMs = [int]$Done.RunMs
    }
    if ($Done.Ended) { return $result }
    $why = if ($Done.TimedOut) { 'the time ran out' } elseif ($Done.Cancelled) { 'PC Scanner is closing' } elseif ($Done.NotStarted) { 'its process did not become ready' } else { 'its process ended without a result' }
    if ($Done.StopUnconfirmed) {
        $result.Reason = 'stopUnconfirmed'
        $result.Error = "Stop not confirmed ($why): the work may still be running in Windows. Fixes are blocked until the PC restarts."
    }
    elseif ($Done.NotStarted) {
        $result.Reason = if ($Done.Cancelled) { 'cancelled' } else { 'notStarted' }
        $result.Error = "The step did not start ($why): nothing was changed by it. $(([string]$Done.ErrorText).Trim())".Trim()
    }
    elseif ($Done.EndUnknown) {
        # not "stopped", and not a block: failed
        $result.Reason = if ($Done.Cancelled) { 'cancelled' } elseif ($Done.TimedOut) { 'timeoutUnverified' } else { 'noResult' }
        $result.Error = if ($Done.Lingering) { "Failed ($why): a process of the step did not end; the next fix waits until it has. No restart is needed." }
        else { "Failed ($why): its processes were ended; Windows may still finish the work, which was not confirmed. Fixes are not blocked." }
    }
    else {
        $result.Reason = if ($Done.Cancelled) { 'cancelled' } elseif ($Done.TimedOut) { 'timeoutStopped' } else { 'noResult' }
        $result.Error = "Stopped ($why): 0 processes left; part of the step may have been done."
    }
    $result
}

# ============================================================================
#  A PowerShell step in a process of its own
# ============================================================================
# The supervisor's side. The process has no window and loads no profile; it gets this code through its input, as a
# background runspace does, and does nothing before the gate is written and it is told "go".
function Invoke-ContainedCall {
    param([Parameter(Mandatory)][ValidateSet('Action', 'Cmdlet', 'Function')][string]$Kind, [Parameter(Mandatory)][string]$Name,
        [Collections.IDictionary]$Arguments = @{}, [int]$TimeoutMs = 30000, $Gate, [hashtable]$Control)
    if (-not $script:FixStepSource) { throw 'The code of a step is not loaded: nothing was run.' }
    $plain = @{}
    foreach ($key in $Arguments.Keys) { $plain[[string]$key] = $Arguments[$key] }
    $xml = [Management.Automation.PSSerializer]::Serialize(@{ Kind = $Kind; Name = $Name; Arguments = $plain; ViewOnly = [bool]$script:ViewOnlyMode }, 5)
    $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    $boot = '$stepInput = New-Object IO.StreamReader ([Console]::OpenStandardInput()); . ([scriptblock]::Create($stepInput.ReadLine().Replace([char]1, [char]10)))'
    $done = Invoke-ContainedProcess -File $powershell -Arguments ('-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "{0}"' -f $boot) `
        -Encoding (Get-OemEncoding) -TimeoutMs $TimeoutMs -AtRisk (-not (Test-StopConfirmable -Kind $Kind -Name $Name)) -Blocks (Test-StepBlocks -Kind $Kind -Name $Name) -Gate $Gate -Control $Control `
        -Call @{ Source = $script:FixStepSource; Request = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($xml)) }
    $result = New-ContainedResult -Command $Name -Done $done
    if (-not $done.Ended) { return $result }
    try {
        $answer = [Management.Automation.PSSerializer]::Deserialize([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($done.Response)))
        Repair-Facts $answer
    }
    catch {
        $result.Reason = 'noResult'
        $result.Error = "The step ended, but its result could not be read: $($_.Exception.Message)"
        return $result
    }
    foreach ($field in 'ExitCode', 'Output', 'Error', 'Reason', 'ErrorCode', 'NativeCode', 'Data') { $result.$field = $answer.$field }
    $result
}

# The process's side (called by the line that comes after this code).
function Start-StepCall {
    param([Parameter(Mandatory)][string]$Token, [Parameter(Mandatory)]$Reader)
    # before any module loads: only Windows' own module folders (see PCScanner.ps1)
    $env:PSModulePath = @([IO.Path]::Combine($PSHOME, 'Modules'), [IO.Path]::Combine([Environment]::GetFolderPath('ProgramFiles'), 'WindowsPowerShell\Modules')) -join ';'
    $ProgressPreference = 'SilentlyContinue'
    $request = [Management.Automation.PSSerializer]::Deserialize([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Reader.ReadLine())))
    $script:ViewOnlyMode = [bool]$request.ViewOnly
    $script:InStepProcess = $true
    [Console]::Out.WriteLine("$Token ready")
    [Console]::Out.Flush()
    if ($Reader.ReadLine() -cne 'go') { return }
    $answer = Invoke-StepCall -Kind $request.Kind -Name $request.Name -Arguments $request.Arguments
    [Console]::Out.WriteLine('')
    [Console]::Out.WriteLine(('{0} result {1}' -f $Token, [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([Management.Automation.PSSerializer]::Serialize($answer, 5)))))
    [Console]::Out.Flush()
}

# Runs the one thing asked for, here. The allowlists and view-only hold in this process too.
function Invoke-StepCall {
    param([Parameter(Mandatory)][string]$Kind, [Parameter(Mandatory)][string]$Name, [Collections.IDictionary]$Arguments = @{})
    $answer = [pscustomobject]@{ ExitCode = $null; Output = ''; Error = $null; Reason = $null; ErrorCode = $null; NativeCode = $null; Data = $null }
    $script:StepData = $null
    $plain = @{}
    foreach ($key in $Arguments.Keys) { $plain[[string]$key] = $Arguments[$key] }
    try {
        $allowed = @{ Action = $AllowedActions; Cmdlet = $AllowedCmdlets; Function = $ContainedFunctions }[$Kind]
        if ($allowed -notcontains $Name) { throw "Not in the allowlist: $Name" }
        Assert-ChangesAllowed -What $Name
        if ($Kind -eq 'Cmdlet') {
            $call = Invoke-CmdletCall -Name $Name -Parameters $plain
            foreach ($field in 'ExitCode', 'Output', 'Error', 'Reason', 'ErrorCode', 'NativeCode') { $answer.$field = $call.$field }
        }
        else {
            $returned = & $Name @plain
            if ($Kind -eq 'Function') { $answer.Data = @($returned) | Select-Object -Last 1 }
            else { $answer.Output = [string]$returned; $answer.Data = $script:StepData }
            $answer.ExitCode = 0
        }
    }
    catch {
        $facts = Get-StepFailureFacts -Exception $_.Exception
        $answer.Error = $_.Exception.Message
        $answer.Reason = $facts.Reason; $answer.ErrorCode = $facts.ErrorCode; $answer.NativeCode = $facts.NativeCode
        $answer.Data = $script:StepData
    }
    $answer
}

# ============================================================================
#  Disk cleanup actions (PC Scanner's own code, allowlisted in $AllowedActions)
# ============================================================================
# The ONLY folders the temp cleanup may delete from: this user's temp and Windows' temp.
# Fixed places only - TMP / TEMP are NOT trusted (they could point to C:\, a profile or a junction).
# A root that does not exist or is itself a link is dropped.
function Get-CleanupTempRoots {
    $candidates = @((Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Temp'), (Join-Path $env:windir 'Temp'))
    foreach ($path in $candidates) {
        try {
            $dir = New-Object IO.DirectoryInfo ([IO.Path]::GetFullPath($path))
            if ($dir.Exists -and -not ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $dir.FullName.TrimEnd('\') }
        }
        catch { }
    }
}

# Personal folders (also when redirected, e.g. to OneDrive) - never touched, even if a temp folder
# were configured inside one of them.
function Get-PersonalFolders {
    $userDir = [Environment]::GetFolderPath('UserProfile')
    $folders = @('Desktop', 'MyDocuments', 'MyPictures', 'MyMusic', 'MyVideos', 'Favorites') | ForEach-Object { [Environment]::GetFolderPath($_) }
    try { $folders += (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders' -ErrorAction Stop).'{374DE290-123F-4565-9164-39C4925E467B}' } catch { }   # Downloads
    $folders += @('Downloads', 'Documents', 'Desktop', 'Pictures', 'Music', 'Videos', 'OneDrive') | ForEach-Object { Join-Path $userDir $_ }
    $folders += @($env:OneDrive, $env:OneDriveCommercial, $env:OneDriveConsumer)
    # ... and those of the user signed in at the screen (another account when PC Scanner is elevated as an administrator)
    try { $folders += @(Get-UserPersonalFolders -User (Get-SignedInUser)) } catch { }
    @($folders | Where-Object { $_ } | ForEach-Object { [IO.Path]::GetFullPath($_).TrimEnd('\') } | Select-Object -Unique)
}

# A path may be deleted only when it is INSIDE an allowed temp root and NOT inside a personal folder.
# GetFullPath first, so "..\" tricks cannot leave the root.
function Test-CleanupPathAllowed {
    param([Parameter(Mandatory)][string]$Path, [string[]]$Roots = (Get-CleanupTempRoots), [string[]]$Personal = (Get-PersonalFolders))
    try { $full = [IO.Path]::GetFullPath($Path).TrimEnd('\') } catch { return $false }
    $isInside = { param($Child, $Parent) $Child.StartsWith($Parent.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) }
    if (-not @($Roots | Where-Object { & $isInside $full $_ }).Count) { return $false }
    if (@($Personal | Where-Object { $full -eq $_ -or (& $isInside $full $_) }).Count) { return $false }
    return $true
}

# Files older than $OlderThanDays in the temp roots. Links / junctions are never followed or deleted,
# files in use are skipped. Returns counts and bytes.
function Get-TempCleanupCandidates {
    param([string[]]$Roots = (Get-CleanupTempRoots), [int]$OlderThanDays = 1)
    $cutoff = (Get-Date).AddDays(-$OlderThanDays)
    $personal = Get-PersonalFolders          # read once, not per file (thousands of files)
    $files = New-Object System.Collections.Generic.List[IO.FileInfo]
    $dirs = New-Object System.Collections.Generic.List[IO.DirectoryInfo]
    $stack = New-Object System.Collections.Generic.Stack[IO.DirectoryInfo]
    $unread = @{ inUse = 0; accessDenied = 0; deleteFailed = 0 }          # a folder that cannot be listed is not an empty one
    foreach ($root in $Roots) { if ([IO.Directory]::Exists($root)) { $stack.Push((New-Object IO.DirectoryInfo $root)) } }
    while ($stack.Count) {
        $dir = $stack.Pop()
        try { $entries = @($dir.EnumerateFileSystemInfos()) }
        catch {
            $kind = Get-DeleteErrorKind -Exception $_.Exception
            if ($kind -ne 'gone') { $unread[$kind]++ }
            continue
        }
        foreach ($entry in $entries) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($entry -is [IO.DirectoryInfo]) { $stack.Push($entry); $dirs.Add($entry) }
            elseif ($entry.LastWriteTime -lt $cutoff -and (Test-CleanupPathAllowed -Path $entry.FullName -Roots $Roots -Personal $personal)) { $files.Add($entry) }
        }
    }
    [pscustomobject]@{ Files = $files; Dirs = $dirs; Bytes = [long]($files | Measure-Object -Property Length -Sum).Sum; Unread = $unread }
}

# Why a file or folder could not be handled, from the exception's type and number - never from its message.
function Get-DeleteErrorKind {
    param([Parameter(Mandatory)][Exception]$Exception)
    $base = $Exception.GetBaseException()
    if ($base -is [IO.FileNotFoundException] -or $base -is [IO.DirectoryNotFoundException]) { return 'gone' }
    if ($base.HResult -in -2147024864, -2147024863) { return 'inUse' }                 # sharing / lock violation
    if ($base -is [UnauthorizedAccessException] -or $base.HResult -eq -2147024891) { return 'accessDenied' }
    'deleteFailed'
}

# The one reason of what stayed behind, 'mixed' when there are several, nothing when nothing stayed.
function Get-DeleteLeftReason {
    param($Removed)
    $kinds = @(
        if ($Removed.InUse) { 'inUse' }
        if ($Removed.Denied) { 'accessDenied' }
        if ($Removed.Failed) { 'deleteFailed' }
    )
    if ($kinds.Count -gt 1) { 'mixed' } elseif ($kinds.Count) { $kinds[0] }
}

function Format-DeleteLeft {
    param($Removed)
    'not deleted {0} (in use {1}, access denied {2}, other {3})' -f ([int]$Removed.InUse + [int]$Removed.Denied + [int]$Removed.Failed), [int]$Removed.InUse, [int]$Removed.Denied, [int]$Removed.Failed
}

# The end of a cleanup action: keeps the numbers for the result; nothing deleted while something had to go = failed.
# -SkipsInUse: files in use are skipped by design (temp), so they alone do not make the result "partly".
function Complete-Deletion {
    param([Parameter(Mandatory)]$Removed, [Parameter(Mandatory)][string]$What, [switch]$SkipsInUse, [string]$Reason)
    $left = Get-DeleteLeftReason -Removed $Removed
    if ($left -and $Reason) { $left = $Reason }
    $partly = [bool]($left -and -not ($SkipsInUse -and $left -eq 'inUse'))
    $script:StepData = @{
        Deleted = [int]$Removed.Deleted; Bytes = [long]$Removed.Bytes; InUse = [int]$Removed.InUse; Denied = [int]$Removed.Denied; Failed = [int]$Removed.Failed
        LeftReason = [string]$left; Partial = [bool]($partly -and $Removed.Deleted)
    }
    if ($left -and -not $Removed.Deleted) { throw (New-FixFailure -Reason $left -Message "Nothing was deleted from $What; $(Format-DeleteLeft $Removed).") }
}

# Deletes the candidate files below $Roots (links never followed, personal folders refused), then the
# sub-folders that became empty (deepest first). The roots themselves stay.
function Remove-FolderContents {
    param([Parameter(Mandatory)][string[]]$Roots, [int]$OlderThanDays = 1)
    Assert-ChangesAllowed -What 'deleting files'
    $personal = Get-PersonalFolders
    $found = Get-TempCleanupCandidates -Roots $Roots -OlderThanDays $OlderThanDays
    $deleted = 0; $bytes = [long]0; $dirsDeleted = 0
    $left = $found.Unread.Clone()
    foreach ($file in $found.Files) {
        try {
            if (-not (Test-NoLinkOnPath -Path $file.FullName -Roots $Roots)) { $left.deleteFailed++; continue }
            $size = $file.Length; $file.Delete(); $deleted++; $bytes += $size
        }
        catch {
            $kind = Get-DeleteErrorKind -Exception $_.Exception
            if ($kind -ne 'gone') { $left[$kind]++ }
        }
    }
    foreach ($dir in @($found.Dirs | Sort-Object { $_.FullName.Length } -Descending)) {
        $dir.Refresh()
        if ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        if ((Test-CleanupPathAllowed -Path $dir.FullName -Roots $Roots -Personal $personal) -and (Test-NoLinkOnPath -Path $dir.FullName -Roots $Roots)) {
            try { $dir.Delete($false); $dirsDeleted++ } catch { }
        }
    }
    [pscustomobject]@{ Deleted = $deleted; Bytes = $bytes; DirsDeleted = $dirsDeleted
        Skipped = $left.inUse + $left.accessDenied + $left.deleteFailed; InUse = $left.inUse; Denied = $left.accessDenied; Failed = $left.deleteFailed }
}

function Clear-TempFolders {
    param([int]$OlderThanDays = 1)
    $roots = Get-CleanupTempRoots
    $r = Remove-FolderContents -Roots $roots -OlderThanDays $OlderThanDays
    Complete-Deletion -Removed $r -What 'the temp folders' -SkipsInUse
    'Deleted {0} temp files ({1:N0} MB), {2}, removed {4} empty folders. Folders: {3}' -f $r.Deleted, ($r.Bytes / 1MB), (Format-DeleteLeft $r), ($roots -join ', '), $r.DirsDeleted
}

# ============================================================================
#  Windows Update download cache (allowlisted action Clear-WuDownloadCache)
# ============================================================================
# The ONLY folder this cleanup touches: Windows re-downloads from Microsoft whatever it still needs.
function Get-WuDownloadFolder {
    [IO.Path]::GetFullPath((Join-Path $env:windir 'SoftwareDistribution\Download')).TrimEnd('\')
}

function Measure-WuDownloadCache {
    [pscustomobject]@{ wuDownload = (Get-TempCleanupCandidates -Roots @(Get-WuDownloadFolder) -OlderThanDays 0).Bytes }
}

# Runs only after wuauserv and BITS were stopped (RequiresPrevious), so no file is in use by them.
function Clear-WuDownloadCache {
    $folder = Get-WuDownloadFolder
    $r = Remove-FolderContents -Roots @($folder) -OlderThanDays 0
    Complete-Deletion -Removed $r -What $folder
    'Deleted {0} files ({1:N0} MB) from {2}, {3}, removed {4} empty folders.' -f $r.Deleted, ($r.Bytes / 1MB), $folder, (Format-DeleteLeft $r), $r.DirsDeleted
}

# This user's Recycle Bin on the system drive (what Clear-RecycleBin -DriveLetter C empties).
function Get-UserRecycleBinFolder {
    Join-Path "$env:SystemDrive\`$Recycle.Bin" ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
}

# What is in it. Readable = $false: not everything could be read, so nothing may be claimed about it being empty.
function Get-UserRecycleBinState {
    $bin = Get-UserRecycleBinFolder
    if (-not (Test-Path -LiteralPath $bin)) { return [pscustomobject]@{ Items = 0; Bytes = [long]0; Readable = $true } }
    $unread = $null
    $entries = @(Get-ChildItem -LiteralPath $bin -Recurse -Force -ErrorAction SilentlyContinue -ErrorVariable unread | Where-Object { $_.Name -ne 'desktop.ini' })
    [pscustomobject]@{
        Items    = $entries.Count
        Bytes    = [long](@($entries | Where-Object { -not $_.PSIsContainer }) | Measure-Object -Property Length -Sum).Sum
        Readable = -not @($unread).Count
    }
}

function Get-UserRecycleBinBytes {
    (Get-UserRecycleBinState).Bytes
}

# Clear-RecycleBin reports an error on an empty bin, so a bin READ as empty is simply "already empty".
# "Emptied" is said only after the bin was read again and is empty.
function Clear-UserRecycleBin {
    Assert-ChangesAllowed -What 'emptying the Recycle Bin'
    $before = Get-UserRecycleBinState
    if ($before.Readable -and -not $before.Items) { return 'Recycle Bin on {0} is already empty.' -f $env:SystemDrive }
    Clear-RecycleBin -DriveLetter $env:SystemDrive.TrimEnd(':') -Force -ErrorAction Stop
    $after = Get-UserRecycleBinState
    if (-not $after.Readable) { throw "Clear-RecycleBin ran on $env:SystemDrive, but the Recycle Bin could not be read afterwards: not verified as empty." }
    if ($after.Items) { throw "Clear-RecycleBin ran on $env:SystemDrive, but $($after.Items) item(s) are still in the Recycle Bin ($($before.Items) before)." }
    'Emptied the Recycle Bin on {0} ({1:N0} MB).' -f $env:SystemDrive, ($before.Bytes / 1MB)
}

# Sizes for the "Free up disk space" choice. $null = Windows only knows it after the cleanup.
function Measure-CleanupItems {
    param([int]$OlderThanDays = 1)
    $sizes = [ordered]@{ temp = $null; recycle = $null; deliveryOpt = $null; wuCleanup = $null }
    try { $sizes.temp = (Get-TempCleanupCandidates -OlderThanDays $OlderThanDays).Bytes } catch { }
    try { $sizes.recycle = Get-UserRecycleBinBytes } catch { }
    # bytes really in the cache (Get-DeliveryOptimizationStatus' FileSize is the full size of files still downloading)
    try { $sizes.deliveryOpt = [long](Get-DeliveryOptimizationPerfSnap -ErrorAction Stop).CacheSizeBytes } catch { }
    [pscustomobject]$sizes
}

# ============================================================================
#  Print queue (allowlisted action Clear-SpoolFolder)
# ============================================================================
# The ONLY folder the print queue cleanup touches.
function Get-SpoolFolder {
    [IO.Path]::GetFullPath((Join-Path ([Environment]::SystemDirectory) 'spool\PRINTERS')).TrimEnd('\')
}

# Deletes the waiting job files (*.SPL / *.SHD) directly in $Folder: no sub-folders, no links.
# Returns how many files were removed. Tests pass a temporary folder; the fix always uses Get-SpoolFolder.
function Remove-SpoolFiles {
    param([string]$Folder = (Get-SpoolFolder))
    Assert-ChangesAllowed -What 'deleting print jobs'
    $root = [IO.Path]::GetFullPath($Folder).TrimEnd('\')
    $removed = 0; $bytes = [long]0; $failed = 0; $reason = $null
    if (-not [IO.Directory]::Exists($root)) { return [pscustomobject]@{ Folder = $root; Removed = 0; Bytes = 0; Failed = 0 } }
    $rootInfo = New-Object IO.DirectoryInfo $root
    if ($rootInfo.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "The print queue folder is a link, nothing deleted: $root" }
    foreach ($file in @($rootInfo.GetFiles('*.SPL') + $rootInfo.GetFiles('*.SHD'))) {          # job files directly in the folder only
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        if (-not [string]::Equals([IO.Path]::GetDirectoryName($file.FullName).TrimEnd('\'), $root, [StringComparison]::OrdinalIgnoreCase)) { continue }
        try { $size = $file.Length; $file.Delete(); $removed++; $bytes += $size }
        catch {
            $kind = Get-DeleteErrorKind -Exception $_.Exception
            if ($kind -eq 'gone') { continue }
            $failed++
            $reason = if ($reason -and $reason -ne $kind) { 'mixed' } else { $kind }
        }
    }
    [pscustomobject]@{ Folder = $root; Removed = $removed; Bytes = $bytes; Failed = $failed; Reason = $reason }
}

function Clear-SpoolFolder {
    $r = Remove-SpoolFiles
    if ($r.Failed) { throw (New-FixFailure -Reason $r.Reason -Message (('Removed {0} print job file(s), {1} could not be deleted ({2}). Folder: {3}' -f $r.Removed, $r.Failed, $r.Reason, $r.Folder))) }
    'Removed {0} print job file(s) ({1:N0} KB) from {2}' -f $r.Removed, ($r.Bytes / 1KB), $r.Folder
}

# -Arguments: plain values from the fix definition (names, true / false) - the action validates them itself.
# An action that changes something runs in a process of its own; one that only opens a window does not.
function Invoke-AllowedAction {
    param([Parameter(Mandatory)][string]$Name, [Collections.IDictionary]$Arguments = @{}, [int]$TimeoutMs = 30000, $Gate, [hashtable]$Control)
    if ($AllowedActions -notcontains $Name) { throw "Not in the allowlist: $Name" }
    if ($ViewOnlyActions -contains $Name) {
        $output = & $Name @Arguments
        return [pscustomobject]@{ Command = $Name; ExitCode = 0; TimedOut = $false; Output = [string]$output; Error = $null }
    }
    Assert-ChangesAllowed -What $Name
    Invoke-ContainedCall -Kind Action -Name $Name -Arguments $Arguments -TimeoutMs $TimeoutMs -Gate $Gate -Control $Control
}

function Get-SystemDriveFreeBytes {
    try { return (New-Object IO.DriveInfo $env:SystemDrive).AvailableFreeSpace } catch { return $null }
}

# Runs one allowlisted cmdlet in a process of its own, so that a timeout really ends it.
function Invoke-AllowedCmdlet {
    param([Parameter(Mandatory)][string]$Name, [Collections.IDictionary]$Parameters = @{}, [int]$TimeoutMs = 60000, $Gate, [hashtable]$Control)
    if ($AllowedCmdlets -notcontains $Name) { throw "Not in the allowlist: $Name" }
    Assert-ChangesAllowed -What $Name          # every cmdlet of the allowlist changes something
    Invoke-ContainedCall -Kind Cmdlet -Name $Name -Arguments $Parameters -TimeoutMs $TimeoutMs -Gate $Gate -Control $Control
}

# Inside that process. "Exit code": 0 = no error, 1 = the cmdlet reported an error (its message is in Error).
function Invoke-CmdletCall {
    param([Parameter(Mandatory)][string]$Name, [hashtable]$Parameters = @{})
    Assert-ChangesAllowed -What $Name
    $ps = [PowerShell]::Create()
    $ps.Runspace = [RunspaceFactory]::CreateRunspace()
    try {
        $ps.Runspace.Open()
        [void]$ps.AddCommand($Name)
        foreach ($key in $Parameters.Keys) { [void]$ps.AddParameter($key, $Parameters[$key]) }
        [void]$ps.AddCommand('Out-String')
        $output = ''
        $failure = $null
        $facts = $null
        try { $output = (@($ps.Invoke()) -join '').Trim() }
        catch { $failure = $_.Exception.GetBaseException().Message; $facts = Get-StepFailureFacts -Exception $_.Exception }
        $errors = @($ps.Streams.Error | ForEach-Object { $_.Exception.Message })
        if (-not $facts -and $errors.Count) { $facts = Get-StepFailureFacts -Exception @($ps.Streams.Error)[0].Exception }
        $warnings = @($ps.Streams.Warning | ForEach-Object { 'WARNING: ' + $_.Message })
        if (-not $failure -and $errors.Count) { $failure = $errors -join ' ' }
        [pscustomobject]@{
            ExitCode   = $(if ($failure) { 1 } else { 0 })
            Output     = ((@($warnings) + @($output)) -join "`n").Trim()
            Error      = $failure
            Reason     = $(if ($failure -and $facts) { $facts.Reason } else { $null })
            ErrorCode  = $(if ($failure -and $facts) { $facts.ErrorCode } else { $null })
            NativeCode = $(if ($failure -and $facts) { $facts.NativeCode } else { $null })
        }
    }
    finally { $ps.Runspace.Dispose(); $ps.Dispose() }
}

function Get-RunningDependentServices {
    param([Parameter(Mandatory)][string]$Name)
    try { @((Get-Service -Name $Name -ErrorAction Stop).DependentServices | Where-Object { $_.Status -eq 'Running' } | ForEach-Object { $_.Name }) }
    catch { @() }
}

# Opens a window or only writes a report: nothing to wait for and nothing to block.
function Test-StepChangesPc {
    param($Step)
    if ($Step.Cmdlet) { return $true }
    if ($Step.Action) { return ($ViewOnlyActions -notcontains $Step.Action) }
    -not (Test-ViewOnlyProcessAllowed -File $Step.File -Arguments @($Step.Args) -NoWait ([bool]$Step.NoWait))
}

# The restart (and cancelling it) is the way out of a block, so the block does not stop it.
function Test-StepIsRestart {
    param($Step)
    [bool](-not $Step.Cmdlet -and -not $Step.Action -and $Step.File -eq 'shutdown.exe' -and @($Step.Args)[0] -in '/r', '/a')
}

# Puts back what an earlier step of the SAME fix took away. These still run after a stop that was not confirmed, so the
# PC is not left without its services or its network until the restart.
function Test-StepRestores {
    param($Step, [object[]]$Ran)
    if ($Step.Cmdlet -eq 'Start-Service') { return [bool]@($Ran | Where-Object { $_.Cmdlet -eq 'Stop-Service' }).Count }
    if ($Step.File -eq 'ipconfig.exe' -and @($Step.Args) -contains '/renew') {
        return [bool]@($Ran | Where-Object { $_.File -eq 'ipconfig.exe' -and @($_.Args) -contains '/release' }).Count
    }
    $false
}

# Runs every step, even after a failed one: "ipconfig /release" must always be followed by
# "/renew", otherwise the PC would stay offline. A step with RequiresPrevious is skipped instead
# when an earlier step failed (SFC only after a successful DISM).
# After a blocking stop, a process that would not end, "Close anyway", or when the time is used up, only the restoring
# steps still run. An ordinary timeout of a step that does not block is an ordinary failed step.
# Returns only when every process of the run has ended or the block is written; holds the gate until then.
# -Progress (synchronized hashtable): Step / Total / Label / Percent for the progress banner; Cancel = stop now;
# Blocks = a destructive step runs right now (for the window's own time limit).
function Invoke-FixSteps {
    param([Parameter(Mandatory)][object[]]$Steps, [int]$TimeoutMs = 30000, [hashtable]$Progress)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $gate = $null
    $changing = @($Steps | Where-Object { Test-StepChangesPc -Step $_ })
    $restartOnly = -not @($Steps | Where-Object { -not (Test-StepIsRestart -Step $_) }).Count
    # in view-only every changing step refuses by itself: nothing to record
    if ($changing.Count -and -not $restartOnly -and -not $script:ViewOnlyMode) {
        $entry = Enter-FixGate -What (@($changing | ForEach-Object { "$($_.Cmdlet)$($_.Action)$($_.File)" }) -join ', ')
        if (-not $entry.Gate) {
            return [pscustomobject]@{
                Steps = @(); Success = $false; RebootNeeded = $false; StopUnconfirmed = $false; Cancelled = $false
                Refused = [string]$entry.Refused; RefusedError = [string]$entry.Error; DurationMs = 0; FreeBefore = $null; FreeAfter = $null
            }
        }
        $gate = $entry.Gate
    }
    try { Invoke-FixStepList -Steps $Steps -TimeoutMs $TimeoutMs -Progress $Progress -Gate $gate -Clock $clock }
    finally { if ($gate) { Exit-FixGate -Gate $gate } }
}

function Invoke-FixStepList {
    param([object[]]$Steps, [int]$TimeoutMs, [hashtable]$Progress, $Gate, $Clock)
    $freeBefore = Get-SystemDriveFreeBytes
    $failed = $false
    $unconfirmed = $false
    $lingering = $false
    $spentMs = 0               # what the steps ran: starting their processes is not taken out of a fix's time
    $index = 0
    $ran = New-Object System.Collections.Generic.List[object]
    $dependents = @{}          # service -> its dependent services that were running before Stop-Service
    $results = @(foreach ($step in $Steps) {
            $index++
            $name = if ($step.Cmdlet) { $step.Cmdlet } elseif ($step.Action) { $step.Action } else { $step.File }
            if ($Progress) { $Progress.Step = $index; $Progress.Total = $Steps.Count; $Progress.Label = $step.Label; $Progress.Percent = $null }
            if ($step.RequiresPrevious -and $failed) {
                [pscustomobject]@{ Command = $name; ExitCode = $null; TimedOut = $false; Output = ''; Error = $null; Skipped = $true; Item = $step['Item'] }
                continue
            }
            $restores = Test-StepRestores -Step $step -Ran $ran.ToArray()
            # own time budget per step when the definition gives one (DISM / SFC), else what is left
            $left = if ($step.TimeoutMs) { [int]$step.TimeoutMs } else { $TimeoutMs - $spentMs }
            $notRun = if ($restores) { $null }
            elseif ($unconfirmed) { 'stopUnconfirmed' }
            elseif ($lingering) { 'stillRunning' }
            elseif ($Progress -and $Progress.Cancel) { 'cancelled' }
            elseif ($index -gt 1 -and $left -le 0 -and $step.Cmdlet -ne 'Start-Service') { 'timeout' }
            if ($notRun) {
                $failed = $true
                [pscustomobject]@{ Command = $name; ExitCode = $null; TimedOut = $false; Output = "not started ($notRun)"; Error = $null; Reason = $notRun; Skipped = $true; Item = $step['Item'] }
                continue
            }
            $left = [math]::Max(1000, $left)
            if ($restores) { $left = [math]::Max($left, 60000) }
            $control = if ($restores) { $null } else { $Progress }          # "Close anyway" does not cancel putting back
            if ($step.Cmdlet -eq 'Start-Service') {
                # bringing a service back must never starve: own 60 s, and first wait until a
                # "stop pending" (after a slow or timed-out Stop-Service) has really finished
                $left = [math]::Max($left, 60000)
                try {
                    $service = Get-Service -Name $step.Parameters.Name -ErrorAction Stop
                    if ($service.Status -eq 'StopPending') { $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30)) }
                }
                catch { }
            }
            # Stop-Service -Force also stops the services that depend on it: remember the running ones
            if ($step.Cmdlet -eq 'Stop-Service') {
                $serviceName = [string]$step.Parameters.Name
                $dependents[$serviceName] = @(Get-RunningDependentServices -Name $serviceName)
            }
            $ran.Add($step)
            if ($Progress) {
                $kind = if ($step.Cmdlet) { 'Cmdlet' } elseif ($step.Action) { 'Action' } else { 'Process' }
                $Progress.Blocks = [bool](Test-StepBlocks -Kind $kind -Name $name)
            }
            $stepStarted = Get-Date
            $result = try {
                if ($step.Cmdlet) { Invoke-AllowedCmdlet -Name $step.Cmdlet -Parameters $step.Parameters -TimeoutMs $left -Gate $Gate -Control $control }
                elseif ($step.Action) {
                    $arguments = if ($step.Arguments) { $step.Arguments } else { @{} }
                    if ($step['UndoFile']) {
                        # beside the arguments: not in the logged command, and the step itself stays as it was
                        $arguments = @{ UndoFile = $step['UndoFile'] }
                        foreach ($key in $step.Arguments.Keys) { $arguments[$key] = $step.Arguments[$key] }
                    }
                    Invoke-AllowedAction -Name $step.Action -Arguments $arguments -TimeoutMs $left -Gate $Gate -Control $control
                }
                else {
                    Invoke-AllowedProcess -File $step.File -Arguments @($step.Args) -TimeoutMs $left -NoWait:([bool]$step.NoWait) -Gate $Gate -Control $control `
                        -Progress $(if ($step.Progress) { $Progress }) -Encoding $(if ($step.Encoding) { $step.Encoding } else { 'Oem' })
                }
            }
            catch {
                $facts = Get-StepFailureFacts -Exception $_.Exception
                [pscustomobject]@{ Command = $name; ExitCode = $null; TimedOut = $false; Output = ''; Error = $_.Exception.Message
                    Reason = $facts.Reason; ErrorCode = $facts.ErrorCode; NativeCode = $facts.NativeCode }
            }
            $spentMs += [int]$result.RunMs
            if ($result.StopUnconfirmed) { $unconfirmed = $true }
            if ($result.Lingering) { $lingering = $true }
            if ($Progress) { $Progress.Blocks = $false }
            # ... and start them again together with the service they depend on
            if ($step.Cmdlet -eq 'Start-Service' -and -not $result.StopUnconfirmed -and $dependents.ContainsKey([string]$step.Parameters.Name)) {
                $restarted = @(); $notRestarted = @()
                $until = [Diagnostics.Stopwatch]::StartNew()          # 3 min together, not a minute for each of any number
                foreach ($dependent in $dependents[[string]$step.Parameters.Name]) {
                    if ($until.Elapsed.TotalMinutes -gt 3) { $notRestarted += "$dependent (not tried: the time ran out)"; continue }
                    $again = Invoke-AllowedCmdlet -Name 'Start-Service' -Parameters @{ Name = $dependent } -TimeoutMs 60000 -Gate $Gate
                    if ($again.StopUnconfirmed) { $unconfirmed = $true }
                    if ($again.ExitCode -eq 0) { $restarted += $dependent } else { $notRestarted += "$dependent ($($again.Error))" }
                }
                if ($restarted.Count) { $result.Output = (@($result.Output, "Dependent services started again: $($restarted -join ', ')") | Where-Object { $_ }) -join "`n" }
                if ($notRestarted.Count) { $result.ExitCode = 1; $result.Error = (@($result.Error, "Dependent services NOT started again: $($notRestarted -join ', ')") | Where-Object { $_ }) -join ' ' }
            }
            # SFC: its result lines from CBS.log (language independent) for Get-SfcOutcome
            if ($step.ReadCbs) { $result | Add-Member -NotePropertyName CbsLines -NotePropertyValue @(Get-CbsSrLines -Since $stepStarted) -Force }
            $result | Add-Member -NotePropertyName Skipped -NotePropertyValue $false -Force
            $result | Add-Member -NotePropertyName Item -NotePropertyValue $step['Item'] -Force
            # 3010 / 1641 = done, Windows applies it after a restart: not a failure. An action says so in its data
            # (RebootRequired, e.g. Windows Update after a driver install). PC Scanner never restarts by itself.
            $askedRestart = [bool]($result.Data -and $result.Data -is [Collections.IDictionary] -and $result.Data['RebootRequired'] -eq $true)
            $result | Add-Member -NotePropertyName RebootNeeded -NotePropertyValue ([bool](-not $result.Error -and -not $result.TimedOut -and ($result.ExitCode -in 3010, 1641 -or $askedRestart))) -Force
            if (($result.Error -or $result.TimedOut -or $result.ExitCode -ne 0) -and -not $result.RebootNeeded) { $failed = $true }
            $result
        })
    [pscustomobject]@{
        Steps      = $results
        Success    = -not $unconfirmed -and -not @($results | Where-Object { $_.Skipped -or $_.Error -or $_.TimedOut -or ($_.ExitCode -ne 0 -and -not $_.RebootNeeded) }).Count
        RebootNeeded = [bool]@($results | Where-Object { $_.RebootNeeded }).Count
        StopUnconfirmed = [bool]$unconfirmed
        Cancelled  = [bool]($Progress -and $Progress.Cancel)
        Refused    = $null
        DurationMs = [int]$Clock.ElapsedMilliseconds
        FreeBefore = $freeBefore
        FreeAfter  = Get-SystemDriveFreeBytes
    }
}

# ============================================================================
#  Changes that are not steps of a fix: the same job, the same gate
# ============================================================================
function Invoke-ContainedFunction {
    param([Parameter(Mandatory)][string]$Name, [hashtable]$Arguments = @{}, [int]$TimeoutMs = 180000, [hashtable]$Progress)
    if ($ContainedFunctions -notcontains $Name) { throw "Not in the allowlist: $Name" }
    Assert-ChangesAllowed -What $Name
    $entry = Enter-FixGate -What $Name
    if (-not $entry.Gate) {
        return [pscustomobject]@{ Refused = [string]$entry.Refused; Error = "Not started ($($entry.Refused)). $($entry.Error)".Trim(); StopUnconfirmed = $false; Cancelled = $false; Data = $null }
    }
    try {
        if ($Progress) { $Progress.Blocks = [bool](Test-StepBlocks -Kind Function -Name $Name) }
        $result = Invoke-ContainedCall -Kind Function -Name $Name -Arguments $Arguments -TimeoutMs $TimeoutMs -Gate $entry.Gate -Control $Progress
        $result | Add-Member -NotePropertyName Refused -NotePropertyValue $null -Force
        $result
    }
    finally { Exit-FixGate -Gate $entry.Gate }
}

# New-RestorePoint's own answer, or why there is none.
function Invoke-ContainedRestorePoint {
    param([Parameter(Mandatory)][string]$Description, [switch]$EnableProtection, [int]$TimeoutMs = 180000, [hashtable]$Progress)
    $call = Invoke-ContainedFunction -Name 'New-RestorePoint' -Arguments @{ Description = $Description; EnableProtection = [bool]$EnableProtection } -TimeoutMs $TimeoutMs -Progress $Progress
    $point = $call.Data
    if (-not $point -or $call.Error) {
        $point = [pscustomobject]@{ Protection = $null; Enabled = $false; Created = $false; LimitHit = $false; LatestTime = $null; Warning = $null; Reason = $null
            Error = $(if ($call.Error) { [string]$call.Error } else { 'no result' }) }
        if ($call.TimedOut) { $point.Reason = 'timedOut' }
    }
    foreach ($field in 'Refused', 'StopUnconfirmed', 'Cancelled') { $point | Add-Member -NotePropertyName $field -NotePropertyValue $call.$field -Force }
    $point
}

function Invoke-ContainedSystemRestore {
    param([Parameter(Mandatory)][int]$Sequence, [int]$TimeoutMs = 600000, [hashtable]$Progress)
    $call = Invoke-ContainedFunction -Name 'Start-SystemRestore' -Arguments @{ Sequence = $Sequence } -TimeoutMs $TimeoutMs -Progress $Progress
    if ($call.Error) { throw [string]$call.Error }
    [string]$call.Data
}

# "Clean" in the disk usage window: one cleanup action, as a fix of one step.
function Invoke-ContainedClean {
    param([Parameter(Mandatory)][ValidateSet('Clear-TempFolders', 'Clear-UserRecycleBin')][string]$Name, [int]$TimeoutMs = 600000, [hashtable]$Progress)
    Assert-ChangesAllowed -What $Name
    $run = Invoke-FixSteps -Steps @(@{ Action = $Name }) -TimeoutMs $TimeoutMs -Progress $Progress
    if ($run.Refused) { throw "Not started ($($run.Refused))." }
    $step = @($run.Steps)[0]
    if (-not $run.Success) { throw $(if ($step.Error) { [string]$step.Error } else { 'The cleanup did not finish.' }) }
    [string]$step.Output
}

# $true / $false, or $null when Windows does not say (usually: not running as Administrator).
function Get-SystemProtectionState {
    $drive = $env:SystemDrive.Replace(':', '%3A')        # registry stores "C:" as "C%3A"
    try {
        $clients = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SPP\Clients' -ErrorAction Stop).'{09F7EDC5-294E-4180-AF6A-FB0E6A0E9513}'
        return [bool](@($clients) | Where-Object { $_ -like "*($drive)*" })
    }
    catch [System.Management.Automation.ItemNotFoundException] { return $false }   # never turned on
    catch { return $null }
}

# "Undo changes" (Undo.ps1): the restore points there are, read-only. Time as [datetime]; Protection as above.
function Get-RestorePointList {
    $result = [pscustomobject]@{ Protection = Get-SystemProtectionState; Points = @(); Error = $null }
    try {
        $result.Points = @(Get-ComputerRestorePoint -ErrorAction Stop | Where-Object { $_ } | ForEach-Object {
                [pscustomobject]@{
                    Sequence    = [int]$_.SequenceNumber
                    Description = [string]$_.Description
                    Time        = [Management.ManagementDateTimeConverter]::ToDateTime($_.CreationTime)
                }
            })
    }
    catch { $result.Error = $_.Exception.Message }
    $result
}

# "Undo changes": System Restore to one restore point, which RESTARTS the PC. Only a point that exists right now;
# nothing else can be passed in. Called only after the person confirmed it (Undo.ps1), never by a fix or the batch.
function Start-SystemRestore {
    param([Parameter(Mandatory)][int]$Sequence)
    Assert-ChangesAllowed -What 'System Restore'
    $point = @(Get-ComputerRestorePoint -ErrorAction Stop | Where-Object { [int]$_.SequenceNumber -eq $Sequence })[0]
    if (-not $point) { throw "Restore point $Sequence does not exist." }
    Restore-Computer -RestorePoint $Sequence -Confirm:$false -ErrorAction Stop
    "System Restore to restore point $Sequence started; Windows restarts the PC."
}

# Readable = $false is not "no restore points": the list could not be read, so nothing can be concluded from it.
function Get-RestorePointSnapshot {
    try { [pscustomobject]@{ Readable = $true; Points = @(Get-ComputerRestorePoint -ErrorAction Stop | Where-Object { $_ }) } }
    catch { [pscustomobject]@{ Readable = $false; Points = @() } }
}

<#
    Creates a restore point. Does NOT turn System Protection on unless -EnableProtection is given
    (the user is asked first): when it is off, it returns Protection = $false and creates nothing.

    Created = $true ONLY when it was seen: the list was readable before and after, and now holds a point that is newer
    than all the earlier ones and has our description. "Windows gave no error" is not proof.
    Windows allows one restore point per 24 h; a second request only gives a warning. LimitHit = that warning AND a
    point of the last 24 h really in the list. Anything else not created: Error, and Reason when it is our own finding
    (notVerified = the list could not be read, notListed = no error but no new point).
#>
function New-RestorePoint {
    param([Parameter(Mandatory)][string]$Description, [switch]$EnableProtection)
    Assert-ChangesAllowed -What 'creating a restore point'
    $result = [pscustomobject]@{ Protection = $null; Enabled = $false; Created = $false; LimitHit = $false; LatestTime = $null; Error = $null; Warning = $null; Reason = $null }
    try {
        if ($EnableProtection) {
            Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop
            $result.Enabled = $true
        }
        $result.Protection = Get-SystemProtectionState
        if ($result.Protection -eq $false) { return $result }

        $before = Get-RestorePointSnapshot
        $lastSequence = [long]-1
        foreach ($point in $before.Points) { $lastSequence = [math]::Max($lastSequence, [long]$point.SequenceNumber) }
        $warnings = $null
        Checkpoint-Computer -Description $Description -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningVariable warnings -WarningAction SilentlyContinue
        if ($warnings) { $result.Warning = (@($warnings) | ForEach-Object { $_.Message }) -join ' ' }

        # the list can lag a moment behind the new point
        for ($attempt = 1; $attempt -le 5; $attempt++) {
            $after = Get-RestorePointSnapshot
            $ours = @($after.Points | Where-Object { [long]$_.SequenceNumber -gt $lastSequence -and [string]$_.Description -eq $Description })[0]
            if ($ours -or $warnings -or -not $before.Readable -or -not $after.Readable -or $attempt -eq 5) { break }
            Start-Sleep -Seconds 1
        }
        if (-not $before.Readable -or -not $after.Readable) {
            $result.Reason = 'notVerified'
            $result.Error = 'The list of restore points could not be read: it is not verified that one was created.'
            return $result
        }
        $latest = if ($ours) { $ours } else { @($after.Points | Sort-Object -Property SequenceNumber) | Select-Object -Last 1 }
        if ($latest) { try { $result.LatestTime = [Management.ManagementDateTimeConverter]::ToDateTime($latest.CreationTime) } catch { } }

        if ($ours) { $result.Created = $true }
        elseif ($warnings -and $result.LatestTime -and ((Get-Date) - $result.LatestTime).TotalHours -le 24) { $result.LimitHit = $true }
        elseif ($result.Warning) { $result.Error = $result.Warning }
        else {
            $result.Reason = 'notListed'
            $result.Error = 'Windows reported no error, but no new restore point is in the list.'
        }
    }
    catch {
        $result.Error = $_.Exception.Message
    }
    return $result
}

# ============================================================================
#  Startup items (allowlisted action Set-StartupItemState)
# ============================================================================
# Same places as Performance.Collect.ps1: the item itself, and Task Manager's on / off state for it.
$StartupApprovedKeys = @{
    'HKCU-Run'       = @{ Source = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run';             Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' }
    'HKLM-Run'       = @{ Source = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run';             Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' }
    'HKLM-Run32'     = @{ Source = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32' }
    'User-Startup'   = @{ Folder = 'Startup';       Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
    'Common-Startup' = @{ Folder = 'CommonStartup'; Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' }
}
# Never switched off, whatever is asked: Windows security.
$ProtectedStartupNames = '^(SecurityHealth|Windows Defender|WindowsDefender)'

# Task Manager's format: 12 bytes; first byte 2 = on, 3 = off; bytes 4-11 = when it was switched off.
function Get-StartupApprovedBytes {
    param([bool]$Enabled, [datetime]$When = (Get-Date))
    if ($Enabled) { return [byte[]](2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) }
    return [byte[]](@(3, 0, 0, 0) + [BitConverter]::GetBytes($When.ToFileTime()))
}

# All or nothing: this process can be killed at any moment ("Close anyway", a timeout).
function Write-StartupUndoFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][byte[]]$Bytes)
    Assert-ChangesAllowed -What 'startup-changes.json'
    $new = "$Path.tmp"
    [IO.File]::WriteAllBytes($new, $Bytes)
    for ($try = 0; $try -lt 10; $try++) {
        try {
            if ([IO.File]::Exists($Path)) { [IO.File]::Replace($new, $Path, [NullString]::Value) } else { [IO.File]::Move($new, $Path) }
            return
        }
        catch { Start-Sleep -Milliseconds 100 }          # the window reads the list just now
    }
    # cannot be swapped here (held open, or a drive without that): written in place
    [IO.File]::WriteAllBytes($Path, $Bytes)
    Remove-Item -LiteralPath $new -Force -ErrorAction SilentlyContinue
}

# "Enable again" (startup-changes.json) gets the item here, in the process that switches it off: the summary at the end
# of a fix never runs after "Close anyway". Returns the file as it was, for a switch-off that then fails.
function Add-StartupUndoRecord {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Location, [Parameter(Mandatory)][string]$Name)
    try {
        [byte[]]$before = [Text.Encoding]::ASCII.GetBytes('[]')
        $records = New-Object System.Collections.Generic.List[object]
        if ([IO.File]::Exists($Path)) {
            $before = [IO.File]::ReadAllBytes($Path)
            $text = [IO.File]::ReadAllText($Path)
            if ($text.Trim()) {
                $parsed = ConvertFrom-Json -InputObject $text -ErrorAction Stop
                foreach ($record in $parsed) {
                    if ($record.Pc -ne $env:COMPUTERNAME -or $record.Location -ne $Location -or $record.Name -ne $Name) { $records.Add($record) }
                }
            }
        }
        $records.Add([pscustomobject]@{ Pc = $env:COMPUTERNAME; Location = $Location; Name = $Name
                Time = (Get-Date).ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) })
        $json = ConvertTo-Json -InputObject $records.ToArray() -Depth 3
        Write-StartupUndoFile -Path $Path -Bytes (New-Object Text.UTF8Encoding $false).GetBytes($json)
    }
    catch { throw "startup-changes.json could not be updated, so nothing was switched off: $(Hide-UserText $_.Exception.Message)" }
    return , $before
}

# Switches a startup item on or off exactly like Task Manager: only its StartupApproved value is written.
# The program's own entry (Run value / shortcut) is never changed or deleted, so it is fully reversible.
function Set-StartupItemState {
    param([Parameter(Mandatory)][string]$Location, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][bool]$Enabled, $User = (Get-SignedInUser), [string]$UndoFile)
    $place = $StartupApprovedKeys[$Location]
    if (-not $place) { throw "Unknown startup location: $Location" }
    if ($Name -match $ProtectedStartupNames) { throw "Protected startup item, not changed: $Name" }
    # it must really be a startup item there (nothing else can be switched)
    $exists = if ($place.Source) {
        try { $null -ne (Get-ItemProperty -Path (Resolve-UserRegistryPath -Path $place.Source -User $User) -Name $Name -ErrorAction Stop).$Name } catch { $false }
    }
    else {
        $folder = Get-StartupFolderPath -Folder $place.Folder -User $User
        $folder -and $Name -notmatch '[\/]' -and (Test-Path -LiteralPath (Join-Path $folder $Name) -PathType Leaf)
    }
    if (-not $exists) { throw "No startup item '$Name' in $Location" }
    $approved = Resolve-UserRegistryPath -Path $place.Approved -User $User
    if (-not (Test-Path -LiteralPath $approved)) { New-Item -Path $approved -Force -ErrorAction Stop | Out-Null }
    # the record first: killed between the two lines, an item too many in "Enable again" is harmless, one too few is not
    $undoBefore = $null
    if ($UndoFile -and -not $Enabled) { $undoBefore = Add-StartupUndoRecord -Path $UndoFile -Location $Location -Name $Name }
    try { New-ItemProperty -Path $approved -Name $Name -PropertyType Binary -Value (Get-StartupApprovedBytes -Enabled $Enabled) -Force -ErrorAction Stop | Out-Null }
    catch {
        $failure = $_
        if ($null -ne $undoBefore) { try { Write-StartupUndoFile -Path $UndoFile -Bytes $undoBefore } catch { } }          # if not, the record stays
        throw $failure
    }
    "{0} at startup: '{1}' ({2})" -f $(if ($Enabled) { 'Enabled' } else { 'Disabled' }), $Name, $Location
}

# ============================================================================
#  Settings pages (allowlisted action Open-SettingsPage) - opens a page, changes nothing
# ============================================================================
$AllowedSettingsPages = @('sound', 'privacy-webcam', 'privacy-microphone', 'lockscreen')

function Open-SettingsPage {
    param([Parameter(Mandatory)][string]$Page)
    if ($AllowedSettingsPages -notcontains $Page) { throw "Settings page not allowed: $Page" }
    Start-Process -FilePath "ms-settings:$Page"
    "Opened Settings: ms-settings:$Page"
}

# Windows Security pages (allowlisted action Open-WindowsSecurityPage) - opens a page, changes nothing.
$AllowedWindowsSecurityPages = @('threathistory')      # Virus & threat protection > Protection history

function Open-WindowsSecurityPage {
    param([Parameter(Mandatory)][string]$Page)
    if ($AllowedWindowsSecurityPages -notcontains $Page) { throw "Windows Security page not allowed: $Page" }
    Start-Process -FilePath "windowsdefender://$Page"
    "Opened Windows Security: windowsdefender://$Page"
}

# ============================================================================
#  Teams cache (allowlisted actions Stop-TeamsProcesses, Clear-TeamsCache)
# ============================================================================
$TeamsNames = @{ newTeams = 'new Teams'; classicTeams = 'classic Teams' }

# Teams of THIS Windows session only (new Teams: ms-teams.exe, classic: Teams.exe) - it holds the cache files.
$TeamsProcessNames = @('ms-teams', 'Teams')

function Get-TeamsProcesses {
    $session = (Get-Process -Id $PID).SessionId
    @(Get-Process -Name $TeamsProcessNames -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session })
}

function Stop-TeamsProcesses {
    Assert-ChangesAllowed -What 'closing Teams'
    $running = @(Get-TeamsProcesses)
    if (-not $running.Count) { return 'Teams was not running.' }
    foreach ($p in $running) { try { $p.Kill() } catch { } }
    foreach ($p in $running) { try { [void]$p.WaitForExit(10000) } catch { } }
    Start-Sleep -Seconds 2          # its WebView2 helpers end a moment later and release the cache files
    $left = @(Get-TeamsProcesses)
    if ($left.Count) { throw (New-FixFailure -Reason inUse -Message ("Teams could not be closed ($($left.Count) process(es) still running); nothing deleted.")) }
    'Closed Teams ({0} process(es)).' -f $running.Count
}

# Runs only after Stop-TeamsProcesses succeeded (RequiresPrevious). The output names no path (user name).
function Clear-TeamsCache {
    param([Parameter(Mandatory)][ValidateSet('newTeams', 'classicTeams')][string]$Kind)
    $roots = @(Get-TeamsCacheRoots -Kind $Kind -User (Get-SignedInUser))      # asked again right before the delete
    if (-not $roots.Count) { return 'No {0} cache on this PC.' -f $TeamsNames[$Kind] }
    $r = Remove-FolderContents -Roots $roots -OlderThanDays 0
    Complete-Deletion -Removed $r -What "the $($TeamsNames[$Kind]) cache"
    'Deleted {0} files ({1:N0} MB) from the {2} cache, {3}, removed {4} empty folders.' -f $r.Deleted, ($r.Bytes / 1MB), $TeamsNames[$Kind], (Format-DeleteLeft $r), $r.DirsDeleted
}

# ============================================================================
#  Outlook in safe mode (allowlisted action Start-OutlookSafeMode) - starts Outlook, changes nothing
# ============================================================================
# Outlook must not run as Administrator. When PC Scanner is elevated, the desktop (Explorer, not elevated)
# starts it: its Shell.Application object is asked for, as in Raymond Chen's "How can I launch an
# unelevated process from my elevated process". The interfaces list unused methods only for the vtable order.
$UnelevatedShellCode = @'
using System;
using System.Runtime.InteropServices;
namespace PCScannerShell {
    [ComImport, Guid("9BA05972-F6A8-11CF-A442-00A0C90A8F39")] class ShellWindowsCom { }
    [ComImport, Guid("85CB6900-4D95-11CF-960C-0080C7F4EE85"), InterfaceType(ComInterfaceType.InterfaceIsDual)]
    interface IShellWindows {
        void _Count(); void _Item(); void _NewEnum(); void _Register(); void _RegisterPending(); void _Revoke(); void _OnNavigate(); void _OnActivated();
        [PreserveSig] int FindWindowSW(ref object loc, ref object root, int swClass, out int hwnd, int options, [MarshalAs(UnmanagedType.IDispatch)] out object dispatch);
    }
    [ComImport, Guid("6D5140C1-7436-11CE-8034-00AA006009FA"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IServiceProvider { [PreserveSig] int QueryService(ref Guid service, ref Guid riid, [MarshalAs(UnmanagedType.IUnknown)] out object result); }
    [ComImport, Guid("000214E2-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellBrowser {
        void _GetWindow(); void _ContextSensitiveHelp(); void _InsertMenusSB(); void _SetMenuSB(); void _RemoveMenusSB(); void _SetStatusTextSB();
        void _EnableModelessSB(); void _TranslateAcceleratorSB(); void _BrowseObject(); void _GetViewStateStream(); void _GetControlWindow(); void _SendControlMsg();
        [PreserveSig] int QueryActiveShellView(out IShellView view);
    }
    [ComImport, Guid("000214E3-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellView {
        void _GetWindow(); void _ContextSensitiveHelp(); void _TranslateAccelerator(); void _EnableModeless(); void _UIActivate(); void _Refresh();
        void _CreateViewWindow(); void _DestroyViewWindow(); void _GetCurrentInfo(); void _AddPropertySheetPages(); void _SaveViewState(); void _SelectItem();
        [PreserveSig] int GetItemObject(uint item, ref Guid riid, [MarshalAs(UnmanagedType.IDispatch)] out object result);
    }
    public static class Desktop {
        // The desktop folder view (IShellFolderViewDual); its .Application.ShellExecute runs inside Explorer.
        public static object FolderView() {
            IShellWindows windows = (IShellWindows)new ShellWindowsCom();
            object loc = 0; object root = null; int hwnd; object dispatch;                       // CSIDL_DESKTOP
            int hr = windows.FindWindowSW(ref loc, ref root, 8, out hwnd, 1, out dispatch);   // SWC_DESKTOP, SWFO_NEEDDISPATCH
            if (hr != 0 || dispatch == null) throw new InvalidOperationException("The Windows desktop (Explorer) was not found.");
            Guid service = new Guid("4C96BE40-915C-11CF-99D3-00AA004AE837");                    // SID_STopLevelBrowser
            Guid browserId = typeof(IShellBrowser).GUID; object browser;
            Marshal.ThrowExceptionForHR(((IServiceProvider)dispatch).QueryService(ref service, ref browserId, out browser));
            IShellView view;
            Marshal.ThrowExceptionForHR(((IShellBrowser)browser).QueryActiveShellView(out view));
            Guid dispatchId = new Guid("00020400-0000-0000-C000-000000000046"); object folderView;
            Marshal.ThrowExceptionForHR(view.GetItemObject(0, ref dispatchId, out folderView));  // SVGIO_BACKGROUND
            return folderView;
        }
    }
}
'@

function Start-Unelevated {
    param([Parameter(Mandatory)][string]$File, [string]$Arguments = '')
    if (-not ('PCScannerShell.Desktop' -as [type])) { Add-Type -TypeDefinition $UnelevatedShellCode -Language CSharp -ErrorAction Stop }
    $view = [PCScannerShell.Desktop]::FolderView()
    $view.Application.ShellExecute($File, $Arguments, '', 'open', 1)
}

function Start-OutlookSafeMode {
    $exe = Get-OutlookExePath
    if (-not $exe) { throw 'Outlook (classic) is not installed on this PC.' }
    if (@(Get-Process -Name 'OUTLOOK' -ErrorAction SilentlyContinue).Count) { throw (New-FixFailure -Reason inUse -Message ('Outlook is already running: close it first, then try again.')) }
    $elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($elevated) {
        Start-Unelevated -File $exe -Arguments '/safe'
        return 'Started Outlook in safe mode (outlook.exe /safe) without Administrator rights.'
    }
    Start-Process -FilePath $exe -ArgumentList '/safe'
    'Started Outlook in safe mode (outlook.exe /safe).'
}

# ============================================================================
#  Security settings (allowlisted actions Set-UacDefault, Set-RdpNla, Remove-AutoLogon,
#  Disable-BuiltinAccount, Set-AutoRunOff). Security.Collect.ps1 is loaded together with this file,
#  so the scan and the fix decide from exactly the same account facts (Get-LocalAccountFacts).
#  PRIVACY: account names and passwords are never read, returned or logged - only SIDs in memory,
#  and the auto sign-in password is only checked for presence (its value is never read).
# ============================================================================
$UacKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
$RdpKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp'
$WinlogonKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
$AutoRunPolicyKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'

$BuiltinBlockText = @{
    signedIn     = 'it is the account PC Scanner runs as or the one signed in now'
    noOtherAdmin = 'there is no other enabled administrator account (lockout risk)'
    unknown      = 'the local accounts or the Administrators group could not be read'
}

function Disable-BuiltinAccount {
    param([Parameter(Mandatory)][ValidateSet('Administrator', 'Guest')][string]$Kind)
    $facts = Get-LocalAccountFacts
    $block = Get-BuiltinAccountBlock -Kind $Kind -Facts $facts
    if ($block) { throw "The built-in $Kind account was NOT disabled: $($BuiltinBlockText[$block])." }
    $rid = if ($Kind -eq 'Administrator') { 500 } else { 501 }
    $target = @($facts.Accounts | Where-Object { $_.Rid -eq $rid })[0]
    if (-not $target.Enabled) { return "The built-in $Kind account is already disabled." }
    Disable-LocalUser -SID $target.Sid -ErrorAction Stop
    "Built-in $Kind account disabled. To enable it again: Computer Management > Local Users and Groups."
}

# Windows' default UAC: on, administrators are asked (consent on the secure desktop).
function Set-UacDefault {
    $key = Get-Item -Path $UacKey -ErrorAction Stop
    $before = foreach ($name in 'EnableLUA', 'ConsentPromptBehaviorAdmin', 'PromptOnSecureDesktop') { '{0}={1}' -f $name, $key.GetValue($name) }
    Set-ItemProperty -Path $UacKey -Name EnableLUA -Value 1 -Type DWord -ErrorAction Stop
    Set-ItemProperty -Path $UacKey -Name ConsentPromptBehaviorAdmin -Value 5 -Type DWord -ErrorAction Stop
    Set-ItemProperty -Path $UacKey -Name PromptOnSecureDesktop -Value 1 -Type DWord -ErrorAction Stop
    "UAC set to the Windows default (before: $($before -join ', '); now: EnableLUA=1, ConsentPromptBehaviorAdmin=5, PromptOnSecureDesktop=1)"
}

# Remote Desktop only after Network Level Authentication (sign-in before the session starts).
function Set-RdpNla {
    Set-ItemProperty -Path $RdpKey -Name UserAuthentication -Value 1 -Type DWord -ErrorAction Stop
    'Remote Desktop now requires Network Level Authentication (UserAuthentication=1).'
}

# Switches automatic sign-in off and deletes a stored auto sign-in password WITHOUT reading it.
function Remove-AutoLogon {
    Assert-ChangesAllowed -What 'deleting the sign-in password'
    $names = @((Get-Item -Path $WinlogonKey -ErrorAction Stop).GetValueNames())
    Set-ItemProperty -Path $WinlogonKey -Name AutoAdminLogon -Value '0' -Type String -ErrorAction Stop
    $removed = $names -contains 'DefaultPassword'
    if ($removed) { Remove-ItemProperty -Path $WinlogonKey -Name DefaultPassword -ErrorAction Stop }
    'Automatic sign-in switched off (AutoAdminLogon=0){0}.' -f $(if ($removed) { '; the stored password value was deleted unread' } else { '' })
}

# "Turn off AutoPlay" for all drive types, for every user (NoDriveTypeAutoRun = 0xFF).
function Set-AutoRunOff {
    if (-not (Test-Path -Path $AutoRunPolicyKey)) { New-Item -Path $AutoRunPolicyKey -Force -ErrorAction Stop | Out-Null }
    New-ItemProperty -Path $AutoRunPolicyKey -Name NoDriveTypeAutoRun -PropertyType DWord -Value 255 -Force -ErrorAction Stop | Out-Null
    'AutoRun / AutoPlay switched off for all drive types (HKLM NoDriveTypeAutoRun=255).'
}

# The user signed in at the screen: src\engine\SignedInUser.ps1

# Personal folders of the signed-in user: never deleted from (see Get-PersonalFolders).
function Get-UserPersonalFolders {
    param([Parameter(Mandatory)]$User)
    $profilePath = Get-UserProfilePath -User $User
    if (-not $profilePath) { return @() }
    $names = @('Desktop', 'Personal', 'My Pictures', 'My Music', 'My Video', 'Favorites', '{374DE290-123F-4565-9164-39C4925E467B}')
    $folders = @($names | ForEach-Object { Get-UserShellFolder -User $User -Name $_ })
    $folders += @('Downloads', 'Documents', 'Desktop', 'Pictures', 'Music', 'Videos', 'OneDrive') | ForEach-Object { Join-Path $profilePath $_ }
    try { $folders += @(Get-OneDriveAccounts -User $User | ForEach-Object { $_.Path }) } catch { }
    @($folders | Where-Object { $_ })
}

# Starts a program AS THE SIGNED-IN USER: through the desktop (Explorer, not elevated) when PC Scanner is elevated.
function Start-AsSignedInUser {
    param([Parameter(Mandatory)][string]$File, [string]$Arguments = '')
    $elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($elevated) { Start-Unelevated -File $File -Arguments $Arguments }
    # inside a step's job too: what Explorer starts outlives the job
    elseif ($script:InStepProcess) { Start-Unelevated -File $File -Arguments $Arguments }
    elseif ($Arguments) { Start-Process -FilePath $File -ArgumentList $Arguments }
    else { Start-Process -FilePath $File }
}

# ============================================================================
#  Mapped network drives of the signed-in user (HKU\<SID>\Network = the drives Windows reconnects at
#  sign-in). Shared by the Network and access check and "Reconnect mapped drives".
#  PRIVACY: the share path is read only to find its server and is never returned (home drives often
#  contain the user name); the account a drive was mapped with (UserName value) is never read.
# ============================================================================
# ============================================================================
#  Network and access fixes (allowlisted actions Reset-UserProxy, Connect-MappedDrives,
#  Set-NetworkCategoryPrivate). Each one needs a decision; none is ever in "Fix all safe issues".
# ============================================================================

# A proxy setting as it may be shown or logged: credentials ("user:password@") and URL paths are dropped.
function ConvertTo-SafeProxyText {
    param([string]$Text)
    if (-not $Text) { return '' }
    @($Text -split ';' | ForEach-Object { ($_ -replace '(?<=^|=|//)[^@/;=]*@', '') -replace '(://[^/]+)/.*$', '$1' }) -join ';'
}

# Proxy of the signed-in user off: "Use a proxy server" off, the setup script (PAC) removed, and the copy in
# Connections\DefaultConnectionSettings set to "direct" ("Automatically detect settings" is kept as it was).
# The old values go into the fix output (logs\output), without credentials, so they can be set again.
function Reset-UserProxy {
    Assert-ChangesAllowed -What 'removing the proxy settings'
    $user = Get-SignedInUser
    if (Get-ProxyPolicy -User $user) { throw (New-FixFailure -Reason policy -Message ('The proxy is set by a group policy (or for all users of this PC): change it there. Nothing was changed.')) }
    $path = "$($user.Hive)\$InternetSettingsSubKey"
    $key = Get-Item -LiteralPath $path -ErrorAction Stop
    $before = 'ProxyEnable={0}; ProxyServer={1}; AutoConfigURL={2}' -f $key.GetValue('ProxyEnable'), (ConvertTo-SafeProxyText ([string]$key.GetValue('ProxyServer'))), (ConvertTo-SafeProxyText ([string]$key.GetValue('AutoConfigURL')))
    Set-ItemProperty -LiteralPath $path -Name ProxyEnable -Value 0 -Type DWord -ErrorAction Stop
    if (@($key.GetValueNames()) -contains 'AutoConfigURL') { Remove-ItemProperty -LiteralPath $path -Name AutoConfigURL -ErrorAction Stop }
    $connections = "$path\Connections"
    $blob = Get-RegistryValue -Path $connections -Name 'DefaultConnectionSettings'
    if ($blob -is [byte[]] -and $blob.Length -ge 12) {
        $blob[8] = [byte](($blob[8] -band 0x08) -bor 0x01)        # 0x01 direct, 0x02 proxy, 0x04 setup script, 0x08 detect
        $counter = [uint32](([long][BitConverter]::ToUInt32($blob, 4) + 1) % 4294967296)
        [Array]::Copy([BitConverter]::GetBytes($counter), 0, $blob, 4, 4)
        Set-ItemProperty -LiteralPath $connections -Name DefaultConnectionSettings -Value $blob -Type Binary -ErrorAction Stop
    }
    "Proxy of the signed-in user switched off (before: $before). Close and reopen the browser and Outlook. To set it again: Settings > Network & internet > Proxy."
}

# Opens each mapped drive whose server answers in File Explorer AS THE SIGNED-IN USER (through the desktop,
# not elevated): Windows reconnects a disconnected mapped drive when it is opened, and asks for the password
# itself when it needs one. Nothing is deleted or mapped anew.
function Connect-MappedDrives {
    $user = Get-SignedInUser
    $drives = @(Get-MappedDriveEntries -User $user | Where-Object { $_.Server })
    if (-not $drives.Count) { throw 'The signed-in user has no saved mapped network drives.' }
    $endpoints = @($drives | Group-Object { '{0}:{1}' -f $_.Server, $_.Port } | ForEach-Object { @{ Host = $_.Group[0].Server; Port = $_.Group[0].Port } })
    $answering = @(Test-TcpEndpoints -Endpoints $endpoints | Where-Object { $_.Reachable } | ForEach-Object { '{0}:{1}' -f $_.Host, $_.Port })
    $up = @($drives | Where-Object { $answering -contains ('{0}:{1}' -f $_.Server, $_.Port) } | ForEach-Object { $_.Letter })
    $down = @($drives | Where-Object { $answering -notcontains ('{0}:{1}' -f $_.Server, $_.Port) } | ForEach-Object { "$($_.Letter):" })
    if (-not $up.Count) { throw "No file server of the mapped drives answers ($($down -join ', ')): connect to the company network or VPN first, then try again." }
    $elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $explorer = Join-Path $env:SystemRoot 'explorer.exe'
    foreach ($letter in $up) {
        if ($letter -notmatch '^[A-Z]$') { continue }
        # by Explorer also from inside a step's job: the window it opens must not die with the job
        if ($elevated -or $script:InStepProcess) { Start-Unelevated -File $explorer -Arguments "${letter}:\" } else { Start-Process -FilePath $explorer -ArgumentList "${letter}:\" }
    }
    'Opened {0} in File Explorer as the signed-in user (Windows reconnects a mapped drive when it is opened).{1}' -f (($up | ForEach-Object { "${_}:" }) -join ', '),
        $(if ($down.Count) { " Not opened, the server does not answer: $($down -join ', ')." } else { '' })
}

# One network (by adapter index) from Public to Private. Domain networks are never touched.
function Set-NetworkCategoryPrivate {
    param([Parameter(Mandatory)][int]$InterfaceIndex)
    $connection = @(Get-NetConnectionProfile -InterfaceIndex $InterfaceIndex -ErrorAction Stop)[0]
    $alias = [string]$connection.InterfaceAlias
    if ([string]$connection.NetworkCategory -ne 'Public') { return "The network on '$alias' is not Public ($($connection.NetworkCategory)): not changed." }
    Set-NetConnectionProfile -InterfaceIndex $InterfaceIndex -NetworkCategory Private -ErrorAction Stop
    "The network on '$alias' is now Private (was Public)."
}

# ============================================================================
#  OneDrive of the signed-in user (allowlisted actions Restart-OneDrive, Reset-OneDrive). Shared with
#  OneDrive.Collect.ps1, so the scan and the fixes find the same OneDrive.exe and the same processes.
#  OneDrive runs as the user at the screen: it is closed and started AS THAT USER (Start-AsSignedInUser), never
#  as the administrator PC Scanner may be elevated as. Nothing is deleted; outputs name no path.
# ============================================================================
function Wait-OneDriveState {
    param([Parameter(Mandatory)]$User, [bool]$Running, [int]$Seconds)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ([bool]@(Get-OneDriveProcesses -User $User).Count -eq $Running) { return $true }
        Start-Sleep -Milliseconds 500
    } while ($clock.Elapsed.TotalSeconds -lt $Seconds)
    $false
}

# OneDrive's own commands: /shutdown closes it after it saved its state, /background starts it without a window.
function Restart-OneDrive {
    $user = Get-SignedInUser
    $exe = Get-OneDriveExePath -User $user
    if (-not $exe) { throw 'OneDrive is not installed for the signed-in user.' }
    $wasRunning = [bool]@(Get-OneDriveProcesses -User $user).Count
    if ($wasRunning) {
        Start-AsSignedInUser -File $exe -Arguments '/shutdown'
        if (-not (Wait-OneDriveState -User $user -Running $false -Seconds 30)) {
            throw 'OneDrive did not close within 30 s, so it was not started again. Quit it from its icon next to the clock (Settings > Pause syncing > Quit OneDrive), then try again.'
        }
    }
    Start-AsSignedInUser -File $exe -Arguments '/background'
    if (-not (Wait-OneDriveState -User $user -Running $true -Seconds 20)) { throw 'OneDrive did not start within 20 s: start it from the Start menu.' }
    if ($wasRunning) { 'OneDrive restarted for the signed-in user (OneDrive.exe /shutdown, then /background).' }
    else { 'OneDrive was not running: started it for the signed-in user (OneDrive.exe /background).' }
}

# OneDrive.exe /reset: OneDrive closes, resets its sync settings and checks every file again (no file is deleted).
# It normally starts again by itself; if not, it is started here.
function Reset-OneDrive {
    Assert-ChangesAllowed -What 'resetting OneDrive'
    $user = Get-SignedInUser
    $exe = Get-OneDriveExePath -User $user
    if (-not $exe) { throw 'OneDrive is not installed for the signed-in user.' }
    Start-AsSignedInUser -File $exe -Arguments '/reset'
    $closed = Wait-OneDriveState -User $user -Running $false -Seconds 60
    $selfStarted = Wait-OneDriveState -User $user -Running $true -Seconds 30
    if (-not $selfStarted) {
        Start-AsSignedInUser -File $exe
        if (-not (Wait-OneDriveState -User $user -Running $true -Seconds 20)) { throw 'OneDrive was reset but did not start again: start it from the Start menu and sign in if it asks.' }
    }
    'OneDrive reset for the signed-in user (OneDrive.exe /reset{0}); it now checks every file again.{1}' -f $(if ($selfStarted) { ', it started again by itself' } else { ', then started again' }),
        $(if ($closed) { '' } else { ' OneDrive did not close within 60 s: the reset may not have run.' })
}

# ============================================================================
#  Windows Search index (allowlisted action Reset-SearchIndex)
# ============================================================================

# Runs only after Stop-Service WSearch succeeded (RequiresPrevious); the next step starts the service again.
# SetupCompletedSuccessfully = 0 makes Windows Search delete its index and build it again when it starts.
function Reset-SearchIndex {
    Assert-ChangesAllowed -What 'deleting the search index'
    $service = Get-Service -Name WSearch -ErrorAction Stop
    if ([string]$service.Status -ne 'Stopped') { throw "Windows Search did not stop ($($service.Status)): the index was not reset." }
    New-ItemProperty -Path $SearchKey -Name SetupCompletedSuccessfully -PropertyType DWord -Value 0 -Force -ErrorAction Stop | Out-Null
    'Windows Search index marked for a rebuild (SetupCompletedSuccessfully=0): Windows deletes it and indexes again when the service starts.'
}

# ============================================================================
#  System hygiene (allowlisted actions Set-FastStartupOff, Start-StoppedAutoService, Set-VendorServiceManual)
# ============================================================================
# Fast Startup off: only this setting. Hibernation stays as it is ("powercfg /h off" would remove it as well).
function Set-FastStartupOff {
    if ($null -ne (Get-RegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' -Name 'HiberbootEnabled')) { throw (New-FixFailure -Reason policy -Message ('A group policy sets Fast Startup: nothing was changed.')) }
    New-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name HiberbootEnabled -PropertyType DWord -Value 0 -Force -ErrorAction Stop | Out-Null
    'Fast Startup turned off (HiberbootEnabled=0): the next "Shut down" really shuts Windows down.'
}

# Memory dumps at a blue screen: only CrashDumpEnabled, set to 7 ("Automatic memory dump", the Windows default).
# No other value of CrashControl is touched. Windows applies it after a restart.
function Set-CrashDumpAuto {
    param([string]$KeyPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl')
    if (-not (Test-Path -LiteralPath $KeyPath)) { throw 'The CrashControl key does not exist: nothing was changed.' }
    New-ItemProperty -Path $KeyPath -Name CrashDumpEnabled -PropertyType DWord -Value 7 -Force -ErrorAction Stop | Out-Null
    'Memory dumps turned on (CrashDumpEnabled=7, automatic): Windows saves a dump at the next blue screen after a restart.'
}

function Invoke-ServiceStartMethod {
    param([Parameter(Mandatory)]$Service)
    (Invoke-CimMethod -InputObject $Service -MethodName StartService -ErrorAction Stop).ReturnValue
}

# Asked again right before the start: it must still be an automatic service, and it must really run afterwards.
function Invoke-ServiceManualMethod {
    param([Parameter(Mandatory)]$Service)
    (Invoke-CimMethod -InputObject $Service -MethodName ChangeStartMode -Arguments @{ StartMode = 'Manual' } -ErrorAction Stop).ReturnValue
}

# A vendor utility's service: startup Automatic -> Manual, and nothing else (not started, stopped or disabled).
function Set-VendorServiceManual {
    param([Parameter(Mandatory)][string]$Name)
    Assert-ChangesAllowed -What 'setting a service to Manual'
    $filter = "Name='{0}'" -f ($Name -replace "[\\']", '\$0')
    $service = @(Get-CimInstance -ClassName Win32_Service -Filter $filter -ErrorAction Stop)[0]
    if (-not $service) { throw "Service not found: $Name" }
    if ($service.StartMode -eq 'Manual') { return "$Name is already Manual." }
    if ($service.StartMode -ne 'Auto') { throw "$Name is no longer set to start automatically: not changed." }
    if ($service.State -eq 'Running') { throw "$Name is running now, so somebody uses it: not changed." }
    $answer = Invoke-ServiceManualMethod -Service $service
    if ($answer -ne 0) { throw "$Name could not be set to Manual: Windows answered $answer." }
    $mode = [string]@(Get-CimInstance -ClassName Win32_Service -Filter $filter -ErrorAction Stop)[0].StartMode
    if ($mode -ne 'Manual') { throw "$Name is still set to $mode." }
    "$Name startup: Automatic -> Manual (not started, stopped or removed)."
}

function Start-StoppedAutoService {
    param([Parameter(Mandatory)][string]$Name, [int]$WaitSeconds = 20)
    $filter = "Name='{0}'" -f ($Name -replace "[\\']", '\$0')
    $service = @(Get-CimInstance -ClassName Win32_Service -Filter $filter -ErrorAction Stop)[0]
    if (-not $service) { throw "Service not found: $Name" }
    if ($service.StartMode -ne 'Auto') { throw "$Name is no longer set to start automatically: not started." }
    if ($service.State -eq 'Running') { return "$Name is already running." }
    $answer = Invoke-ServiceStartMethod -Service $service
    if ($answer -notin 0, 10) { throw "$Name could not be started: Windows answered $answer." }      # 10 = already running
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $state = [string]@(Get-CimInstance -ClassName Win32_Service -Filter $filter -ErrorAction Stop)[0].State
        if ($state -eq 'Running') { return "$Name is running." }
        Start-Sleep -Milliseconds 500
    } while ($clock.Elapsed.TotalSeconds -lt $WaitSeconds)
    throw "$Name did not keep running (now $state)."
}

# ============================================================================
#  Driver update: ONE update the official Windows Update offers (the install itself; the fixes run it through
#  Install-SafeDriverUpdate below, which adds the restore point check, the device check and the rollback)
# ============================================================================
# The Windows Update Agent's own objects (COM), one function each so tests can stand in for them.
function New-WuSession { New-Object -ComObject Microsoft.Update.Session }
function New-WuUpdateCollection { , (New-Object -ComObject Microsoft.Update.UpdateColl) }      # "," keeps the (empty) collection itself

<#
    Installs exactly the driver update with this ID, and only if Windows Update still offers it right now
    ("IsInstalled=0 and Type='Driver'"): IUpdateDownloader, then IUpdateInstaller, with a collection that holds only
    that one update. Never a source other than Windows Update, never a licence accepted for the person, and NEVER a
    restart: RebootRequired is only reported ($script:StepData), the person decides. Each failure says how far it got:
    before the install nothing was changed. $script:StepData: UpdateId, Title, Stage (search / download / install / done),
    Installed, RebootRequired, ResultCode.
#>
function Install-DriverUpdate {
    param([Parameter(Mandatory)][string]$UpdateId)
    Assert-ChangesAllowed -What 'installing a driver update'
    Assert-WuUpdateId -UpdateId $UpdateId
    $data = @{ UpdateId = $UpdateId; Title = $null; Stage = 'search'; Installed = $false; RebootRequired = $false; ResultCode = $null }
    $script:StepData = $data
    $session = New-WuSession
    $session.ClientApplicationID = 'PC Scanner'
    $update = Find-OfferedDriverUpdate -Session $session -UpdateId $UpdateId -Data $data
    Install-OfferedDriverUpdate -Session $session -Update $update -Data $data
}

<#
    "Update driver" (1.2, PRO): the SAFE driver update - the step of installDriverUpdate / installAllDriverUpdates
    (Get-DriverUpdateSteps). One update, in four stages, each said in $script:StepData.Stage:
      (a) restorePoint  a restore point PC Scanner made right before (the fix requires one - RequiresRestorePoint -
                        and this step reads it back: none in the last hour = nothing is installed)
      (b) install       exactly that update from Windows Update (Install-OfferedDriverUpdate); its device is found
                        first - exactly one device with the update's own hardware ID, else nothing is installed (it
                        could not be checked afterwards). A failed install that still changed the device's driver is
                        taken back as in (d).
      (c) verify        the device read again until it works (Device Manager code 0) or $DeviceSettleSeconds are over
      (d) rollback      still an error (or a new one) = worse: the driver is taken back at once (Undo-StepDriverInstall:
                        only the package Windows Update just added); the restore point stays the way back
    A restart that Windows asks for: nothing can be checked before it - reported, the restore point is the way back.
    $script:StepData: UpdateId, Title, Stage, Installed, RebootRequired, ResultCode, RestorePoint, CardId, CodeBefore,
    Verified (works / error / gone / restart), CodeAfter, RolledBack, RollbackError.

    LIVE, switched on for the 1.2 release: $script:SafeDriverInstallLive is $true. It stays a switch: $false = the step
    refuses before anything (and the window does not even start it: Test-SafeDriverInstallBlocked in
    DriverUpdates.Fixes.ps1, switched together). The same switch holds the driver for a device with an error
    (Install-DeviceDriver). The tests run with it off and mock Test-SafeDriverInstallLive where the step runs.
    The check on a test machine: tests\vm (a real update, a device that fails after it, the rollback).
#>
$script:SafeDriverInstallLive = $true

function Test-SafeDriverInstallLive { [bool]$script:SafeDriverInstallLive }

# (a) A restore point of PC Scanner's ("PC Scanner - before ...") made in the last -Minutes. Read-only; a list that
# cannot be read counts as none.
function Confirm-StepRestorePoint {
    param([int]$Minutes = 60, [datetime]$Now = (Get-Date))
    $snapshot = Get-RestorePointSnapshot
    if (-not $snapshot.Readable) { return $false }
    foreach ($point in @($snapshot.Points)) {
        if ([string]$point.Description -notlike 'PC Scanner - before *') { continue }
        try { $time = [Management.ManagementDateTimeConverter]::ToDateTime([string]$point.CreationTime) } catch { continue }
        if (($Now - $time).TotalMinutes -le $Minutes -and $time -le $Now.AddMinutes(5)) { return $true }
    }
    $false
}

# The card id of the ONE device with this hardware ID among its own Hardware IDs (no case, as Windows compares them);
# none or several = $null. No ID leaves this function.
function Find-StepDeviceForHardwareId {
    param([string]$HardwareId)
    $id = ([string]$HardwareId).Trim()
    if (-not $id) { return $null }
    $found = @(Get-CimInstance -ClassName Win32_PnPEntity -Property DeviceID, HardwareID -ErrorAction Stop | Where-Object {
            $_.DeviceID -and @($_.HardwareID | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() }) -contains $id })
    if ($found.Count -ne 1) { return $null }
    Get-StepCardKey -DeviceId ([string]$found[0].DeviceID)
}

function Install-SafeDriverUpdate {
    param([Parameter(Mandatory)][string]$UpdateId)
    Assert-ChangesAllowed -What 'installing a driver update'
    Assert-WuUpdateId -UpdateId $UpdateId
    $data = @{ UpdateId = $UpdateId; Title = $null; Stage = 'live'; Installed = $false; RebootRequired = $false; ResultCode = $null; RestorePoint = $false
        CardId = $null; CodeBefore = $null; Verified = $null; CodeAfter = $null; RolledBack = $false; RollbackError = $null }
    $script:StepData = $data
    if (-not (Test-SafeDriverInstallLive)) { throw 'The safe driver installation is not switched on in this version. Nothing was installed.' }

    # (a) the restore point
    $data.Stage = 'restorePoint'
    if (-not (Confirm-StepRestorePoint)) { throw 'No restore point made by PC Scanner in the last hour was found. Nothing was installed.' }
    $data.RestorePoint = $true

    # (b) the update, its device, then the install
    $data.Stage = 'search'
    $session = New-WuSession
    $session.ClientApplicationID = 'PC Scanner'
    $update = Find-OfferedDriverUpdate -Session $session -UpdateId $UpdateId -Data $data
    $card = Find-StepDeviceForHardwareId -HardwareId ([string]$update.DriverHardwareID)
    if (-not $card) { throw "$($data.Title): the device it is for was not found exactly once, so it could not be checked after the install. Nothing was installed." }
    $data.CardId = $card
    $before = Get-StepDeviceState -CardId $card
    if ($before) { $data.CodeBefore = $before.Code }
    $storeBefore = @(Get-StepDriverStore)
    try { $installed = Install-OfferedDriverUpdate -Session $session -Update $update -Data $data }
    catch {
        $message = $_.Exception.Message
        $now = Get-StepDeviceState -CardId $card
        if ($data.Stage -eq 'install' -and $now -and $now.InfName -and (-not $before -or $now.InfName -ne $before.InfName)) {
            $data.Stage = 'rollback'
            $undo = Undo-StepDriverInstall -CardId $card -Before $before -After $now -StoreBefore $storeBefore
            $data.RolledBack = [bool]$undo.RolledBack
            $data.RollbackError = $undo.Error
            $message += $(if ($undo.RolledBack) { ' Its driver had changed anyway: it was taken back.' } else { " Its driver had changed anyway and could not be taken back by itself ($($undo.Error)) - the restore point is the way back." })
        }
        throw $message
    }
    if ($data.RebootRequired) { $data.Verified = 'restart'; return $installed }

    # (c) the device works?
    $data.Stage = 'verify'
    $after = Wait-StepDeviceSettled -CardId $card
    if (-not $after) { $data.Verified = 'gone'; $data.Stage = 'done'; return "$installed. The device is not there any more after the install - the restore point is the way back." }
    $data.CodeAfter = $after.Code
    if ($after.Code -eq 0) { $data.Verified = 'works'; $data.Stage = 'done'; return "$installed. The device works (no error in Device Manager)." }
    $data.Verified = 'error'

    # (d) worse: taken back at once
    $data.Stage = 'rollback'
    $undo = Undo-StepDriverInstall -CardId $card -Before $before -After $after -StoreBefore $storeBefore
    $data.RolledBack = [bool]$undo.RolledBack
    $data.RollbackError = $undo.Error
    $data.Stage = 'done'
    if ($undo.RolledBack) { return "$installed. The device then reported error code $($after.Code): the driver was taken back, the device has the driver it had." }
    "$installed. The device then reported error code $($after.Code); the driver could not be taken back by itself ($($undo.Error)) - the restore point is the way back."
}

# A Windows Update ID is a GUID: anything else is refused before Windows Update is even asked.
function Assert-WuUpdateId {
    param([string]$UpdateId)
    if ($UpdateId -notmatch '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$') { throw "Not a Windows Update ID: '$UpdateId'. Nothing was installed." }
}

# The driver update with this ID, only if Windows Update offers it right now.
function Find-OfferedDriverUpdate {
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)][string]$UpdateId, [Parameter(Mandatory)][hashtable]$Data)
    $found = $Session.CreateUpdateSearcher().Search("IsInstalled=0 and Type='Driver'")
    $update = @(@($found.Updates) | Where-Object { $_ -and [string]$_.Identity.UpdateID -eq $UpdateId })[0]
    if (-not $update) { throw "Windows Update no longer offers this driver update ($UpdateId). Nothing was installed." }
    $Data.Title = [string]$update.Title
    $update
}

# Downloads and installs that ONE update (a collection with only it). Never a licence accepted, never a restart.
function Install-OfferedDriverUpdate {
    param([Parameter(Mandatory)]$Session, [Parameter(Mandatory)]$Update, [Parameter(Mandatory)][hashtable]$Data)
    if (-not $Update.EulaAccepted) { throw "$($Data.Title): it has a licence that must be accepted in Windows Update itself. Nothing was installed." }
    $collection = New-WuUpdateCollection
    [void]$collection.Add($Update)

    if (-not $Update.IsDownloaded) {
        $Data.Stage = 'download'
        $downloader = $Session.CreateUpdateDownloader()
        $downloader.Updates = $collection
        $download = $downloader.Download()
        if ([int]$download.ResultCode -notin 2, 3 -or -not $Update.IsDownloaded) {
            throw "$($Data.Title): the download did not finish (Windows Update result code $([int]$download.ResultCode)). Nothing was installed."
        }
    }

    $Data.Stage = 'install'
    $installer = $Session.CreateUpdateInstaller()
    $installer.Updates = $collection
    $install = $installer.Install()
    $one = $install.GetUpdateResult(0)
    $Data.ResultCode = [int]$one.ResultCode
    $Data.RebootRequired = [bool]($install.RebootRequired -or $one.RebootRequired)
    if ($Data.ResultCode -notin 2, 3) {
        $code = if ($one.HResult) { ' 0x{0:X8}' -f [int]$one.HResult } else { '' }
        throw "$($Data.Title): Windows Update could not install it (result code $($Data.ResultCode)$code). The driver stays as it was."
    }
    $Data.Stage = 'done'
    $Data.Installed = $true
    "Installed: $($Data.Title)$(if ($Data.RebootRequired) { '. Windows needs a restart to finish it (PC Scanner does not restart by itself).' })"
}

# ============================================================================
#  A driver for the device with an error (allowlisted action Install-DeviceDriver, 1.2): ONE exact driver
# ============================================================================
# The devices with a Device Manager error right now: the card id (the same hash of the Device ID as the device card's,
# Get-DeviceCardId), Hardware IDs, class, code, present. The Device ID itself never leaves this function.
function Get-StepErrorDevices {
    $md5 = [Security.Cryptography.MD5]::Create()
    @(Get-CimInstance -ClassName Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' -Property DeviceID, HardwareID, PNPClass, ConfigManagerErrorCode, Present -ErrorAction Stop |
            ForEach-Object {
                $hash = ($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes([string]$_.DeviceID)) | Select-Object -First 5 | ForEach-Object { $_.ToString('x2') }) -join ''
                [pscustomobject]@{
                    CardId      = "drv-$hash"
                    HardwareIds = @($_.HardwareID | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() })
                    Class       = [string]$_.PNPClass
                    Code        = [int]$_.ConfigManagerErrorCode
                    Present     = $(if ($null -ne $_.Present) { [bool]$_.Present } else { $null })
                }
            })
}

# ----------------------------------------------------------------------------
#  After the install: the device checked again, and the driver taken back when it did not help (1.2)
# ----------------------------------------------------------------------------
$script:DeviceSettleSeconds = 30          # how long the device may take to start with its new driver
$script:DeviceSettleStepMs = 2000

# The card id of a Device ID: the same hash as the device card's (Get-DeviceCardId).
function Get-StepCardKey {
    param([Parameter(Mandatory)][string]$DeviceId)
    $md5 = [Security.Cryptography.MD5]::Create()
    'drv-' + (($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($DeviceId)) | Select-Object -First 5 | ForEach-Object { $_.ToString('x2') }) -join '')
}

# One device as it is now, found by its card id (also when it has no error any more): its error code (0 = working),
# present, and the driver package it uses (InfName, e.g. oem42.inf; none = no driver). $null = not found. No ID leaves.
function Get-StepDeviceState {
    param([Parameter(Mandatory)][string]$CardId)
    foreach ($entity in @(Get-CimInstance -ClassName Win32_PnPEntity -Property DeviceID, ConfigManagerErrorCode, Present -ErrorAction Stop)) {
        $id = [string]$entity.DeviceID
        if (-not $id -or (Get-StepCardKey -DeviceId $id) -ne $CardId) { continue }
        $escaped = $id.Replace('\', '\\').Replace("'", "\'")
        $driver = @(Get-CimInstance -ClassName Win32_PnPSignedDriver -Filter "DeviceID = '$escaped'" -Property InfName, DriverVersion -ErrorAction SilentlyContinue)[0]
        return [pscustomobject]@{
            Code    = [int]$entity.ConfigManagerErrorCode
            Present = $(if ($null -ne $entity.Present) { [bool]$entity.Present } else { $null })
            InfName = $(if ($driver -and $driver.InfName) { [string]$driver.InfName } else { '' })
            Version = $(if ($driver) { [string]$driver.DriverVersion } else { '' })
        }
    }
    $null
}

# The third-party driver packages in Windows' driver store now (oem*.inf): what was there before the install.
function Get-StepDriverStore {
    @(Get-ChildItem -LiteralPath (Join-Path ([Environment]::GetFolderPath('Windows')) 'INF') -Filter 'oem*.inf' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name.ToLowerInvariant() })
}

# Windows' own pnputil.exe (System32, never one from the environment): exit code and output.
function Invoke-StepPnputil {
    param([Parameter(Mandatory)][string[]]$Arguments)
    $exe = Join-Path ([Environment]::GetFolderPath('System')) 'pnputil.exe'
    $output = & $exe @Arguments 2>&1
    [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = (@($output) -join ' ').Trim() }
}

# The device after its new driver: read until it works (code 0) or -Seconds are over. $null = the device is gone.
function Wait-StepDeviceSettled {
    param([Parameter(Mandatory)][string]$CardId, [int]$Seconds = $script:DeviceSettleSeconds, [int]$StepMs = $script:DeviceSettleStepMs)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $state = Get-StepDeviceState -CardId $CardId
        if (-not $state -or $state.Code -eq 0) { return $state }
        if ($clock.Elapsed.TotalSeconds -ge $Seconds) { return $state }
        Start-Sleep -Milliseconds $StepMs
    } while ($true)
}

<#
    Takes back a driver that did not help: ONLY the package Windows Update just added for this device - it is the
    device's driver now, it was not in the driver store before the install, and the device had another (or none). Then
    "pnputil /delete-driver <it> /uninstall /force": the package leaves the device and the store, and the device goes back
    to the driver it had (or to none, as before). A package that was there before is never removed (other devices may
    use it): then nothing is taken back, and the restore point is the way back. Returns RolledBack, Error, State.
#>
function Undo-StepDriverInstall {
    param([Parameter(Mandatory)][string]$CardId, $Before, $After, [string[]]$StoreBefore = @())
    $result = [pscustomobject]@{ RolledBack = $false; Error = $null; State = $After }
    $new = if ($After) { ([string]$After.InfName).ToLowerInvariant() } else { '' }
    $old = if ($Before) { ([string]$Before.InfName).ToLowerInvariant() } else { '' }
    if (-not $new -or $new -notmatch '^oem\d+\.inf$') { $result.Error = 'the driver it uses now is not a package from Windows Update that could be taken back'; return $result }
    if ($new -eq $old) { $result.Error = 'the device still uses the driver it had: there is nothing to take back'; return $result }
    if (@($StoreBefore | ForEach-Object { ([string]$_).ToLowerInvariant() }) -contains $new) { $result.Error = "$new was in the driver store before the install (other devices may use it): it is not removed"; return $result }
    $run = Invoke-StepPnputil -Arguments @('/delete-driver', $new, '/uninstall', '/force')
    $state = Get-StepDeviceState -CardId $CardId
    $result.State = $state
    $now = if ($state) { ([string]$state.InfName).ToLowerInvariant() } else { '' }
    if ($run.ExitCode -ne 0 -and $now -eq $new) { $result.Error = "pnputil could not remove $new (exit code $($run.ExitCode))"; return $result }
    if ($now -eq $new) { $result.Error = "the device still uses $new after it was removed"; return $result }
    $result.RolledBack = $true
    $result
}

<#
    Installs ONE driver from Windows Update on the device of this card - only if, right now:
      - the device still has a Device Manager error, and is connected and not disabled (22 / 45);
      - Windows Update still offers this update, and its DriverHardwareID is EXACTLY one of the device's own Hardware IDs
        (a generic driver, matched on a Compatible ID only, is never installed from here);
      - a display adapter (its class or the driver's is Display) fails with code 43 or 28 - never on another error.
    Anything else: nothing is downloaded or installed, and the reason is said. Then exactly as Install-DriverUpdate: one
    update, no licence accepted, no restart. No hardware ID or Device ID is ever written into a message or the data.
    AFTER the install (unless Windows asks for a restart - then only the restart tells): the device is read again until
    it works or $DeviceSettleSeconds are over. Still an error = the driver did not help, and it is taken back at once
    (Undo-StepDriverInstall: only the package Windows Update just added for it); the restore point stays the way back.
    $script:StepData: UpdateId, CardId, Title, Stage (device / search / download / install / done / verify / rollback),
    Installed, RebootRequired, ResultCode, Code (the error code before), Display, Verified (fixed / still / gone /
    restart), CodeAfter, RolledBack, RollbackError.
#>
function Install-DeviceDriver {
    param([Parameter(Mandatory)][string]$UpdateId, [Parameter(Mandatory)][string]$CardId)
    Assert-ChangesAllowed -What 'installing a driver for a device'
    Assert-WuUpdateId -UpdateId $UpdateId
    if ($CardId -notmatch '^drv-[0-9a-f]{10}$') { throw "Not a device card: '$CardId'. Nothing was installed." }
    $data = @{ UpdateId = $UpdateId; CardId = $CardId; Title = $null; Stage = 'device'; Installed = $false; RebootRequired = $false; ResultCode = $null; Code = $null; Display = $false
        Verified = $null; CodeAfter = $null; RolledBack = $false; RollbackError = $null }
    $script:StepData = $data
    # the same switch as "Update driver" (Install-SafeDriverUpdate): switched off = nothing is installed
    if (-not (Test-SafeDriverInstallLive)) { $data.Stage = 'live'; throw 'The safe driver installation is not switched on in this version. Nothing was installed.' }
    $device = @(Get-StepErrorDevices | Where-Object { $_.CardId -eq $CardId })[0]
    if (-not $device) { throw 'The device no longer has a Device Manager error (or is gone). Nothing was installed.' }
    $data.Code = $device.Code
    if ($device.Code -in 22, 45 -or $device.Present -eq $false) { throw "The device is disabled or not connected now (code $($device.Code)). Nothing was installed." }

    $data.Stage = 'search'
    $session = New-WuSession
    $session.ClientApplicationID = 'PC Scanner'
    $update = Find-OfferedDriverUpdate -Session $session -UpdateId $UpdateId -Data $data
    $offeredFor = ([string]$update.DriverHardwareID).Trim()
    # -contains compares without case, as Windows does with device IDs
    if (-not $offeredFor -or @($device.HardwareIds) -notcontains $offeredFor) {
        throw "$($data.Title): it is not made for one of this device's own hardware IDs (a generic driver is never installed from here). Nothing was installed."
    }
    $data.Display = [bool]($device.Class -eq 'Display' -or [string]$update.DriverClass -eq 'Display')
    if ($data.Display -and $device.Code -notin 43, 28) {
        throw "$($data.Title): a graphics driver is only installed when the display adapter fails with code 43 or 28; it now has code $($device.Code). Nothing was installed."
    }
    # what the device had before: its driver, and the packages already in the store (never taken back later)
    $before = Get-StepDeviceState -CardId $CardId
    $storeBefore = @(Get-StepDriverStore)
    $installed = Install-OfferedDriverUpdate -Session $session -Update $update -Data $data
    if ($data.RebootRequired) { $data.Verified = 'restart'; return $installed }

    $data.Stage = 'verify'
    $after = Wait-StepDeviceSettled -CardId $CardId
    if (-not $after) { $data.Verified = 'gone'; return "$installed. The device is not there any more after the install." }
    $data.CodeAfter = $after.Code
    if ($after.Code -eq 0) { $data.Verified = 'fixed'; $data.Stage = 'done'; return "$installed. The device works now (no error in Device Manager)." }
    $data.Verified = 'still'

    $data.Stage = 'rollback'
    $undo = Undo-StepDriverInstall -CardId $CardId -Before $before -After $after -StoreBefore $storeBefore
    $data.RolledBack = [bool]$undo.RolledBack
    $data.RollbackError = $undo.Error
    $data.Stage = 'done'
    if ($undo.RolledBack) { return "$installed. The device still reported error code $($after.Code): the driver was taken back, the device has the driver it had." }
    "$installed. The device still reports error code $($after.Code); the driver could not be taken back by itself ($($undo.Error)) - the restore point is the way back."
}

# ============================================================================
#  Browser cache (allowlisted action Clear-BrowserCache) of the signed-in user
# ============================================================================
# Only while the browser is closed: PC Scanner never closes it (open tabs and forms would be lost).
# Each failure says its own reason: "still running" only when its process was really seen.
function Clear-BrowserCache {
    param([Parameter(Mandatory)][ValidateSet('edge', 'chrome', 'firefox', 'opera', 'operagx', 'brave')][string]$Kind)
    $name = $BrowserInfo[$Kind].Name
    $running = @(Get-BrowserProcesses -Kind $Kind)
    if ($running.Count) { throw (New-FixFailure -Reason browserRunning -Message ("$name is still running ($($running.Count) process(es)), so nothing was deleted. Close all its windows (and its icon next to the clock), then try again.")) }
    $user = Get-SignedInUser
    $roots = @(Get-BrowserCacheRoots -Kind $Kind -User $user)
    if (-not $roots.Count) {
        # "no cache" only when it was possible to look
        if (-not (Get-BrowserBaseFolder -Base $BrowserInfo[$Kind].Home[0] -User $user)) {
            throw (New-FixFailure -Reason profileUnknown -Message "The signed-in user's profile folder could not be read: the $name cache was not looked at.")
        }
        $script:StepData = @{ Deleted = 0; None = $true }
        return "No $name cache for the signed-in user."
    }
    $r = Remove-FolderContents -Roots $roots -OlderThanDays 0
    # files in use: the browser's doing only if it has been started meanwhile - otherwise some other program's
    $why = if ((Get-DeleteLeftReason -Removed $r) -eq 'inUse' -and @(Get-BrowserProcesses -Kind $Kind).Count) { 'browserRunning' } else { '' }
    Complete-Deletion -Removed $r -What "the $name cache" -Reason $why
    'Deleted {0} files ({1:N0} MB) from the {2} cache, {3}, removed {4} empty folders.' -f $r.Deleted, ($r.Bytes / 1MB), $name, (Format-DeleteLeft $r), $r.DirsDeleted
}
