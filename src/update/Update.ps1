<#
    Updates through GitHub Releases: a check at start, a banner when there is a newer version, and an update with one
    click. Never in the background on its own: nothing is downloaded or replaced until the person presses "Update".

      at start     one request to api.github.com (Update.Fetch.ps1, in the background): the latest release's tag and
                   notes. Only when thresholds.json update.checkOnLaunch is true; "Check for updates" (About) asks too
      a newer one  a banner at the top of the window: "A new version X.Y is available -> Update", with the release's
                   notes. Nothing is blocked, and nothing is downloaded or installed on its own
      Update       only on that press (Invoke-UpdateNow -Consent): the release's ZIP is downloaded (progress in the
                   banner) and CHECKED before anything changes (Update.Verify.ps1): its SHA-256 against the one the
                   release gives (none, or another = stopped), then the Authenticode signatures (update.enforceSignature
                   = true: one not valid = stopped; with update.expectedCertThumbprint, one signed by another
                   certificate = stopped too). A stopped update says why in the banner; nothing was changed
      install      Updater.ps1 waits for PC Scanner to close, puts the new files over this folder keeping each old one
                   (the backup), and starts it again. The new version confirms its window is up (Confirm-UpdateStarted);
                   if it does not start, the old version is put back and says so (Show-UpdateRollbackNote)
      offline      or any failure (no internet, rate limit, a release with no ZIP): nothing is shown, the app goes on,
                   and only the log says why. A failed download says so in the banner, without a dialog

    The repository is thresholds.json update.updateRepo (Get-UpdateSetting; the built-in default is next to the
    version in PCScanner.ps1). Nothing about this PC or its user is sent: no telemetry.

    AN INSTALLED COPY (Program Files, 1.2 item 3d) updates itself only when everything below holds - else "Update" opens
    the release's page (its new installer) or asks for Administrator rights (Get-UpdateMode):
      - PC Scanner runs with Administrator rights (no download without them: it would land where a user can change it);
      - update.enforceSignature is on AND update.expectedCertThumbprint is set: never into Program Files without a
        signature checked against PC Scanner's own certificate (until 1.2 item 3e sets it: the page only);
      - its data folder %ProgramData%\PCScanner is trusted (3a).
    Then everything happens in %ProgramData%\PCScanner\update\PCScanner-update-<guid>, a folder only Administrators can
    change (never %TEMP%: a user's process could swap a file between the check and the copy): the download, the unpacked
    release, the helper's own copy and the backup. The helper checks the signatures again (always, whatever the
    settings), checks the app folder after the copy like an elevated start does (Get-AppTreeProblems: else the old
    version comes back), writes update-result.json into the user's logs, and sets the version in Apps & features.
#>

$script:Paths.UpdateFetch = Join-Path $PSScriptRoot 'Update.Fetch.ps1'
$script:Paths.Updater = Join-Path $PSScriptRoot 'Updater.ps1'
$script:Paths.UpdateVerify = Join-Path $PSScriptRoot 'Update.Verify.ps1'
$script:UpdateState = @{ Checked = $false; Checking = $false; ManualPending = $false; Release = $null; Downloading = $false; Progress = $null; Timer = $null; Dismissed = $false; Consented = $false; RolledBack = $null }
$script:UpdateNotesMaxChars = 600       # a few lines in the banner; the full notes are on the release page
$script:UpdateWorkMaxAgeHours = 24      # an installed copy's work folders older than this are removed before the next update
# Apps & features: the installer's entry (installer\PCScanner.iss AppId), its version set after a self-update
$script:UninstallEntryKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{6B2E1C47-3D58-4F1A-9C6E-2A7D8B4F0E13}_is1'

<#
    How "Update" goes (pure):
      portable    the copy updates itself, as always (%TEMP%)
      installed   the installed copy updates itself (protected folder, signature + thumbprint required)
      needsAdmin  installed, without Administrator rights: nothing is downloaded, the person is asked to start with them
      page        installed, but the signature is not set up (enforceSignature off or no thumbprint) or the data folder
                  is not trusted: the release's page is opened (its new installer)
