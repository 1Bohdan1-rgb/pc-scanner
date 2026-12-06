<#
    What makes a timeout REAL. Every step of a fix that changes the PC is a process of its own in a Windows Job Object
    (Invoke-ContainedProcess); a timeout, "Close anyway" or the end of PC Scanner ends the whole job.

      stopped              said only when the job has 0 processes and each of them has really ended
      not "stopped"        the step hands its work to Windows (DISM, SFC, Defender, services, CIM, RPC): ending our process
                           does not end that work. Also when the job could not be emptied. What follows depends on the step:
                             destructive ($BlockingSteps in Fix.Run.ps1: DISM / SFC, System Restore, disk cleanup)
                                 "stop not confirmed": fixes are blocked until Windows is restarted
                             any other (flushDns, gpupdate, services, ...)
                                 "failed", no block and no restart. Only if a process of ours would not end, the next fix
                                 waits (busy) until that process is gone.

    The gate is one volatile registry key (in memory only, Windows drops it at a restart):
      busy      a change is running, here or in another PC Scanner (or a process of one would not end): the next one waits
      blocked   the stop of a destructive step was not confirmed, or PC Scanner died in the middle of one
    It is written BEFORE a step may change anything, and without it the step does not start.

    Loaded in the window (reads the gate) and together with Fix.Run.ps1 (runs the steps).
#>

$StepProcessCode = @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Microsoft.Win32.SafeHandles;

