// "PC Scanner.exe": the launcher people double-click. tools\Build-Launcher.ps1 compiles this file with the C# compiler
// of .NET Framework 4 (part of Windows) and puts the app's icon, its version and its name into the .exe.
//
// It does what "Запустити PC Scanner.bat" did, and nothing more:
//   1. Windows older than 10: src\setup\Requirements.ps1 -Check shows the message (English and Ukrainian), exit code 3.
//   2. Starts Windows' own PowerShell, hidden:
//        powershell.exe -NonInteractive -NoProfile -ExecutionPolicy Bypass -STA -File "<this folder>\src\PCScanner.ps1" -HideConsole
//      asking for Administrator rights (UAC) unless it has them already. The .exe itself asks for nothing (asInvoker):
//      declined, PC Scanner starts again without them, with -ViewOnly.
//      An installed copy (Program Files) whose person turned on "start without prompt" (About; src\setup\ElevatedTask.ps1)
//      is started by that account's task instead: schtasks.exe /run, no UAC prompt. No such task, or it does not start:
//      the UAC prompt as always. A portable copy never looks for one.
//   3. It never dies silently (1.2): it waits up to 45 s for the sign of life of PCScanner.ps1, the named event
//      Local\PCScanner.Ready (set when its window is on the screen, or right before it shows its own error message).
//      PowerShell gone without it (an antivirus such as ESET, a script policy of the organisation, ...) or no sign in
//      45 s: a message in English and Ukrainian with the exit code, the likely causes, the log folder and /debug.
//   4. Exit code: 0 = started as Administrator, 2 = started in view-only mode, 1 = not started, 3 = Windows too old,
//      4 = started, but no sign of life within 45 s.
// /demo adds -Demo (sample data), /debug shows PowerShell's window and keeps it open (no -HideConsole, no waiting: the
// window shows what happens).
// /guardian and /disk-reader (1.2) are for the guardian's tasks only: Start-Guardian.ps1 / DiskCounters.ps1 in PowerShell
// with no window at all (Launcher.RunTask).
// Every path comes from the folder of the .exe, so it works from any folder and any drive letter.
// It installs nothing. The one thing it writes (1.2): a ZIP downloaded from the internet leaves Windows' "downloaded"
// mark (the Zone.Identifier stream, mark of the web) on every file, which can keep the scripts from running. Before
// any script starts, it takes that mark off ITS OWN files only - src\ (every file, never through a link to another
// folder), "PC Scanner.exe" and Start.bat - and nothing else; what it cannot take off (no rights) is left quietly.
// PCScanner.ps1 checks again and writes what it found into its log (src\setup\Unblock.ps1).

using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Threading;
using Microsoft.Win32;

namespace PcScanner
{
    // What came of the wait for the sign of life.
    public enum ReadyWait { Ready, Exited, TimedOut }

    // What the launcher needs from Windows. The tests give it a stand-in, so no UAC prompt and no PowerShell are needed.
    public interface ILauncherHost
    {
        int WindowsMajor();                         // 10 on Windows 10 / 11, 6 on 7 / 8 / 8.1, -1 = could not be read
        bool IsElevated();
        string PowerShellPath();
        string SchtasksPath();                      // Windows' own schtasks.exe
        string UserSid();                           // the account running the launcher
        string LocalAppData();                      // %LOCALAPPDATA% of the account, from Windows: an installed copy's logs
        bool InProgramFiles(string root);           // the copy is installed (inside Program Files)
        bool FileExists(string path);
        // Starts a program. elevate = ask for Administrator rights (UAC); throws when it cannot (also when declined).
        // Returns the started process (to see whether it ended), or null.
        object Start(string file, string arguments, bool elevate, bool hidden);
        int RunAndWait(string file, string arguments);
        // Makes the sign of life (Launcher.ReadySignalName), not set yet: before anything is started.
        void PrepareReadySignal();
        // Waits until the sign of life is set (Ready), the process ended without it (Exited, with its exit code) or
        // timeoutMs passed (TimedOut). process = what Start returned; null (the task) = only the sign and the time.
        ReadyWait WaitUntilReady(object process, int timeoutMs, out int exitCode);
        void ShowError(string text);
        // Takes the "downloaded" mark (Zone.Identifier) off the app's own files: src\ (recursive, no links followed),
        // "PC Scanner.exe", Start.bat. How many it took off; a file it cannot change is skipped. Never throws.
        int UnblockOwnFiles(string root);
    }

