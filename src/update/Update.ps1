<#
    Updates through GitHub Releases: a check at start, a banner when there is a newer version, and an update with one
    click. Never in the background on its own: nothing is downloaded or replaced until the person presses "Update".

      at start     one request to api.github.com (Update.Fetch.ps1, in the background): the latest release's tag
      a newer one  a banner at the top of the window: "A new version X.Y is available -> Update". Nothing is blocked
      Update       the release's ZIP is downloaded (progress in the banner), then Updater.ps1 waits for PC Scanner to
                   close, puts the new files over this folder, and starts it again
      offline      or any failure (no internet, rate limit, a release with no ZIP): nothing is shown, the app goes on,
                   and only the log says why. A failed download says so in the banner, without a dialog

    The repository is $script:UpdateRepo, next to the version in PCScanner.ps1.
#>

$script:Paths.UpdateFetch = Join-Path $PSScriptRoot 'Update.Fetch.ps1'
$script:Paths.Updater = Join-Path $PSScriptRoot 'Updater.ps1'
$script:UpdateState = @{ Checked = $false; Release = $null; Downloading = $false; Progress = $null; Timer = $null; Dismissed = $false }

# ============================================================================
#  Versions
# ============================================================================
# '1.2', 'v1.2.3', 'V1.2.3-beta.1' -> @{ Numbers = 1,2,3,0; Pre = 'beta.1' }. $null for anything else.
function ConvertTo-AppVersion {
    param([string]$Text)
    if (-not $Text) { return $null }
    $match = [regex]::Match($Text.Trim(), '^[vV]?(\d{1,9})(?:\.(\d{1,9})){0,3}(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$')
    if (-not $match.Success) { return $null }
    $core = $Text.Trim().TrimStart('v', 'V') -replace '[-+].*$', ''
    $numbers = @($core.Split('.') | ForEach-Object { [int]$_ })
    while ($numbers.Count -lt 4) { $numbers += 0 }
    @{ Numbers = $numbers; Pre = $match.Groups[3].Value }
}

# -1, 0 or 1, as semantic versions compare: numbers first, then a pre-release (1.2.0-beta) before its release (1.2.0).
# $null when either is not a version.
function Compare-AppVersion {
    param([string]$Left, [string]$Right)
    $a = ConvertTo-AppVersion $Left
    $b = ConvertTo-AppVersion $Right
    if (-not $a -or -not $b) { return $null }
    for ($i = 0; $i -lt 4; $i++) {
        if ($a.Numbers[$i] -lt $b.Numbers[$i]) { return -1 }
        if ($a.Numbers[$i] -gt $b.Numbers[$i]) { return 1 }
    }
    if ($a.Pre -eq $b.Pre) { return 0 }
    if (-not $a.Pre) { return 1 }
    if (-not $b.Pre) { return -1 }
    [Math]::Sign([string]::CompareOrdinal($a.Pre, $b.Pre))
}

function Test-NewerVersion {
    param([string]$Current, [string]$Candidate)
    (Compare-AppVersion -Left $Candidate -Right $Current) -eq 1
}

# ============================================================================
#  What GitHub says
# ============================================================================
# The release, as much of it as an update needs, or $null if it cannot be used: no version in its tag, no ZIP, or a ZIP
# that is not this repository's own release file.
function ConvertFrom-ReleaseInfo {
    param($Release, [Parameter(Mandatory)][string]$Repo)
    if (-not $Release -or -not $Release.PSObject.Properties['tag_name']) { return $null }
    $tag = [string]$Release.tag_name
    if (-not (ConvertTo-AppVersion $tag)) { return $null }
    if ($Release.PSObject.Properties['draft'] -and $Release.draft -eq $true) { return $null }
    if ($Release.PSObject.Properties['prerelease'] -and $Release.prerelease -eq $true) { return $null }
    $prefix = "https://github.com/$Repo/releases/download/"
    $asset = @($Release.assets | Where-Object {
            $_ -and ([string]$_.name) -match '\.zip$' -and ([string]$_.browser_download_url).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
        }) | Select-Object -First 1
    if (-not $asset) { return $null }
    $sha = $null
    if ($asset.PSObject.Properties['digest'] -and ([string]$asset.digest) -match '^sha256:([0-9a-fA-F]{64})$') { $sha = $Matches[1].ToLowerInvariant() }
    [pscustomobject]@{
        Version = $tag.TrimStart('v', 'V')
        Tag     = $tag
        ZipUrl  = [string]$asset.browser_download_url
        ZipName = [string]$asset.name
        Size    = [long]$asset.size
        Sha256  = $sha
    }
}