namespace PCScannerJob {
    // One step of a fix: a process that is born inside a Job Object (no moment outside it), with nothing of ours inherited
    // but its three pipes. Closing the job's only handle (also when PC Scanner dies) ends every process in it.
    public sealed class StepProcess : IDisposable {
        [StructLayout(LayoutKind.Sequential)] struct SecurityAttributes { public int Length; public IntPtr Descriptor; public int Inherit; }
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct StartupInfo {
            public int Cb; public string Reserved, Desktop, Title;
            public int X, Y, XSize, YSize, XCount, YCount, Fill, Flags; public short Show, Reserved2; public IntPtr Reserved3;
            public IntPtr Input, Output, Error;
        }
        [StructLayout(LayoutKind.Sequential)] struct StartupInfoEx { public StartupInfo Info; public IntPtr Attributes; }
        [StructLayout(LayoutKind.Sequential)] struct ProcessInfo { public IntPtr Process, Thread; public int ProcessId, ThreadId; }

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObjectW(IntPtr security, string name);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetInformationJobObject(IntPtr job, int kind, IntPtr info, int size);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool QueryInformationJobObject(IntPtr job, int kind, IntPtr info, int size, IntPtr returned);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool TerminateJobObject(IntPtr job, uint code);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool IsProcessInJob(IntPtr process, IntPtr job, out bool result);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool CreatePipe(out IntPtr read, out IntPtr write, ref SecurityAttributes security, int size);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetHandleInformation(IntPtr handle, int mask, int flags);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, int flags, ref IntPtr size);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool UpdateProcThreadAttribute(IntPtr list, uint flags, IntPtr attribute, IntPtr value, IntPtr size, IntPtr previous, IntPtr returned);
        [DllImport("kernel32.dll")] static extern void DeleteProcThreadAttributeList(IntPtr list);
        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool CreateProcessW(string file, StringBuilder commandLine, IntPtr processSecurity, IntPtr threadSecurity, bool inherit, uint flags, IntPtr environment, string folder, ref StartupInfoEx startup, out ProcessInfo info);
        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, int id);
        [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr handle, uint ms);
        [DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(IntPtr process, out uint code);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);

        const int KillOnJobClose = 0x2000;
        const uint Synchronize = 0x100000, QueryLimited = 0x1000, Signaled = 0;
        const uint NoWindow = 0x08000000, ExtendedStartup = 0x00080000;
        static readonly object StartLock = new object();

        readonly object gate = new object();
        IntPtr job, process;
        readonly BlockingCollection<string> toSend = new BlockingCollection<string>();
        Thread outputReader, errorReader;
        readonly ConcurrentQueue<string> lines = new ConcurrentQueue<string>();
        readonly StringBuilder errors = new StringBuilder();

        public int Id { get; private set; }

        StepProcess() { }

        static Win32Exception Failure() { return new Win32Exception(Marshal.GetLastWin32Error()); }
        static void Release(ref IntPtr handle) { if (handle != IntPtr.Zero) { CloseHandle(handle); handle = IntPtr.Zero; } }

        public static StepProcess Start(string file, string arguments, string folder, Encoding encoding) {
            StepProcess step = new StepProcess();
            IntPtr inRead = IntPtr.Zero, inWrite = IntPtr.Zero, outRead = IntPtr.Zero, outWrite = IntPtr.Zero, errRead = IntPtr.Zero, errWrite = IntPtr.Zero;
            IntPtr list = IntPtr.Zero, jobs = IntPtr.Zero, handles = IntPtr.Zero;
            bool listReady = false, started = false;
            try {
                step.job = CreateJobObjectW(IntPtr.Zero, null);
                if (step.job == IntPtr.Zero) throw Failure();
                // JOBOBJECT_EXTENDED_LIMIT_INFORMATION: only LimitFlags (offset 16). Breakaway is not allowed.
                int limitSize = IntPtr.Size == 8 ? 144 : 112;
                IntPtr limit = Marshal.AllocHGlobal(limitSize);
                try {
                    for (int i = 0; i < limitSize; i++) Marshal.WriteByte(limit, i, 0);
                    Marshal.WriteInt32(limit, 16, KillOnJobClose);
                    if (!SetInformationJobObject(step.job, 9, limit, limitSize)) throw Failure();
                }
                finally { Marshal.FreeHGlobal(limit); }

                SecurityAttributes security = new SecurityAttributes();
                security.Length = Marshal.SizeOf(typeof(SecurityAttributes));
                if (!CreatePipe(out inRead, out inWrite, ref security, 0)) throw Failure();
                if (!CreatePipe(out outRead, out outWrite, ref security, 0)) throw Failure();
                if (!CreatePipe(out errRead, out errWrite, ref security, 0)) throw Failure();

                IntPtr size = IntPtr.Zero;
                InitializeProcThreadAttributeList(IntPtr.Zero, 2, 0, ref size);
                list = Marshal.AllocHGlobal(size);
                if (!InitializeProcThreadAttributeList(list, 2, 0, ref size)) throw Failure();
                listReady = true;
                jobs = Marshal.AllocHGlobal(IntPtr.Size);
                Marshal.WriteIntPtr(jobs, step.job);
                if (!UpdateProcThreadAttribute(list, 0, (IntPtr)0x2000D, jobs, (IntPtr)IntPtr.Size, IntPtr.Zero, IntPtr.Zero)) throw Failure();     // JOB_LIST
                handles = Marshal.AllocHGlobal(IntPtr.Size * 3);
                Marshal.WriteIntPtr(handles, 0, inRead);
                Marshal.WriteIntPtr(handles, IntPtr.Size, outWrite);
                Marshal.WriteIntPtr(handles, IntPtr.Size * 2, errWrite);
                if (!UpdateProcThreadAttribute(list, 0, (IntPtr)0x20002, handles, (IntPtr)(IntPtr.Size * 3), IntPtr.Zero, IntPtr.Zero)) throw Failure();  // HANDLE_LIST

                StartupInfoEx startup = new StartupInfoEx();
                startup.Info.Cb = Marshal.SizeOf(typeof(StartupInfoEx));
                startup.Info.Flags = 0x100;                 // STARTF_USESTDHANDLES
                startup.Info.Input = inRead; startup.Info.Output = outWrite; startup.Info.Error = errWrite;
                startup.Attributes = list;

                StringBuilder command = new StringBuilder("\"" + file + "\"");
                if (!string.IsNullOrEmpty(arguments)) command.Append(' ').Append(arguments);
                ProcessInfo info;
                lock (StartLock) {
                    try {
                        foreach (IntPtr end in new IntPtr[] { inRead, outWrite, errWrite })
                            if (!SetHandleInformation(end, 1, 1)) throw Failure();
                        if (!CreateProcessW(file, command, IntPtr.Zero, IntPtr.Zero, true, NoWindow | ExtendedStartup, IntPtr.Zero, folder, ref startup, out info)) throw Failure();
                    }
                    finally { Release(ref inRead); Release(ref outWrite); Release(ref errWrite); }
                }
                CloseHandle(info.Thread);
                step.process = info.Process;
                step.Id = info.ProcessId;

                StreamWriter input = new StreamWriter(new FileStream(new SafeFileHandle(inWrite, true), FileAccess.Write), new UTF8Encoding(false));
                inWrite = IntPtr.Zero;
                Write(input, step.toSend);
                StreamReader output = new StreamReader(new FileStream(new SafeFileHandle(outRead, true), FileAccess.Read), encoding, false);
                outRead = IntPtr.Zero;
                StreamReader error = new StreamReader(new FileStream(new SafeFileHandle(errRead, true), FileAccess.Read), encoding, false);
                errRead = IntPtr.Zero;
                // an exception on a thread of its own would end PC Scanner: a broken pipe only ends the reading
                step.outputReader = Read(output, delegate(string line) { step.lines.Enqueue(line); });
                step.errorReader = Read(error, delegate(string line) { lock (step.errors) { step.errors.AppendLine(line); } });
                started = true;
                return step;
            }
            finally {
                Release(ref inRead); Release(ref inWrite); Release(ref outRead); Release(ref outWrite); Release(ref errRead); Release(ref errWrite);
                if (listReady) DeleteProcThreadAttributeList(list);
                if (list != IntPtr.Zero) Marshal.FreeHGlobal(list);
                if (jobs != IntPtr.Zero) Marshal.FreeHGlobal(jobs);
                if (handles != IntPtr.Zero) Marshal.FreeHGlobal(handles);
                if (!started) step.Dispose();
            }
        }

        static Thread Read(StreamReader reader, Action<string> add) {
            Thread thread = new Thread(delegate() {
                try { using (reader) { string line; while ((line = reader.ReadLine()) != null) add(line); } }
                catch (IOException) { }
                catch (ObjectDisposedException) { }
            });
            thread.IsBackground = true;
            thread.Start();
            return thread;
        }

        // A thread of its own writes: a child that hangs before it reads must not hang the timeout with it.
        static void Write(StreamWriter writer, BlockingCollection<string> queue) {
            Thread thread = new Thread(delegate() {
                try {
                    using (writer) {
                        foreach (string line in queue.GetConsumingEnumerable()) { writer.Write(line); writer.Write('\n'); writer.Flush(); }
                    }
                }
                catch (IOException) { }
                catch (ObjectDisposedException) { }
            });
            thread.IsBackground = true;
            thread.Start();
        }

        public void Send(string line) { if (!toSend.IsAddingCompleted) toSend.Add(line); }
        public void CloseInput() { toSend.CompleteAdding(); }

        public bool TryReadLine(out string line) { return lines.TryDequeue(out line); }
        public string ErrorText() { lock (errors) { return errors.ToString(); } }

        public void WaitOutput(int ms) {
            if (outputReader != null) outputReader.Join(ms);
            if (errorReader != null) errorReader.Join(ms);
        }

        public bool WaitMain(int ms) {
            return process == IntPtr.Zero || WaitForSingleObject(process, (uint)ms) == Signaled;
        }

        public int ExitCode() {
            uint code;
            if (!GetExitCodeProcess(process, out code)) throw Failure();
            return unchecked((int)code);
        }

        // Processes in the job now. -1 = Windows did not answer, which is never taken for "none".
        public int Active() {
            lock (gate) {
                if (job == IntPtr.Zero) return -1;
                IntPtr info = Marshal.AllocHGlobal(48);     // JOBOBJECT_BASIC_ACCOUNTING_INFORMATION
                try { return QueryInformationJobObject(job, 1, info, 48, IntPtr.Zero) ? Marshal.ReadInt32(info, 40) : -1; }
                finally { Marshal.FreeHGlobal(info); }
            }
        }

        // Handles of the processes in the job. A count of 0 comes a moment before their last I/O is over; a signalled
        // process handle does not.
        void AddMembers(Dictionary<int, IntPtr> members) {
            const int room = 1024;
            int size = 8 + IntPtr.Size * room;
            IntPtr info = Marshal.AllocHGlobal(size);
            try {
                if (!QueryInformationJobObject(job, 3, info, size, IntPtr.Zero)) return;
                int count = Math.Min(room, Marshal.ReadInt32(info, 4));
                for (int i = 0; i < count; i++) {
                    int id = (int)Marshal.ReadIntPtr(info, 8 + i * IntPtr.Size).ToInt64();
                    if (members.ContainsKey(id)) continue;
                    IntPtr handle = OpenProcess(Synchronize | QueryLimited, false, id);
                    if (handle == IntPtr.Zero) continue;
                    bool inside;
                    if (IsProcessInJob(handle, job, out inside) && inside) members.Add(id, handle);
                    else CloseHandle(handle);               // the number was given to another process meanwhile
                }
            }
            finally { Marshal.FreeHGlobal(info); }
        }

        // Who is in the job now, for a process that would not end.
        public int[] Members() {
            lock (gate) {
                if (job == IntPtr.Zero) return new int[0];
                Dictionary<int, IntPtr> members = new Dictionary<int, IntPtr>();
                AddMembers(members);
                int[] ids = new int[members.Count];
                members.Keys.CopyTo(ids, 0);
                foreach (IntPtr member in members.Values) CloseHandle(member);
                return ids;
            }
        }

        // Ends everything in the job. true only when none is left: the count is 0 and every process has really ended.
        public bool Kill(int waitMs) {
            lock (gate) {
                if (job == IntPtr.Zero) return false;
                Dictionary<int, IntPtr> members = new Dictionary<int, IntPtr>();
                System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();
                try {
                    while (true) {
                        AddMembers(members);
                        TerminateJobObject(job, 1);
                        bool ended = Active() == 0 && (process == IntPtr.Zero || WaitForSingleObject(process, 0) == Signaled);
                        foreach (IntPtr member in members.Values) if (WaitForSingleObject(member, 0) != Signaled) ended = false;
                        if (ended) return true;
                        if (clock.ElapsedMilliseconds >= waitMs) return false;
                        Thread.Sleep(50);
                    }
                }
                finally { foreach (IntPtr member in members.Values) CloseHandle(member); }
            }
        }

        public void Dispose() {
            lock (gate) {
                if (job != IntPtr.Zero) TerminateJobObject(job, 1);
                Release(ref job);
                Release(ref process);
            }
            CloseInput();
        }
    }

    // The "a change is running / was not confirmed as stopped" mark. A volatile key is in memory only: Windows drops it
    // at a restart (not at "Shut down" with Fast Startup, which does not end the services either).
    public static class VolatileKey {
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
        static extern int RegCreateKeyExW(IntPtr root, string path, int reserved, string type, int options, int access, IntPtr security, out IntPtr key, out int disposition);
        [DllImport("advapi32.dll")] static extern int RegCloseKey(IntPtr key);

        // true = created by this call, false = it was there already.
        public static bool Create(bool machine, string path) {
            IntPtr root = new IntPtr(unchecked((int)(machine ? 0x80000002u : 0x80000001u)));
            IntPtr key; int disposition;
            int error = RegCreateKeyExW(root, path, 0, null, 1, 0x20006 | 0x100, IntPtr.Zero, out key, out disposition);
            if (error != 0) throw new Win32Exception(error);
            RegCloseKey(key);
            return disposition == 1;
        }
    }
}
'@