    public static class Launcher
    {
        public const int Started = 0, NotStarted = 1, ViewOnly = 2, WindowsTooOld = 3, NoSignOfLife = 4;
        public const int MinWindowsMajor = 10;
        // the task "Start without prompt" of one account (the same names as src\setup\ElevatedTask.ps1)
        public const string TaskFolder = @"\PC Scanner\";
        public const string TaskPrefix = "Start without prompt - ";
        // The sign of life of PCScanner.ps1 (the same name as $script:ReadySignalName there), and how long it may take.
        public const string ReadySignalName = @"Local\PCScanner.Ready";
        public const int ReadyTimeoutMs = 45000;

        public static string Quote(string path) { return "\"" + path + "\""; }

        // The PowerShell arguments that start the app (without -ViewOnly). -NonInteractive: a question PowerShell would
        // ask in its hidden window (a script policy's "run software from this publisher?") fails at once instead of
        // waiting forever where nobody sees it. Not with /debug: there the window is visible and the question may be read.
        public static string AppArguments(string script, bool demo, bool debug)
        {
            string arguments = "-NoProfile -ExecutionPolicy Bypass -STA -File " + Quote(script);
            if (debug) arguments = "-NoExit " + arguments; else arguments = "-NonInteractive " + arguments + " -HideConsole";
            if (demo) arguments += " -Demo";
            return arguments;
        }

        // Where PC Scanner writes its log: portable = <folder>\logs, installed = %LOCALAPPDATA%\PCScanner\logs
        // (src\setup\DataPaths.ps1).
        public static string LogFolder(string root, bool installed, string localAppData)
        {
            if (installed && !string.IsNullOrEmpty(localAppData)) return Path.Combine(localAppData, @"PCScanner\logs");
            return Path.Combine(root, "logs");
        }

        const string CausesEn =
            "Most likely:\r\n" +
            " - an antivirus (for example ESET) or a security policy of this PC blocked PowerShell or a script of PC Scanner;\r\n" +
            " - the PowerShell script policy set by the organisation (Group Policy) does not allow PC Scanner's scripts.\r\n\r\n" +
            "What to do:\r\n" +
            " - run Start.bat in the same folder as \"PC Scanner.exe\": it opens the same PC Scanner without the .exe;\r\n" +
            " - start \"PC Scanner.exe\" /debug (in a command prompt or a shortcut): PowerShell's window stays open and shows the error;\r\n" +
            " - look at the log (if there is one): {0}\r\n" +
            " - ask the administrator of this PC to allow PC Scanner ({1}) in the antivirus.";
        const string CausesUk =
            "Найімовірніше:\r\n" +
            " - антивірус (наприклад ESET) або політика безпеки цього ПК заблокували PowerShell чи скрипт PC Scanner;\r\n" +
            " - політика скриптів PowerShell, задана організацією (групова політика), не дозволяє скрипти PC Scanner.\r\n\r\n" +
            "Що зробити:\r\n" +
            " - запустіть Start.bat у тій самій папці, що й \"PC Scanner.exe\": він відкриває той самий PC Scanner без .exe;\r\n" +
            " - запустіть \"PC Scanner.exe\" /debug (у командному рядку або ярликом): вікно PowerShell залишиться відкритим і покаже помилку;\r\n" +
            " - перегляньте лог (якщо він є): {0}\r\n" +
            " - попросіть адміністратора цього ПК дозволити PC Scanner ({1}) в антивірусі.";

        // "0x...": the codes Windows gives a process it stopped (e.g. 0xC0000142) are read better in hex.
        static string ExitCodeText(int code) { return code + " (0x" + code.ToString("X8") + ")"; }

