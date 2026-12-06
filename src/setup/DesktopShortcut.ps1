<#
    The "PC Scanner" shortcut on the desktop, made once, at the first start, with no question and no window: a line in the
    log says so. It opens "PC Scanner.exe", so it starts PC Scanner exactly as that file does (the same UAC question, and
    view-only mode if it is declined), and it has the app's icon (assets\pcscanner.ico).

    Once means once: settings.json then says desktopShortcut = created (or found, if the one there was already right),
    and a shortcut the person deleted is not made again.

    One shortcut, always of this copy: when a "PC Scanner" shortcut is there at the first start (of an older version,
    of another folder, with the blue icon of v1.0), it is not skipped and no second one is made: that one is turned to
    this folder's "PC Scanner.exe", with the green icon of now. One that already opens it with that icon is left as it is.

    The same "PC Scanner" shortcut goes into the Start menu (the person's Programs folder), once, with its own entry in
    settings.json (startMenuShortcut) and the same rules.

    From v1.0: its shortcut opens "Запустити PC Scanner.bat" of this folder, which 1.1 no longer has. A
    shortcut that opens that old launcher is turned to "PC Scanner.exe", with the icon of now, whatever settings.json
    says - once, since afterwards it opens the .exe. A shortcut to another folder, or to anything else, is left alone.

    Not made when that would break the launcher's promise ("installs nothing, writes only into this folder") or land on
    the wrong desktop - nor for a copy the installer put into Program Files: its shortcuts are the installer's (Start
    menu for everyone, the desktop if ticked), and removing PC Scanner removes them:
      - PC Scanner runs from a USB stick or a network drive: that is someone else's PC
      - view-only or demo mode: they change nothing on this PC
      - the rights came from another account (an administrator's password typed at the UAC question): this process's
        desktop would be that account's, not the desktop of the person at the screen
#>

$script:DesktopShortcutName = 'PC Scanner.lnk'      # the same name in the Start menu

# The launcher next to the app: "PC Scanner.exe" (src\launcher\Launcher.cs). $null when it is not there (in the
# repository it is built by tools\Build-Launcher.ps1, and every release has it).
$script:AppLauncherName = 'PC Scanner.exe'
function Get-AppLauncherPath {
    param([string]$Root = $script:AppRoot)
    $launcher = Join-Path $Root $script:AppLauncherName
    if (Test-Path -LiteralPath $launcher -PathType Leaf) { $launcher }
}

# This account's desktop, wherever it is (also when OneDrive moved it).
function Get-DesktopFolder { [Environment]::GetFolderPath('Desktop') }

# This account's Start menu programs (%APPDATA%\Microsoft\Windows\Start Menu\Programs): no Administrator rights needed.
function Get-StartMenuFolder { [Environment]::GetFolderPath('Programs') }

# Whether a shortcut opens the launcher of v1.0 in this app's folder ("Запустити PC Scanner.bat").
function Test-OldLauncherTarget {
    param([string]$Target, [string]$Root)
    if (-not $Target -or -not $Root) { return $false }
    $folder = Split-Path -Parent $Target
    [bool]($folder -and $folder.TrimEnd('\') -ieq $Root.TrimEnd('\') -and (Split-Path -Leaf $Target) -like '*PC Scanner.bat')
}

# Fixed | Removable | Network | CDRom | Unknown. A UNC path is a network drive.
function Get-AppDriveType {
    param([Parameter(Mandatory)][string]$Root)
    if ($Root.StartsWith('\\')) { return 'Network' }
    try { [string]([IO.DriveInfo]::new([IO.Path]::GetPathRoot($Root)).DriveType) } catch { 'Unknown' }
}

# Pure: whether to make it, and why not. Every fact is a parameter, so each case can be tested.
function Get-DesktopShortcutPlan {
    param(
        [string]$Done, [bool]$Demo, [bool]$ViewOnly, [string]$DriveType, [bool]$SameUser, [bool]$Installed,
        [string]$Desktop, [string]$Launcher, [string]$Icon, [bool]$Exists,
        [bool]$Outdated,     # the shortcut there opens the launcher of v1.0: turned to the .exe
        [bool]$Current       # the shortcut there already opens this launcher, with this icon
    )
    $why = if ($Installed) { 'installed: the installer made its shortcuts' }
    elseif ($Done -and -not ($Exists -and $Outdated)) { 'already done' }
    elseif ($Demo) { 'demo mode' }
    elseif ($ViewOnly) { 'view-only mode' }
    elseif ($DriveType -ne 'Fixed') { "runs from a $($DriveType.ToLowerInvariant()) drive" }
    elseif (-not $SameUser) { 'the rights came from another account' }
    elseif (-not $Desktop) { 'no desktop folder' }
    elseif (-not $Launcher) { 'no launcher next to the app' }
    elseif (-not $Icon) { 'no icon' }
    else { $null }
    if ($why) { return @{ Create = $false; Record = $null; Why = $why; Retarget = $false } }
    if ($Exists -and $Current) { return @{ Create = $false; Record = 'found'; Why = 'there is one already'; Retarget = $false } }
    if ($Exists) { return @{ Create = $true; Record = 'created'; Why = $null; Retarget = $true } }      # brought up to date
    @{ Create = $true; Record = 'created'; Why = $null; Retarget = $false }
}

# Windows' own shortcut object, through its Unicode interface. WScript.Shell is not used: it checks a path in the system's
# ANSI code page and refuses "Запустити PC Scanner.bat", or any folder with Cyrillic in it, on an English Windows.
$script:ShellLinkCode = @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;

namespace PcScanner {
    public static class ShellLink {
        [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
        private class CShellLink { }

        [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("000214F9-0000-0000-C000-000000000046")]
        private interface IShellLinkW {
            void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszFile, int cch, IntPtr pfd, int fFlags);
            void GetIDList(out IntPtr ppidl);
            void SetIDList(IntPtr pidl);
            void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszName, int cch);
            void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string pszName);
            void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszDir, int cch);
            void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string pszDir);
            void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszArgs, int cch);
            void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
            void GetHotkey(out short pwHotkey);
            void SetHotkey(short wHotkey);
            void GetShowCmd(out int piShowCmd);
            void SetShowCmd(int iShowCmd);
            void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszIconPath, int cch, out int piIcon);
            void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
            void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, int dwReserved);
            void Resolve(IntPtr hwnd, int fFlags);
            void SetPath([MarshalAs(UnmanagedType.LPWStr)] string pszFile);
        }

        public const int ShowNormal = 1;

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        private static extern void SHChangeNotify(int wEventId, int uFlags, string dwItem1, IntPtr dwItem2);

        public static void Save(string path, string target, string workingDirectory, string icon, string description, int showCmd) {
            IShellLinkW link = (IShellLinkW)new CShellLink();
            try {
                link.SetPath(target);
                link.SetWorkingDirectory(workingDirectory);
                link.SetIconLocation(icon, 0);
                link.SetDescription(description);
                link.SetShowCmd(showCmd);
                ((IPersistFile)link).Save(path, true);
            }
            finally { Marshal.ReleaseComObject(link); }
            // Explorer shows the new icon now, not the one it kept for this shortcut (SHCNE_UPDATEITEM, SHCNF_PATHW)
            try { SHChangeNotify(0x00002000, 0x0005, path, IntPtr.Zero); } catch { }
        }

        // target, working folder, icon, icon index, show command: for tests and for the log
        public static string[] Read(string path) {
            IShellLinkW link = (IShellLinkW)new CShellLink();
            try {
                ((IPersistFile)link).Load(path, 0);
                StringBuilder target = new StringBuilder(1024), folder = new StringBuilder(1024), icon = new StringBuilder(1024);
                int index, show;
                link.GetPath(target, target.Capacity, IntPtr.Zero, 0);
                link.GetWorkingDirectory(folder, folder.Capacity);
                link.GetIconLocation(icon, icon.Capacity, out index);
                link.GetShowCmd(out show);
                return new string[] { target.ToString(), folder.ToString(), icon.ToString(), index.ToString(), show.ToString() };
            }
            finally { Marshal.ReleaseComObject(link); }
        }
    }
}
'@

