<#
    Background side of the fix framework. Runs in a DEDICATED background runspace (a fix or a
    restore point can take a minute and must not block the shared check worker).

    Safety: it only executes the structured steps of an allowlisted fix definition:
      @{ File = 'ipconfig.exe'; Args = @(...) }                    System32 executables in $AllowedExecutables
      @{ Cmdlet = 'Update-MpSignature'; Parameters = @{ ... } }     cmdlets in $AllowedCmdlets
      @{ Action = 'Clear-TempFolders' }                             PC Scanner's own functions in $AllowedActions
    No string is ever evaluated as code; arguments and parameters come from the fix definition only.
    Step options: Progress = live % from the output, Encoding = 'Unicode' (sfc writes UTF-16),
    RequiresPrevious = skipped unless every earlier step succeeded.
#>

$AllowedExecutables = @('ipconfig.exe', 'pnputil.exe', 'powercfg.exe', 'mmc.exe', 'perfmon.exe', 'w32tm.exe', 'gpupdate.exe', 'dism.exe', 'sfc.exe', 'shutdown.exe', 'control.exe',
    'netsh.exe', 'mdsched.exe')
$AllowedCmdlets = @('Update-MpSignature', 'Start-MpScan', 'Set-MpPreference', 'Restart-Service', 'Start-Service', 'Stop-Service', 'Delete-DeliveryOptimizationCache',
    'Set-NetFirewallProfile', 'Disable-WindowsOptionalFeature')
$AllowedActions = @('Clear-TempFolders', 'Clear-UserRecycleBin', 'Clear-SpoolFolder', 'Clear-WuDownloadCache', 'Set-StartupItemState', 'Open-SettingsPage', 'Open-WindowsSecurityPage',
    'Stop-TeamsProcesses', 'Clear-TeamsCache', 'Start-OutlookSafeMode',
    'Set-UacDefault', 'Set-RdpNla', 'Remove-AutoLogon', 'Disable-BuiltinAccount', 'Set-AutoRunOff',
    'Reset-UserProxy', 'Connect-MappedDrives', 'Set-NetworkCategoryPrivate',
    'Restart-OneDrive', 'Reset-OneDrive', 'Reset-SearchIndex', 'Clear-BrowserCache',
    'Set-FastStartupOff', 'Start-StoppedAutoService')
# Never: /ResetBase makes installed updates impossible to uninstall.
$ForbiddenArguments = @('/ResetBase')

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

# After a timeout: the tool AND what it started (DISM leaves DismHost.exe holding the servicing lock).
function Stop-ProcessTree {
    param([int]$Id)
    try {
        foreach ($child in @(Get-CimInstance -ClassName Win32_Process -Filter "ParentProcessId=$Id" -ErrorAction Stop)) { Stop-ProcessTree -Id ([int]$child.ProcessId) }
    }
    catch { }
    try { Stop-Process -Id $Id -Force -ErrorAction Stop } catch { }
}

