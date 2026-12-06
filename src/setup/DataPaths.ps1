<#
    Where PC Scanner keeps its data (1.2, item 3a). Two kinds of copy, told by where the app folder is:

      portable   anywhere but Program Files (a USB stick, Downloads, a project folder): next to the app, as always
      installed  under Program Files: NOTHING is written into the app folder -
                   %ProgramData%\PCScanner\            acknowledged.json, startup-changes.json    the PC; only
                                                                                                    Administrators write
                   %ProgramData%\PCScanner\guardian\   guardian-state.json, guardian-open.json    the guardian writes
                                                                                                    them without rights
                   %LOCALAPPDATA%\PCScanner\           settings.json, reports\, logs\             each user

    The machine folder is trusted only when Administrators, SYSTEM or TrustedInstaller own it and nobody else may
    write to it: %ProgramData% lets ANY user create a folder there, so a user who made "PCScanner" first could plant an
    acknowledged.json that hides findings from the administrator. So:
      - only PC Scanner with Administrator rights creates it, in one step with its ACL (owner Administrators; SYSTEM and
        Administrators full control, Users read; nothing inherited from %ProgramData%; guardian\ also Users: modify);
      - one that exists but is not trusted is repaired by PC Scanner with rights (owner and ACL), and its data files a
        non-administrator owns (or may write) are moved aside as *.untrusted-<date>, never read;
      - without rights (view-only, the guardian) it is never created or repaired, and from a folder that is not trusted
        nothing is read or written: an accepted finding is then simply not accepted - nothing is hidden;
      - the guardian without its folder keeps its state in its own %LOCALAPPDATA%\PCScanner\guardian.
    Data files are only ever read as JSON, never run. The decisions (first block) are pure: tests\DataPaths.Tests.ps1.
#>

