<#
    Data collection for the "OneDrive and files" check. Read-only, BACKGROUND worker.
    Uses src\engine: everything is read for the user signed in at the screen
    (Get-SignedInUser: their HKU\<SID> hive and profile folders), not for the administrator PC Scanner may be
    elevated as - with the same functions "Restart OneDrive" / "Reset OneDrive" use (Get-OneDriveExePath,
    Get-OneDriveProcesses, Get-OneDriveAccounts).

    Sync errors: OneDrive has NO official interface for them, so only INDIRECT signs are read:
      - is OneDrive running for the user, does every sync folder still exist
      - conflict copies: files OneDrive saved as "<name>-<PC name>.<ext>" (two versions changed at the same time)
      - paths longer than onedrive.longPathChars (400) inside a sync folder: OneDrive cannot sync them
    The folder walk has a time budget (onedrive.scanBudgetMs). OneDrive's own placeholders are reparse points, so
    only real links (junctions / symbolic links) are skipped. Listing a folder never downloads a file.

    PRIVACY: what leaves this file are counts, yes / no flags and the account KIND (business / personal). Never
    file or folder names, paths (they contain the user and organisation name), e-mail addresses or account names.
#>

$OneDrivePolicyKey = 'HKLM:\SOFTWARE\Policies\Microsoft\OneDrive'
$OneDriveOffPolicyKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive'

# Which OneDrive (business / personal) a folder is in, or $null when it is outside every sync folder. Pure.
function Get-FolderSyncKind {
    param([string]$Path, [object[]]$Accounts)
    if (-not $Path) { return $null }
    $full = $Path.TrimEnd('\')
    foreach ($account in @($Accounts | Where-Object { $_ -and $_.Path })) {
        $root = ([string]$account.Path).TrimEnd('\')
        if ([string]::Equals($full, $root, [StringComparison]::OrdinalIgnoreCase) -or $full.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase)) { return $account.Kind }
    }
    $null
}

# Known Folder Move: are Desktop / Documents / Pictures inside a OneDrive folder? Kinds only, never the paths.
# KFMSilentOptIn holds the organisation's tenant ID: only whether it is set is read out.
function Get-KnownFolderFacts {
    param([Parameter(Mandatory)]$User, [object[]]$Accounts)
    $signedIn = @($Accounts | Where-Object { $_.SignedIn })
    [pscustomobject]@{
        Desktop   = Get-FolderSyncKind -Path (Get-UserShellFolder -User $User -Name 'Desktop') -Accounts $signedIn
        Documents = Get-FolderSyncKind -Path (Get-UserShellFolder -User $User -Name 'Personal') -Accounts $signedIn
        Pictures  = Get-FolderSyncKind -Path (Get-UserShellFolder -User $User -Name 'My Pictures') -Accounts $signedIn
        Blocked   = [string](Get-RegistryValue -Path $OneDrivePolicyKey -Name 'KFMBlockOptIn') -eq '1'
        Policy    = [bool](Get-RegistryValue -Path $OneDrivePolicyKey -Name 'KFMSilentOptIn')
    }
}

# A OneDrive conflict copy: "<name>-<PC name>.<ext>" or "<name>-<PC name>-2.<ext>". Pure.
function Test-ConflictCopyName {
    param([string]$Name, [string]$ComputerName)
    if (-not $Name -or -not $ComputerName) { return $false }
    [IO.Path]::GetFileNameWithoutExtension($Name) -match ('-' + [regex]::Escape($ComputerName) + '(-\d+)?$')
}

# A junction / symbolic link (never followed). OneDrive placeholders are reparse points WITHOUT a link type.
function Test-FolderLink {
    param([Parameter(Mandatory)][IO.DirectoryInfo]$Folder)
    if (-not ($Folder.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
    try { [bool][Microsoft.PowerShell.Commands.InternalSymbolicLinkLinkCodeMethods]::GetLinkType([psobject]$Folder) } catch { $true }
}

# Walks the sync folders within -BudgetMs: files, conflict copies, files whose path inside the sync folder is
# -LongPathChars or longer. Complete = $false when the time ran out (the counts are then "at least").
function Get-SyncSignFacts {
    param([string[]]$Roots, [int]$LongPathChars = 400, [int]$BudgetMs = 5000, [string]$ComputerName = $env:COMPUTERNAME)
    $files = 0; $conflicts = 0; $long = 0; $complete = $true
    $clock = [Diagnostics.Stopwatch]::StartNew()
    foreach ($root in @($Roots | Where-Object { $_ -and [IO.Directory]::Exists($_) })) {
        $rootLength = $root.TrimEnd('\').Length + 1
        $stack = New-Object System.Collections.Generic.Stack[IO.DirectoryInfo]
        $stack.Push((New-Object IO.DirectoryInfo $root))
        while ($stack.Count) {
            if ($clock.ElapsedMilliseconds -gt $BudgetMs) { $complete = $false; break }
            $dir = $stack.Pop()
            try { $entries = $dir.GetFileSystemInfos() } catch { continue }
            foreach ($entry in $entries) {
                if ($entry -is [IO.DirectoryInfo]) {
                    if (-not (Test-FolderLink -Folder $entry)) { $stack.Push($entry) }
                    continue
                }
                $files++
                if ($entry.FullName.Length - $rootLength -ge $LongPathChars) { $long++ }
                if (Test-ConflictCopyName -Name $entry.Name -ComputerName $ComputerName) { $conflicts++ }
            }
        }
        if (-not $complete) { break }
    }
    [pscustomobject]@{ Files = $files; Conflicts = $conflicts; LongPaths = $long; Complete = $complete }
}

function Get-OneDriveFacts {
    param([int]$LongPathChars = 400, [int]$BudgetMs = 5000)
    $user = Get-SignedInUser
    $facts = [pscustomobject]@{
        User = [pscustomobject]@{ Source = $user.Source; OtherUser = -not $user.IsProcessUser }
        PolicyOff = $false; Installed = $false; Running = $false; Accounts = @(); KnownFolders = $null; Sync = $null
        Errors = @{}
    }
    $work = @{ Accounts = @() }          # the sync folder paths stay in here, inside the background worker
    $parts = [ordered]@{
        app      = {
            $facts.PolicyOff = [string](Get-RegistryValue -Path $OneDriveOffPolicyKey -Name 'DisableFileSyncNGSC') -eq '1'
            $facts.Installed = [bool](Get-OneDriveExePath -User $user)
            $facts.Running = [bool]@(Get-OneDriveProcesses -User $user).Count
        }
        accounts = { $work.Accounts = @(Get-OneDriveAccounts -User $user) }
        folders  = { $facts.KnownFolders = Get-KnownFolderFacts -User $user -Accounts $work.Accounts }
        sync     = {
            $roots = @($work.Accounts | Where-Object { $_.SignedIn -and $_.FolderExists } | ForEach-Object { $_.Path })
            $facts.Sync = Get-SyncSignFacts -Roots $roots -LongPathChars $LongPathChars -BudgetMs $BudgetMs
        }
    }
    foreach ($name in $parts.Keys) {
        try { & $parts[$name] } catch { $facts.Errors[$name] = Hide-UserText $_.Exception.Message }
    }
    $facts.Accounts = @($work.Accounts | ForEach-Object { [pscustomobject]@{ Kind = $_.Kind; SignedIn = $_.SignedIn; FolderExists = $_.FolderExists } })
    $facts
}
