<#
    Puts a new version of PC Scanner over its folder. Started by Update.ps1 (Start-Updater) from a copy in %TEMP%, as
    this file is one of those being replaced. It runs hidden, with the rights PC Scanner had, and writes logs\update.log.

      1. waits for PC Scanner to close: the files of a running program cannot be replaced
      2. unpacks the release's ZIP into its own folder in %TEMP%. An entry whose path leaves that folder stops it all
      3. finds the program in it (src\PCScanner.ps1), at the top or in the one folder the ZIP holds
      4. copies it over this folder, file by file, keeping a copy of each file it replaces. Never touched: the person's
         settings, logs and reports. Files that only this folder has are left as they are
      5. if anything fails, puts every replaced file back: the old version stays whole
      6. starts PC Scanner again, as it was started (view-only or not), and removes what it unpacked
#>
param([string]$ConfigPath)

$script:UpdaterKeep = @('settings.json', 'startup-changes.json', 'logs\*', 'reports\*')
$script:UpdaterWaitSec = 60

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

# Unpacks entry by entry, refusing any path that would land outside $Destination (a "zip slip").
function Expand-UpdateZip {
    param([Parameter(Mandatory)][string]$Zip, [Parameter(Mandatory)][string]$Destination)
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $root = [IO.Path]::GetFullPath($Destination).TrimEnd('\') + '\'
    [void][IO.Directory]::CreateDirectory($root)
    $archive = [IO.Compression.ZipFile]::OpenRead($Zip)
    try {
        foreach ($entry in $archive.Entries) {
            $target = [IO.Path]::GetFullPath((Join-Path $root $entry.FullName))
            if (-not $target.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { throw "The ZIP has a path outside its folder: $($entry.FullName)" }
            if ($entry.FullName.EndsWith('/') -or $entry.FullName.EndsWith('\')) { [void][IO.Directory]::CreateDirectory($target); continue }
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
        }
    }
    finally { $archive.Dispose() }
}

# The folder that holds the program: the top of the ZIP, or the one folder in it.
function Find-UpdateSource {
    param([Parameter(Mandatory)][string]$Folder)
    if (Test-Path -LiteralPath (Join-Path $Folder 'src\PCScanner.ps1') -PathType Leaf) { return $Folder }
    $inside = @(Get-ChildItem -LiteralPath $Folder -Directory -Force)
    if ($inside.Count -eq 1 -and (Test-Path -LiteralPath (Join-Path $inside[0].FullName 'src\PCScanner.ps1') -PathType Leaf)) { return $inside[0].FullName }
    throw 'The ZIP does not hold PC Scanner (no src\PCScanner.ps1).'
}

function Test-UpdaterKeep {
    param([Parameter(Mandatory)][string]$Relative)
    foreach ($pattern in $script:UpdaterKeep) { if ($Relative -like $pattern) { return $true } }
    $false
}

# Copies the new files over $Root. Returns how many. On any failure every replaced file is put back, new ones are
# removed, and the error goes on to the caller.
function Install-UpdateFiles {
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Backup, [string]$Log)
    $sourceRoot = [IO.Path]::GetFullPath($Source).TrimEnd('\')
    $targetRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    $replaced = New-Object Collections.Generic.List[string]
    $added = New-Object Collections.Generic.List[string]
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
        $replaced.Count + $added.Count
    }
    catch {
        Write-UpdaterLog $Log "Failed while copying: $($_.Exception.Message). Putting the old files back."
        foreach ($relative in $replaced) {
            try { Copy-Item -LiteralPath (Join-Path $Backup $relative) -Destination (Join-Path $targetRoot $relative) -Force -ErrorAction Stop }
            catch { Write-UpdaterLog $Log "Could not put back ${relative}: $($_.Exception.Message)" }
        }
        foreach ($relative in $added) { Remove-Item -LiteralPath (Join-Path $targetRoot $relative) -Force -ErrorAction SilentlyContinue }
        throw
    }
}

function Start-AppAgain {
    param([Parameter(Mandatory)][string]$Root, [bool]$ViewOnly)
    $script = Join-Path $Root 'src\PCScanner.ps1'
    $arguments = '-NoProfile -ExecutionPolicy Bypass -STA -File "{0}" -HideConsole' -f $script
    if ($ViewOnly) { $arguments += ' -ViewOnly' }
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $arguments -WindowStyle Hidden
}

function Invoke-Updater {
    param([Parameter(Mandatory)][string]$ConfigPath)
    $config = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $log = [string]$config.Log
    $work = [string]$config.WorkFolder
    Write-UpdaterLog $log "Updating $($config.Root) from $($config.Zip)."
    $installed = $false
    try {
        if (-not (Wait-AppExit -AppPid ([int]$config.AppPid))) { throw 'PC Scanner did not close.' }
        $unpacked = Join-Path $work 'unpacked'
        Expand-UpdateZip -Zip ([string]$config.Zip) -Destination $unpacked
        $source = Find-UpdateSource -Folder $unpacked
        $count = Install-UpdateFiles -Source $source -Root ([string]$config.Root) -Backup (Join-Path $work 'backup') -Log $log
        Write-UpdaterLog $log "Done: $count files."
        $installed = $true
    }
    catch { Write-UpdaterLog $log "Not updated, the old version stays: $($_.Exception.Message)" }
    finally {
        try { Start-AppAgain -Root ([string]$config.Root) -ViewOnly ([bool]$config.ViewOnly) }
        catch { Write-UpdaterLog $log "PC Scanner could not be started again: $($_.Exception.Message)" }
        if ($work -and (Split-Path -Leaf $work) -like 'PCScanner-update-*') {
            # this script runs from that folder: what remains goes the next time %TEMP% is cleaned
            Get-ChildItem -LiteralPath $work -Force -ErrorAction SilentlyContinue | Where-Object Name -ne 'Updater.ps1' |
                Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    $installed
}

if ($MyInvocation.InvocationName -ne '.' -and $ConfigPath) { [void](Invoke-Updater -ConfigPath $ConfigPath) }