# -NoWait: a window tool (Device Manager, Reliability Monitor) - started, not waited for.
# -Progress: a synchronized hashtable; the output is read line by line and .Percent is updated live.
function Invoke-AllowedProcess {
    param([Parameter(Mandatory)][string]$File, [string[]]$Arguments = @(), [int]$TimeoutMs = 30000, [switch]$NoWait,
        [hashtable]$Progress, [ValidateSet('Oem', 'Unicode')][string]$Encoding = 'Oem')
    if ($AllowedExecutables -notcontains $File) { throw "Not in the allowlist: $File" }
    foreach ($argument in $Arguments) {
        foreach ($forbidden in $ForbiddenArguments) {
            # also inside a combined argument ("/Cleanup-Image/ResetBase", "-resetbase")
            if ([string]$argument -match [regex]::Escape($forbidden.TrimStart('/'))) { throw "Argument not allowed: $argument" }
        }
    }

    $quoted = @($Arguments | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } })
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path ([Environment]::SystemDirectory) $File
    $psi.Arguments = $quoted -join ' '
    if ($NoWait) {
        $psi.UseShellExecute = $false
        [void][System.Diagnostics.Process]::Start($psi)
        return [pscustomobject]@{ Command = ('{0} {1}' -f ($File -replace '\.exe$', ''), $psi.Arguments).Trim(); ExitCode = 0; TimedOut = $false; Output = 'started'; Error = $null }
    }
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $textEncoding = if ($Encoding -eq 'Unicode') { [Text.Encoding]::Unicode } else { Get-OemEncoding }
    $psi.StandardOutputEncoding = $textEncoding
    $psi.StandardErrorEncoding = $textEncoding

    $process = [System.Diagnostics.Process]::Start($psi)
    $stderr = $process.StandardError.ReadToEndAsync()
    if ($Progress) {
        # Line by line (DISM / SFC redraw their progress with CR, which also ends a line here).
        # Progress-only lines are not kept, so the saved output stays readable.
        $lines = New-Object System.Collections.Generic.List[string]
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $timedOut = $false
        $read = $process.StandardOutput.ReadLineAsync()
        while ($true) {
            if ($read.Wait(500)) {
                $line = $read.Result
                if ($null -eq $line) { break }                       # end of output
                $clean = $line.Replace([string][char]0, '').Trim()
                $percent = Get-ProgressPercent -Line $clean
                if ($null -ne $percent) { $Progress.Percent = $percent }
                $isProgressOnly = $clean -match '^\[?[=\s\-]*\d{1,3}([.,]\d+)?\s*%[=\s\]]*$' -or $clean -match '^\D{0,30}\d{1,3}\s*%\D{0,30}$'
                if ($clean -and -not $isProgressOnly) { $lines.Add($clean) }
                $read = $process.StandardOutput.ReadLineAsync()
            }
            if ($clock.ElapsedMilliseconds -gt $TimeoutMs) { $timedOut = $true; break }
        }
        if (-not $timedOut) { $timedOut = -not $process.WaitForExit([math]::Max(1000, $TimeoutMs - [int]$clock.ElapsedMilliseconds)) }
        if ($timedOut) { Stop-ProcessTree -Id $process.Id }
        $stdoutText = $lines -join "`n"
    }
    else {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $timedOut = -not $process.WaitForExit($TimeoutMs)
        if ($timedOut) { Stop-ProcessTree -Id $process.Id }
        try { [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($stdout), 3000) } catch { }
        $stdoutText = $stdout.Result
    }
    try { [void]$stderr.Wait(3000) } catch { }

    [pscustomobject]@{
        Command  = ('{0} {1}' -f ($File -replace '\.exe$', ''), $psi.Arguments).Trim()
        ExitCode = $(if ($timedOut) { $null } else { $process.ExitCode })
        TimedOut = $timedOut
        Output   = ('{0}{1}' -f $stdoutText, $stderr.Result).Replace([string][char]0, '').Trim()
        Error    = $null
    }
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
    foreach ($root in $Roots) { if ([IO.Directory]::Exists($root)) { $stack.Push((New-Object IO.DirectoryInfo $root)) } }
    while ($stack.Count) {
        $dir = $stack.Pop()
        try { $entries = @($dir.EnumerateFileSystemInfos()) } catch { continue }
        foreach ($entry in $entries) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($entry -is [IO.DirectoryInfo]) { $stack.Push($entry); $dirs.Add($entry) }
            elseif ($entry.LastWriteTime -lt $cutoff -and (Test-CleanupPathAllowed -Path $entry.FullName -Roots $Roots -Personal $personal)) { $files.Add($entry) }
        }
    }
    [pscustomobject]@{ Files = $files; Dirs = $dirs; Bytes = [long]($files | Measure-Object -Property Length -Sum).Sum }
}

# Deletes the candidate files below $Roots (links never followed, personal folders refused), then the
# sub-folders that became empty (deepest first). The roots themselves stay.
function Remove-FolderContents {
    param([Parameter(Mandatory)][string[]]$Roots, [int]$OlderThanDays = 1)
    $personal = Get-PersonalFolders
    $found = Get-TempCleanupCandidates -Roots $Roots -OlderThanDays $OlderThanDays
    $deleted = 0; $bytes = [long]0; $skipped = 0
    foreach ($file in $found.Files) {
        if (-not (Test-NoLinkOnPath -Path $file.FullName -Roots $Roots)) { $skipped++; continue }
        try { $size = $file.Length; $file.Delete(); $deleted++; $bytes += $size } catch { $skipped++ }
    }
    foreach ($dir in @($found.Dirs | Sort-Object { $_.FullName.Length } -Descending)) {
        $dir.Refresh()
        if ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        if ((Test-CleanupPathAllowed -Path $dir.FullName -Roots $Roots -Personal $personal) -and (Test-NoLinkOnPath -Path $dir.FullName -Roots $Roots)) {
            try { $dir.Delete($false) } catch { }
        }
    }
    [pscustomobject]@{ Deleted = $deleted; Bytes = $bytes; Skipped = $skipped }
}

