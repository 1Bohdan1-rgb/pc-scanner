<#
    THE GUARDIAN, stage 3a: the LIVING loop - really in the background, and woken by events. Nothing new is decided here:
    the loop only says WHEN the existing tick runs (Guardian.Run.ps1), and the tick and the engine do the rest.

      the loop      one cheap timer (once a second): it starts the light tick every guardian.schedule.lightTickMinutes, and
                    at once when an event woke it (at most once per schedule.eventDebounceSeconds). The heavy (daily) level
                    stays the engine's: once a day, only idle and on mains power - a wake never forces it.
      events        Windows tells the guardian, it does not ask: WHEA hardware errors (System log, WHEA-Logger), device
                    arrivals / removals / errors (WMI Win32_DeviceChangeEvent), a disk predicting its failure (WMI
                    root\wmi MSStorageDriver_FailurePredictEvent). An event only sets a flag (PCScanner.GuardianWake); the
                    timer sees it and runs the same tick, with a fresh emergency reading. ~0 work between events.
      no SMART event  when Windows does not offer that subscription here (class missing, no rights): the light tick runs
                    more often instead (schedule.fallbackTickMinutes), each with a fresh emergency reading - honest, never
                    a guessed SMART state.
      priority      the guardian's process runs below normal priority.
      Windows' Task Scheduler  Register-GuardianSchedule (only when called on purpose - never by itself): at log on, and
                    Windows' own idle trigger / plugged in, only on mains power (the heavy level's moment). -Disable removes both.
    guardian.enabled = false: nothing lives - no loop, no subscription, no task. Nothing here changes the PC beyond the
    guardian's own state file (and, only when asked, its two scheduled tasks).
#>

$script:GuardianLoop = $null              # LastLightAt, LastWakeAt, PendingWake, Watchers, SmartAvailable
$script:GuardianInstance = $null          # the mutex that keeps one guardian per signed-in user
# In the Task Scheduler's own root (a folder of its own may need Administrator rights to be made)
$script:GuardianTaskPath = '\'
$script:GuardianTaskNames = [ordered]@{ logon = 'PC Scanner Guardian (log on)'; heavy = 'PC Scanner Guardian (idle, on mains power)' }

# What Windows is asked to tell (each one only wakes the tick).
$script:GuardianWatchSpecs = @(
    @{ Kind = 'whea'; Type = 'eventlog'; Log = 'System'; Query = "*[System[Provider[@Name='Microsoft-Windows-WHEA-Logger']]]" }
    @{ Kind = 'device'; Type = 'wmi'; Scope = 'root\cimv2'; Query = 'SELECT * FROM Win32_DeviceChangeEvent' }
    @{ Kind = 'smart'; Type = 'wmi'; Scope = 'root\wmi'; Query = 'SELECT * FROM MSStorageDriver_FailurePredictEvent' }
)

# ============================================================================
#  When to tick (pure)
# ============================================================================
<#
    The loop's next step. Pure.
      wake    an event is waiting and the last wake is at least eventDebounceSeconds ago: the tick now
      light   the light interval is over (lightTickMinutes; fallbackTickMinutes when the SMART event cannot be had)
      none    nothing yet (a waiting event stays waiting until the debounce is over)
    Force = the tick reads the emergency level anew (a wake, or the fallback that stands in for the missing event).
#>
function Get-GuardianLoopAction {
    param([Parameter(Mandatory)][datetime]$Now, [Parameter(Mandatory)]$Loop, $Config = (Get-GuardianConfig))
    if (-not $Config.enabled) { return [pscustomobject]@{ Action = 'none'; Force = $false; IntervalMinutes = 0 } }
    $interval = if ($Loop.SmartAvailable) { [double]$Config.schedule.lightTickMinutes } else { [double]$Config.schedule.fallbackTickMinutes }
    $debounced = -not $Loop.LastWakeAt -or ($Now - $Loop.LastWakeAt).TotalSeconds -ge $Config.schedule.eventDebounceSeconds
    if ($Loop.PendingWake -and $debounced) { return [pscustomobject]@{ Action = 'wake'; Force = $true; IntervalMinutes = $interval } }
    if (-not $Loop.LastLightAt -or ($Now - $Loop.LastLightAt).TotalMinutes -ge $interval) {
        return [pscustomobject]@{ Action = 'light'; Force = -not $Loop.SmartAvailable; IntervalMinutes = $interval }
    }
    [pscustomobject]@{ Action = 'none'; Force = $false; IntervalMinutes = $interval }
}