#>
function Get-UpdateMode {
    param([string]$Kind = $script:InstallKind, [bool]$IsAdmin, [bool]$Enforce, [string]$Thumbprint, [bool]$MachineTrusted)
    if ($Kind -ne 'installed') { return @{ Mode = 'portable'; Why = $null } }
    if (-not $IsAdmin) { return @{ Mode = 'needsAdmin'; Why = 'an installed copy is updated only with Administrator rights' } }
    if (-not $Enforce -or (ConvertTo-CertThumbprint $Thumbprint) -notmatch '^[0-9A-F]{40}$') {
        return @{ Mode = 'page'; Why = 'the signature check is not set up (update.enforceSignature and update.expectedCertThumbprint)' }
    }
    if (-not $MachineTrusted) { return @{ Mode = 'page'; Why = 'its data folder (%ProgramData%\PCScanner) is not safe' } }
    @{ Mode = 'installed'; Why = $null }
}

# The installed copy's update folder: %ProgramData%\PCScanner\update, made with the machine folder's security (only
# Administrators / SYSTEM change it) and used only when trusted.
function Get-UpdateWorkRoot {
    $root = [IO.Path]::Combine([Environment]::GetFolderPath('CommonApplicationData'), $script:DataFolderName, 'update')
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { New-DataFolder -Path $root }
    if (-not (Test-DataFolderTrusted -View (Get-DataAclView -Path $root))) { throw "$root is not safe (it can be changed by an account without Administrator rights)." }
    $root
}

