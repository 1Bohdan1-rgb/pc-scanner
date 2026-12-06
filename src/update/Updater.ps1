<#
    Puts a new version of PC Scanner over its folder. Started by Update.ps1 (Start-Updater) from a copy in %TEMP%, as
    this file is one of those being replaced; Update.Verify.ps1 is copied next to it. It runs hidden, with the rights PC
    Scanner had, and writes logs\update.log. The new version was downloaded, checked (SHA-256, signatures) and unpacked
    by PC Scanner before it closed: this helper gets that folder.

      1. waits for PC Scanner to close: the files of a running program cannot be replaced
      2. update.enforceSignature on: checks the signatures once more, right before copying - and with
         update.expectedCertThumbprint, that every one is made with that certificate
      3. copies the new version over this folder, file by file, keeping a copy of each file it replaces (the backup of
         the old version). Never touched: the person's settings, logs and reports. Files only this folder has stay.
         Then removes the files the OLD version brought and the new one no longer has - known from files.manifest, the
         list of its files every release carries (Write-UpdateManifest; tools\Export-Public.ps1 writes it). Only those:
         never a file that is not on the old version's list (src\remote, the person's own files), never settings, logs,
         reports or src\config (thresholds.json), never a file the new version still has. No manifest in this folder
         (an older version) or in the new version: nothing is removed. Removed files go to the backup too
      4. if copying fails, puts the old version back from the backup
      5. starts PC Scanner again, as it was started (view-only or not), and waits for its window
      6. the new version does not start (it ends, or shows no window within $UpdaterStartSec seconds): the old version
         comes back from the backup and is started; it says so in its banner (update-result.json: ResultPath, the
         user's logs; logs\ of this folder for a config without it)
    AN INSTALLED COPY (config Installed = true, 1.2 item 3d; it runs from the protected work folder in %ProgramData%):
      - the signatures are ALWAYS checked, against the certificate thumbprint - none set = nothing is copied;
      - after the copy, before the new version starts: the app folder is checked as an elevated start does
        (Get-AppTreeProblems: a link, or a file someone but administrators may change = the old version comes back);
      - after the new version started: its version in Apps & features (DisplayVersion of the installer's entry).
#>
param([string]$ConfigPath)

. (Join-Path $PSScriptRoot 'Update.Verify.ps1')

$script:UpdaterKeep = @('settings.json', 'startup-changes.json', 'logs\*', 'reports\*')
# The list of a release's files (one path per line, relative to the folder; "#" starts a comment).
$script:UpdateManifestName = 'files.manifest'
# Never removed, even when the old version had it and the new one does not: the person's configuration.
$script:UpdaterNeverRemove = @('src\config\*')
$script:UpdaterWaitSec = 60
$script:UpdaterStartSec = 120          # a slow PC opens the window in well under a minute
$script:UpdateConfirmVariable = 'PCS_UPDATE_CONFIRM'

function Write-UpdaterLog {
    param([string]$Log, [string]$Message)
    if (-not $Log) { return }
    try {
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Log))
        [IO.File]::AppendAllText($Log, ('{0} {1}{2}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture), $Message, [Environment]::NewLine))
    }
    catch { }
}

function Wait-AppExit {
    param([int]$AppPid, [int]$Seconds = $script:UpdaterWaitSec)
    if ($AppPid -le 0) { return $true }
    try { $process = [Diagnostics.Process]::GetProcessById($AppPid) } catch { return $true }      # already gone
    try { return $process.WaitForExit($Seconds * 1000) } finally { $process.Dispose() }
}

function Test-UpdaterKeep {
    param([Parameter(Mandatory)][string]$Relative)
    foreach ($pattern in $script:UpdaterKeep) { if ($Relative -like $pattern) { return $true } }
    $false
}

# The files of a release from the files.manifest in $Folder. $null (= remove nothing) when there is none, it cannot be
# read, or it does not name src\PCScanner.ps1 (then it is not the list of a PC Scanner release).
function Read-UpdateManifest {
    param([Parameter(Mandatory)][string]$Folder)
    $path = Join-Path $Folder $script:UpdateManifestName
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try { $lines = [IO.File]::ReadAllLines($path) } catch { return $null }
    $files = @($lines | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') } | ForEach-Object { $_.Replace('/', '\') })
    if ($files -notcontains 'src\PCScanner.ps1') { return $null }
    $files
}

# Writes files.manifest into a release folder: every file in it, except the person's settings, logs and reports and
# the manifest itself. tools\Export-Public.ps1 calls it for every release.
function Write-UpdateManifest {
    param([Parameter(Mandatory)][string]$Folder)
    $rootFull = [IO.Path]::GetFullPath($Folder).TrimEnd('\')
    $files = @(Get-ChildItem -LiteralPath $rootFull -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($rootFull.Length + 1) } |
            Where-Object { $_ -ine $script:UpdateManifestName -and -not (Test-UpdaterKeep -Relative $_) })
    [Array]::Sort($files, [StringComparer]::OrdinalIgnoreCase)
    $lines = @('# PC Scanner: the files of this release. The updater of a later version removes the files listed here that the',
        '# later version no longer has (src\update\Updater.ps1). One path per line, relative to the PC Scanner folder.') + $files
    [IO.File]::WriteAllLines((Join-Path $rootFull $script:UpdateManifestName), [string[]]$lines, (New-Object Text.UTF8Encoding $false))
    $files.Count
}

# What to remove: on the old version's list ($Old), not on the new one's ($New), and safe to remove. Relative paths.
function Get-UpdateRemovals {
    param([string[]]$Old, [string[]]$New, [Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Root)
    if (-not $Old -or -not $New) { return @() }
    $still = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($relative in $New) { [void]$still.Add($relative) }
    $rootFull = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    @(foreach ($relative in $Old) {
            if ($still.Contains($relative)) { continue }
            if ($relative -match '(^|\\)\.\.(\\|$)|:|^\\') { continue }              # only a plain path inside the folder
            if ($relative -ieq $script:UpdateManifestName -or (Test-UpdaterKeep -Relative $relative)) { continue }
            if (@($script:UpdaterNeverRemove | Where-Object { $relative -like $_ }).Count) { continue }
            if (Test-Path -LiteralPath (Join-Path $Source $relative)) { continue }      # the new version has it after all
            $full = [IO.Path]::GetFullPath((Join-Path $rootFull $relative))
            if (-not $full.StartsWith($rootFull + '\', [StringComparison]::OrdinalIgnoreCase)) { continue }
            if (Test-Path -LiteralPath $full -PathType Leaf) { $relative }
        })
}

# Removes the folders a removal left empty, up to (not including) $Root.
function Remove-EmptyUpdateFolders {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Path)
    try {
        $dir = Split-Path -Parent $Path
        while ($dir.Length -gt $Root.Length -and -not @(Get-ChildItem -LiteralPath $dir -Force).Count) {
            Remove-Item -LiteralPath $dir -Force -ErrorAction Stop
            $dir = Split-Path -Parent $dir
        }
    }
    catch { }
}

# Puts the old version back: every replaced and removed file from $Backup, every added file removed. Goes on past a
# file that cannot be put back (logged), so as much as possible of the old version returns.
function Restore-UpdateBackup {
    param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Backup, [string[]]$Replaced = @(), [string[]]$Added = @(), [string[]]$Removed = @(), [string]$Log)
    $targetRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    $failed = 0
    foreach ($relative in @($Replaced) + @($Removed) | Where-Object { $_ }) {
        try {
            $target = Join-Path $targetRoot $relative
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
            Copy-Item -LiteralPath (Join-Path $Backup $relative) -Destination $target -Force -ErrorAction Stop
        }
        catch { $failed++; Write-UpdaterLog $Log "Could not put back ${relative}: $($_.Exception.Message)" }
    }
    foreach ($relative in $Added) { Remove-Item -LiteralPath (Join-Path $targetRoot $relative) -Force -ErrorAction SilentlyContinue }
    $failed -eq 0
}

# Copies the new files over $Root, then removes the old version's files the new one no longer has (Get-UpdateRemovals).
# Returns what it did: Count (copied), Replaced, Added and Removed (paths relative to $Root), the old copies of Replaced
# and Removed being in $Backup. On any failure the old version is put back and the error goes on to the caller.
function Install-UpdateFiles {
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Backup, [string]$Log)
    $sourceRoot = [IO.Path]::GetFullPath($Source).TrimEnd('\')
    $targetRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    $replaced = New-Object Collections.Generic.List[string]
    $added = New-Object Collections.Generic.List[string]
    $removed = New-Object Collections.Generic.List[string]
    # read before copying: the new version's manifest replaces this one
    $oldManifest = Read-UpdateManifest -Folder $targetRoot
    $newManifest = Read-UpdateManifest -Folder $sourceRoot
    try {
        foreach ($file in Get-ChildItem -LiteralPath $sourceRoot -Recurse -File -Force) {
            $relative = $file.FullName.Substring($sourceRoot.Length + 1)
            if (Test-UpdaterKeep -Relative $relative) { continue }
            $target = Join-Path $targetRoot $relative
            if (Test-Path -LiteralPath $target -PathType Leaf) {
                $saved = Join-Path $Backup $relative
                [void][IO.Directory]::CreateDirectory((Split-Path -Parent $saved))
                Copy-Item -LiteralPath $target -Destination $saved -Force -ErrorAction Stop
                $replaced.Add($relative)
            }
            else { $added.Add($relative) }
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
            Copy-Item -LiteralPath $file.FullName -Destination $target -Force -ErrorAction Stop
        }
        if ($null -eq $oldManifest) { Write-UpdaterLog $Log "No $($script:UpdateManifestName) of the old version: no old files removed." }
        elseif ($null -eq $newManifest) { Write-UpdaterLog $Log "No $($script:UpdateManifestName) in the new version: no old files removed." }
        foreach ($relative in @(Get-UpdateRemovals -Old $oldManifest -New $newManifest -Source $sourceRoot -Root $targetRoot)) {
            $target = Join-Path $targetRoot $relative
            $saved = Join-Path $Backup $relative
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $saved))
            Copy-Item -LiteralPath $target -Destination $saved -Force -ErrorAction Stop
            Remove-Item -LiteralPath $target -Force -ErrorAction Stop
            $removed.Add($relative)
            Remove-EmptyUpdateFolders -Root $targetRoot -Path $target
        }
        [pscustomobject]@{ Count = $replaced.Count + $added.Count; Replaced = $replaced.ToArray(); Added = $added.ToArray(); Removed = $removed.ToArray() }
    }
    catch {
        Write-UpdaterLog $Log "Failed while copying: $($_.Exception.Message). Putting the old files back."
        [void](Restore-UpdateBackup -Root $Root -Backup $Backup -Replaced $replaced.ToArray() -Added $added.ToArray() -Removed $removed.ToArray() -Log $Log)
        throw
    }
}

# Starts PC Scanner from $Root. -ConfirmPath: the new version writes that file once its window is on screen
# (Confirm-UpdateStarted in Update.ps1 reads the path from the environment). Returns the process.
function Start-AppAgain {
    param([Parameter(Mandatory)][string]$Root, [bool]$ViewOnly, [string]$ConfirmPath)
    $script = Join-Path $Root 'src\PCScanner.ps1'
    $arguments = '-NoProfile -ExecutionPolicy Bypass -STA -File "{0}" -HideConsole' -f $script
    if ($ViewOnly) { $arguments += ' -ViewOnly' }
    [Environment]::SetEnvironmentVariable($script:UpdateConfirmVariable, $ConfirmPath, 'Process')
    try { Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $arguments -WindowStyle Hidden -PassThru }
    finally { [Environment]::SetEnvironmentVariable($script:UpdateConfirmVariable, $null, 'Process') }
}

# $true once $ConfirmPath exists (the new version shows its window). $false when the process ends first, or after
# $Seconds without it.
function Wait-UpdateStarted {
    param($Process, [Parameter(Mandatory)][string]$ConfirmPath, [int]$Seconds = $script:UpdaterStartSec)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt $Seconds) {
        if (Test-Path -LiteralPath $ConfirmPath) { return $true }
        if ($Process -and $Process.HasExited) { return (Test-Path -LiteralPath $ConfirmPath) }
        Start-Sleep -Milliseconds 250
    }
    Test-Path -LiteralPath $ConfirmPath
}

# What the old version shows in its banner when it is back: the version that did not start. -Path: where the app
# reads it (the user's logs); without it logs\ of the app folder (a config of an older version).
function Write-UpdateResult {
    param([Parameter(Mandatory)][string]$Root, [string]$Version, [string]$Path)
    $path = if ($Path) { $Path } else { Join-Path $Root 'logs\update-result.json' }
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
    $json = @{ RolledBack = $true; Version = $Version; Time = (Get-Date).ToString('s', [Globalization.CultureInfo]::InvariantCulture) } | ConvertTo-Json -Compress
    [IO.File]::WriteAllText($path, $json, (New-Object Text.UTF8Encoding $false))
}

# An installed copy's folder after the copy: what stops an elevated start from running it (empty = nothing). The checks
# of src\setup\ElevatedTask.ps1, from the copies PC Scanner put next to this helper.
function Get-UpdatedTreeProblems {
    param([Parameter(Mandatory)][string]$Root)
    foreach ($name in 'DataPaths.ps1', 'ElevatedTask.ps1') {
        $file = Join-Path $PSScriptRoot $name
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return @("$name is missing next to the updater") }
        . $file
    }
    @(Get-AppTreeProblems -Root $Root)
}