$script:DataFolderName = 'PCScanner'
# Who may own and write the machine folder: Administrators, SYSTEM, TrustedInstaller.
$script:DataTrustedSids = @('S-1-5-32-544', 'S-1-5-18', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
$script:DataUsersSid = 'S-1-5-32-545'
# Rights that let a holder change what is in a folder or file (or its permissions): write / append / create files and
# folders, write (extended) attributes, delete (a child), change permissions, take ownership, generic write / all.
$script:DataWriteRights = 0x2 -bor 0x4 -bor 0x10 -bor 0x40 -bor 0x100 -bor 0x10000 -bor 0x40000 -bor 0x80000 -bor 0x40000000 -bor 0x10000000

# ============================================================================
#  Decisions (pure)
# ============================================================================
# The Program Files folders of this Windows (64-bit and 32-bit), from Windows itself - never from the environment.
function Get-ProgramFilesRoots {
    @([Environment]::GetFolderPath('ProgramFiles'), [Environment]::GetFolderPath('ProgramFilesX86')) | Where-Object { $_ } | Select-Object -Unique
}

# 'installed' when the app folder is INSIDE a Program Files folder (whole folder names: "C:\Program Files Evil" is not;
# ".." is resolved first), else 'portable'.
function Get-AppInstallKind {
    param([Parameter(Mandatory)][string]$AppRoot, [string[]]$ProgramFiles = @(Get-ProgramFilesRoots))
    try { $full = [IO.Path]::GetFullPath($AppRoot).TrimEnd('\') + '\' } catch { return 'portable' }
    foreach ($root in @($ProgramFiles | Where-Object { $_ })) {
        $base = [IO.Path]::GetFullPath($root).TrimEnd('\') + '\'
        if ($full.Length -gt $base.Length -and $full.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) { return 'installed' }
    }
    'portable'
}

# The seven places PC Scanner writes to. Portable: next to the app, exactly as before. Installed: see the header;
# -GuardianShared = the machine folder is trusted and has its guardian\ folder (else the user's own).
function Get-DataPaths {
    param([Parameter(Mandatory)][string]$AppRoot, [ValidateSet('portable', 'installed')][string]$Kind = 'portable',
        [string]$MachineRoot, [string]$UserRoot, [bool]$GuardianShared = $false)
    if ($Kind -eq 'portable') {
        return @{
            Settings        = [IO.Path]::Combine($AppRoot, 'settings.json')
            StartupChanges  = [IO.Path]::Combine($AppRoot, 'startup-changes.json')
            Acknowledged    = [IO.Path]::Combine($AppRoot, 'acknowledged.json')
            GuardianRequest = [IO.Path]::Combine($AppRoot, 'guardian-open.json')
            GuardianState   = [IO.Path]::Combine($AppRoot, 'guardian-state.json')
            Logs            = [IO.Path]::Combine($AppRoot, 'logs')
            Reports         = [IO.Path]::Combine($AppRoot, 'reports')
        }
    }
    $guardian = if ($GuardianShared) { [IO.Path]::Combine($MachineRoot, 'guardian') } else { [IO.Path]::Combine($UserRoot, 'guardian') }
    @{
        Settings        = [IO.Path]::Combine($UserRoot, 'settings.json')
        StartupChanges  = [IO.Path]::Combine($MachineRoot, 'startup-changes.json')
        Acknowledged    = [IO.Path]::Combine($MachineRoot, 'acknowledged.json')
        GuardianRequest = [IO.Path]::Combine($guardian, 'guardian-open.json')
        GuardianState   = [IO.Path]::Combine($guardian, 'guardian-state.json')
        Logs            = [IO.Path]::Combine($UserRoot, 'logs')
        Reports         = [IO.Path]::Combine($UserRoot, 'reports')
    }
}

<#
    May this folder (or file) be trusted? -View: Owner (a SID) and Rules (@{ Sid; Rights; Allow }), as Get-DataAclView
    reads them. Trusted = owned by Administrators / SYSTEM / TrustedInstaller, and no Allow rule gives anyone else a
    right to change it. -AllowUsersWrite: the guardian's folder, where Users may write on purpose.
#>
function Test-DataFolderTrusted {
    param($View, [switch]$AllowUsersWrite)
    if (-not $View -or -not $View.Owner) { return $false }
    if ($script:DataTrustedSids -notcontains [string]$View.Owner) { return $false }
    foreach ($rule in @($View.Rules | Where-Object { $_ -and $_.Allow })) {
        $sid = [string]$rule.Sid
        if ($script:DataTrustedSids -contains $sid) { continue }
        if ($AllowUsersWrite -and $sid -eq $script:DataUsersSid) { continue }
        if (([int64]$rule.Rights -band $script:DataWriteRights) -ne 0) { return $false }
    }
    $true
}

# ============================================================================
#  Reading and making the folders (side effects; each one small, so tests can stand in for it)
# ============================================================================
# Owner and rules of a folder or file as SIDs; $null when it cannot be read.
function Get-DataAclView {
    param([Parameter(Mandatory)][string]$Path)
    try {
        $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
        [pscustomobject]@{
            Owner = [string]$acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
            Rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | ForEach-Object {
                    [pscustomobject]@{ Sid = [string]$_.IdentityReference.Value; Rights = [int64]$_.FileSystemRights; Allow = ($_.AccessControlType -eq 'Allow') }
                })
        }
    }
    catch { $null }
}

# The machine folder's security: owner Administrators, nothing inherited, SYSTEM / Administrators full control, Users
# read - and, for the guardian's folder, Users modify. Inherited by everything made inside.
function New-DataFolderSecurity {
    param([switch]$Guardian)
    $sid = { param($Value) New-Object Security.Principal.SecurityIdentifier $Value }
    $inherit = [Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    $none = [Security.AccessControl.PropagationFlags]::None
    $security = New-Object Security.AccessControl.DirectorySecurity
    $security.SetOwner((& $sid 'S-1-5-32-544'))
    $security.SetAccessRuleProtection($true, $false)
    foreach ($owner in 'S-1-5-18', 'S-1-5-32-544') {
        $security.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule((& $sid $owner), 'FullControl', $inherit, $none, 'Allow')))
    }
    $users = if ($Guardian) { 'Modify' } else { 'ReadAndExecute' }
    $security.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule((& $sid $script:DataUsersSid), $users, $inherit, $none, 'Allow')))
    , $security
}

# Makes a folder with its security in ONE step (no moment in which another user could take it).
function New-DataFolder {
    param([Parameter(Mandatory)][string]$Path, [switch]$Guardian)
    [void][IO.Directory]::CreateDirectory($Path, (New-DataFolderSecurity -Guardian:$Guardian))
}

