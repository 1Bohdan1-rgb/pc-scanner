<#
    Data collection for the "Office apps: Outlook and Teams" check. Read-only, BACKGROUND worker.
    Uses src\engine, so the Teams cache folders measured here are exactly the ones
    "Clear Teams cache" may empty (Get-TeamsCacheRoots), and Outlook is found the same way (Get-OutlookExePath).
    Per-user data (Outlook profiles, data files, add-ins, Teams) is read for the user signed in at the screen
    (Get-SignedInUser: their HKU\<SID> hive and folders), not for the administrator PC Scanner may run as.

    PRIVACY: what leaves this file are numbers, versions, yes / no and add-in names. Never e-mail addresses,
    profile or account names, data file names or paths (they contain the user name), or credential targets.
#>

# Office Click-to-Run (Microsoft 365 / Office 2019+), else an MSI Office found by its program files.
function Get-OfficeInstall {
    $c2r = try { Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' -ErrorAction Stop } catch { $null }
    $policy = try { [string](Get-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\office\16.0\common\officeupdate' -Name updatebranch -ErrorAction Stop).updatebranch } catch { $null }
    if ($c2r -and $c2r.VersionToReport) {
        $channelUrl = @([string]$c2r.UpdateChannel, [string]$c2r.CDNBaseUrl) | Where-Object { $_ -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}' } | Select-Object -First 1
        return [pscustomobject]@{
            Installed = $true; ClickToRun = $true; Version = [string]$c2r.VersionToReport; Platform = [string]$c2r.Platform
            Products = @(([string]$c2r.ProductReleaseIds) -split ',' | Where-Object { $_ })
            ChannelId = $(if ($channelUrl -and $channelUrl -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') { $Matches[1].ToLower() } else { $null })
            PolicyBranch = $policy
            UpdatesEnabled = $(if ($null -ne $c2r.UpdatesEnabled) { [string]$c2r.UpdatesEnabled -ne 'False' } else { $true })
        }
    }
    $exe = Get-OutlookExePath
    if (-not $exe) {
        $root = try { [string](Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Office\16.0\Common\InstallRoot' -Name Path -ErrorAction Stop).Path } catch { $null }
        if ($root -and [IO.File]::Exists((Join-Path $root 'WINWORD.EXE'))) { $exe = Join-Path $root 'WINWORD.EXE' }
    }
    if (-not $exe) { return [pscustomobject]@{ Installed = $false; ClickToRun = $false } }
    [pscustomobject]@{
        Installed = $true; ClickToRun = $false; Version = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe).ProductVersion
        Platform = $null; Products = @(); ChannelId = $null; PolicyBranch = $policy; UpdatesEnabled = $true
    }
}

# Number of mail profiles only - profile names are often e-mail addresses. Read for the user at the screen.
function Get-OutlookProfileCount {
    param([Parameter(Mandatory)]$User)
    $count = 0
    foreach ($version in '16.0', '15.0') {
        $key = "$($User.Hive)\Software\Microsoft\Office\$version\Outlook\Profiles"
        if (Test-Path -LiteralPath $key) { $count += @(Get-ChildItem -LiteralPath $key -ErrorAction Stop).Count }
    }
    $count
}

# OST / PST files in Outlook's default places of the user at the screen (top level only): type and size, never
# the name or path.
function Get-OutlookDataFiles {
    param([Parameter(Mandatory)]$User)
    $local = Get-UserShellFolder -User $User -Name 'Local AppData'
    $documents = Get-UserShellFolder -User $User -Name 'Personal'
    $profilePath = Get-UserProfilePath -User $User
    $folders = @(
        $(if ($local) { Join-Path $local 'Microsoft\Outlook' })
        $(if ($documents) { Join-Path $documents 'Outlook Files' })
        $(if ($profilePath) { Join-Path $profilePath 'Documents\Outlook Files' })
    ) | Where-Object { $_ } | ForEach-Object { [IO.Path]::GetFullPath($_).TrimEnd('\') } | Select-Object -Unique
    $seen = @{}
    foreach ($folder in $folders) {
        if (-not [IO.Directory]::Exists($folder)) { continue }
        foreach ($file in (New-Object IO.DirectoryInfo $folder).GetFiles()) {
            $kind = $file.Extension.TrimStart('.').ToLower()
            if ($kind -notin 'ost', 'pst' -or $seen.ContainsKey($file.FullName)) { continue }
            $seen[$file.FullName] = $true
            [pscustomobject]@{ Kind = $kind; Bytes = [long]$file.Length }
        }
    }
}

# One Resiliency\DisabledItems value: DWORD type, DWORD path bytes, DWORD name bytes, path, friendly name (UTF-16).
# Returns the friendly name, else the DLL's file name - never the path, which can contain the user name.
function ConvertFrom-DisabledItem {
    param([byte[]]$Bytes)
    if (-not $Bytes -or $Bytes.Length -lt 12) { return $null }
    $pathLength = [BitConverter]::ToInt32($Bytes, 4)
    $nameLength = [BitConverter]::ToInt32($Bytes, 8)
    if ($pathLength -lt 0 -or $nameLength -lt 0 -or 12 + $pathLength + $nameLength -gt $Bytes.Length) { return $null }
    $path = [Text.Encoding]::Unicode.GetString($Bytes, 12, $pathLength).TrimEnd([char]0)
    $name = [Text.Encoding]::Unicode.GetString($Bytes, 12 + $pathLength, $nameLength).TrimEnd([char]0).Trim()
    if (-not $name -and $path) { $name = [IO.Path]::GetFileName($path.TrimEnd([char]0, '\')) }
    if (-not $name -or $name -match '@|[\\/]') { return $null }        # an address or a path is never shown
    $name
}

function Get-OutlookDisabledAddins {
    param([Parameter(Mandatory)]$User)
    $names = foreach ($version in '16.0', '15.0') {
        $key = "$($User.Hive)\Software\Microsoft\Office\$version\Outlook\Resiliency\DisabledItems"
        if (-not (Test-Path -LiteralPath $key)) { continue }
        $item = Get-Item -LiteralPath $key -ErrorAction Stop
        foreach ($valueName in $item.GetValueNames()) {
            $value = $item.GetValue($valueName)
            if ($value -is [byte[]]) { ConvertFrom-DisabledItem -Bytes $value }
        }
    }
    @($names | Where-Object { $_ } | Select-Object -Unique)
}

# Is Outlook running, and was it started with /safe? Only yes / no leaves this function.
function Get-OutlookRunState {
    $processes = @(Get-CimInstance -ClassName Win32_Process -Filter "Name='OUTLOOK.EXE'" -ErrorAction Stop)
    [pscustomobject]@{
        Running  = [bool]$processes.Count
        SafeMode = [bool](@($processes | Where-Object { [string]$_.CommandLine -match '(^|\s)[/-]safe\b' }).Count)
    }
}

# Office / Microsoft sign-ins in Credential Manager: a COUNT. cmdkey never shows passwords; the target and
# user lines it prints stay inside this function and are dropped right away.
$script:OfficeCredentialPattern = 'MicrosoftOffice|MicrosoftAccount|SSO_POP_|msteams|Microsoft_OC|OneDrive Cached Credential|virtualapp/didlogical|MSOID|OneAuth|Outlook|Teams|Office|microsoftonline|office365|lync|skype'

function Get-OfficeCredentialCount {
    param([string[]]$Lines)
    @($Lines | Where-Object { $_ -match 'target=' } | ForEach-Object {
            # only the target name is compared, without a ":user=..." part (an outlook.com address is not Outlook)
            (($_ -replace '^.*?target=', '') -replace '[:;]?user=.*$', '')
        } | Where-Object { $_ -match $script:OfficeCredentialPattern }).Count
}

# An app package (new Outlook, new Teams) of the user at the screen; another account's needs Administrator rights.
function Get-UserAppxPackage {
    param([Parameter(Mandatory)]$User, [Parameter(Mandatory)][string]$Name)
    if ($User.IsProcessUser) { @(Get-AppxPackage -Name $Name -ErrorAction Stop) } else { @(Get-AppxPackage -Name $Name -User $User.Sid -ErrorAction Stop) }
}

# Everything per user is read for the user signed in at the screen (Get-SignedInUser), except the saved sign-ins:
# cmdkey only lists the vault of the account PC Scanner runs as, so they are not counted for another account.
function Get-OfficeFacts {
    $user = Get-SignedInUser
    $facts = [pscustomobject]@{
        User = [pscustomobject]@{ Source = $user.Source; OtherUser = -not $user.IsProcessUser }
        Office = $null; Outlook = $null; Teams = $null; CredentialCount = $null; Errors = @{}
    }
    try { $facts.Office = Get-OfficeInstall } catch { $facts.Errors['office'] = Hide-UserText $_.Exception.Message }

    $outlook = [pscustomobject]@{ Installed = [bool](Get-OutlookExePath); NewOutlook = $false; ProfileCount = 0; DataFiles = @(); DisabledAddins = @(); Running = $false; SafeMode = $false }
    try { $outlook.NewOutlook = [bool](@(Get-UserAppxPackage -User $user -Name 'Microsoft.OutlookForWindows').Count) } catch { }
    if ($outlook.Installed) {
        try { $outlook.ProfileCount = Get-OutlookProfileCount -User $user } catch { $facts.Errors['profiles'] = Hide-UserText $_.Exception.Message }
        try { $outlook.DataFiles = @(Get-OutlookDataFiles -User $user) } catch { $facts.Errors['datafiles'] = Hide-UserText $_.Exception.Message }
        try {
            $outlook.DisabledAddins = @(Get-OutlookDisabledAddins -User $user)
            $state = Get-OutlookRunState
            $outlook.Running = $state.Running; $outlook.SafeMode = $state.SafeMode
        }
        catch { $facts.Errors['addins'] = Hide-UserText $_.Exception.Message }
    }
    $facts.Outlook = $outlook

    try {
        $new = $null
        try { $new = @(Get-UserAppxPackage -User $user -Name 'MSTeams')[0] } catch { if ($user.IsProcessUser) { throw } }
        $local = Get-UserShellFolder -User $user -Name 'Local AppData'
        # without Administrator rights another account's packages cannot be listed: its package folder still tells
        $newFolder = [bool](-not $user.IsProcessUser -and -not $new -and $local -and [IO.Directory]::Exists((Join-Path $local 'Packages\MSTeams_8wekyb3d8bbwe')))
        $classicFolder = if ($local) { Join-Path $local 'Microsoft\Teams' } else { $null }
        $classic = [bool]($classicFolder -and ([IO.File]::Exists((Join-Path $classicFolder 'current\Teams.exe')) -or [IO.File]::Exists((Join-Path $classicFolder 'Update.exe'))))
        $cache = Measure-TeamsCache -User $user
        $facts.Teams = [pscustomobject]@{
            New = [bool]$new -or $newFolder; NewVersion = $(if ($new) { [string]$new.Version } else { $null }); Classic = $classic
            NewCacheBytes = [long]$cache.newTeams; ClassicCacheBytes = [long]$cache.classicTeams
        }
    }
    catch { $facts.Errors['teams'] = Hide-UserText $_.Exception.Message }

    if ($user.IsProcessUser) {
        try {
            $lines = @(& (Join-Path ([Environment]::SystemDirectory) 'cmdkey.exe') /list 2>$null)
            $facts.CredentialCount = Get-OfficeCredentialCount -Lines $lines
            $lines = $null
        }
        catch { $facts.Errors['credentials'] = Hide-UserText $_.Exception.Message }
    }
    return $facts
}
