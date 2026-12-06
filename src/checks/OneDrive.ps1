<#
    REAL check: OneDrive and files. Read-only. Facts: Get-OneDriveFacts (OneDrive.Collect.ps1), read for the user
    signed in at the screen.
      od-1-app     OneDrive switched off by a policy / not installed / no account signed in / not running = Info,
                   the only card then, and can be "my setting": switching it off is a choice, not a fault, and what
                   would be judged below means something only while it runs (no points for any of it);
                   a Work PC with only a personal account = Info; running = OK
      od-2-kfm     Known Folder Move (only while OneDrive runs): Desktop and Documents in OneDrive = OK; not =
                   Warning on a Work PC (desktop files have no backup), Info on a Home PC; blocked by IT = Info
      od-3-sync    INDIRECT signs of sync problems (OneDrive has no official interface for its errors): a sync folder
                   that is gone, or paths too long for OneDrive (onedrive.longPathChars) = Warning; conflict copies:
                   onedrive.conflictWarningCount (10) or more = Warning, fewer = Info; none = OK
    Restart / reset OneDrive need your decision; neither is in "Fix all safe issues" ('onedrive' is on the never-list).
    PRIVACY: counts, flags and the account kind only - never file names, paths, e-mail addresses or account names.
#>

$script:OneDriveLimits = @{
    LongPathChars = Get-Threshold 'onedrive.longPathChars'
    ConflictCount = Get-Threshold 'onedrive.conflictWarningCount'
    BudgetMs      = Get-Threshold 'onedrive.scanBudgetMs'
}

$script:OneDriveCommands = @{
    App     = "Get-Process OneDrive | Select-Object Id, SessionId; Get-ChildItem 'HKCU:\Software\Microsoft\OneDrive\Accounts' | ForEach-Object { [pscustomobject]@{ Account = `$_.PSChildName; SignedIn = [bool]`$_.GetValue('UserFolder') } }"
    Folders = "Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' | Select-Object Desktop, Personal, 'My Pictures'; Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\OneDrive' -ErrorAction SilentlyContinue"
    Sync    = "Get-ChildItem `$env:OneDrive -Recurse -File | Where-Object { `$_.BaseName -match ""-`$env:COMPUTERNAME(-\d+)?`$"" -or `$_.FullName.Length - `$env:OneDrive.Length -ge 400 } | Measure-Object"
}

function ConvertTo-OneDriveResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:OneDriveCommands
    $homeProfile = $script:Profile -eq 'home'
    $who = Get-UserSourceArg -User $Facts.User
    $new = { param($Id, $Severity, $Key, $Command, $TextArgs = @{}) New-ScanResult -Id $Id -CheckId 'onedrive' -Severity $Severity -TextKey $Key -Command $Command -TextArgs $TextArgs }
    $failed = { param($Part, $Id, $Command) New-CheckFailedResult -CheckId 'onedrive' -Id "$Id-error" -PartKey "od.part.$Part" -Message $Facts.Errors[$Part] -Command $Command }

    # 1. OneDrive itself: installed, signed in, running
    if ($Facts.Errors['app'] -or $Facts.Errors['accounts']) { & $failed $(if ($Facts.Errors['app']) { 'app' } else { 'accounts' }) 'od-1' $cmd.App; return }
    $signedIn = @($Facts.Accounts | Where-Object { $_.SignedIn })
    $kinds = @($signedIn | ForEach-Object { $_.Kind } | Sort-Object -Unique)
    $appArgs = @{
        who      = $who
        accounts = New-JoinedTextArg -Keys @($kinds | ForEach-Object { "od.kind.$_" })
        count    = $signedIn.Count
    }
    if ($Facts.PolicyOff) { & $new 'od-1-app' 'Info' 'odPolicyOff' $cmd.App $appArgs; return }
    if (-not $Facts.Installed) { & $new 'od-1-app' 'Info' 'odNotInstalled' $cmd.App $appArgs; return }
    if (-not $signedIn.Count) { & $new 'od-1-app' 'Info' 'odNotSignedIn' $cmd.App $appArgs; return }
    if (-not $Facts.Running) { & $new 'od-1-app' 'Info' 'odNotRunning' $cmd.App $appArgs; return }
    if ($kinds -notcontains 'business' -and -not $homeProfile) { & $new 'od-1-app' 'Info' 'odPersonalOnly' $cmd.App $appArgs }
    else { & $new 'od-1-app' 'OK' 'odRunning' $cmd.App $appArgs }

    # 2. Known Folder Move (Desktop / Documents / Pictures in OneDrive)
    if ($Facts.Errors['folders']) { & $failed 'folders' 'od-2' $cmd.Folders }
    else {
        $kfm = $Facts.KnownFolders
        $where = { param($Kind) if ($Kind) { "@od.where.$Kind" } else { '@od.where.local' } }
        $kfmArgs = @{ desktop = (& $where $kfm.Desktop); documents = (& $where $kfm.Documents); pictures = (& $where $kfm.Pictures); who = $who }
        if ($kfm.Desktop -and $kfm.Documents) { & $new 'od-2-kfm' 'OK' 'odKfmOn' $cmd.Folders $kfmArgs }
        elseif ($kfm.Blocked) { & $new 'od-2-kfm' 'Info' 'odKfmBlocked' $cmd.Folders $kfmArgs }
        else { & $new 'od-2-kfm' $(if ($homeProfile) { 'Info' } else { 'Warning' }) 'odKfmOff' $cmd.Folders $kfmArgs }
    }

    # 3. indirect signs of sync problems
    if ($Facts.Errors['sync']) { & $failed 'sync' 'od-3' $cmd.Sync; return }
    $sync = $Facts.Sync
    $missing = @($signedIn | Where-Object { -not $_.FolderExists }).Count
    $syncArgs = @{
        files     = [double]$sync.Files
        conflicts = [double]$sync.Conflicts
        long      = [double]$sync.LongPaths
        missing   = $missing
        chars     = [double]$script:OneDriveLimits.LongPathChars
        limit     = [double]$script:OneDriveLimits.ConflictCount
        scan      = $(if ($sync.Complete) { '@od.scanComplete' } else { '@od.scanPartial' })
        who       = $who
    }
    if ($missing) { & $new 'od-3-sync' 'Warning' 'odSyncFolderMissing' $cmd.Sync $syncArgs }
    elseif ([int]$sync.LongPaths -gt 0 -or [int]$sync.Conflicts -ge [int]$script:OneDriveLimits.ConflictCount) { & $new 'od-3-sync' 'Warning' 'odSyncSigns' $cmd.Sync $syncArgs }
    elseif ([int]$sync.Conflicts -gt 0) { & $new 'od-3-sync' 'Info' 'odSyncConflicts' $cmd.Sync $syncArgs }
    else { & $new 'od-3-sync' 'OK' 'odSyncOK' $cmd.Sync $syncArgs }
}