# Puts PC Scanner's security on a folder that exists (owner and rules).
function Set-DataFolderSecurity {
    param([Parameter(Mandatory)][string]$Path, [switch]$Guardian)
    [IO.Directory]::SetAccessControl($Path, (New-DataFolderSecurity -Guardian:$Guardian))
}

# A data file that cannot be trusted: renamed aside, never read, never deleted (it is left for the person to look at).
function Move-DataFileAside {
    param([Parameter(Mandatory)][string]$Path)
    $aside = '{0}.untrusted-{1}' -f $Path, (Get-Date).ToString('yyyyMMdd-HHmmss', [Globalization.CultureInfo]::InvariantCulture)
    Move-Item -LiteralPath $Path -Destination $aside -ErrorAction Stop
    $aside
}

<#
    The machine folder, as PC Scanner WITH Administrator rights leaves it at its start (installed copy only):
      created   it was missing: made with its security, with guardian\
      trusted   it was there and may be trusted (guardian\ made if missing)
      repaired  it was not trusted: owner and rules set again; its data files a non-administrator owns or may write
                moved aside (*.untrusted-<date>)
      untrusted it could not be made or repaired: nothing in it is read or written
#>
function Initialize-MachineDataFolder {
    param([Parameter(Mandatory)][string]$Root)
    $guardian = Join-Path $Root 'guardian'
    $files = @('acknowledged.json', 'startup-changes.json' | ForEach-Object { Join-Path $Root $_ })
    try {
        if (-not (Test-Path -LiteralPath $Root -PathType Container)) {
            New-DataFolder -Path $Root
            New-DataFolder -Path $guardian -Guardian
            Write-Log "Data: made $Root (PC Scanner's data of this PC, written by Administrators only)."
            return 'created'
        }
        $state = 'trusted'
        if (-not (Test-DataFolderTrusted -View (Get-DataAclView -Path $Root))) {
            Set-DataFolderSecurity -Path $Root
            if (-not (Test-DataFolderTrusted -View (Get-DataAclView -Path $Root))) { throw 'its owner or permissions could not be set' }
            Write-Log -Level WARN -Message "Data: $Root was not safe (made or changed by an account without Administrator rights) - its owner and permissions were set again."
            $state = 'repaired'
        }
        foreach ($file in @($files | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })) {
            if (-not (Test-DataFolderTrusted -View (Get-DataAclView -Path $file))) {
                $aside = Move-DataFileAside -Path $file
                Write-Log -Level WARN -Message "Data: $file was made or may be changed by an account without Administrator rights - not used, moved aside to $aside."
                $state = 'repaired'
            }
        }
        if (-not (Test-Path -LiteralPath $guardian -PathType Container)) { New-DataFolder -Path $guardian -Guardian }
        elseif ($state -eq 'repaired') { Set-DataFolderSecurity -Path $guardian -Guardian }
        $state
    }
    catch {
        Write-Log -Level WARN -Message "Data: $Root cannot be used safely ($($_.Exception.Message)) - accepted findings and switched-off startup items are not read or written until it is fixed."
        'untrusted'
    }
}

# Without rights: may the machine folder be read? Missing = yes (there is nothing in it); there = only when trusted.
function Test-MachineDataReadable {
    param([Parameter(Mandatory)][string]$Root)
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) { return $true }
    Test-DataFolderTrusted -View (Get-DataAclView -Path $Root)
}

<#
    Data an installed copy finds NEXT TO ITSELF (an unpacked portable release put into Program Files): moved once to its
    new place - each file only when nothing is there yet (what is there is never overwritten: the old one stays and the
    log says so). Only with Administrator rights, only for an installed copy. Returns what was moved.