# ============================================================================
#  At start: the check
# ============================================================================
# Once per run, never in demo mode. Returns whether a check was started.
function Start-UpdateCheck {
    if ($script:UpdateState.Checked -or $script:DemoMode -or -not $script:UpdateRepo) { return $false }
    $script:UpdateState.Checked = $true
    try {
        $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.UpdateFetch) -Command 'Get-LatestRelease' -Parameters @{ Repo = $script:UpdateRepo; AppVersion = $script:AppVersion }
        Start-UiTask -Job $job -OnDone 'Complete-UpdateCheck' -TimeoutMs 30000
        return $true
    }
    catch {
        Write-Log -Level WARN -Message "Update check skipped: $($_.Exception.Message)"
        return $false
    }
}

# Quietly: a check that failed is only a line in the log, and the app goes on.
function Complete-UpdateCheck {
    param($Output, $ErrorText, $Context)
    try {
        if ($ErrorText) { Write-Log "Update check skipped: $ErrorText"; return }
        $release = ConvertFrom-ReleaseInfo -Release $Output -Repo $script:UpdateRepo
        if (-not $release) { Write-Log 'Update check: the latest release has no usable version or ZIP.'; return }
        if (-not (Test-NewerVersion -Current $script:AppVersion -Candidate $release.Version)) {
            Write-Log "Update check: $($script:AppVersion) is up to date (latest $($release.Version))."
            return
        }
        Write-Log "Update check: version $($release.Version) is available."
        $script:UpdateState.Release = $release
        Show-UpdateBanner
    }
    catch { Write-Log -Level WARN -Message "Update check skipped: $($_.Exception.Message)" }
}

# ============================================================================
#  The banner
# ============================================================================
function Show-UpdateBanner {
    $ui = $script:UI
    $release = $script:UpdateState.Release
    if (-not $ui -or -not $ui.UpdateBanner -or -not $release -or $script:UpdateState.Dismissed) { return }
    $ui.UpdateText.Text = Get-Text -Key 'update.available' -Arguments @{ version = $release.Version; current = (Get-AppVersionText) }
    $ui.UpdateNote.Text = ''
    $ui.UpdateNote.Visibility = 'Collapsed'
    $ui.UpdateProgress.Visibility = 'Collapsed'
    $ui.UpdateButton.IsEnabled = $true
    $ui.UpdateCloseButton.Visibility = 'Visible'
    $ui.UpdateBanner.Visibility = 'Visible'
}

function Hide-UpdateBanner {
    $script:UpdateState.Dismissed = $true
    if ($script:UI -and $script:UI.UpdateBanner) { $script:UI.UpdateBanner.Visibility = 'Collapsed' }
}

function Set-UpdateNote {
    param([string]$Text)
    $ui = $script:UI
    $ui.UpdateNote.Text = $Text
    $ui.UpdateNote.Visibility = if ($Text) { 'Visible' } else { 'Collapsed' }
}

# ============================================================================
#  "Update": download, then the helper
# ============================================================================
function Invoke-UpdateNow {
    $release = $script:UpdateState.Release
    if (-not $release -or $script:UpdateState.Downloading) { return }
    $ui = $script:UI
    # the new files go in only when the app has closed: not in the middle of a scan or a fix
    if ($script:IsScanning -or $script:FixInProgress) { Set-UpdateNote (Get-Text -Key 'update.busy'); return }
    $folder = Join-Path ([IO.Path]::GetTempPath()) "PCScanner-update-$([guid]::NewGuid().ToString('N'))"
    [void][IO.Directory]::CreateDirectory($folder)
    $zip = Join-Path $folder 'release.zip'
    $progress = [hashtable]::Synchronized(@{ Done = 0; Total = $release.Size })
    $script:UpdateState.Downloading = $true
    $script:UpdateState.Progress = $progress
    $ui.UpdateButton.IsEnabled = $false
    $ui.UpdateCloseButton.Visibility = 'Collapsed'
    $ui.UpdateProgress.Value = 0
    $ui.UpdateProgress.Visibility = 'Visible'
    Set-UpdateNote (Get-Text -Key 'update.downloading' -Arguments @{ percent = 0 })
    try {
        $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.UpdateFetch) -Command 'Save-ReleaseZip' -Parameters @{
            Url = $release.ZipUrl; Path = $zip; Sha256 = $release.Sha256; ExpectedBytes = $release.Size; Progress = $progress; AppVersion = $script:AppVersion
        }
        Start-UiTask -Job $job -OnDone 'Complete-UpdateDownload' -Context @{ Zip = $zip; Folder = $folder } -TimeoutMs 600000
        $timer = New-Object Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromMilliseconds(250)
        $timer.add_Tick({ Update-UpdateProgress })
        $timer.Start()
        $script:UpdateState.Timer = $timer
    }
    catch { Complete-UpdateDownload -Output $null -ErrorText $_.Exception.Message -Context @{ Zip = $zip; Folder = $folder } }
}