# ============================================================================
#  The wake flag and the subscriptions
# ============================================================================
# The flag Windows' events set (on their own threads) and the loop's timer takes: no PowerShell runs on those threads.
function Initialize-GuardianWakeType {
    if ('PCScanner.GuardianWake' -as [type]) { return }
    Add-Type -ReferencedAssemblies System.Management, System.Core -TypeDefinition @'
using System;
using System.Threading;
using System.Management;
using System.Diagnostics.Eventing.Reader;
namespace PCScanner {
    public static class GuardianWake {
        static int pending;
        static string reason;
        public static void Signal(string why) { reason = why; Interlocked.Exchange(ref pending, 1); }
        public static string Take() { return Interlocked.Exchange(ref pending, 0) == 1 ? (reason ?? "event") : null; }
        public static object WatchEventLog(string log, string query, string why) {
            EventLogWatcher watcher = new EventLogWatcher(new EventLogQuery(log, PathType.LogName, query));
            watcher.EventRecordWritten += delegate(object s, EventRecordWrittenEventArgs e) { if (e.EventRecord != null) e.EventRecord.Dispose(); Signal(why); };
            watcher.Enabled = true;
            return watcher;
        }
        public static object WatchWmi(string scope, string query, string why) {
            ManagementEventWatcher watcher = new ManagementEventWatcher(new ManagementScope(scope), new WqlEventQuery(query));
            watcher.EventArrived += delegate(object s, EventArrivedEventArgs e) { Signal(why); };
            watcher.Start();
            return watcher;
        }
        public static void Stop(object watcher) {
            EventLogWatcher log = watcher as EventLogWatcher;
            if (log != null) { log.Enabled = false; log.Dispose(); return; }
            ManagementEventWatcher wmi = watcher as ManagementEventWatcher;
            if (wmi != null) { wmi.Stop(); wmi.Dispose(); }
        }
    }
}
'@
}

function Start-GuardianWatcher {
    param([Parameter(Mandatory)]$Spec)
    Initialize-GuardianWakeType
    if ($Spec.Type -eq 'eventlog') { return [PCScanner.GuardianWake]::WatchEventLog($Spec.Log, $Spec.Query, $Spec.Kind) }
    [PCScanner.GuardianWake]::WatchWmi($Spec.Scope, $Spec.Query, $Spec.Kind)
}

function Stop-GuardianWatcher {
    param([Parameter(Mandatory)]$Watcher)
    Initialize-GuardianWakeType
    [PCScanner.GuardianWake]::Stop($Watcher)
}

# The event an earlier signal left, or $null (taking it clears it).
function Get-GuardianWake {
    if (-not ('PCScanner.GuardianWake' -as [type])) { return $null }
    [PCScanner.GuardianWake]::Take()
}

<#
    Subscribes to every event of -Specs. One that Windows does not offer here (missing class, no rights) is noted as not
    available - it is never pretended. Returns one entry per spec: Kind, Available, Watcher, Error.
#>
function Register-GuardianWatchers {
    param([object[]]$Specs = $script:GuardianWatchSpecs, [scriptblock]$Start = { param($Spec) Start-GuardianWatcher -Spec $Spec })
    foreach ($spec in @($Specs)) {
        try {
            $watcher = & $Start $spec
            [pscustomobject]@{ Kind = $spec.Kind; Available = $true; Watcher = $watcher; Error = $null }
        }
        catch {
            Write-Log -Level WARN -Message "Guardian: the $($spec.Kind) event is not available here ($($_.Exception.Message))."
            [pscustomobject]@{ Kind = $spec.Kind; Available = $false; Watcher = $null; Error = $_.Exception.Message }
        }
    }
}