#>
function Move-AppFolderData {
    param([Parameter(Mandatory)][string]$AppRoot, [Parameter(Mandatory)][hashtable]$Paths)
    $moved = New-Object Collections.Generic.List[string]
    $pairs = @(
        @{ From = 'settings.json'; To = $Paths.Settings }, @{ From = 'acknowledged.json'; To = $Paths.Acknowledged },
        @{ From = 'startup-changes.json'; To = $Paths.StartupChanges }, @{ From = 'guardian-state.json'; To = $Paths.GuardianState },
        @{ From = 'guardian-open.json'; To = $Paths.GuardianRequest })
    foreach ($folder in @(@{ From = 'logs'; To = $Paths.Logs }, @{ From = 'reports'; To = $Paths.Reports })) {
        $old = Join-Path $AppRoot $folder.From
        if (-not (Test-Path -LiteralPath $old -PathType Container)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $old -File -ErrorAction SilentlyContinue)) {
            $pairs += @{ From = (Join-Path $folder.From $file.Name); To = (Join-Path $folder.To $file.Name) }
        }
    }
    foreach ($pair in $pairs) {
        $old = Join-Path $AppRoot $pair.From
        if (-not $pair.To -or -not (Test-Path -LiteralPath $old -PathType Leaf)) { continue }
        if (Test-Path -LiteralPath $pair.To) { Write-Log -Level WARN -Message "Data: $old not moved - $($pair.To) is there already (both kept)."; continue }
        try {
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $pair.To))
            Move-Item -LiteralPath $old -Destination $pair.To -ErrorAction Stop
            $moved.Add($pair.From)
        }
        catch { Write-Log -Level WARN -Message "Data: $old could not be moved to $($pair.To): $($_.Exception.Message)" }
    }
    if ($moved.Count) { Write-Log "Data: moved out of the app folder: $($moved -join ', ')." }
    @($moved)
}

<#
    The data paths of this copy, from what is on disk now (no change to the PC except the user's own folder of an
    installed copy, made when missing). Sets $script:MachineDataTrusted: $false = nothing of the machine folder is
    read or written (Read-Acknowledgements, Get-StartupChanges and their saves ask Test-MachineDataUsable).
#>
function Resolve-DataPaths {
    param([string]$AppRoot = $script:AppRoot, [string]$Kind = (Get-AppInstallKind -AppRoot $AppRoot))
    $script:InstallKind = $Kind
    if ($Kind -ne 'installed') {
        $script:MachineDataTrusted = $true
        return Get-DataPaths -AppRoot $AppRoot -Kind portable
    }
    $machine = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) $script:DataFolderName
    $user = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) $script:DataFolderName
    $script:MachineDataTrusted = [bool](Test-MachineDataReadable -Root $machine)
    $shared = $script:MachineDataTrusted -and (Test-Path -LiteralPath (Join-Path $machine 'guardian') -PathType Container)
    $paths = Get-DataPaths -AppRoot $AppRoot -Kind installed -MachineRoot $machine -UserRoot $user -GuardianShared $shared
    foreach ($folder in @($user, (Split-Path -Parent $paths.GuardianState) | Select-Object -Unique)) {
        if ($folder.StartsWith($user, [StringComparison]::OrdinalIgnoreCase)) { try { [void][IO.Directory]::CreateDirectory($folder) } catch { } }
    }
    $paths
}

# Puts the data paths into $script:Paths (at load, and again after the machine folder was made at the start).
function Set-DataPaths {
    param([Parameter(Mandatory)][hashtable]$Paths)
    foreach ($key in $Paths.Keys) { $script:Paths[$key] = $Paths[$key] }
}

# Accepted findings and switched-off startup items may be read / saved: a portable copy always; an installed copy only
# from a trusted machine folder.
function Test-MachineDataUsable { [bool]($script:InstallKind -ne 'installed' -or $script:MachineDataTrusted) }

# At the start of PC Scanner (not the guardian, not the demo): an installed copy WITH Administrator rights makes or
# repairs its machine folder and moves data it finds next to itself; then the paths are read again.
function Initialize-DataFolders {
    param([bool]$IsAdmin = (Test-IsAdmin))
    if ($script:InstallKind -ne 'installed' -or $script:DemoMode -or -not $IsAdmin) { return }
    $machine = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) $script:DataFolderName
    $state = Initialize-MachineDataFolder -Root $machine
    Set-DataPaths -Paths (Resolve-DataPaths)
    if ($state -eq 'untrusted') { $script:MachineDataTrusted = $false; return }
    [void](Move-AppFolderData -AppRoot $script:AppRoot -Paths $script:Paths)
}