        // PowerShell ended before PC Scanner's window opened.
        public static string ExitedText(int exitCode, string logs, string root)
        {
            return "PC Scanner did not start: PowerShell closed before its window opened (exit code " + ExitCodeText(exitCode) + ").\r\n\r\n" +
                string.Format(CausesEn, logs, root) + "\r\n\r\n----------\r\n\r\n" +
                "PC Scanner не запустився: PowerShell закрився раніше, ніж відкрилося вікно (код виходу " + ExitCodeText(exitCode) + ").\r\n\r\n" +
                string.Format(CausesUk, logs, root);
        }

        // No sign of life in the time: it may still open (a slow PC), or it was stopped where nobody sees it.
        public static string NoSignText(string logs, string root)
        {
            int seconds = ReadyTimeoutMs / 1000;
            return "PC Scanner has not opened its window in " + seconds + " seconds. It may still open on a slow or busy PC; if it does not, it was stopped without a message.\r\n\r\n" +
                string.Format(CausesEn, logs, root) + "\r\n\r\n----------\r\n\r\n" +
                "PC Scanner не відкрив вікно за " + seconds + " секунд. На повільному чи зайнятому ПК воно ще може з'явитися; якщо ні, його зупинили без жодного повідомлення.\r\n\r\n" +
                string.Format(CausesUk, logs, root);
        }

        // Waits for the sign of life; says why when there is none. started = the exit code when it came.
        static int AwaitReady(ILauncherHost host, object process, int started, string root)
        {
            int exitCode;
            ReadyWait wait = host.WaitUntilReady(process, ReadyTimeoutMs, out exitCode);
            if (wait == ReadyWait.Ready) return started;
            string logs = LogFolder(root, host.InProgramFiles(root), host.LocalAppData());
            if (wait == ReadyWait.Exited)
            {
                if (exitCode == WindowsTooOld) return WindowsTooOld;      // Requirements.ps1 showed its own message
                host.ShowError(ExitedText(exitCode, logs, root));
                return NotStarted;
            }
            host.ShowError(NoSignText(logs, root));
            return NoSignOfLife;
        }

        // The guardian's tasks (src\guardian\Guardian.Loop.ps1, src\setup\ElevatedTask.ps1) start PowerShell through the .exe:
        // a window program has no console, and PowerShell started from it with CreateNoWindow gets none either - no window,
        // not even a flash (-WindowStyle Hidden still flashes one, and Windows Terminal as the default terminal shows it).
        // Only these two scripts of its own folder, with fixed arguments; it waits for PowerShell and returns its exit code,
        // so the task runs (and is ended, and times out) as long as the script does. Nothing else: no unblocking, no
        // message (nobody to read it at log on or as SYSTEM).
        public const string GuardianSwitch = "/guardian", DiskReaderSwitch = "/disk-reader";

        // The PowerShell arguments of a task's script, or null when the switch is not one of them.
        public static string TaskArguments(string root, string taskSwitch)
        {
            if (string.Equals(taskSwitch, GuardianSwitch, StringComparison.OrdinalIgnoreCase))
                return "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File " + Quote(Path.Combine(root, @"src\guardian\Start-Guardian.ps1"));
            if (string.Equals(taskSwitch, DiskReaderSwitch, StringComparison.OrdinalIgnoreCase))
                return "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File " + Quote(Path.Combine(root, @"src\guardian\DiskCounters.ps1"));
            return null;
        }

        static int RunTask(string root, string taskSwitch, ILauncherHost host)
        {
            string script = Path.Combine(root, string.Equals(taskSwitch, GuardianSwitch, StringComparison.OrdinalIgnoreCase) ? @"src\guardian\Start-Guardian.ps1" : @"src\guardian\DiskCounters.ps1");
            if (!host.FileExists(script)) return NotStarted;
            try { return host.RunAndWait(host.PowerShellPath(), TaskArguments(root, taskSwitch)); }
            catch (Exception) { return NotStarted; }
        }