function Clear-TempFolders {
    param([int]$OlderThanDays = 1)
    $roots = Get-CleanupTempRoots
    $r = Remove-FolderContents -Roots $roots -OlderThanDays $OlderThanDays
    'Deleted {0} temp files ({1:N0} MB), skipped {2} in use. Folders: {3}' -f $r.Deleted, ($r.Bytes / 1MB), $r.Skipped, ($roots -join ', ')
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
    'Deleted {0} files ({1:N0} MB) from {2}, skipped {3} in use.' -f $r.Deleted, ($r.Bytes / 1MB), $folder, $r.Skipped
}

# This user's Recycle Bin on the system drive (what Clear-RecycleBin -DriveLetter C empties).
function Get-UserRecycleBinBytes {
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $bin = Join-Path "$env:SystemDrive\`$Recycle.Bin" $sid
    if (-not (Test-Path -LiteralPath $bin)) { return [long]0 }
    [long](Get-ChildItem -LiteralPath $bin -Recurse -Force -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' } | Measure-Object Length -Sum).Sum
}

# Clear-RecycleBin reports an error on an empty bin, so an empty bin is simply "already empty".
function Clear-UserRecycleBin {
    $bytes = Get-UserRecycleBinBytes
    if ($bytes -eq 0) { return 'Recycle Bin on {0} is already empty.' -f $env:SystemDrive }
    Clear-RecycleBin -DriveLetter $env:SystemDrive.TrimEnd(':') -Force -ErrorAction Stop
    'Emptied the Recycle Bin on {0} ({1:N0} MB).' -f $env:SystemDrive, ($bytes / 1MB)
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
    $root = [IO.Path]::GetFullPath($Folder).TrimEnd('\')
    $removed = 0; $bytes = [long]0; $failed = 0
    if (-not [IO.Directory]::Exists($root)) { return [pscustomobject]@{ Folder = $root; Removed = 0; Bytes = 0; Failed = 0 } }
    $rootInfo = New-Object IO.DirectoryInfo $root
    if ($rootInfo.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "The print queue folder is a link, nothing deleted: $root" }
    foreach ($file in @($rootInfo.GetFiles('*.SPL') + $rootInfo.GetFiles('*.SHD'))) {          # job files directly in the folder only
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        if (-not [string]::Equals([IO.Path]::GetDirectoryName($file.FullName).TrimEnd('\'), $root, [StringComparison]::OrdinalIgnoreCase)) { continue }
        try { $size = $file.Length; $file.Delete(); $removed++; $bytes += $size } catch { $failed++ }
    }
    [pscustomobject]@{ Folder = $root; Removed = $removed; Bytes = $bytes; Failed = $failed }
}

function Clear-SpoolFolder {
    $r = Remove-SpoolFiles
    if ($r.Failed) { throw ('Removed {0} print job file(s), {1} could not be deleted (still in use). Folder: {2}' -f $r.Removed, $r.Failed, $r.Folder) }
    'Removed {0} print job file(s) ({1:N0} KB) from {2}' -f $r.Removed, ($r.Bytes / 1KB), $r.Folder
}

# -Arguments: plain values from the fix definition (names, true / false) - the action validates them itself.
function Invoke-AllowedAction {
    param([Parameter(Mandatory)][string]$Name, [hashtable]$Arguments = @{})
    if ($AllowedActions -notcontains $Name) { throw "Not in the allowlist: $Name" }
    $output = & $Name @Arguments
    [pscustomobject]@{ Command = $Name; ExitCode = 0; TimedOut = $false; Output = [string]$output; Error = $null }
}

function Get-SystemDriveFreeBytes {
    try { return (New-Object IO.DriveInfo $env:SystemDrive).AvailableFreeSpace } catch { return $null }
}

# Runs one allowlisted cmdlet in its own runspace, so it can be stopped on timeout.
# "Exit code": 0 = no error, 1 = the cmdlet reported an error (its message is in Error).
function Invoke-AllowedCmdlet {
    param([Parameter(Mandatory)][string]$Name, [hashtable]$Parameters = @{}, [int]$TimeoutMs = 60000)
    if ($AllowedCmdlets -notcontains $Name) { throw "Not in the allowlist: $Name" }
    $ps = [PowerShell]::Create()
    $ps.Runspace = [RunspaceFactory]::CreateRunspace()
    $ps.Runspace.Open()
    [void]$ps.AddCommand($Name)
    foreach ($key in $Parameters.Keys) { [void]$ps.AddParameter($key, $Parameters[$key]) }
    [void]$ps.AddCommand('Out-String')
    $handle = $ps.BeginInvoke()
    $timedOut = -not $handle.AsyncWaitHandle.WaitOne($TimeoutMs)
    $output = ''
    $failure = $null
    if ($timedOut) {
        [void]$ps.BeginStop($null, $null)
    }
    else {
        try { $output = (@($ps.EndInvoke($handle)) -join '').Trim() }
        catch { $failure = $_.Exception.GetBaseException().Message }
    }
    $errors = @($ps.Streams.Error | ForEach-Object { $_.Exception.Message })
    $warnings = @($ps.Streams.Warning | ForEach-Object { 'WARNING: ' + $_.Message })
    if (-not $failure -and $errors.Count) { $failure = $errors -join ' ' }
    if (-not $timedOut) { $ps.Runspace.Dispose(); $ps.Dispose() }
    [pscustomobject]@{
        Command  = $Name
        ExitCode = $(if ($timedOut) { $null } elseif ($failure) { 1 } else { 0 })
        TimedOut = $timedOut
        Output   = ((@($warnings) + @($output)) -join "`n").Trim()
        Error    = $failure
    }
}

function Get-RunningDependentServices {
    param([Parameter(Mandatory)][string]$Name)
    try { @((Get-Service -Name $Name -ErrorAction Stop).DependentServices | Where-Object { $_.Status -eq 'Running' } | ForEach-Object { $_.Name }) }
    catch { @() }
}

# Runs every step, even after a failed one: "ipconfig /release" must always be followed by
# "/renew", otherwise the PC would stay offline. A step with RequiresPrevious is skipped instead
# when an earlier step failed (SFC only after a successful DISM).
# -Progress (synchronized hashtable): Step / Total / Label / Percent for the progress banner.
function Invoke-FixSteps {
    param([Parameter(Mandatory)][object[]]$Steps, [int]$TimeoutMs = 30000, [hashtable]$Progress)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $freeBefore = Get-SystemDriveFreeBytes
    $failed = $false
    $index = 0
    $dependents = @{}          # service -> its dependent services that were running before Stop-Service
    $results = @(foreach ($step in $Steps) {
            $index++
            $name = if ($step.Cmdlet) { $step.Cmdlet } elseif ($step.Action) { $step.Action } else { $step.File }
            if ($Progress) { $Progress.Step = $index; $Progress.Total = $Steps.Count; $Progress.Label = $step.Label; $Progress.Percent = $null }
            if ($step.RequiresPrevious -and $failed) {
                [pscustomobject]@{ Command = $name; ExitCode = $null; TimedOut = $false; Output = ''; Error = $null; Skipped = $true; Item = $step['Item'] }
                continue
            }
            # own time budget per step when the definition gives one (DISM / SFC), else what is left
            $left = if ($step.TimeoutMs) { [int]$step.TimeoutMs } else { [math]::Max(1000, $TimeoutMs - [int]$clock.ElapsedMilliseconds) }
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
            $stepStarted = Get-Date
            $result = try {
                if ($step.Cmdlet) { Invoke-AllowedCmdlet -Name $step.Cmdlet -Parameters $step.Parameters -TimeoutMs $left }
                elseif ($step.Action) { Invoke-AllowedAction -Name $step.Action -Arguments $(if ($step.Arguments) { $step.Arguments } else { @{} }) }
                else {
                    Invoke-AllowedProcess -File $step.File -Arguments @($step.Args) -TimeoutMs $left -NoWait:([bool]$step.NoWait) `
                        -Progress $(if ($step.Progress) { $Progress }) -Encoding $(if ($step.Encoding) { $step.Encoding } else { 'Oem' })
                }
            }
            catch {
                [pscustomobject]@{ Command = $name; ExitCode = $null; TimedOut = $false; Output = ''; Error = $_.Exception.Message }
            }
            # ... and start them again together with the service they depend on
            if ($step.Cmdlet -eq 'Start-Service' -and $dependents.ContainsKey([string]$step.Parameters.Name)) {
                $restarted = @(); $notRestarted = @()
                foreach ($dependent in $dependents[[string]$step.Parameters.Name]) {
                    $again = Invoke-AllowedCmdlet -Name 'Start-Service' -Parameters @{ Name = $dependent } -TimeoutMs 60000
                    if ($again.ExitCode -eq 0) { $restarted += $dependent } else { $notRestarted += "$dependent ($($again.Error))" }
                }
                if ($restarted.Count) { $result.Output = (@($result.Output, "Dependent services started again: $($restarted -join ', ')") | Where-Object { $_ }) -join "`n" }
                if ($notRestarted.Count) { $result.ExitCode = 1; $result.Error = (@($result.Error, "Dependent services NOT started again: $($notRestarted -join ', ')") | Where-Object { $_ }) -join ' ' }
            }
            # SFC: its result lines from CBS.log (language independent) for Get-SfcOutcome
            if ($step.ReadCbs) { $result | Add-Member -NotePropertyName CbsLines -NotePropertyValue @(Get-CbsSrLines -Since $stepStarted) -Force }
            $result | Add-Member -NotePropertyName Skipped -NotePropertyValue $false -Force
            $result | Add-Member -NotePropertyName Item -NotePropertyValue $step['Item'] -Force
            if ($result.Error -or $result.TimedOut -or $result.ExitCode -ne 0) { $failed = $true }
            $result
        })
    [pscustomobject]@{
        Steps      = $results
        Success    = -not @($results | Where-Object { $_.Skipped -or $_.Error -or $_.TimedOut -or $_.ExitCode -ne 0 }).Count
        DurationMs = [int]$clock.ElapsedMilliseconds
        FreeBefore = $freeBefore
        FreeAfter  = Get-SystemDriveFreeBytes
    }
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
    $point = @(Get-ComputerRestorePoint -ErrorAction Stop | Where-Object { [int]$_.SequenceNumber -eq $Sequence })[0]
    if (-not $point) { throw "Restore point $Sequence does not exist." }
    Restore-Computer -RestorePoint $Sequence -Confirm:$false -ErrorAction Stop
    "System Restore to restore point $Sequence started; Windows restarts the PC."
}

function Get-LatestRestorePoint {
    try { Get-ComputerRestorePoint -ErrorAction Stop | Sort-Object -Property SequenceNumber | Select-Object -Last 1 }
    catch { $null }
}

<#
    Creates a restore point. Does NOT turn System Protection on unless -EnableProtection is given
    (the user is asked first): when it is off, it returns Protection = $false and creates nothing.
    Windows allows one restore point per 24 h; a second request only gives a warning (LimitHit).
#>
function New-RestorePoint {
    param([Parameter(Mandatory)][string]$Description, [switch]$EnableProtection)
    $result = [pscustomobject]@{ Protection = $null; Enabled = $false; Created = $false; LimitHit = $false; LatestTime = $null; Error = $null; Warning = $null }
    try {
        if ($EnableProtection) {
            Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop
            $result.Enabled = $true
        }
        $result.Protection = Get-SystemProtectionState
        if ($result.Protection -eq $false) { return $result }

        $before = Get-LatestRestorePoint
        $warnings = $null
        Checkpoint-Computer -Description $Description -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningVariable warnings -WarningAction SilentlyContinue
        $after = Get-LatestRestorePoint
        if ($warnings) { $result.Warning = (@($warnings) | ForEach-Object { $_.Message }) -join ' ' }

        $isNew = $after -and (-not $before -or $after.SequenceNumber -gt $before.SequenceNumber)
        if ($isNew) { $result.Created = $true }
        elseif ($warnings) { $result.LimitHit = $true }
        else { $result.Created = $true }      # list not readable, no warning: Windows accepted it

        $latest = if ($after) { $after } else { $before }
        if ($latest) { $result.LatestTime = [Management.ManagementDateTimeConverter]::ToDateTime($latest.CreationTime) }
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

# Switches a startup item on or off exactly like Task Manager: only its StartupApproved value is written.
# The program's own entry (Run value / shortcut) is never changed or deleted, so it is fully reversible.
function Set-StartupItemState {
    param([Parameter(Mandatory)][string]$Location, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][bool]$Enabled, $User = (Get-SignedInUser))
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
    New-ItemProperty -Path $approved -Name $Name -PropertyType Binary -Value (Get-StartupApprovedBytes -Enabled $Enabled) -Force -ErrorAction Stop | Out-Null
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
    $running = @(Get-TeamsProcesses)
    if (-not $running.Count) { return 'Teams was not running.' }
    foreach ($p in $running) { try { $p.Kill() } catch { } }
    foreach ($p in $running) { try { [void]$p.WaitForExit(10000) } catch { } }
    Start-Sleep -Seconds 2          # its WebView2 helpers end a moment later and release the cache files
    $left = @(Get-TeamsProcesses)
    if ($left.Count) { throw "Teams could not be closed ($($left.Count) process(es) still running); nothing deleted." }
    'Closed Teams ({0} process(es)).' -f $running.Count
}

# Runs only after Stop-TeamsProcesses succeeded (RequiresPrevious). The output names no path (user name).
function Clear-TeamsCache {
    param([Parameter(Mandatory)][ValidateSet('newTeams', 'classicTeams')][string]$Kind)
    $roots = @(Get-TeamsCacheRoots -Kind $Kind -User (Get-SignedInUser))      # asked again right before the delete
    if (-not $roots.Count) { return 'No {0} cache on this PC.' -f $TeamsNames[$Kind] }
    $r = Remove-FolderContents -Roots $roots -OlderThanDays 0
    'Deleted {0} files ({1:N0} MB) from the {2} cache, skipped {3} in use.' -f $r.Deleted, ($r.Bytes / 1MB), $TeamsNames[$Kind], $r.Skipped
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
    if (@(Get-Process -Name 'OUTLOOK' -ErrorAction SilentlyContinue).Count) { throw 'Outlook is already running: close it first, then try again.' }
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
    $user = Get-SignedInUser
    if (Get-ProxyPolicy -User $user) { throw 'The proxy is set by a group policy (or for all users of this PC): change it there. Nothing was changed.' }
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
        if ($elevated) { Start-Unelevated -File $explorer -Arguments "${letter}:\" } else { Start-Process -FilePath $explorer -ArgumentList "${letter}:\" }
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
    $service = Get-Service -Name WSearch -ErrorAction Stop
    if ([string]$service.Status -ne 'Stopped') { throw "Windows Search did not stop ($($service.Status)): the index was not reset." }
    New-ItemProperty -Path $SearchKey -Name SetupCompletedSuccessfully -PropertyType DWord -Value 0 -Force -ErrorAction Stop | Out-Null
    'Windows Search index marked for a rebuild (SetupCompletedSuccessfully=0): Windows deletes it and indexes again when the service starts.'
}

# ============================================================================
#  System hygiene (allowlisted actions Set-FastStartupOff, Start-StoppedAutoService)
# ============================================================================
# Fast Startup off: only this setting. Hibernation stays as it is ("powercfg /h off" would remove it as well).
function Set-FastStartupOff {
    if ($null -ne (Get-RegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' -Name 'HiberbootEnabled')) { throw 'A group policy sets Fast Startup: nothing was changed.' }
    New-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name HiberbootEnabled -PropertyType DWord -Value 0 -Force -ErrorAction Stop | Out-Null
    'Fast Startup turned off (HiberbootEnabled=0): the next "Shut down" really shuts Windows down.'
}

function Invoke-ServiceStartMethod {
    param([Parameter(Mandatory)]$Service)
    (Invoke-CimMethod -InputObject $Service -MethodName StartService -ErrorAction Stop).ReturnValue
}

# Asked again right before the start: it must still be an automatic service, and it must really run afterwards.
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
#  Browser cache (allowlisted action Clear-BrowserCache) of the signed-in user
# ============================================================================
# Only while the browser is closed: PC Scanner never closes it (open tabs and forms would be lost).
function Clear-BrowserCache {
    param([Parameter(Mandatory)][ValidateSet('edge', 'chrome')][string]$Kind)
    $name = $BrowserInfo[$Kind].Name
    $running = @(Get-BrowserProcesses -Kind $Kind)
    if ($running.Count) { throw "$name is still running ($($running.Count) process(es)), so nothing was deleted. Close all its windows (and its icon next to the clock), then try again." }
    $roots = @(Get-BrowserCacheRoots -Kind $Kind -User (Get-SignedInUser))
    if (-not $roots.Count) { return "No $name cache for the signed-in user." }
    $r = Remove-FolderContents -Roots $roots -OlderThanDays 0
    'Deleted {0} files ({1:N0} MB) from the {2} cache, skipped {3} in use.' -f $r.Deleted, ($r.Bytes / 1MB), $name, $r.Skipped
}