function Unregister-GuardianWatchers {
    param([object[]]$Watchers, [scriptblock]$Stop = { param($Watcher) Stop-GuardianWatcher -Watcher $Watcher })
    foreach ($entry in @($Watchers | Where-Object { $_ -and $_.Available -and $_.Watcher })) {
        try { & $Stop $entry.Watcher } catch { Write-Log -Level WARN -Message "Guardian: the $($entry.Kind) event could not be closed: $($_.Exception.Message)" }
    }
}

# ============================================================================
#  The loop
# ============================================================================
function Start-GuardianLoop {
    param($Config = (Get-GuardianConfig), [scriptblock]$StartWatcher = { param($Spec) Start-GuardianWatcher -Spec $Spec })
    if (-not $Config.enabled) { return $false }
    $watchers = @(Register-GuardianWatchers -Start $StartWatcher)
    $smart = @($watchers | Where-Object { $_.Kind -eq 'smart' -and $_.Available }).Count -gt 0
    if (-not $smart) { Write-Log "Guardian: no SMART event here - the light tick runs every $($Config.schedule.fallbackTickMinutes) min instead." }
    $script:GuardianLoop = @{ LastLightAt = $null; LastWakeAt = $null; PendingWake = $null; Watchers = $watchers; SmartAvailable = $smart; Config = $Config }
    $true
}

# One second of the loop: the running tick moves on, or the loop decides whether one starts now.
function Step-GuardianLoop {
    param([datetime]$Now = (Get-Date), [scriptblock]$Deliver)
    $loop = $script:GuardianLoop
    if (-not $loop -or -not $loop.Config.enabled) { return 'none' }
    $woken = Get-GuardianWake
    if ($woken) { $loop.PendingWake = $woken }
    if ($script:GuardianTick) { Step-GuardianTick -Now $Now; return 'busy' }
    $step = Get-GuardianLoopAction -Now $Now -Loop $loop -Config $loop.Config
    if ($step.Action -eq 'none') { return 'none' }
    if ($step.Action -eq 'wake') { Write-Log "Guardian: woken by an event ($($loop.PendingWake))."; $loop.LastWakeAt = $Now; $loop.PendingWake = $null }
    $loop.LastLightAt = $Now
    Start-GuardianTick -Now $Now -Config $loop.Config -Deliver $Deliver -ForceEmergency:([bool]$step.Force)
    $step.Action
}

function Stop-GuardianLoop {
    $loop = $script:GuardianLoop
    if (-not $loop) { return }
    Unregister-GuardianWatchers -Watchers $loop.Watchers
    $script:GuardianLoop = $null
}

# The guardian's process below normal priority (it must never compete with the person's work).
function Set-GuardianLowPriority {
    param($Process = [Diagnostics.Process]::GetCurrentProcess(), [string]$Class = 'BelowNormal')
    try { $Process.PriorityClass = [Diagnostics.ProcessPriorityClass]$Class; $true }
    catch { Write-Log -Level WARN -Message "Guardian: the priority could not be lowered: $($_.Exception.Message)"; $false }
}

# One guardian per signed-in user: $true = this one is it; $false = another one runs already.
function Enter-GuardianInstance {
    param([string]$Name = 'Local\PCScanner.Guardian')
    $created = $false
    $mutex = New-Object Threading.Mutex($true, $Name, [ref]$created)
    if (-not $created) { $mutex.Dispose(); return $false }
    $script:GuardianInstance = $mutex
    $true
}

function Exit-GuardianInstance {
    if ($script:GuardianInstance) { try { $script:GuardianInstance.ReleaseMutex() } catch { }; $script:GuardianInstance.Dispose(); $script:GuardianInstance = $null }
}