        public static int Run(string[] args, string root, ILauncherHost host)
        {
            if (args != null && args.Length == 1 && TaskArguments(root, args[0]) != null) return RunTask(root, args[0], host);

            bool demo = false, debug = false;
            foreach (string arg in args ?? new string[0])
            {
                if (string.Equals(arg, "/demo", StringComparison.OrdinalIgnoreCase)) demo = true;
                else if (string.Equals(arg, "/debug", StringComparison.OrdinalIgnoreCase)) debug = true;
            }

            string script = Path.Combine(root, @"src\PCScanner.ps1");
            if (!host.FileExists(script))
            {
                host.ShowError("Cannot find src\\PCScanner.ps1 next to PC Scanner.exe.\r\nCopy the whole PC Scanner folder (with src\\), not only the .exe.\r\n\r\n" +
                    "Не знайдено src\\PCScanner.ps1 поруч із PC Scanner.exe.\r\nСкопіюйте всю папку PC Scanner (разом із src\\), а не лише .exe.");
                return NotStarted;
            }

            // before ANY script runs (also Requirements.ps1): its own files lose Windows' "downloaded" mark, quietly
            try { host.UnblockOwnFiles(root); } catch (Exception) { }

            string powershell = host.PowerShellPath();
            int major = host.WindowsMajor();
            if (major >= 0 && major < MinWindowsMajor)
            {
                // the message comes from Requirements.ps1, so it is the same as from the other ways in
                string requirements = Path.Combine(root, @"src\setup\Requirements.ps1");
                try { host.RunAndWait(powershell, "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + Quote(requirements) + " -Check"); }
                catch (Exception) { host.ShowError("Windows 10 or newer is required.\r\n\r\nПотрібна Windows 10 або новіша."); }
                return WindowsTooOld;
            }

            // the sign of life exists before anything is started, so it cannot be missed (not with /debug: no waiting)
            if (!debug) host.PrepareReadySignal();

            // installed, not elevated, a normal start: this account's task, if it has one (no UAC prompt)
            if (!demo && !debug && !host.IsElevated() && host.InProgramFiles(root))
            {
                bool taskStarted = false;
                try
                {
                    string sid = host.UserSid();
                    taskStarted = !string.IsNullOrEmpty(sid) && host.RunAndWait(host.SchtasksPath(), "/run /tn " + Quote(TaskFolder + TaskPrefix + sid)) == 0;
                }
                catch (Exception) { }      // no task, or it would not start: the UAC prompt below
                if (taskStarted) return AwaitReady(host, null, Started, root);
            }

            string arguments = AppArguments(script, demo, debug);
            object process = null;
            bool viewOnly = false;
            try { process = host.Start(powershell, arguments, !host.IsElevated(), !debug); }
            catch (Exception)      // the UAC prompt declined (or no rights to be had): view-only, as the .bat did
            {
                viewOnly = true;
            }
            try
            {
                if (viewOnly) process = host.Start(powershell, arguments + " -ViewOnly", false, !debug);
            }
            catch (Exception e)
            {
                host.ShowError("PC Scanner could not be started: " + e.Message + "\r\n\r\nНе вдалося запустити PC Scanner: " + e.Message);
                return NotStarted;
            }
            int started = viewOnly ? ViewOnly : Started;
            if (debug) return started;      // its window is visible and stays open: it shows what happens
            return AwaitReady(host, process, started, root);
        }

        [STAThread]
        public static int Main(string[] args)
        {
            string root = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
            return Run(args, root, new WindowsHost());
        }
    }

    // The real Windows.
    public class WindowsHost : ILauncherHost
    {
        public int WindowsMajor()
        {
            try
            {
                using (RegistryKey key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion"))
                {
                    if (key == null) return -1;
                    object major = key.GetValue("CurrentMajorVersionNumber");      // Windows 10 and newer only
                    if (major is int) return (int)major;
                    string version = key.GetValue("CurrentVersion") as string;      // "6.3" = Windows 8.1
                    int value;
                    if (version != null && int.TryParse(version.Split('.')[0], out value)) return value;
                }
            }
            catch (Exception) { }
            return -1;      // unknown: PCScanner.ps1 checks again
        }

        public bool IsElevated()
        {
            using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
                return new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator);
        }

        // Windows' own PowerShell by its full path: never a powershell.exe planted next to the launcher, and the folder from
        // Windows itself, never from the environment (%SystemRoot% can be set by any process of the user).
        public string PowerShellPath()
        {
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
        }

        public string SchtasksPath() { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "schtasks.exe"); }

        public string UserSid()
        {
            using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
                return identity.User == null ? null : identity.User.Value;
        }

        // Inside Program Files (64-bit or 32-bit), whole folder names: as src\setup\DataPaths.ps1 (Get-AppInstallKind).
        public bool InProgramFiles(string root)
        {
            string full;
            try { full = Path.GetFullPath(root).TrimEnd('\\') + "\\"; } catch (Exception) { return false; }
            foreach (Environment.SpecialFolder folder in new[] { Environment.SpecialFolder.ProgramFiles, Environment.SpecialFolder.ProgramFilesX86 })
            {
                string programs = Environment.GetFolderPath(folder);
                if (string.IsNullOrEmpty(programs)) continue;
                string prefix = programs.TrimEnd('\\') + "\\";
                if (full.Length > prefix.Length && full.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return true;
            }
            return false;
        }

        public bool FileExists(string path) { return File.Exists(path); }

        public string LocalAppData() { return Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData); }

        // Kept open (not disposed): the launcher looks whether it ended; it ends itself a moment later anyway.
        public object Start(string file, string arguments, bool elevate, bool hidden)
        {
            ProcessStartInfo info = new ProcessStartInfo(file, arguments);
            info.UseShellExecute = true;
            if (elevate) info.Verb = "runas";
            info.WindowStyle = hidden ? ProcessWindowStyle.Hidden : ProcessWindowStyle.Normal;
            Process process = Process.Start(info);
            if (process == null) throw new Win32Exception("PowerShell did not start.");
            return process;
        }

        EventWaitHandle ready;

        // Any signed-in account of this session may set it: the elevated PowerShell may run as another administrator
        // (a standard user who typed an administrator's password). Setting it does nothing but end the wait.
        public void PrepareReadySignal()
        {
            try
            {
                EventWaitHandleSecurity security = new EventWaitHandleSecurity();
                const EventWaitHandleRights setAndWait = EventWaitHandleRights.Synchronize | EventWaitHandleRights.Modify;
                security.AddAccessRule(new EventWaitHandleAccessRule(new SecurityIdentifier(WellKnownSidType.AuthenticatedUserSid, null), setAndWait, AccessControlType.Allow));
                using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
                    if (identity.User != null) security.AddAccessRule(new EventWaitHandleAccessRule(identity.User, EventWaitHandleRights.FullControl, AccessControlType.Allow));
                bool created;
                ready = new EventWaitHandle(false, EventResetMode.ManualReset, Launcher.ReadySignalName, out created, security);
                ready.Reset();      // one left set by another start must not count for this one
            }
            catch (Exception) { ready = null; }      // no sign to wait for: started as before 1.2, without waiting
        }

        public ReadyWait WaitUntilReady(object process, int timeoutMs, out int exitCode)
        {
            exitCode = 0;
            if (ready == null) return ReadyWait.Ready;
            Process started = process as Process;
            Stopwatch clock = Stopwatch.StartNew();
            while (clock.ElapsedMilliseconds < timeoutMs)
            {
                if (ready.WaitOne(200)) return ReadyWait.Ready;
                bool ended = false;
                try { ended = started != null && started.HasExited; }
                catch (Exception) { started = null; }      // cannot be watched (no rights): only the sign and the time
                if (ended)
                {
                    if (ready.WaitOne(0)) return ReadyWait.Ready;      // it gave the sign, then ended (closed at once)
                    try { exitCode = started.ExitCode; } catch (Exception) { exitCode = -1; }
                    return ReadyWait.Exited;
                }
            }
            return ready.WaitOne(0) ? ReadyWait.Ready : ReadyWait.TimedOut;
        }

        public int RunAndWait(string file, string arguments)
        {
            ProcessStartInfo info = new ProcessStartInfo(file, arguments);
            info.UseShellExecute = false;
            info.CreateNoWindow = true;
            using (Process process = Process.Start(info))
            {
                TieToThisProcess(process);
                process.WaitForExit();
                return process.ExitCode;
            }
        }

        [StructLayout(LayoutKind.Sequential)]
        struct JobLimits      // JOBOBJECT_EXTENDED_LIMIT_INFORMATION
        {
            public long PerProcessUserTimeLimit, PerJobUserTimeLimit;
            public uint LimitFlags;
            public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize;
            public uint ActiveProcessLimit;
            public UIntPtr Affinity;
            public uint PriorityClass, SchedulingClass;
            public ulong ReadOperationCount, WriteOperationCount, OtherOperationCount, ReadTransferCount, WriteTransferCount, OtherTransferCount;
            public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed;
        }
        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr CreateJobObject(IntPtr attributes, string name);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetInformationJobObject(IntPtr job, int infoClass, ref JobLimits info, int length);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
        const int ExtendedLimitInformation = 9;
        const uint KillOnJobClose = 0x2000, SilentBreakawayOk = 0x1000;
        static IntPtr job;      // closed by Windows when this process ends, however it ends

        // The started program ends with this one: the Task Scheduler's "End" and a task's time limit stop the launcher,
        // and so the script, as they stopped PowerShell itself before. What the script starts on its own (silent
        // breakaway) is not touched, as before. Not possible (an old Windows): it runs on untied, as without the .exe.
        static void TieToThisProcess(Process process)
        {
            try
            {
                if (job == IntPtr.Zero)
                {
                    IntPtr created = CreateJobObject(IntPtr.Zero, null);
                    if (created == IntPtr.Zero) return;
                    JobLimits limits = new JobLimits();
                    limits.LimitFlags = KillOnJobClose | SilentBreakawayOk;
                    if (!SetInformationJobObject(created, ExtendedLimitInformation, ref limits, Marshal.SizeOf(typeof(JobLimits)))) return;
                    job = created;
                }
                AssignProcessToJobObject(job, process.Handle);
            }
            catch (Exception) { }
        }

        public void ShowError(string text)
        {
            System.Windows.Forms.MessageBox.Show(text, "PC Scanner", System.Windows.Forms.MessageBoxButtons.OK, System.Windows.Forms.MessageBoxIcon.Error);
        }

        [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
        static extern bool DeleteFile(string path);

        // The mark is the file's alternate stream "Zone.Identifier": deleting that stream is all Unblock-File does.
        static bool RemoveMark(string file)
        {
            try { return DeleteFile(file + ":Zone.Identifier"); }      // false: there was none, or no rights - skipped
            catch (Exception) { return false; }
        }

        // Every file of one folder and its subfolders - a link (junction, symbolic link) to anywhere else is not followed.
        static int RemoveMarks(DirectoryInfo folder)
        {
            int count = 0;
            try
            {
                if ((folder.Attributes & FileAttributes.ReparsePoint) != 0) return 0;
                foreach (FileInfo file in folder.GetFiles())
                    if ((file.Attributes & FileAttributes.ReparsePoint) == 0 && RemoveMark(file.FullName)) count++;
                foreach (DirectoryInfo sub in folder.GetDirectories()) count += RemoveMarks(sub);
            }
            catch (Exception) { }
            return count;
        }

        public int UnblockOwnFiles(string root)
        {
            int count = 0;
            try
            {
                count += RemoveMarks(new DirectoryInfo(Path.Combine(root, "src")));
                foreach (string name in new[] { "PC Scanner.exe", "Start.bat" })
                {
                    string path = Path.Combine(root, name);
                    if (File.Exists(path) && (File.GetAttributes(path) & FileAttributes.ReparsePoint) == 0 && RemoveMark(path)) count++;
                }
            }
            catch (Exception) { }
            return count;
        }
    }
}