# Work folders of earlier updates (only PCScanner-update-<32 hex>) older than -MaxAgeHours.
function Remove-OldUpdateFolders {
    param([Parameter(Mandatory)][string]$Root, [datetime]$Now = (Get-Date), [int]$MaxAgeHours = $script:UpdateWorkMaxAgeHours)
    $removed = @()
    foreach ($folder in @(Get-ChildItem -LiteralPath $Root -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($folder.Name -notmatch '^PCScanner-update-[0-9a-f]{32}$' -or ($Now - $folder.LastWriteTime).TotalHours -le $MaxAgeHours) { continue }
        if (($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
        try { Remove-Item -LiteralPath $folder.FullName -Recurse -Force -ErrorAction Stop; $removed += $folder.Name } catch { }
    }
    $removed
}

# Where one update is downloaded, unpacked and backed up: %TEMP% for a portable copy, the protected folder for an installed one.
function New-UpdateWorkFolder {
    param([switch]$Installed)
    $name = "PCScanner-update-$([guid]::NewGuid().ToString('N'))"
    $base = if ($Installed) { $root = Get-UpdateWorkRoot; [void](Remove-OldUpdateFolders -Root $root); $root } else { [IO.Path]::GetTempPath() }
    $folder = Join-Path $base $name
    [void][IO.Directory]::CreateDirectory($folder)
    $folder
}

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
    # the release's checksum file for the ZIP, "<zip name>.sha256", from this repository's releases only
    $shaAsset = @($Release.assets | Where-Object {
            $_ -and ([string]$_.name) -eq "$($asset.name).sha256" -and ([string]$_.browser_download_url).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
        }) | Select-Object -First 1
    $body = if ($Release.PSObject.Properties['body']) { [string]$Release.body } else { '' }
    [pscustomobject]@{
        Version = $tag.TrimStart('v', 'V')
        Tag     = $tag
        # the release's own page of this repository: where an installed copy gets its new installer (1.2 item 3b)
        PageUrl = "https://github.com/$Repo/releases/tag/$([uri]::EscapeDataString($tag))"
        ZipUrl  = [string]$asset.browser_download_url
        ZipName = [string]$asset.name
        Size    = [long]$asset.size
        Sha256  = $sha
        ShaUrl  = $(if ($shaAsset) { [string]$shaAsset.browser_download_url } else { $null })
        Notes   = ConvertTo-ReleaseNotesText -Body $body
    }
}

# The release's notes as plain text for the banner: no control characters, no Markdown marks, at most
# $script:UpdateNotesMaxChars characters. Shown as text only (a TextBlock), never as a link or markup.
function ConvertTo-ReleaseNotesText {
    param([string]$Body)
    if (-not $Body) { return '' }
    $text = $Body -replace "`r`n?", "`n" -replace '[\x00-\x09\x0B-\x1F\x7F]', ''
    $text = $text -replace '(?m)^ {0,3}#{1,6} *', '' -replace '\*\*|__|`', '' -replace '(?m)^ *[-*] +', ([string][char]0x2022 + ' ')
    $text = ($text -replace '\n{3,}', "`n`n").Trim()
    if ($text.Length -gt $script:UpdateNotesMaxChars) { $text = $text.Substring(0, $script:UpdateNotesMaxChars).TrimEnd() + [char]0x2026 }
    $text
}

# ============================================================================
#  The check: at start, or "Check for updates"
# ============================================================================
# At start: once per run, only when update.checkOnLaunch is on. -Manual ("Check for updates" in About): every time it
# is pressed, and it says how it went (Set-UpdateCheckStatus). Never in demo mode, never without a repository.
# Returns whether a check is running.
function Start-UpdateCheck {
    param([switch]$Manual)
    $repo = Get-UpdateSetting 'updateRepo'
    if ($script:DemoMode -or -not $repo) {
        if ($Manual) { Set-UpdateCheckStatus -Key 'update.checkOff' }
        return $false
    }
    if (-not $Manual) {
        if ($script:UpdateState.Checked) { return $false }
        $script:UpdateState.Checked = $true
        if (-not (Get-UpdateSetting 'checkOnLaunch')) { Write-Log 'Update check at start is off (thresholds.json update.checkOnLaunch).'; return $false }
    }
    if ($script:UpdateState.Checking) {
        # one request at a time: the one running answers this press too
        if ($Manual) { $script:UpdateState.ManualPending = $true; Set-UpdateCheckStatus -Key 'update.checking' -Busy }
        return $true
    }
    try {
        $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.UpdateFetch) -Command 'Get-LatestRelease' -Parameters @{ Repo = $repo; AppVersion = $script:AppVersion }
        Start-UiTask -Job $job -OnDone 'Complete-UpdateCheck' -Context @{ Manual = [bool]$Manual } -TimeoutMs 30000
        $script:UpdateState.Checking = $true
        if ($Manual) { Set-UpdateCheckStatus -Key 'update.checking' -Busy }
        return $true
    }
    catch {
        Write-Log -Level WARN -Message "Update check skipped: $($_.Exception.Message)"
        if ($Manual) { Set-UpdateCheckStatus -Key 'update.checkFailed' }
        return $false
    }
}

# Quietly: a check that failed (offline, rate limit, anything) is only a line in the log, and the app goes on. When it
# was asked for by "Check for updates", one calm line under the button says how it went - never a dialog.
function Complete-UpdateCheck {
    param($Output, $ErrorText, $Context)
    $manual = ($Context -is [hashtable] -and $Context.Manual) -or $script:UpdateState.ManualPending
    $script:UpdateState.Checking = $false
    $script:UpdateState.ManualPending = $false
    $status = 'update.checkFailed'
    $release = $null
    try {
        if ($ErrorText) { Write-Log "Update check skipped: $ErrorText" }
        else {
            $release = ConvertFrom-ReleaseInfo -Release $Output -Repo (Get-UpdateSetting 'updateRepo')
            if (-not $release) { Write-Log 'Update check: the latest release has no usable version or ZIP.' }
            elseif (-not (Test-NewerVersion -Current $script:AppVersion -Candidate $release.Version)) {
                Write-Log "Update check: $($script:AppVersion) is up to date (latest $($release.Version))."
                $status = 'update.upToDate'
            }
            elseif (-not $manual -and $script:UpdateState.RolledBack -eq $release.Version) {
                # it was just put back because it did not start: the banner keeps saying that; "Check for updates" offers it again
                Write-Log "Update check: version $($release.Version) did not start before - not offered again at start."
            }
            else {
                Write-Log "Update check: version $($release.Version) is available."
                $script:UpdateState.Release = $release
                if ($manual) { $script:UpdateState.Dismissed = $false }      # asked for: shown again after "Not now"
                Show-UpdateBanner
                $status = 'update.checkNewer'
            }
        }
    }
    catch { Write-Log -Level WARN -Message "Update check skipped: $($_.Exception.Message)" }
    if ($manual) {
        $version = if ($release) { $release.Version } else { '' }
        Set-UpdateCheckStatus -Key $status -Arguments @{ version = $version; current = (Get-AppVersionText) }
    }
}

# "Check for updates" in About.
function Invoke-ManualUpdateCheck { [void](Start-UpdateCheck -Manual) }

# The line under "Check for updates" in About (when it is open); the button can be pressed again unless -Busy.
function Set-UpdateCheckStatus {
    param([Parameter(Mandatory)][string]$Key, [hashtable]$Arguments = @{}, [switch]$Busy)
    $text = Get-Text -Key $Key -Arguments $Arguments
    $script:UpdateState.Status = $text
    $dialog = $script:AboutDialog
    if (-not $dialog -or -not $dialog.UpdateStatus) { return }
    $dialog.UpdateStatus.Text = $text
    $dialog.UpdateStatus.Visibility = 'Visible'
    $dialog.CheckUpdatesButton.IsEnabled = -not $Busy
}

# ============================================================================
#  The banner
# ============================================================================
function Show-UpdateBanner {
    $ui = $script:UI
    $release = $script:UpdateState.Release
    if (-not $ui -or -not $ui.UpdateBanner -or -not $release -or $script:UpdateState.Dismissed) { return }
    $ui.UpdateText.Text = Get-Text -Key 'update.available' -Arguments @{ version = $release.Version; current = (Get-AppVersionText) }
    $notes = if ($release.PSObject.Properties['Notes']) { [string]$release.Notes } else { '' }
    $ui.UpdateNotes.Text = $notes
    $ui.UpdateNotesPanel.Visibility = if ($notes) { 'Visible' } else { 'Collapsed' }
    $ui.UpdateNote.Text = ''
    $ui.UpdateNote.Visibility = 'Collapsed'
    $ui.UpdateProgress.Visibility = 'Collapsed'
    $ui.UpdateButton.IsEnabled = $true
    $ui.UpdateButton.Visibility = 'Visible'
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
#  "Update": the verified download, then the helper
# ============================================================================
# -Consent = the person pressed "Update" (the button is the only caller with it). Without it nothing is downloaded,
# and the helper never starts (Start-Updater checks it again).
function Invoke-UpdateNow {
    param([switch]$Consent)
    $release = $script:UpdateState.Release
    if (-not $release -or $script:UpdateState.Downloading) { return }
    if (-not $Consent) { Write-Log 'Update not started: it needs the person to press Update.'; return }
    $ui = $script:UI
    # an installed copy (Program Files): itself only with rights, a set-up signature and a trusted data folder (Get-UpdateMode)
    $mode = Get-UpdateMode -IsAdmin (Test-IsAdmin) -Enforce ([bool](Get-UpdateSetting 'enforceSignature')) -Thumbprint ([string](Get-UpdateSetting 'expectedCertThumbprint')) -MachineTrusted (Test-MachineDataUsable)
    if ($mode.Mode -eq 'needsAdmin') {
        Write-Log "Update $($release.Version) not started: $($mode.Why)."
        if ($ui -and $ui.UpdateNote) { Set-UpdateNote (Get-Text -Key 'update.needsAdmin') }
        return
    }
    if ($mode.Mode -eq 'page') {
        Write-Log "Update $($release.Version): the release page is opened - $($mode.Why)."
        [void](Open-UpdatePage -Release $release)
        return
    }
    $installedCopy = $mode.Mode -eq 'installed'
    # the new files go in only when the app has closed: not in the middle of a scan or a fix
    if ($script:IsScanning -or $script:FixInProgress -or (Get-RunningChangeTask)) { Set-UpdateNote (Get-Text -Key 'update.busy'); return }
    # a release that gives no SHA-256 cannot be checked: never downloaded
    if (-not $release.Sha256 -and -not ($release.PSObject.Properties['ShaUrl'] -and $release.ShaUrl)) {
        Write-Log -Level WARN -Message "Update $($release.Version) not downloaded: the release gives no SHA-256 for $($release.ZipName)."
        Set-UpdateNote (Get-Text -Key 'update.noHash')
        return
    }
    $script:UpdateState.Consented = $true
    $enforce = $installedCopy -or [bool](Get-UpdateSetting 'enforceSignature')      # an installed copy: always
    $thumbprint = [string](Get-UpdateSetting 'expectedCertThumbprint')
    if ($enforce -and -not $thumbprint) {
        Write-Log -Level WARN -Message 'Update signatures: no certificate thumbprint set (thresholds.json update.expectedCertThumbprint) - any valid signature is accepted.'
    }
    try { $folder = New-UpdateWorkFolder -Installed:$installedCopy }
    catch {
        Write-Log -Level WARN -Message "Update not started, nothing was changed: $($_.Exception.Message)"
        Set-UpdateNote (Get-Text -Key 'update.failed')
        return
    }
    $script:UpdateState.Installed = $installedCopy
    $progress = [hashtable]::Synchronized(@{ Done = 0; Total = $release.Size })
    $script:UpdateState.Downloading = $true
    $script:UpdateState.Progress = $progress
    $ui.UpdateButton.IsEnabled = $false
    $ui.UpdateCloseButton.Visibility = 'Collapsed'
    $ui.UpdateProgress.Value = 0
    $ui.UpdateProgress.Visibility = 'Visible'
    Set-UpdateNote (Get-Text -Key 'update.downloading' -Arguments @{ percent = 0 })
    try {
        $job = Start-BackgroundJob -Dedicated -Files @($script:Paths.UpdateVerify, $script:Paths.UpdateFetch) -Command 'Save-VerifiedUpdate' -Parameters @{
            Url = $release.ZipUrl; Folder = $folder; FileName = $release.ZipName; Sha256 = $release.Sha256
            ShaUrl = $(if ($release.PSObject.Properties['ShaUrl']) { $release.ShaUrl } else { $null })
            ExpectedBytes = $release.Size; Progress = $progress; AppVersion = $script:AppVersion
            EnforceSignature = $enforce; ExpectedThumbprint = $(if ($enforce) { $thumbprint } else { '' })
        }
        Start-UiTask -Job $job -OnDone 'Complete-UpdateDownload' -Context @{ Folder = $folder } -TimeoutMs 600000
        $timer = New-Object Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromMilliseconds(250)
        $timer.add_Tick({ Update-UpdateProgress })
        $timer.Start()
        $script:UpdateState.Timer = $timer
    }
    catch { Complete-UpdateDownload -Output $null -ErrorText $_.Exception.Message -Context @{ Folder = $folder } }
}

# An installed copy: "Update" opens the release's page, where its new installer is (only that page of this repository:
# PageUrl). Nothing is downloaded or replaced by PC Scanner itself. -Open is replaceable for tests.
function Open-UpdatePage {
    param([Parameter(Mandatory)]$Release, [scriptblock]$Open = { param($Url) Start-Process -FilePath $Url -ErrorAction Stop })
    $url = if ($Release.PSObject.Properties['PageUrl']) { [string]$Release.PageUrl } else { '' }
    $repo = [string](Get-UpdateSetting 'updateRepo')
    if (-not $repo -or -not $url.StartsWith("https://github.com/$repo/releases/", [StringComparison]::OrdinalIgnoreCase)) {
        Write-Log -Level WARN -Message "Update page not opened: not a release page of $repo."
        return $false
    }
    try {
        & $Open $url
        Write-Log "Update $($Release.Version): installed copy - its download page was opened (the new installer replaces the files)."
        if ($script:UI -and $script:UI.UpdateNote) { Set-UpdateNote (Get-Text -Key 'update.installedPage') }
        $true
    }
    catch {
        Write-Log -Level WARN -Message "The update page could not be opened: $($_.Exception.Message)"
        if ($script:UI -and $script:UI.UpdateNote) { Set-UpdateNote (Get-Text -Key 'update.installedPageFailed' -Arguments @{ url = $url }) }
        $false
    }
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

# The banner's text for a stopped update, from the start of the error (Update.Verify.ps1, Update.Fetch.ps1).
function Get-UpdateFailureKey {
    param([string]$ErrorText)
    if ($ErrorText -match '\[hash\]') { return 'update.hashMismatch' }
    if ($ErrorText -match '\[nohash\]') { return 'update.noHash' }
    if ($ErrorText -match '\[signature\]') { return 'update.badSignature' }
    if ($ErrorText -match '\[signer\]') { return 'update.wrongSigner' }
    'update.failed'
}

# A download that failed or did not pass the checks says why in the banner, with no dialog; nothing was changed and
# what was downloaded is removed. "Update" can be pressed again.
function Complete-UpdateDownload {
    param($Output, $ErrorText, $Context)
    Stop-UpdateProgress
    $script:UpdateState.Downloading = $false
    $ui = $script:UI
    $source = if ($Output -and $Output.PSObject.Properties['Source']) { [string]$Output.Source } else { $null }
    if ($ErrorText -or -not $source -or -not (Test-Path -LiteralPath $source)) {
        $reason = if ($ErrorText) { $ErrorText } else { 'no file' }
        Write-Log -Level WARN -Message "Update stopped, nothing was changed: $reason"
        Remove-Item -LiteralPath $Context.Folder -Recurse -Force -ErrorAction SilentlyContinue
        $ui.UpdateProgress.Visibility = 'Collapsed'
        $ui.UpdateButton.IsEnabled = $true
        $ui.UpdateCloseButton.Visibility = 'Visible'
        Set-UpdateNote (Get-Text -Key (Get-UpdateFailureKey -ErrorText $ErrorText))
        return
    }
    $signatures = $Output.Signatures
    Write-Log ("Update downloaded and checked: {0}, SHA-256 {1}. Signatures: {2} of {3} valid{4}." -f $script:UpdateState.Release.ZipName, $Output.Sha256,
        $signatures.Valid, $signatures.Checked, $(if ($signatures.Enforced -and $signatures.Pinned) { ' (required, from the expected certificate)' } elseif ($signatures.Enforced) { ' (required, any signer: no thumbprint set)' } else { ' (not required: update.enforceSignature = false)' }))
    $ui.UpdateProgress.Value = 100
    Set-UpdateNote (Get-Text -Key 'update.restarting')
    try { Start-Updater -Source $source -Folder $Context.Folder }
    catch {
        Write-Log -Level WARN -Message "The updater could not start: $($_.Exception.Message)"
        $ui.UpdateButton.IsEnabled = $true
        $ui.UpdateCloseButton.Visibility = 'Visible'
        Set-UpdateNote (Get-Text -Key 'update.failed')
    }
}

# The helper runs from its own copy in the work folder (%TEMP% for a portable copy, the protected folder of an installed
# one), as the one in this folder is about to be replaced. It waits for this process to end, so PC Scanner closes right
# after starting it. Never without the person's press. An installed copy: the signature is required, with the thumbprint
# (no thumbprint = not started), and the helper gets DataPaths.ps1 + ElevatedTask.ps1 to check the app folder afterwards.
function Start-Updater {
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Folder)
    if (-not $script:UpdateState.Consented) { throw 'The update needs the person to press Update.' }
    $installedCopy = [bool]$script:UpdateState.Installed
    $thumbprint = [string](Get-UpdateSetting 'expectedCertThumbprint')
    if ($installedCopy -and (ConvertTo-CertThumbprint $thumbprint) -notmatch '^[0-9A-F]{40}$') { throw 'An installed copy is updated only with the certificate thumbprint set (update.expectedCertThumbprint).' }
    $helper = Join-Path $Folder 'Updater.ps1'
    Copy-Item -LiteralPath $script:Paths.Updater -Destination $helper -Force
    Copy-Item -LiteralPath $script:Paths.UpdateVerify -Destination (Join-Path $Folder 'Update.Verify.ps1') -Force
    if ($installedCopy) {
        foreach ($name in 'DataPaths.ps1', 'ElevatedTask.ps1') { Copy-Item -LiteralPath (Join-Path $script:AppRoot "src\setup\$name") -Destination (Join-Path $Folder $name) -Force }
    }
    $config = @{
        AppPid = $PID; Source = $Source; Root = $script:AppRoot; ViewOnly = [bool]$script:ViewOnlyMode
        Log = Join-Path $script:Paths.Logs 'update.log'; WorkFolder = $Folder
        EnforceSignature = ($installedCopy -or [bool](Get-UpdateSetting 'enforceSignature')); ExpectedThumbprint = $thumbprint; FromVersion = $script:AppVersion; ToVersion = $script:UpdateState.Release.Version
        Installed = $installedCopy; ResultPath = Join-Path $script:Paths.Logs 'update-result.json'
        UninstallKey = $(if ($installedCopy) { $script:UninstallEntryKey } else { '' })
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

# ============================================================================
#  After an update: the new version confirms, or the old one says it is back
# ============================================================================
# Called when the window is on screen. Started by the helper after an update (PCS_UPDATE_CONFIRM names the file it
# waits for): writes that file, so the helper keeps this version. Only a "started.flag" in an update folder.
function Confirm-UpdateStarted {
    $path = $env:PCS_UPDATE_CONFIRM
    if (-not $path) { return $false }
    [Environment]::SetEnvironmentVariable('PCS_UPDATE_CONFIRM', $null, 'Process')      # not passed on to anything started later
    try {
        $full = [IO.Path]::GetFullPath($path)
        if ((Split-Path -Leaf $full) -ne 'started.flag' -or (Split-Path -Leaf (Split-Path -Parent $full)) -notmatch '^PCScanner-update-[0-9a-f]{32}$') {
            Write-Log -Level WARN -Message "Update confirmation ignored: not an update folder ($full)."
            return $false
        }
        [IO.File]::WriteAllText($full, $script:AppVersion)
        Write-Log "Update: version $($script:AppVersion) started."
        return $true
    }
    catch { Write-Log -Level WARN -Message "Update confirmation not written: $($_.Exception.Message)"; return $false }
}

# At start: the helper put this version back because the new one did not start (logs\update-result.json). Says so
# once in the banner, without the Update button, and removes the file. Returns whether it did.
function Show-UpdateRollbackNote {
    $path = Join-Path $script:Paths.Logs 'update-result.json'
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    try { $result = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { $result = $null }
    Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    if (-not $result -or -not $result.RolledBack) { return $false }
    $script:UpdateState.RolledBack = [string]$result.Version
    Write-Log -Level WARN -Message "Update to $($result.Version) did not start; the previous version $($script:AppVersion) was put back (logs\update.log)."
    $ui = $script:UI
    if (-not $ui -or -not $ui.UpdateBanner) { return $true }
    $ui.UpdateText.Text = Get-Text -Key 'update.rolledBack' -Arguments @{ version = [string]$result.Version; current = (Get-AppVersionText) }
    $ui.UpdateNotesPanel.Visibility = 'Collapsed'
    $ui.UpdateNote.Visibility = 'Collapsed'
    $ui.UpdateProgress.Visibility = 'Collapsed'
    $ui.UpdateButton.Visibility = 'Collapsed'
    $ui.UpdateCloseButton.Visibility = 'Visible'
    $ui.UpdateBanner.Visibility = 'Visible'
    $true
}
