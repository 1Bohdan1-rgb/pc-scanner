<#
    What the checks read and the fixes also need: Teams and browser cache folders, Outlook and OneDrive programs, local
    accounts, mapped drives, the proxy. Moved out of Fix.Run.ps1 so a collector needs no fix code. Reads only: the fixes
    that change something stay in fixes\Fix.Run.ps1 and call these.

    Loaded before every background job (Start-BackgroundJob) and in the window.
#>

$InternetSettingsSubKey = 'Software\Microsoft\Windows\CurrentVersion\Internet Settings'

$SearchKey = 'HKLM:\SOFTWARE\Microsoft\Windows Search'

# Right before a delete: no folder between the item and its root may have become a link since the scan
# (a junction swapped in would redirect an elevated delete somewhere else).
function Test-NoLinkOnPath {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string[]]$Roots)
    $dir = [IO.Path]::GetDirectoryName($Path)
    while ($dir) {
        $info = New-Object IO.DirectoryInfo $dir
        if ($info.Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
        if (@($Roots | Where-Object { [string]::Equals($_.TrimEnd('\'), $dir.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase) }).Count) { return $true }
        $dir = [IO.Path]::GetDirectoryName($dir)
    }
    return $false          # left every root: never delete
}

# Total size of the files below $Roots; links are not followed. Only counts - fast enough for a scan
# (Get-TempCleanupCandidates checks every file against the delete rules, which takes seconds here).
function Measure-FolderBytes {
    param([string[]]$Roots)
    $bytes = [long]0
    $stack = New-Object System.Collections.Generic.Stack[IO.DirectoryInfo]
    foreach ($root in $Roots) { if ([IO.Directory]::Exists($root)) { $stack.Push((New-Object IO.DirectoryInfo $root)) } }
    while ($stack.Count) {
        $dir = $stack.Pop()
        try { $entries = $dir.GetFileSystemInfos() } catch { continue }
        foreach ($entry in $entries) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($entry -is [IO.DirectoryInfo]) { $stack.Push($entry) } else { $bytes += $entry.Length }
        }
    }
    $bytes
}

# The ONLY folders "Clear Teams cache" touches - Microsoft's documented Teams cache folders:
#   new Teams      %LOCALAPPDATA%\Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams
#   classic Teams  these sub-folders of %APPDATA%\Microsoft\Teams
# Everything else (the rest of the package, sign-in data under LocalCache\Local, chats and files on the
# server) is never touched. A folder that is a link, or sits below one, is dropped.
$TeamsClassicCacheFolders = @('Application Cache', 'blob_storage', 'Cache', 'Code Cache', 'databases', 'GPUCache', 'IndexedDB', 'Local Storage', 'tmp')

# The folders of the user signed in at the screen (Get-SignedInUser), not of the administrator PC Scanner runs as.
function Get-TeamsCacheRoots {
    param([Parameter(Mandatory)][ValidateSet('newTeams', 'classicTeams')][string]$Kind, $User = (Get-SignedInUser))
    if ($Kind -eq 'newTeams') {
        $base = Get-UserShellFolder -User $User -Name 'Local AppData'
        if (-not $base) { return }
        $candidates = @(Join-Path $base 'Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams')
    }
    else {
        $base = Get-UserShellFolder -User $User -Name 'AppData'
        if (-not $base) { return }
        $candidates = @($TeamsClassicCacheFolders | ForEach-Object { Join-Path $base "Microsoft\Teams\$_" })
    }
    foreach ($path in $candidates) {
        $full = [IO.Path]::GetFullPath($path).TrimEnd('\')
        # the folder itself and every folder up to %LOCALAPPDATA% / %APPDATA% must be real folders
        if ([IO.Directory]::Exists($full) -and (Test-NoLinkOnPath -Path (Join-Path $full 'x') -Roots @($base))) { $full }
    }
}

# Bytes per cache for the choice dialog and the check: @{ newTeams; classicTeams } (0 = no such cache).
function Measure-TeamsCache {
    param($User = (Get-SignedInUser))
    $sizes = [ordered]@{}
    foreach ($kind in 'newTeams', 'classicTeams') { $sizes[$kind] = [long](Measure-FolderBytes -Roots @(Get-TeamsCacheRoots -Kind $kind -User $User)) }
    [pscustomobject]$sizes
}

# OUTLOOK.EXE as Office registered it (App Paths); only a file named OUTLOOK.EXE inside Program Files.
function Get-OutlookExePath {
    try { $path = ([string](Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\OUTLOOK.EXE' -ErrorAction Stop).'(default)').Trim('"') }
    catch { return $null }
    if (-not $path -or [IO.Path]::GetFileName($path) -ne 'OUTLOOK.EXE' -or -not [IO.File]::Exists($path)) { return $null }
    $inPrograms = @(@($env:ProgramFiles, ${env:ProgramFiles(x86)}) | Where-Object { $_ -and $path.StartsWith($_.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) }).Count
    if ($inPrograms) { $path } else { $null }
}

# SIDs of the members of the local Administrators group (S-1-5-32-544: works in any Windows language).
# ADSI, not Get-LocalGroupMember: that fails for the whole group when one member is an orphaned SID.
function Get-AdministratorsMemberSids {
    $name = (New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544').Translate([Security.Principal.NTAccount]).Value.Split('\')[-1]
    $group = [ADSI]"WinNT://$env:COMPUTERNAME/$name,group"
    @(foreach ($member in @($group.psbase.Invoke('Members'))) {
            $bytes = $member.GetType().InvokeMember('objectSid', 'GetProperty', $null, $member, $null)
            (New-Object Security.Principal.SecurityIdentifier -ArgumentList ([byte[]]$bytes), 0).Value
        })
}

# Local accounts as numbers and flags: RID (500 = built-in Administrator, 501 = Guest), enabled, member of
# Administrators, in use now (the account PC Scanner runs as, or the one signed in at the screen - they differ
# when another administrator elevated PC Scanner). DirectoryAdmin: the PC is in a domain / Entra ID and the
# Administrators group has domain or Entra members, so an administrator can still sign in when every local
# one is disabled. ConsoleAdmin: the user at the screen is an administrator (directly, or through this
# elevated session); $null when nobody is signed in at the screen or it could not be read.
function Get-LocalAccountFacts {
    $facts = [pscustomobject]@{ Accounts = @(); Joined = $false; DirectoryCount = 0; DirectoryAdmin = $false; ConsoleAdmin = $null; Error = $null; MembersError = $null }
    try {
        $users = if (Get-Command -Name Get-LocalUser -ErrorAction SilentlyContinue) {
            @(Get-LocalUser -ErrorAction Stop | ForEach-Object { [pscustomobject]@{ Sid = $_.SID.Value; Enabled = [bool]$_.Enabled } })
        }
        else {
            @(Get-CimInstance -ClassName Win32_UserAccount -Filter 'LocalAccount=True' -Property SID, Disabled -ErrorAction Stop |
                    ForEach-Object { [pscustomobject]@{ Sid = [string]$_.SID; Enabled = -not $_.Disabled } })
        }
    }
    catch { $facts.Error = $_.Exception.Message; return $facts }
    $members = @()
    try { $members = @(Get-AdministratorsMemberSids) } catch { $facts.MembersError = $_.Exception.Message }
    $cs = try { Get-CimInstance -ClassName Win32_ComputerSystem -Property UserName, PartOfDomain -ErrorAction Stop } catch { $null }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $processSid = $identity.User.Value
    $consoleSid = Get-ConsoleUserSid -ConsoleUser $(if ($cs) { [string]$cs.UserName })
    $current = @($processSid, $consoleSid | Where-Object { $_ })
    if ($consoleSid) {
        $elevatedAsConsole = $consoleSid -eq $processSid -and (New-Object Security.Principal.WindowsPrincipal $identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        $facts.ConsoleAdmin = if ($members -contains $consoleSid -or $elevatedAsConsole) { $true } elseif ($facts.MembersError) { $null } else { $false }
    }
    $machine = @($users | ForEach-Object { $_.Sid -replace '-\d+$', '' } | Where-Object { $_ -match '^S-1-5-21-' })[0]
    $facts.Accounts = @($users | ForEach-Object {
            [pscustomobject]@{ Sid = $_.Sid; Rid = [long]($_.Sid.Split('-')[-1]); Enabled = $_.Enabled; IsAdmin = $members -contains $_.Sid; IsCurrent = $current -contains $_.Sid }
        })
    # domain users / groups (S-1-5-21-<another authority>) and Entra ID users / roles (S-1-12-1-...)
    $facts.DirectoryCount = @($members | Where-Object { ($_ -match '^S-1-5-21-' -and -not ($machine -and $_.StartsWith("$machine-"))) -or $_ -match '^S-1-12-1-' }).Count
    $entra = [bool](@(Get-ChildItem -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\CloudDomainJoin\JoinInfo' -ErrorAction SilentlyContinue).Count)
    $facts.Joined = [bool]($cs -and $cs.PartOfDomain) -or $entra
    $facts.DirectoryAdmin = $facts.Joined -and $facts.DirectoryCount -gt 0
    $facts
}

# Why a built-in account must NOT be disabled, or $null when it is safe. Pure - the scan uses it to decide
# whether the fix is offered, and Disable-BuiltinAccount asks it again right before changing anything.
#   signedIn      it is the account PC Scanner runs as, or the one signed in at the screen
#   noOtherAdmin  no OTHER enabled local administrator and no domain / Entra administrators:
#                 disabling it could leave the PC without any administrator (lockout)
#   unknown       the accounts or the Administrators group could not be read - never guessed
function Get-BuiltinAccountBlock {
    param([Parameter(Mandatory)][ValidateSet('Administrator', 'Guest')][string]$Kind, [Parameter(Mandatory)]$Facts)
    if ($Facts.Error -or $Facts.MembersError) { return 'unknown' }
    $rid = if ($Kind -eq 'Administrator') { 500 } else { 501 }
    $target = @($Facts.Accounts | Where-Object { [long]$_.Rid -eq $rid })[0]
    if (-not $target) { return 'unknown' }
    if ($target.IsCurrent) { return 'signedIn' }
    if (@($Facts.Accounts | Where-Object { [long]$_.Rid -ne $rid -and $_.Enabled -and $_.IsAdmin }).Count) { return $null }
    if ($Facts.DirectoryAdmin) { return $null }
    'noOtherAdmin'
}

# OneDrive sync folders of the signed-in user (Accounts\<Personal | BusinessN>\UserFolder): Kind + Path. The paths
# contain the user / organisation name: they are used inside the background worker only, never returned to a card.
function Get-OneDriveAccounts {
    param([Parameter(Mandatory)]$User)
    $root = "$($User.Hive)\Software\Microsoft\OneDrive\Accounts"
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    @(foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction Stop)) {
            $name = [string]$key.PSChildName
            $kind = if ($name -eq 'Personal') { 'personal' } elseif ($name -match '^Business\d+$') { 'business' } else { continue }
            $folder = [string]$key.GetValue('UserFolder')           # never UserEmail / DisplayName
            [pscustomobject]@{ Kind = $kind; SignedIn = [bool]$folder; Path = Get-ValueOrNull $(if ($folder) { $folder.TrimEnd('\') }); FolderExists = [bool]($folder -and [IO.Directory]::Exists($folder)) }
        })
}

# \\server\share -> @{ Server; Port }: SMB = 445; WebDAV \\server@SSL[@port]\... = 443 / that port. $null otherwise.
function ConvertTo-ShareServer {
    param([string]$RemotePath)
    if ($RemotePath -notmatch '^\\\\([^\\@]+)((?:@SSL)?)(?:@(\d{1,5}))?(?:\\|$)') { return $null }
    $port = if ($Matches[3]) { [int]$Matches[3] } elseif ($Matches[2]) { 443 } else { 445 }
    [pscustomobject]@{ Server = $Matches[1]; Port = $port }
}

function Get-MappedDriveEntries {
    param([Parameter(Mandatory)]$User)
    $root = "$($User.Hive)\Network"
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    @(foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction Stop)) {
            $letter = ([string]$key.PSChildName).ToUpperInvariant()
            if ($letter -notmatch '^[A-Z]$') { continue }
            $target = ConvertTo-ShareServer -RemotePath ([string]$key.GetValue('RemotePath'))
            [pscustomobject]@{ Letter = $letter; Server = Get-ValueOrNull $(if ($target) { $target.Server }); Port = Get-ValueOrNull $(if ($target) { $target.Port }) }
        })
}

# TCP connection test, all endpoints (@{ Host; Port }) at the same time, -TimeoutMs in total. Nothing is sent.
#   Reachable  the port accepted the connection
#   Resolved   $false when DNS does not know the name (Reachable is $false then too)
function Test-TcpEndpoints {
    param([object[]]$Endpoints, [int]$TimeoutMs = 1500)
    $pending = @(foreach ($endpoint in @($Endpoints | Where-Object { $_ -and $_.Host })) {
            $client = New-Object Net.Sockets.TcpClient
            $task = $null; $failure = $null
            try { $task = $client.ConnectAsync([string]$endpoint.Host, [int]$endpoint.Port) } catch { $failure = $_.Exception.GetBaseException() }
            [pscustomobject]@{ Host = [string]$endpoint.Host; Port = [int]$endpoint.Port; Client = $client; Task = $task; Failure = $failure }
        })
    $tasks = [Threading.Tasks.Task[]]@($pending | Where-Object { $_.Task } | ForEach-Object { $_.Task })
    if ($tasks.Count) {
        try { [void][Threading.Tasks.Task]::WaitAll($tasks, $TimeoutMs) } catch { }     # faults are read per task below
    }
    foreach ($p in $pending) {
        $reachable = [bool]($p.Task -and $p.Task.Status -eq 'RanToCompletion' -and $p.Client.Connected)
        $failure = if ($p.Failure) { $p.Failure } elseif ($p.Task -and $p.Task.IsFaulted) { $p.Task.Exception.GetBaseException() } else { $null }
        $notFound = $failure -is [Net.Sockets.SocketException] -and [string]$failure.SocketErrorCode -in 'HostNotFound', 'NoData'
        try { $p.Client.Close() } catch { }
        [pscustomobject]@{ Host = $p.Host; Port = $p.Port; Reachable = $reachable; Resolved = -not $notFound }
    }
}

# Why the user's proxy must not be changed, or $null: 'machine' = one proxy for all users of the PC
# (policy ProxySettingsPerUser = 0), 'locked' = group policy "Prevent changing proxy settings".
function Get-ProxyPolicy {
    param([Parameter(Mandatory)]$User)
    if ([string](Get-RegistryValue -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CurrentVersion\Internet Settings' -Name 'ProxySettingsPerUser') -eq '0') { return 'machine' }
    $panel = 'Software\Policies\Microsoft\Internet Explorer\Control Panel'
    foreach ($path in "$($User.Hive)\$panel", "HKLM:\$panel") {
        foreach ($name in 'Proxy', 'Autoconfig') { if ([string](Get-RegistryValue -Path $path -Name $name) -eq '1') { return 'locked' } }
    }
    $null
}

# OneDrive.exe: per-machine (Program Files) or per-user (the user's AppData\Local\Microsoft\OneDrive) install.
function Get-OneDriveExePath {
    param([Parameter(Mandatory)]$User)
    $local = Get-UserShellFolder -User $User -Name 'Local AppData'
    $candidates = @(@($env:ProgramFiles, ${env:ProgramFiles(x86)}) | Where-Object { $_ } | ForEach-Object { Join-Path $_ 'Microsoft OneDrive\OneDrive.exe' })
    if ($local) { $candidates += Join-Path $local 'Microsoft\OneDrive\OneDrive.exe' }
    @($candidates | Where-Object { [IO.File]::Exists($_) })[0]
}

# OneDrive.exe processes of the signed-in user (owner SID; when Windows does not say: this Windows session).
function Get-OneDriveProcesses {
    param([Parameter(Mandatory)]$User)
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    @(Get-CimInstance -ClassName Win32_Process -Filter "Name='OneDrive.exe'" -ErrorAction Stop | Where-Object {
            $owner = Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid -ErrorAction SilentlyContinue
            if ($owner -and $owner.ReturnValue -eq 0 -and $owner.Sid) { [string]$owner.Sid -eq $User.Sid } else { [int]$_.SessionId -eq $session }
        })
}

# The ONLY folders "Clear browser cache" touches: the named cache folders in each browser profile.
# Cookies, passwords, history, bookmarks, extensions and the rest of the profile are never touched.
#   Home    the folder that says this user has used the browser (missing = the browser is skipped, no error)
#   Places  where profiles live: Base 'Local' = the user's AppData\Local, 'Roaming' = AppData\Roaming;
#           Folders = the cache folders emptied in each profile there
#   Profiles  profile folder names (regex); SideProfiles = also every folder in _side_profiles (Opera)
# Firefox: ONLY AppData\Local\Mozilla\Firefox\Profiles\* - the Roaming profile (passwords, cookies, history,
# bookmarks) is never listed. Opera / Opera GX: profile in Roaming, the HTTP cache in Local; each its own folder.
# Opera and Opera GX share the process name: they are told apart by the folder opera.exe runs from
# (Get-BrowserProcesses); when that folder is not known, both count as open (nothing is cleaned in use).
# The kinds are also an allowlist (ValidateSet) in Clear-BrowserCache - keep the same order and names there.
$ChromiumProfiles = '^(Default|Profile \d+)$'
$ChromiumCache = @('Cache', 'Code Cache', 'GPUCache')
$BrowserInfo = [ordered]@{
    edge    = @{ Name = 'Microsoft Edge'; Process = 'msedge'; Home = @('Local', 'Microsoft\Edge\User Data'); Profiles = $ChromiumProfiles
        Places = @(@{ Base = 'Local'; Path = 'Microsoft\Edge\User Data'; Folders = $ChromiumCache }) }
    chrome  = @{ Name = 'Google Chrome'; Process = 'chrome'; Home = @('Local', 'Google\Chrome\User Data'); Profiles = $ChromiumProfiles
        Places = @(@{ Base = 'Local'; Path = 'Google\Chrome\User Data'; Folders = $ChromiumCache }) }
    firefox = @{ Name = 'Mozilla Firefox'; Process = 'firefox'; Home = @('Local', 'Mozilla\Firefox\Profiles'); Profiles = '.'
        Places = @(@{ Base = 'Local'; Path = 'Mozilla\Firefox\Profiles'; Folders = @('cache2', 'startupCache') }) }
    opera   = @{ Name = 'Opera'; Process = 'opera'; Home = @('Roaming', 'Opera Software\Opera Stable'); Profiles = $ChromiumProfiles; SideProfiles = $true
        Places = @(@{ Base = 'Local'; Path = 'Opera Software\Opera Stable'; Folders = @('Cache', 'System Cache') }
                   @{ Base = 'Roaming'; Path = 'Opera Software\Opera Stable'; Folders = @('Code Cache', 'GPUCache') }) }
    operagx = @{ Name = 'Opera GX'; Process = 'opera'; Home = @('Roaming', 'Opera Software\Opera GX Stable'); Profiles = $ChromiumProfiles; SideProfiles = $true
        Places = @(@{ Base = 'Local'; Path = 'Opera Software\Opera GX Stable'; Folders = @('Cache', 'System Cache') }
                   @{ Base = 'Roaming'; Path = 'Opera Software\Opera GX Stable'; Folders = @('Code Cache', 'GPUCache') }) }
    brave   = @{ Name = 'Brave'; Process = 'brave'; Home = @('Local', 'BraveSoftware\Brave-Browser\User Data'); Profiles = $ChromiumProfiles
        Places = @(@{ Base = 'Local'; Path = 'BraveSoftware\Brave-Browser\User Data'; Folders = $ChromiumCache }) }
}

# The user's AppData\Local ('Local') or AppData\Roaming ('Roaming'), or $null.
function Get-BrowserBaseFolder {
    param([Parameter(Mandatory)][ValidateSet('Local', 'Roaming')][string]$Base, [Parameter(Mandatory)]$User)
    Get-UserShellFolder -User $User -Name $(if ($Base -eq 'Local') { 'Local AppData' } else { 'AppData' })
}

# The browser's home folder of the signed-in user, or $null when this user never used the browser.
function Get-BrowserDataFolder {
    param([Parameter(Mandatory)][ValidateScript({ $BrowserInfo.Contains($_) })][string]$Kind, [Parameter(Mandatory)]$User)
    $base = Get-BrowserBaseFolder -Base $BrowserInfo[$Kind].Home[0] -User $User
    if (-not $base) { return $null }
    $folder = Join-Path $base $BrowserInfo[$Kind].Home[1]
    if ([IO.Directory]::Exists($folder)) { $folder } else { $null }
}

function Get-BrowserCacheRoots {
    param([Parameter(Mandatory)][ValidateScript({ $BrowserInfo.Contains($_) })][string]$Kind, [Parameter(Mandatory)]$User)
    $info = $BrowserInfo[$Kind]
    if (-not (Get-BrowserDataFolder -Kind $Kind -User $User)) { return }
    foreach ($place in $info.Places) {
        $base = Get-BrowserBaseFolder -Base $place.Base -User $User
        if (-not $base) { continue }
        $data = Join-Path $base $place.Path
        if (-not [IO.Directory]::Exists($data)) { continue }
        $profiles = @((New-Object IO.DirectoryInfo $data).GetDirectories() | Where-Object { $_.Name -match $info.Profiles -and $_.Name -ne '_side_profiles' })
        $side = Join-Path $data '_side_profiles'
        if ($info.SideProfiles -and [IO.Directory]::Exists($side)) { $profiles += @((New-Object IO.DirectoryInfo $side).GetDirectories()) }
        foreach ($profileDir in $profiles) {
            foreach ($name in $place.Folders) {
                $full = [IO.Path]::GetFullPath((Join-Path $profileDir.FullName $name)).TrimEnd('\')
                # the folder itself and every folder up to the user's AppData\Local (or \Roaming) must be real folders
                if ([IO.Directory]::Exists($full) -and (Test-NoLinkOnPath -Path (Join-Path $full 'x') -Roots @($base))) { $full }
            }
        }
    }
}

# Bytes per browser for the scan and the choice dialog: @{ edge; chrome; ... } ($null = not used by this user).
function Measure-BrowserCache {
    param($User = (Get-SignedInUser))
    $sizes = [ordered]@{}
    foreach ($kind in $BrowserInfo.Keys) {
        $sizes[$kind] = if (Get-BrowserDataFolder -Kind $kind -User $User) { [long](Measure-FolderBytes -Roots @(Get-BrowserCacheRoots -Kind $kind -User $User)) } else { $null }
    }
    [pscustomobject]$sizes
}

# Install folders of Opera / Opera GX from the Uninstall entries: @{ <folder> = 'opera' | 'operagx' }.
# DisplayName "Opera Stable <version>" / "Opera GX Stable <version>", InstallLocation = the folder of opera.exe.
function Get-OperaInstallFolders {
    $folders = @{}
    foreach ($root in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall') {
        foreach ($key in @(Get-ChildItem -Path $root -ErrorAction SilentlyContinue)) {
            $name = [string]$key.GetValue('DisplayName'); $location = [string]$key.GetValue('InstallLocation')
            $kind = if ($name -match '^Opera GX') { 'operagx' } elseif ($name -match '^Opera Stable') { 'opera' } else { $null }
            if (-not $kind -or -not $location) { continue }
            try { $folders[[IO.Path]::GetFullPath($location).TrimEnd('\')] = $kind } catch { }
        }
    }
    $folders
}

# 'opera' / 'operagx' for the opera.exe at $Path, $null = not known. The folder of the exe (or its parent, when the
# exe sits in a version folder such as 139.0.6053.38): an Uninstall InstallLocation first, else the default
# folder names "Opera GX" / "Opera" (%LOCALAPPDATA%\Programs\...). Pure apart from GetFullPath.
function Get-OperaKindFromPath {
    param([string]$Path, [hashtable]$InstallFolders = @{})
    if (-not $Path) { return $null }
    try { $dir = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($Path)) } catch { return $null }
    if (-not $dir) { return $null }
    $dir = $dir.TrimEnd('\')
    $candidates = @($dir)
    if ([IO.Path]::GetFileName($dir) -match '^\d+(\.\d+)+$') { $candidates += ([IO.Path]::GetDirectoryName($dir)).TrimEnd('\') }
    foreach ($folder in $candidates) {
        if ($InstallFolders.ContainsKey($folder)) { return $InstallFolders[$folder] }
        switch ([IO.Path]::GetFileName($folder)) { 'Opera GX' { return 'operagx' } 'Opera' { return 'opera' } }
    }
    $null
}

# Full path of a process's exe, or $null when Windows does not say (no rights, the process ended).
function Get-BrowserProcessPath {
    param($Process)
    $path = $null
    try { $path = [string]$Process.Path } catch { }
    if (-not $path -and $Process.Id) {
        try { $path = [string](Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$([int]$Process.Id)" -ErrorAction Stop).ExecutablePath } catch { }
    }
    $path
}

# The browser of THIS Windows session (the user at the screen): Edge also runs without a window (startup boost).
# Opera and Opera GX share opera.exe: a process counts for the one whose folder it runs from; a process whose folder
# is not known counts for BOTH (never clean a cache that may be in use).
function Get-BrowserProcesses {
    param([Parameter(Mandatory)][ValidateScript({ $BrowserInfo.Contains($_) })][string]$Kind)
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $all = @(Get-Process -Name $BrowserInfo[$Kind].Process -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session })
    if ($Kind -notin 'opera', 'operagx' -or -not $all.Count) { return $all }
    $folders = Get-OperaInstallFolders
    @($all | Where-Object { $owner = Get-OperaKindFromPath -Path (Get-BrowserProcessPath -Process $_) -InstallFolders $folders; -not $owner -or $owner -eq $Kind })
}

# The browsers open in this Windows session, in $BrowserInfo order (the choice dialog and the check before the run).
function Get-RunningBrowserKinds {
    foreach ($kind in $BrowserInfo.Keys) { if (@(Get-BrowserProcesses -Kind $kind).Count) { $kind } }
}
