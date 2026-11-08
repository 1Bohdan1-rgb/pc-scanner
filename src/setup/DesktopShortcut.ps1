<#
    The "PC Scanner" shortcut on the desktop, made once, at the first start, with no question and no window: a line in the
    log says so. It opens "Запустити PC Scanner.bat", so it starts PC Scanner exactly as that file does (the same UAC
    question, and view-only mode if it is declined), and it has the app's icon (assets\pcscanner.ico).

    Once means once: settings.json then says desktopShortcut = created (or found, if there was one already), and a
    shortcut the person deleted is not made again.

    Not made when that would break the launcher's promise ("installs nothing, writes only into this folder") or land on
    the wrong desktop:
      - PC Scanner runs from a USB stick or a network drive: that is someone else's PC
      - view-only or demo mode: they change nothing on this PC
      - the rights came from another account (an administrator's password typed at the UAC question): this process's
        desktop would be that account's, not the desktop of the person at the screen
#>

$script:DesktopShortcutName = 'PC Scanner.lnk'

# The launcher next to the app: "Запустити PC Scanner.bat", found by its ending so the file's name stays in one place.
function Get-AppLauncherPath {
    param([string]$Root = $script:AppRoot)
    $launcher = @(Get-ChildItem -LiteralPath $Root -Filter '*PC Scanner.bat' -File -ErrorAction SilentlyContinue | Where-Object Name -ne 'Start.bat') | Select-Object -First 1
    if ($launcher) { $launcher.FullName }
}

# This account's desktop, wherever it is (also when OneDrive moved it).
function Get-DesktopFolder { [Environment]::GetFolderPath('Desktop') }

# Fixed | Removable | Network | CDRom | Unknown. A UNC path is a network drive.
function Get-AppDriveType {
    param([Parameter(Mandatory)][string]$Root)
    if ($Root.StartsWith('\\')) { return 'Network' }
    try { [string]([IO.DriveInfo]::new([IO.Path]::GetPathRoot($Root)).DriveType) } catch { 'Unknown' }
}

# Pure: whether to make it, and why not. Every fact is a parameter, so each case can be tested.
function Get-DesktopShortcutPlan {
    param(
        [string]$Done, [bool]$Demo, [bool]$ViewOnly, [string]$DriveType, [bool]$SameUser,
        [string]$Desktop, [string]$Launcher, [string]$Icon, [bool]$Exists
    )
    $why = if ($Done) { 'already done' }
    elseif ($Demo) { 'demo mode' }
    elseif ($ViewOnly) { 'view-only mode' }
    elseif ($DriveType -ne 'Fixed') { "runs from a $($DriveType.ToLowerInvariant()) drive" }
    elseif (-not $SameUser) { 'the rights came from another account' }
    elseif (-not $Desktop) { 'no desktop folder' }
    elseif (-not $Launcher) { 'no launcher next to the app' }
    elseif (-not $Icon) { 'no icon' }
    else { $null }
    if ($why) { return @{ Create = $false; Record = $null; Why = $why } }
    if ($Exists) { return @{ Create = $false; Record = 'found'; Why = 'there is one already' } }
    @{ Create = $true; Record = 'created'; Why = $null }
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

        public const int ShowMinimized = 7;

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
    # minimized: the launcher's console window does not show, only PC Scanner's window does
    [PcScanner.ShellLink]::Save($Path, $Target, (Split-Path -Parent $Target), $Icon, $Description, [PcScanner.ShellLink]::ShowMinimized)
}

# @{ Target; Folder; Icon; IconIndex; Show } of a shortcut.
function Read-DesktopShortcut {
    param([Parameter(Mandatory)][string]$Path)
    Initialize-ShellLink
    $values = [PcScanner.ShellLink]::Read($Path)
    @{ Target = $values[0]; Folder = $values[1]; Icon = $values[2]; IconIndex = [int]$values[3]; Show = [int]$values[4] }
}

# At start. Never stops PC Scanner: whatever fails is a line in the log.
function Initialize-DesktopShortcut {
    try {
        $extra = if ($script:SettingsExtra) { $script:SettingsExtra } else { @{} }
        $desktop = Get-DesktopFolder
        $path = if ($desktop) { Join-Path $desktop $script:DesktopShortcutName } else { $null }
        $sameUser = try { [bool](Get-SignedInUser).IsProcessUser } catch { $false }
        $plan = Get-DesktopShortcutPlan -Done ([string]$extra['desktopShortcut']) -Demo $script:DemoMode -ViewOnly $script:ViewOnlyMode `
            -DriveType (Get-AppDriveType -Root $script:AppRoot) -SameUser $sameUser -Desktop $desktop -Launcher (Get-AppLauncherPath) `
            -Icon $(if (Test-Path -LiteralPath $script:Paths.AppIcon -PathType Leaf) { $script:Paths.AppIcon }) `
            -Exists $([bool]($path -and (Test-Path -LiteralPath $path)))
        if ($plan.Create) {
            New-DesktopShortcut -Path $path -Target (Get-AppLauncherPath) -Icon $script:Paths.AppIcon
            Write-Log 'Desktop shortcut made: PC Scanner.'      # not its path: that holds the user's name
        }
        elseif ($plan.Why -and $plan.Why -ne 'already done') { Write-Log "No desktop shortcut: $($plan.Why)." }
        if ($plan.Record) {
            if (-not $script:SettingsExtra) { $script:SettingsExtra = [ordered]@{} }
            $script:SettingsExtra['desktopShortcut'] = $plan.Record
            Save-Settings
        }
        $plan
    }
    catch {
        Write-Log -Level WARN -Message "The desktop shortcut could not be made: $($_.Exception.Message)"
        $null
    }
}