function Get-UpdatePercent {
    param([long]$Done, [long]$Total)
    if ($Total -le 0) { return 0 }
    [int][Math]::Min(100, [Math]::Floor(100 * $Done / $Total))
}

function Update-UpdateProgress {
    $progress = $script:UpdateState.Progress
    if (-not $progress -or -not $script:UI) { return }
    $percent = Get-UpdatePercent -Done ([long]$progress.Done) -Total ([long]$progress.Total)
    $script:UI.UpdateProgress.Value = $percent
    $script:UI.UpdateNote.Text = Get-Text -Key 'update.downloading' -Arguments @{ percent = $percent }
}

function Stop-UpdateProgress {
    if ($script:UpdateState.Timer) { $script:UpdateState.Timer.Stop(); $script:UpdateState.Timer = $null }
}

# A download that failed says so in the banner, with no dialog, and "Update" can be pressed again.
function Complete-UpdateDownload {
    param($Output, $ErrorText, $Context)
    Stop-UpdateProgress
    $script:UpdateState.Downloading = $false
    $ui = $script:UI
    if ($ErrorText -or -not $Output -or -not (Test-Path -LiteralPath $Context.Zip)) {
        Write-Log -Level WARN -Message "Update download failed: $(if ($ErrorText) { $ErrorText } else { 'no file' })"
        Remove-Item -LiteralPath $Context.Folder -Recurse -Force -ErrorAction SilentlyContinue
        $ui.UpdateProgress.Visibility = 'Collapsed'
        $ui.UpdateButton.IsEnabled = $true
        $ui.UpdateCloseButton.Visibility = 'Visible'
        Set-UpdateNote (Get-Text -Key 'update.failed')
        return
    }
    Write-Log "Update downloaded: $($script:UpdateState.Release.ZipName), SHA-256 $Output."
    $ui.UpdateProgress.Value = 100
    Set-UpdateNote (Get-Text -Key 'update.restarting')
    try { Start-Updater -Zip $Context.Zip -Folder $Context.Folder }
    catch {
        Write-Log -Level WARN -Message "The updater could not start: $($_.Exception.Message)"
        $ui.UpdateButton.IsEnabled = $true
        $ui.UpdateCloseButton.Visibility = 'Visible'
        Set-UpdateNote (Get-Text -Key 'update.failed')
    }
}

# The helper runs from its own copy in %TEMP%, as the one in this folder is about to be replaced. It waits for this
# process to end, so PC Scanner closes right after starting it.
function Start-Updater {
    param([Parameter(Mandatory)][string]$Zip, [Parameter(Mandatory)][string]$Folder)
    $helper = Join-Path $Folder 'Updater.ps1'
    Copy-Item -LiteralPath $script:Paths.Updater -Destination $helper -Force
    $config = @{
        AppPid = $PID; Zip = $Zip; Root = $script:AppRoot; ViewOnly = [bool]$script:ViewOnlyMode
        Log = Join-Path $script:AppRoot 'logs\update.log'; WorkFolder = $Folder
    } | ConvertTo-Json -Compress
    $configPath = Join-Path $Folder 'update.json'
    [IO.File]::WriteAllText($configPath, $config, (New-Object Text.UTF8Encoding $false))
    $powershell = Join-Path $PSHOME 'powershell.exe'      # full path, never a planted copy
    $arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -ConfigPath "{1}"' -f $helper, $configPath
    Start-Process -FilePath $powershell -ArgumentList $arguments -WindowStyle Hidden -ErrorAction Stop | Out-Null
    Write-Log 'Updater started: PC Scanner closes now and starts again with the new version.'
    $script:UpdateState.Closing = $true
    $script:UI.Root.Close()
}
