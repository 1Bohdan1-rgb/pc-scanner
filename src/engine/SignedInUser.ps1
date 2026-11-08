<#
    The user signed in at the screen. Shared by every check and fix that reads per-user settings
    (mapped drives, proxy, temporary profile, AutoPlay, screen saver).
    PC Scanner runs elevated, and the elevation can use ANOTHER administrator account: HKCU then belongs to
    that administrator. Get-SignedInUser finds the person at the screen and their registry hive:
    1. the owner of explorer.exe, this Windows session first (an elevated window runs in the session of
    the person at the screen)
    2. Win32_ComputerSystem.UserName (the console user), translated to its SID
    3. the account PC Scanner runs as (nobody else is signed in, or their hive is not loaded)
    PRIVACY: only the SID, and it never leaves the background worker: collectors return Source / OtherUser
    only. The user name is never kept (explorer's owner is asked for its SID; the console name is translated
    to its SID and dropped). Hide-UserSid removes SIDs from error messages before they leave a collector.

    Loaded before every background job (Start-BackgroundJob) and in the window. Reads only.
#>

$SidPattern = 'S-1-(?:5-21|12-1)(?:-\d+){2,}'

function Hide-UserSid {
    param([string]$Text)
    if (-not $Text) { return $Text }
    [regex]::Replace($Text, $SidPattern, '<user>')
}

# Error messages leave a collector without SIDs and without paths ('C:\Users\<name>\...', '\\server\share'):
# a path can contain the user name or a file name.
function Hide-UserText {
    param([string]$Text)
    if (-not $Text) { return $Text }
    $text = Hide-UserSid $Text
    $text = [regex]::Replace($text, '(?<![\w\\])\\\\[^\s''"]+', '<path>')
    [regex]::Replace($text, '\b[A-Za-z]:\\[^''"\r\n]*', '<path>')
}

# Pure: which account is "the user at the screen". -HiveExists says whether HKU\<sid> is loaded.
function Resolve-SignedInUser {
    param([string]$ExplorerSid, [string]$ConsoleSid, [Parameter(Mandatory)][string]$ProcessSid, [scriptblock]$HiveExists = { $true })
    foreach ($candidate in @(@{ Sid = $ExplorerSid; Source = 'explorer' }, @{ Sid = $ConsoleSid; Source = 'console' })) {
        if ($candidate.Sid -and $candidate.Sid -match '^S-1-[\d-]+$' -and (& $HiveExists $candidate.Sid)) {
            return [pscustomobject]@{ Sid = $candidate.Sid; Source = $candidate.Source; IsProcessUser = $candidate.Sid -eq $ProcessSid; Hive = "Registry::HKEY_USERS\$($candidate.Sid)" }
        }
    }
    [pscustomobject]@{ Sid = $ProcessSid; Source = 'process'; IsProcessUser = $true; Hive = 'HKCU:' }
}

# SID of the owner of explorer.exe (GetOwnerSid: the name is never asked for), this Windows session first.
function Get-ExplorerOwnerSid {
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $explorers = @(Get-CimInstance -ClassName Win32_Process -Filter "Name='explorer.exe'" -ErrorAction Stop | Sort-Object { [int]([int]$_.SessionId -ne $session) })
    foreach ($process in $explorers) {
        $owner = Invoke-CimMethod -InputObject $process -MethodName GetOwnerSid -ErrorAction SilentlyContinue
        if ($owner -and $owner.ReturnValue -eq 0 -and $owner.Sid) { return [string]$owner.Sid }
    }
    $null
}

# SID of the user signed in at the screen (Win32_ComputerSystem.UserName). The name is only translated
# to its SID, never kept. $null when nobody is signed in at the console (e.g. only a Remote Desktop session).
function Get-ConsoleUserSid {
    param([string]$ConsoleUser)
    if (-not $ConsoleUser) { return $null }
    try { (New-Object Security.Principal.NTAccount $ConsoleUser).Translate([Security.Principal.SecurityIdentifier]).Value } catch { $null }
}

# @{ Sid; Source = explorer | console | process; IsProcessUser; Hive }. Never throws.
function Get-SignedInUser {
    $processSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $explorerSid = try { Get-ExplorerOwnerSid } catch { $null }
    $consoleSid = $null
    if (-not $explorerSid) {
        $consoleSid = try { Get-ConsoleUserSid -ConsoleUser ([string](Get-CimInstance -ClassName Win32_ComputerSystem -Property UserName -ErrorAction Stop).UserName) } catch { $null }
    }
    Resolve-SignedInUser -ExplorerSid $explorerSid -ConsoleSid $consoleSid -ProcessSid $processSid -HiveExists { param($Sid) Test-Path -LiteralPath "Registry::HKEY_USERS\$Sid" }
}

