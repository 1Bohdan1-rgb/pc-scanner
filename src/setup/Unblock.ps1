<#
    Windows' "downloaded" mark on PC Scanner's OWN files (1.2). A ZIP from the internet gives every file in it the mark of
    the web (the alternate stream Zone.Identifier), which can keep the scripts from running. "PC Scanner.exe" takes it
    off before any script starts (src\launcher\Launcher.cs, UnblockOwnFiles); here PowerShell checks again and says in
    the log what it found - also for a start through Start.bat, which has no .exe in front of it.
      Whose files   src\ (every file; a link to another folder - junction, symbolic link - is never followed),
                    "PC Scanner.exe" and Start.bat next to it. Nothing else, nothing of Windows.
      How           Unblock-File, only where the mark is there.
      When          once per version (settings.json filesUnblockedVersion): a new version may come as a new ZIP. A file
                    that could not be unblocked (no rights, e.g. a copy in Program Files without Administrator) = a WARN
                    line in the log, nothing breaks, and it is tried again at the next start.
#>
$script:UnblockSettingKey = 'filesUnblockedVersion'
$script:UnblockRootFiles = @('PC Scanner.exe', 'Start.bat')

# The app's own files: src\ recursive without following links, and the two starters next to it. Only reads.
function Get-AppOwnFiles {
    param([string]$AppRoot = $script:AppRoot)
    $files = New-Object Collections.Generic.List[string]
    $pending = New-Object Collections.Generic.Stack[IO.DirectoryInfo]
    $src = New-Object IO.DirectoryInfo ([IO.Path]::Combine($AppRoot, 'src'))
    if ($src.Exists) { $pending.Push($src) }
    while ($pending.Count) {
        $folder = $pending.Pop()
        if ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        try {
            foreach ($file in $folder.GetFiles()) { if (-not ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $files.Add($file.FullName) } }
            foreach ($sub in $folder.GetDirectories()) { $pending.Push($sub) }
        }
        catch { }
    }
    foreach ($name in $script:UnblockRootFiles) {
        $path = [IO.Path]::Combine($AppRoot, $name)
        if ([IO.File]::Exists($path) -and -not ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint)) { $files.Add($path) }
    }
    $files.ToArray()
}

# The mark is there (the stream Zone.Identifier).
function Test-FileDownloadMark {
    param([Parameter(Mandatory)][string]$Path)
    [bool](Get-Item -LiteralPath $Path -Stream 'Zone.Identifier' -ErrorAction SilentlyContinue)
}

<#
    Takes the mark off every own file that has it. @{ Checked; Unblocked = [string[]]; Failed = [string[]] ("path: why") }.
    -Files / -HasMark / -Unblock are stand-ins for tests. Never throws.
#>
function Invoke-AppFilesUnblock {
    param([string[]]$Files = (Get-AppOwnFiles), [scriptblock]$HasMark = { param($Path) Test-FileDownloadMark -Path $Path },
        [scriptblock]$Unblock = { param($Path) Unblock-File -LiteralPath $Path -ErrorAction Stop })
    $unblocked = New-Object Collections.Generic.List[string]
    $failed = New-Object Collections.Generic.List[string]
    foreach ($file in @($Files)) {
        $marked = $false
        try { $marked = [bool](& $HasMark $file) } catch { }
        if (-not $marked) { continue }
        try { & $Unblock $file; $unblocked.Add($file) }
        catch { $failed.Add(('{0}: {1}' -f $file, $_.Exception.Message)) }
    }
    [pscustomobject]@{ Checked = @($Files).Count; Unblocked = $unblocked.ToArray(); Failed = $failed.ToArray() }
}

# At the start (Initialize-App): once per version; the log says what was done. Returns the result, or $null when not run.
function Initialize-AppFilesUnblock {
    param([scriptblock]$Run = { Invoke-AppFilesUnblock })
    $done = if ($script:SettingsExtra) { [string]$script:SettingsExtra[$script:UnblockSettingKey] } else { '' }
    if ($done -eq $script:AppVersion) { return $null }
    $result = $null
    try { $result = & $Run }
    catch { Write-Log -Level WARN -Message "Files: the downloaded mark could not be checked: $($_.Exception.Message)"; return $null }
    if (@($result.Unblocked).Count) {
        Write-Log ("Files: {0} of PC Scanner's own files had Windows' ""downloaded"" mark - taken off." -f @($result.Unblocked).Count)
    }
    foreach ($line in @($result.Failed)) { Write-Log -Level WARN -Message "Files: the downloaded mark could not be taken off $line" }
    if (-not @($result.Failed).Count) {
        if (-not $script:SettingsExtra) { $script:SettingsExtra = [ordered]@{} }
        $script:SettingsExtra[$script:UnblockSettingKey] = $script:AppVersion
        Save-Settings
    }
    $result
}