function Initialize-StepProcess {
    if (([Management.Automation.PSTypeName]'PCScannerJob.StepProcess').Type) { return }
    try { Add-Type -TypeDefinition $StepProcessCode -Language CSharp -ErrorAction Stop }
    catch { if (-not ([Management.Automation.PSTypeName]'PCScannerJob.StepProcess').Type) { throw } }      # another runspace was first
}

# ============================================================================
#  The gate
# ============================================================================
function Get-FixGateName {
    if ($script:FixGateName) { [string]$script:FixGateName } else { 'SOFTWARE\PCScanner-FixGate' }      # tests use a name of their own
}

# HKLM when possible: every account sees it and only administrators can remove it.
function Test-FixGateMachine {
    if ($null -ne $script:FixGateMachine) { return [bool]$script:FixGateMachine }
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Open-FixGateHive {
    param([bool]$Machine)
    $hive = if ($Machine) { [Microsoft.Win32.RegistryHive]::LocalMachine } else { [Microsoft.Win32.RegistryHive]::CurrentUser }
    $view = if ([Environment]::Is64BitOperatingSystem) { [Microsoft.Win32.RegistryView]::Registry64 } else { [Microsoft.Win32.RegistryView]::Default }
    [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, $view)
}

# The number alone is not enough: Windows gives it to the next process.
function Test-GateProcessAlive {
    param([int]$Id, [long]$Started)
    try { $process = [Diagnostics.Process]::GetProcessById($Id) } catch { return $false }
    try {
        if ($process.HasExited) { return $false }
        return ($Started -eq 0 -or [math]::Abs($process.StartTime.ToFileTimeUtc() - $Started) -lt 10000000)
    }
    catch { return $true }          # it exists and cannot be looked at: not taken for ended
    finally { $process.Dispose() }
}

# One gate's state from its values. Pure, apart from -Alive.
function Resolve-FixGateState {
    param([hashtable]$Values, [scriptblock]$Alive = { param($Id, $Started) Test-GateProcessAlive -Id $Id -Started $Started })
    if ($Values.Unconfirmed) { return 'blocked' }
    # processes that would not end: "id:started,id:started". They are waited for; a restart is not asked for.
    foreach ($entry in @(([string]$Values.Lingering) -split ',' | Where-Object { $_ })) {
        $id, $born = $entry -split ':'
        if (& $Alive ([int]$id) ([long]$born)) { return 'busy' }
    }
    if ($Values.Released) { return 'free' }                         # the run is over, and so are those processes
    if (-not $Values.Owner) { return 'busy' }                       # being written right now
    if (& $Alive ([int]$Values.Owner) ([long]$Values.OwnerStarted)) { return 'busy' }
    if ($Values.AtRisk) { return 'blocked' }                        # died inside a destructive step whose stop cannot be confirmed
    if ($Values.StepPid -and (& $Alive ([int]$Values.StepPid) ([long]$Values.StepStarted))) { return 'busy' }
    'free'
}

# @{ State = free | busy | blocked; What }. Reads only, and never throws: what cannot be read is not "free".
function Get-FixGateState {
    $found = [pscustomobject]@{ State = 'free'; What = '' }
    foreach ($machine in $true, $false) {
        try {
            $hive = Open-FixGateHive -Machine $machine
            try {
                $key = $hive.OpenSubKey((Get-FixGateName))
                if (-not $key) { continue }
                try {
                    $values = @{}
                    foreach ($name in $key.GetValueNames()) { $values[$name] = $key.GetValue($name) }
                }
                finally { $key.Dispose() }
            }
            finally { $hive.Dispose() }
            $state = Resolve-FixGateState -Values $values
        }
        catch { $state = 'busy'; $values = @{} }
        if ($state -eq 'blocked') { return [pscustomobject]@{ State = 'blocked'; What = [string]$values.What } }
        if ($state -eq 'busy') { $found = [pscustomobject]@{ State = 'busy'; What = [string]$values.What } }
    }
    $found
}

function Write-FixGateValues {
    param([bool]$Machine, [string]$Token, [Parameter(Mandatory)][hashtable]$Values)
    $hive = Open-FixGateHive -Machine $Machine
    try {
        $key = $hive.OpenSubKey((Get-FixGateName), $true)
        if (-not $key) { throw 'The mark of the running change is gone.' }
        try {
            if ($Token -and [string]$key.GetValue('Token') -cne $Token) { throw 'The mark of the running change belongs to another run.' }
            foreach ($name in $Values.Keys) {
                $value = $Values[$name]
                if ($value -is [bool]) { $key.SetValue($name, [int]$value, 'DWord') }
                elseif ($value -is [string]) { $key.SetValue($name, $value, 'String') }
                else { $key.SetValue($name, [long]$value, 'QWord') }
            }
        }
        finally { $key.Dispose() }
    }
    finally { $hive.Dispose() }
}

# @{ Gate } = this run may change the PC. @{ Refused = blocked | busy | gate } = it may not (gate: cannot be recorded).
function Enter-FixGate {
    param([string]$What)
    $state = Get-FixGateState
    if ($state.State -ne 'free') { return @{ Refused = $state.State } }
    try {
        Initialize-StepProcess
        $machine = Test-FixGateMachine
        $name = Get-FixGateName
        $hive = Open-FixGateHive -Machine $machine
        try { $hive.DeleteSubKey($name, $false) }                   # left by a run that ended while nothing was at risk
        finally { $hive.Dispose() }
        if (-not [PCScannerJob.VolatileKey]::Create($machine, $name)) { return @{ Refused = 'busy' } }
        $me = [Diagnostics.Process]::GetCurrentProcess()
        $token = [guid]::NewGuid().ToString('N')
        Write-FixGateValues -Machine $machine -Values @{ Token = $token; What = "$What"; OwnerStarted = $me.StartTime.ToFileTimeUtc(); Owner = $me.Id }
        @{ Gate = @{ Machine = $machine; Token = $token } }
    }
    catch { @{ Refused = 'gate'; Error = $_.Exception.Message } }
}

function Set-FixGateStep {
    param($Gate, [bool]$AtRisk, [int]$StepPid, [long]$StepStarted)
    if (-not $Gate) { return }
    Write-FixGateValues -Machine $Gate.Machine -Token $Gate.Token -Values @{ AtRisk = $AtRisk; StepPid = $StepPid; StepStarted = $StepStarted }
}

# From here only a restart of Windows lifts the block. $false = it could not be written down.
function Set-FixGateUnconfirmed {
    param($Gate, [string]$What)
    if ($Gate) {
        try { Write-FixGateValues -Machine $Gate.Machine -Token $Gate.Token -Values @{ Unconfirmed = $true }; return $true } catch { }
    }
    try {
        Initialize-StepProcess
        $machine = Test-FixGateMachine
        [void][PCScannerJob.VolatileKey]::Create($machine, (Get-FixGateName))
        Write-FixGateValues -Machine $machine -Values @{ Unconfirmed = $true; What = "$What" }
        $true
    }
    catch { $false }
}

# A step that does not block, with a process that would not end: the next change waits for exactly those processes.
function Set-FixGateLingering {
    param($Gate, [int[]]$Ids)
    if (-not $Gate) { return }
    $entries = @(foreach ($id in @($Ids | Where-Object { $_ })) {
            $born = [long]0
            try { $born = [Diagnostics.Process]::GetProcessById($id).StartTime.ToFileTimeUtc() } catch { }
            "${id}:$born"
        })
    if (-not $entries.Count) { return }
    try { Write-FixGateValues -Machine $Gate.Machine -Token $Gate.Token -Values @{ Lingering = ($entries -join ',') } } catch { }
}

# The end of a run. An unconfirmed stop keeps the gate; so does a process that would not end, for as long as it lives.
function Exit-FixGate {
    param($Gate)
    if (-not $Gate) { return }
    try {
        $hive = Open-FixGateHive -Machine $Gate.Machine
        try {
            $name = Get-FixGateName
            $key = $hive.OpenSubKey($name)
            if (-not $key) { return }
            try {
                $mine = [string]$key.GetValue('Token') -ceq $Gate.Token -and -not $key.GetValue('Unconfirmed')
                $lingering = [string]$key.GetValue('Lingering')
            }
            finally { $key.Dispose() }
            if (-not $mine) { return }
            if ($lingering -and (Resolve-FixGateState -Values @{ Lingering = $lingering; Released = 1 }) -eq 'busy') {
                Write-FixGateValues -Machine $Gate.Machine -Token $Gate.Token -Values @{ Released = $true }
            }
            else { $hive.DeleteSubKey($name, $false) }
        }
        finally { $hive.Dispose() }
    }
    catch { }           # left behind it reads as busy until this process ends: never as free too early
}

# ============================================================================
#  One contained process
# ============================================================================
$StepStartupMs = 60000          # PowerShell of a step may start slowly; nothing changes before it is told "go"
$StepKillWaitMs = 15000
$StepLeftoverMs = 120000        # what a program started (DismHost) may end a moment after it
$StepCallExitMs = 15000         # a call that has answered: only its PowerShell still has to close

# $true only when the job is empty and each of its processes has really ended.
function Stop-StepJob {
    param([Parameter(Mandatory)]$Step)
    $Step.Kill($StepKillWaitMs)
}

<#
    Runs one program in a job and does not return before its end is known.

      -Call      @{ Source; Request }: a PowerShell step. It gets the code, says "ready", and changes nothing until it is
                 told "go" - which happens only after the gate says what is at risk. The timeout counts from "go".
      -AtRisk    stopping the job does not stop all the work of this step (it hands it to Windows): never called "stopped"
      -Blocks    the step is destructive: if its stop is not confirmed, fixes are blocked until a restart

    Out: Ended (by itself, with a result), ExitCode, TimedOut, Cancelled, NotStarted, Stopped (0 processes confirmed after
    a kill), StopUnconfirmed (= blocked), EndUnknown (not "stopped", no block), Lingering (a process would not end, no
    block), RunMs, Lines, ErrorText, Response.
#>
function Invoke-ContainedProcess {
    param([Parameter(Mandatory)][string]$File, [string]$Arguments = '', [Text.Encoding]$Encoding = [Text.Encoding]::Default,
        [int]$TimeoutMs = 30000, [bool]$AtRisk = $true, [bool]$Blocks, $Gate, [hashtable]$Control, [hashtable]$Call, [scriptblock]$OnLine)
    $out = [pscustomobject]@{
        Ended = $false; ExitCode = $null; TimedOut = $false; Cancelled = $false; NotStarted = $false; Stopped = $false
        StopUnconfirmed = $false; EndUnknown = $false; Lingering = $false; RunMs = 0; Lines = (New-Object Collections.Generic.List[string]); ErrorText = ''; Response = $null
    }
    if ($Control -and $Control.Cancel) { $out.Cancelled = $true; $out.NotStarted = $true; return $out }
    Initialize-StepProcess
    $step = $null
    $live = $false          # from here on it may be changing the PC
    $settled = $false
    $token = [guid]::NewGuid().ToString('N')
    $blockIfLost = $AtRisk -and $Blocks         # PC Scanner dies in the middle of it: blocked
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        if (-not $Call) { Set-FixGateStep -Gate $Gate -AtRisk $blockIfLost }          # a program changes things at once
        $step = [PCScannerJob.StepProcess]::Start($File, $Arguments, [Environment]::SystemDirectory, $Encoding)
        $born = [long]0
        try { $born = [Diagnostics.Process]::GetProcessById($step.Id).StartTime.ToFileTimeUtc() } catch { }
        if ($Call) {
            # one line each: the code (line breaks as char 1), the request, later "go"
            $code = "$($Call.Source)`nStart-StepCall -Token '$token' -Reader `$stepInput"
            $step.Send($code.Replace("`r`n", "`n").Replace([char]10, [char]1))
            $step.Send([string]$Call.Request)
        }
        else {
            $step.CloseInput()
            $live = $true
            Set-FixGateStep -Gate $Gate -AtRisk $blockIfLost -StepPid $step.Id -StepStarted $born
        }
        $exitedAt = $null
        while ($true) {
            $exited = $step.WaitMain(100)
            $empty = $exited -and $step.Active() -eq 0
            if ($empty) { $step.WaitOutput(3000) }          # everything it wrote, before the last look at it
            $line = $null
            while ($step.TryReadLine([ref]$line)) {
                $at = if ($Call) { $line.IndexOf($token, [StringComparison]::Ordinal) } else { -1 }
                if ($at -ge 0) {
                    $said = $line.Substring($at + $token.Length).Trim()
                    if ($said -ceq 'ready' -and -not $live) {
                        Set-FixGateStep -Gate $Gate -AtRisk $blockIfLost -StepPid $step.Id -StepStarted $born
                        $live = $true
                        $clock.Restart()
                        $step.Send('go')
                    }
                    elseif ($live -and $said.StartsWith('result ')) { $out.Response = $said.Substring(7) }
                }
                elseif ($OnLine) { & $OnLine $line $out.Lines }
                else { $out.Lines.Add($line) }
            }
            if ($empty) {
                $out.Ended = -not $Call -or [bool]$out.Response
                break
            }
            $now = $clock.ElapsedMilliseconds
            if ($exited) { Start-Sleep -Milliseconds 100 }          # WaitMain no longer waits: what is left in the job is waited for here
            if ($exited -or $out.Response) {
                if ($null -eq $exitedAt) { $exitedAt = $now }
                if ($now - $exitedAt -gt $(if ($out.Response) { $StepCallExitMs } else { $StepLeftoverMs })) { break }
            }
            elseif ($Control -and $Control.Cancel) { $out.Cancelled = $true; break }
            elseif (-not $live) { if ($now -gt $StepStartupMs) { break } }
            elseif ($now -gt $TimeoutMs) { $out.TimedOut = $true; break }
        }
        if ($live) { $out.RunMs = [int]$clock.ElapsedMilliseconds }
        if ($out.Ended) {
            if (-not $Call) { $out.ExitCode = $step.ExitCode() }
        }
        else {
            $out.Stopped = [bool](Stop-StepJob -Step $step)
            if ($out.Stopped -and $out.Response) { $out.Ended = $true }         # the call had returned; only its process lingered
            elseif (-not $out.Stopped) {
                if ($Blocks) { $out.StopUnconfirmed = $true }
                else {
                    $out.EndUnknown = $true
                    $out.Lingering = $true
                    Set-FixGateLingering -Gate $Gate -Ids (@($step.Members()) + $step.Id | Select-Object -Unique)
                }
            }
            elseif ($live -and $AtRisk) {
                if ($Blocks) { $out.StopUnconfirmed = $true } else { $out.EndUnknown = $true }
            }
            $out.NotStarted = -not $live
            $step.WaitOutput(1000)
        }
        $out.ErrorText = $step.ErrorText()
        if ($out.StopUnconfirmed) { [void](Set-FixGateUnconfirmed -Gate $Gate -What $File) }
        elseif ($Gate) { try { Set-FixGateStep -Gate $Gate -AtRisk $false } catch { } }
        $settled = $true
        $out
    }
    finally {
        # an error here, or the runspace is being stopped: still killed, and still not called "stopped" without proof
        if (-not $settled) {
            $killed = if ($step) { [bool](Stop-StepJob -Step $step) } else { $true }
            if ($Blocks -and (-not $killed -or ($live -and $AtRisk))) { [void](Set-FixGateUnconfirmed -Gate $Gate -What $File) }
            elseif ($Gate) {
                if (-not $killed) { Set-FixGateLingering -Gate $Gate -Ids (@($step.Members()) + $step.Id | Select-Object -Unique) }
                try { Set-FixGateStep -Gate $Gate -AtRisk $false } catch { }
            }
        }
        if ($step) { $step.Dispose() }
    }
}