# One registry value, or $null when the key or the value does not exist. A binary / multi-string value comes
# back as ONE array (PowerShell would otherwise unroll it, and a byte[] would arrive as object[]).
function Get-RegistryValue {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name)
    $value = $null
    try { $value = (Get-Item -LiteralPath $Path -ErrorAction Stop).GetValue($Name) } catch { }   # assigned inside: "$x = try {...}" unrolls too
    if ($value -is [array]) { return , $value }
    $value
}

# One value from the signed-in user's registry (-SubKey below their hive).
function Get-UserRegValue {
    param([Parameter(Mandatory)]$User, [Parameter(Mandatory)][string]$SubKey, [Parameter(Mandatory)][string]$Name)
    Get-RegistryValue -Path "$($User.Hive)\$SubKey" -Name $Name
}

# ---------- the signed-in user's folders (OneDrive, Office / Teams, browsers) ----------
# Their profile folder: ProfileList\<SID>\ProfileImagePath, or this process's own when it is the same account.
function Get-UserProfilePath {
    param([Parameter(Mandatory)]$User)
    if ($User.IsProcessUser) { return [Environment]::GetFolderPath('UserProfile') }
    $path = [string](Get-RegistryValue -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$($User.Sid)" -Name 'ProfileImagePath')
    if ($path) { [Environment]::ExpandEnvironmentVariables($path).TrimEnd('\') } else { $null }
}

# Windows' default place of each folder below the profile (used when "User Shell Folders" has no value).
$UserShellFolderDefaults = @{
    'Desktop' = 'Desktop'; 'Personal' = 'Documents'; 'My Pictures' = 'Pictures'; 'My Music' = 'Music'; 'My Video' = 'Videos'
    'Favorites' = 'Favorites'; 'Local AppData' = 'AppData\Local'; 'AppData' = 'AppData\Roaming'
    'Startup' = 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup'
    '{374DE290-123F-4565-9164-39C4925E467B}' = 'Downloads'
}

# One folder of the signed-in user ('Desktop', 'Personal' = Documents, 'Local AppData', ...) from THEIR "User Shell
# Folders", read unexpanded: %USERPROFILE% is their profile, not the administrator's. A value that still needs another
# account's variables falls back to Windows' default place in their profile. $null when the profile is not known.
function Get-UserShellFolder {
    param([Parameter(Mandatory)]$User, [Parameter(Mandatory)][string]$Name)
    $profilePath = Get-UserProfilePath -User $User
    if (-not $profilePath) { return $null }
    $raw = $null
    try { $raw = [string](Get-Item -LiteralPath "$($User.Hive)\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders" -ErrorAction Stop).GetValue($Name, $null, 'DoNotExpandEnvironmentNames') } catch { }
    if ($raw) {
        $path = [regex]::Replace($raw, '%USERPROFILE%', $profilePath.Replace('$', '$$'), 'IgnoreCase')
        if ($path -match '%[^%]+%') { $path = if ($User.IsProcessUser) { [Environment]::ExpandEnvironmentVariables($path) } else { $null } }
        if ($path) { try { return [IO.Path]::GetFullPath($path).TrimEnd('\') } catch { } }
    }
    if ($UserShellFolderDefaults.ContainsKey($Name)) { return Join-Path $profilePath $UserShellFolderDefaults[$Name] }
    $null
}

# A registry path in the current user's hive -> the same path in this user's hive.
function Resolve-UserRegistryPath {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$User)
    if ($Path.StartsWith('HKCU:', [StringComparison]::OrdinalIgnoreCase)) { return $User.Hive + $Path.Substring(5) }
    $Path
}

# HKCU\Software\Classes is a separate hive for another account: HKU\<SID>_Classes.
function Get-UserClassesPath {
    param([Parameter(Mandatory)]$User)
    if ($User.Hive -eq 'HKCU:') { return 'HKCU:\Software\Classes' }
    "Registry::HKEY_USERS\$($User.Sid)_Classes"
}

# The Startup folder of this user; the all-users one belongs to no one account.
function Get-StartupFolderPath {
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)]$User)
    if ($Folder -eq 'Startup') { return Get-UserShellFolder -User $User -Name 'Startup' }
    [Environment]::GetFolderPath($Folder)
}