# Apps & features shows the version that is there now (only an installer's entry that exists).
function Set-UninstallVersion {
    param([string]$Key, [string]$Version)
    if (-not $Key -or -not $Version -or -not (Test-Path -LiteralPath $Key)) { return $false }
    try { Set-ItemProperty -LiteralPath $Key -Name 'DisplayVersion' -Value $Version -ErrorAction Stop; $true } catch { $false }
}

function Invoke-Updater {
    param([Parameter(Mandatory)][string]$ConfigPath)
    $config = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $log = [string]$config.Log
    $work = [string]$config.WorkFolder
    $root = [string]$config.Root
    $viewOnly = [bool]$config.ViewOnly
    $installedCopy = [bool]($config.PSObject.Properties['Installed'] -and $config.Installed)
    $resultPath = if ($config.PSObject.Properties['ResultPath']) { [string]$config.ResultPath } else { '' }
    $backup = Join-Path $work 'backup'
    Write-UpdaterLog $log "Updating $root from $($config.FromVersion) to $($config.ToVersion) ($($config.Source))."
    $installed = $false
    $copied = $null
    try {
        if (-not (Wait-AppExit -AppPid ([int]$config.AppPid))) { throw 'PC Scanner did not close.' }
        $source = Find-UpdateSource -Folder ([string]$config.Source)      # what PC Scanner unpacked, and still PC Scanner
        $thumbprint = if ($config.PSObject.Properties['ExpectedThumbprint']) { [string]$config.ExpectedThumbprint } else { '' }
        if ($installedCopy) {
            if (-not $thumbprint) { throw 'an installed copy is updated only with the certificate thumbprint set - nothing was copied.' }
            [void](Test-UpdateSignatures -Folder $source -Enforce -Thumbprint $thumbprint)
        }
        elseif ([bool]$config.EnforceSignature) {
            if (-not $thumbprint) { Write-UpdaterLog $log 'Signatures: no certificate thumbprint set (update.expectedCertThumbprint) - any valid signature is accepted.' }
            [void](Test-UpdateSignatures -Folder $source -Enforce -Thumbprint $thumbprint)
        }
        $copied = Install-UpdateFiles -Source $source -Root $root -Backup $backup -Log $log
        Write-UpdaterLog $log "Copied: $($copied.Count) files ($(@($copied.Replaced).Count) replaced, the old ones kept in the backup); $(@($copied.Removed).Count) old file(s) the new version no longer has removed (also in the backup). Starting the new version."
        if ($installedCopy) {
            $problems = @(Get-UpdatedTreeProblems -Root $root)
            if ($problems.Count) {
                Write-UpdaterLog $log "The app folder is not safe after the copy ($($problems -join '; ')): putting the old version back."
                if (Restore-UpdateBackup -Root $root -Backup $backup -Replaced @($copied.Replaced) -Added @($copied.Added) -Removed @($copied.Removed) -Log $log) {
                    Write-UpdaterLog $log "The old version $($config.FromVersion) is back."
                }
                Write-UpdateResult -Root $root -Version ([string]$config.ToVersion) -Path $resultPath
                $copied = $null
            }
        }
    }
    catch { Write-UpdaterLog $log "Not updated, the old version stays: $($_.Exception.Message)" }

    try {
        if ($copied) {
            $flag = Join-Path $work 'started.flag'
            $process = Start-AppAgain -Root $root -ViewOnly $viewOnly -ConfirmPath $flag
            if (Wait-UpdateStarted -Process $process -ConfirmPath $flag) {
                Write-UpdaterLog $log "Done: version $($config.ToVersion) started."
                $installed = $true
                if ($installedCopy -and $config.PSObject.Properties['UninstallKey']) {
                    if (Set-UninstallVersion -Key ([string]$config.UninstallKey) -Version ([string]$config.ToVersion)) { Write-UpdaterLog $log "Apps & features: version $($config.ToVersion)." }
                }
            }
            else {
                Write-UpdaterLog $log "Version $($config.ToVersion) did not start: putting the old version back."
                if ($process -and -not $process.HasExited) { try { $process.Kill(); [void]$process.WaitForExit(10000) } catch { } }
                if (Restore-UpdateBackup -Root $root -Backup $backup -Replaced @($copied.Replaced) -Added @($copied.Added) -Removed @($copied.Removed) -Log $log) {
                    Write-UpdaterLog $log "The old version $($config.FromVersion) is back."
                }
                Write-UpdateResult -Root $root -Version ([string]$config.ToVersion) -Path $resultPath
                [void](Start-AppAgain -Root $root -ViewOnly $viewOnly)
            }
        }
        else { [void](Start-AppAgain -Root $root -ViewOnly $viewOnly) }
    }
    catch { Write-UpdaterLog $log "PC Scanner could not be started again: $($_.Exception.Message)" }
    finally {
        if ($work -and (Split-Path -Leaf $work) -like 'PCScanner-update-*') {
            # this script runs from that folder: what remains goes the next time %TEMP% is cleaned (an installed copy's:
            # before its next update, Remove-OldUpdateFolders)
            Get-ChildItem -LiteralPath $work -Force -ErrorAction SilentlyContinue | Where-Object Name -notin 'Updater.ps1', 'Update.Verify.ps1', 'DataPaths.ps1', 'ElevatedTask.ps1' |
                Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    $installed
}

if ($MyInvocation.InvocationName -ne '.' -and $ConfigPath) { [void](Invoke-Updater -ConfigPath $ConfigPath) }