function Initialize-ShellLink {
    if (-not ('PcScanner.ShellLink' -as [type])) { Add-Type -TypeDefinition $script:ShellLinkCode -Language CSharp -ErrorAction Stop }
}

function New-DesktopShortcut {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Target, [Parameter(Mandatory)][string]$Icon, [string]$Description = 'PC Scanner')
    Initialize-ShellLink
    # the .exe has no window of its own: only PC Scanner's window shows
    [PcScanner.ShellLink]::Save($Path, $Target, (Split-Path -Parent $Target), $Icon, $Description, [PcScanner.ShellLink]::ShowNormal)
}

# @{ Target; Folder; Icon; IconIndex; Show } of a shortcut.
function Read-DesktopShortcut {
    param([Parameter(Mandatory)][string]$Path)
    Initialize-ShellLink
    $values = [PcScanner.ShellLink]::Read($Path)
    @{ Target = $values[0]; Folder = $values[1]; Icon = $values[2]; IconIndex = [int]$values[3]; Show = [int]$values[4] }
}

# At start, for one place (the desktop or the Start menu). Never stops PC Scanner: whatever fails is a line in the log.
function Initialize-AppShortcut {
    param([string]$Folder, [Parameter(Mandatory)][string]$SettingsKey, [Parameter(Mandatory)][string]$Place)
    try {
        $extra = if ($script:SettingsExtra) { $script:SettingsExtra } else { @{} }
        $path = if ($Folder) { Join-Path $Folder $script:DesktopShortcutName } else { $null }
        $exists = [bool]($path -and (Test-Path -LiteralPath $path))
        $launcher = Get-AppLauncherPath
        $outdated = $false
        $current = $false
        if ($exists -and $launcher) {
            try {
                $there = Read-DesktopShortcut -Path $path
                $outdated = Test-OldLauncherTarget -Target $there.Target -Root (Split-Path -Parent $launcher)
                $current = $there.Target -ieq $launcher -and $there.Icon -ieq $script:Paths.AppIcon -and $there.IconIndex -eq 0
            }
            catch { }      # not a shortcut PC Scanner can read: made anew
        }
        $sameUser = try { [bool](Get-SignedInUser).IsProcessUser } catch { $false }
        $plan = Get-DesktopShortcutPlan -Done ([string]$extra[$SettingsKey]) -Demo $script:DemoMode -ViewOnly $script:ViewOnlyMode `
            -DriveType (Get-AppDriveType -Root $script:AppRoot) -SameUser $sameUser -Installed ($script:InstallKind -eq 'installed') -Desktop $Folder -Launcher $launcher `
            -Icon $(if (Test-Path -LiteralPath $script:Paths.AppIcon -PathType Leaf) { $script:Paths.AppIcon }) `
            -Exists $exists -Outdated $outdated -Current $current
        if ($plan.Create) {
            New-DesktopShortcut -Path $path -Target $launcher -Icon $script:Paths.AppIcon
            # not its path: that holds the user's name
            if ($plan.Retarget -and $outdated) { Write-Log "$Place shortcut now opens PC Scanner.exe (it opened the launcher of v1.0)." }
            elseif ($plan.Retarget) { Write-Log "$Place shortcut brought up to date: it opens this PC Scanner.exe, with the app's icon." }
            else { Write-Log "$Place shortcut made: PC Scanner." }
        }
        elseif ($plan.Why -and $plan.Why -ne 'already done') { Write-Log "No $($Place.ToLowerInvariant()) shortcut: $($plan.Why)." }
        if ($plan.Record) {
            if (-not $script:SettingsExtra) { $script:SettingsExtra = [ordered]@{} }
            $script:SettingsExtra[$SettingsKey] = $plan.Record
            Save-Settings
        }
        $plan
    }
    catch {
        Write-Log -Level WARN -Message "The $($Place.ToLowerInvariant()) shortcut could not be made: $($_.Exception.Message)"
        $null
    }
}

function Initialize-DesktopShortcut { Initialize-AppShortcut -Folder (Get-DesktopFolder) -SettingsKey 'desktopShortcut' -Place 'Desktop' }
function Initialize-StartMenuShortcut { Initialize-AppShortcut -Folder (Get-StartMenuFolder) -SettingsKey 'startMenuShortcut' -Place 'Start menu' }