# ============================================================================
#  Windows' Task Scheduler (only when called on purpose)
# ============================================================================
<#
    The two tasks, as Task Scheduler objects (made here, registered only by Register-GuardianSchedule):
      log on   when the person signs in: the guardian starts with Windows (any power)
      heavy    Windows' own idle trigger, and the power-source change (Kernel-Power 105: plugged in), with the conditions
               "only when idle" and "only on mains power" - the heavy level's moment. It only STARTS the guardian when it
               is not running yet (one guardian per user); the engine still reads the daily level at most once a day.
    Both: for the signed-in user only, without Administrator rights, below normal priority, never stopped by the
    Scheduler (not at the end of idle, not on battery: the guardian ends itself, from the tray's Exit).
    No window at all (1.2): the task runs "PC Scanner.exe" /guardian of the same copy (src\launcher\Launcher.cs), a window
    program that starts PowerShell with no console - powershell.exe -WindowStyle Hidden itself still flashes a console
    window (or opens Windows Terminal, the default terminal of Windows 11). Only without the .exe (a developer's copy that
    was never built) the task runs powershell.exe directly, as before.
#>
function Get-GuardianLauncher {
    param([Parameter(Mandatory)][string]$Script)
    $root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $Script))
    if (-not $root) { return $null }
    $exe = Join-Path $root 'PC Scanner.exe'
    if ((Test-Path -LiteralPath $exe -PathType Leaf) -and $Script -eq (Join-Path $root 'src\guardian\Start-Guardian.ps1')) { $exe } else { $null }
}

function Get-GuardianScheduleTasks {
    param($Config = (Get-GuardianConfig), [string]$Script = (Join-Path $PSScriptRoot 'Start-Guardian.ps1'),
        [string]$User = [Security.Principal.WindowsIdentity]::GetCurrent().Name, [string]$Launcher = (Get-GuardianLauncher -Script $Script))
    $action = if ($Launcher) { New-ScheduledTaskAction -Execute $Launcher -Argument '/guardian' }
    else { New-ScheduledTaskAction -Execute (Join-Path $PSHOME 'powershell.exe') -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "{0}"' -f $Script) }
    $principal = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited
    $describe = 'PC Scanner guardian: it only reads, changes nothing, and ends at once while guardian.enabled is false.'

    $logonSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -Priority 7
    $logon = New-ScheduledTask -Action $action -Principal $principal -Settings $logonSettings -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $User) -Description $describe

    $taskNs = 'Root/Microsoft/Windows/TaskScheduler'
    $idle = New-CimInstance -CimClass (Get-CimClass -Namespace $taskNs -ClassName MSFT_TaskIdleTrigger) -ClientOnly
    $idle.Enabled = $true
    $power = New-CimInstance -CimClass (Get-CimClass -Namespace $taskNs -ClassName MSFT_TaskEventTrigger) -ClientOnly
    $power.Enabled = $true
    $power.Subscription = "<QueryList><Query Id=`"0`" Path=`"System`"><Select Path=`"System`">*[System[Provider[@Name='Microsoft-Windows-Kernel-Power'] and EventID=105]]</Select></Query></QueryList>"
    # not -AllowStartIfOnBatteries: it starts on mains power only; -DontStopIfGoingOnBatteries: once started it lives on
    $heavySettings = New-ScheduledTaskSettingsSet -RunOnlyIfIdle -IdleDuration ([TimeSpan]::FromMinutes([double]$Config.daily.idleMinutes)) -IdleWaitTimeout ([TimeSpan]::FromHours(1)) `
        -DontStopOnIdleEnd -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -Priority 7
    $heavy = New-ScheduledTask -Action $action -Principal $principal -Settings $heavySettings -Trigger @($idle, $power) -Description $describe

    @(
        [pscustomobject]@{ Name = $script:GuardianTaskNames.logon; Task = $logon }
        [pscustomobject]@{ Name = $script:GuardianTaskNames.heavy; Task = $heavy }
    )
}

<#
    The SYSTEM disk reader (src\setup\ElevatedTask.ps1, src\guardian\DiskCounters.ps1): registered with the guardian's
    schedule, only for an installed copy whose folder passes Get-AppTreeProblems, and only with Administrator rights now
    (a SYSTEM task needs them). Returns @{ Registered; Why }.
#>
function Register-DiskReaderTask {
    param([string]$AppRoot = $script:AppRoot, [bool]$IsAdmin = (Test-IsAdmin))
    if ($script:InstallKind -ne 'installed') { return @{ Registered = $false; Why = 'PC Scanner is not installed in Program Files' } }
    if (-not $IsAdmin) { return @{ Registered = $false; Why = 'it needs Administrator rights (run it again as Administrator)' } }
    $problems = @(Get-AppTreeProblems -Root $AppRoot)
    if ($problems.Count) { return @{ Registered = $false; Why = "its folder is not safe for a SYSTEM task: $($problems -join '; ')" } }
    try {
        [void](Register-ScheduledTask -Xml (Get-DiskReaderTaskXml -AppRoot $AppRoot) -TaskPath $script:ElevatedTaskFolder -TaskName $script:DiskReaderTaskName -Force -ErrorAction Stop)
        @{ Registered = $true; Why = $null }
    }
    catch { @{ Registered = $false; Why = "the Task Scheduler refused it: $($_.Exception.Message)" } }
}

function Unregister-DiskReaderTask {
    if (-not (Get-ScheduledTask -TaskPath $script:ElevatedTaskFolder -TaskName $script:DiskReaderTaskName -ErrorAction SilentlyContinue)) { return $false }
    try { Unregister-ScheduledTask -TaskPath $script:ElevatedTaskFolder -TaskName $script:DiskReaderTaskName -Confirm:$false -ErrorAction Stop; $true }
    catch { Write-Log -Level WARN -Message "Guardian: the disk reader task could not be removed: $($_.Exception.Message)"; $false }
}

<#
    Starts the guardian with Windows (the two tasks above) - ONLY when called on purpose: PC Scanner never calls it by
    itself. -Disable removes both. guardian.enabled = false: nothing is registered (removing still works). A task that
    Windows refuses is reported (Errors), never claimed as registered.
      powershell -NoProfile -ExecutionPolicy Bypass -File src\guardian\Start-Guardian.ps1 -Schedule on    (or off)
#>
function Register-GuardianSchedule {
    param([switch]$Disable, $Config = (Get-GuardianConfig), [string]$Script = (Join-Path $PSScriptRoot 'Start-Guardian.ps1'))
    $done = New-Object Collections.ArrayList
    $errors = New-Object Collections.ArrayList
    if ($Disable) {
        foreach ($name in $script:GuardianTaskNames.Values) {
            if (-not (Get-ScheduledTask -TaskName $name -TaskPath $script:GuardianTaskPath -ErrorAction SilentlyContinue)) { continue }
            try { Unregister-ScheduledTask -TaskName $name -TaskPath $script:GuardianTaskPath -Confirm:$false -ErrorAction Stop; [void]$done.Add($name) }
            catch { [void]$errors.Add("${name}: $($_.Exception.Message)") }
        }
        if (Unregister-DiskReaderTask) { [void]$done.Add($script:DiskReaderTaskName) }
        return [pscustomobject]@{ Registered = $false; Removed = @($done); Tasks = @(); Errors = @($errors) }
    }
    if (-not $Config.enabled) {
        Write-Log -Level WARN -Message 'Guardian: not registered with the Task Scheduler - guardian.enabled is false.'
        return [pscustomobject]@{ Registered = $false; Removed = @(); Tasks = @(); Errors = @('the guardian is off (its enabled is false)') }
    }
    foreach ($item in @(Get-GuardianScheduleTasks -Config $Config -Script $Script)) {
        try { [void](Register-ScheduledTask -TaskName $item.Name -TaskPath $script:GuardianTaskPath -InputObject $item.Task -Force -ErrorAction Stop); [void]$done.Add($item.Name) }
        catch { [void]$errors.Add("$($item.Name): $($_.Exception.Message)") }
    }
    # the disk reader (SYSTEM): only an installed copy whose folder only Administrators can change, with rights now
    $reader = Register-DiskReaderTask
    if ($reader.Registered) { [void]$done.Add($script:DiskReaderTaskName) } elseif ($reader.Why) { Write-Log "Guardian: no disk reader task - $($reader.Why)." }
    foreach ($e in $errors) { Write-Log -Level WARN -Message "Guardian: the Task Scheduler refused $e" }
    [pscustomobject]@{ Registered = ($done.Count -ge $script:GuardianTaskNames.Count); Removed = @(); Tasks = @($done); Errors = @($errors) }
}