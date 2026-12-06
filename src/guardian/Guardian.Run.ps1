<#
    THE GUARDIAN, stage 2a: the runner - one tick = facts -> engine -> state saved -> delivery. It only GLUES: every
    verdict (what is a finding, what is told, when) is the engine's (Guardian.ps1); the runner passes the notifications on
    exactly as returned, adds none, drops none, rewords none. guardian.enabled = false: a tick does nothing at all (no
    reading, no state written, nothing shown).

      Get-GuardianIdle / Get-GuardianOnAC   the two things the engine is told and never measures itself
      Invoke-GuardianTick                   the glue, for facts already read (tests call it with fakes)
      Start-GuardianTick / Step-GuardianTick  the same, with the facts read in background runspaces of their own
                                            (Start-BackgroundJob): the tray never waits for a disk or Windows Update
    Reading: the emergency level on every tick that is due (emergency.intervalMinutes), the daily level only when the
    engine's plan says so (idle, on mains power, once a day). Nothing in the runner changes the PC.
#>

# ============================================================================
#  Idle and mains power (measured here, given to the engine)
# ============================================================================
function Get-GuardianInputIdleMinutes {
    if (-not ('PCScanner.GuardianInput' -as [type])) {
        Add-Type -Namespace PCScanner -Name GuardianInput -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
[DllImport("user32.dll")] public static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);
public static long IdleMilliseconds() {
    LASTINPUTINFO info = new LASTINPUTINFO(); info.cbSize = (uint)System.Runtime.InteropServices.Marshal.SizeOf(info);
    if (!GetLastInputInfo(ref info)) return -1;
    return (long)((uint)System.Environment.TickCount - info.dwTime);
}
'@
    }
    $ms = [PCScanner.GuardianInput]::IdleMilliseconds()
    if ($ms -lt 0) { return $null }
    $ms / 60000.0
}

# Idle = no keyboard / mouse for daily.idleMinutes. Not measurable = not idle (the slow level then waits).
function Get-GuardianIdle {
    param($Config = (Get-GuardianConfig))
    try { $minutes = Get-GuardianInputIdleMinutes } catch { return $false }
    [bool]($null -ne $minutes -and $minutes -ge $Config.daily.idleMinutes)
}

# On mains power. Not known = not on mains power (the slow level then waits; a desktop reports Online).
function Get-GuardianOnAC {
    try { [string][Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -eq 'Online' } catch { $false }
}

# ============================================================================
#  The glue
# ============================================================================
<#
    One tick with the facts already read (-EmergencyFacts / -DailyFacts: $null = that level was not read now).
    Returns the engine's own result (Notifications, State) plus Ran; the state is saved, then -Deliver gets the
    notifications, in the engine's order. Disabled: Ran = $false and nothing else happens.
#>
function Invoke-GuardianTick {
    param([Parameter(Mandatory)][datetime]$Now, $EmergencyFacts, $DailyFacts, $Config = (Get-GuardianConfig),
        [string]$StatePath = $script:Paths.GuardianState, [scriptblock]$Deliver)
    if (-not $Config.enabled) { return [pscustomobject]@{ Ran = $false; Notifications = @(); State = $null } }
    $state = Read-GuardianState -Path $StatePath
    $emergency = if ($null -ne $EmergencyFacts) { ConvertTo-GuardianEmergencySignals -Facts $EmergencyFacts -Config $Config } else { $null }
    $daily = if ($null -ne $DailyFacts) { ConvertTo-GuardianDailySignals -DriverUpdateFacts $DailyFacts.DriverUpdates -IntegrityFacts $DailyFacts.Integrity -BatteryFacts $DailyFacts.Battery -Config $Config } else { $null }
    $result = Invoke-GuardianDecision -Now $Now -State $state -Emergency $emergency -Daily $daily -Config $Config
    Save-GuardianState -State $result.State -Path $StatePath
    if ($Deliver) { & $Deliver @($result.Notifications) }
    [pscustomobject]@{ Ran = $true; Notifications = @($result.Notifications); State = $result.State }
}

# ============================================================================
#  The same, with the facts read in the background (the tray's timer)
# ============================================================================
$script:GuardianTick = $null      # the tick in progress: its jobs and the time it started

function Get-GuardianCollectFiles {
    param([ValidateSet('emergency', 'daily')][string]$Level)
    $checks = Join-Path (Split-Path -Parent $PSScriptRoot) 'checks'
    $files = if ($Level -eq 'emergency') { 'Stability.Collect.ps1', 'Hardware.Collect.ps1', 'Disk.Collect.ps1', 'Drivers.Collect.ps1' }
    else { 'Stability.Collect.ps1', 'Updates.Collect.ps1', 'Integrity.Collect.ps1', 'DriverUpdates.Collect.ps1', 'System.Collect.ps1', 'Battery.Collect.ps1' }
    @($files | ForEach-Object { Join-Path $checks $_ }) + @($script:Paths.GuardianCollect)
}

# Starts a tick: the engine's plan (with idle and power measured now) says which levels to read. Nothing due: the tick
# still runs, without facts (a pending daily finding, the weekly summary and "all good" do not need new readings).
# -ForceEmergency (an event woke the loop, or the stand-in for a missing SMART event): the emergency level is read now
# even when its interval is not over. The daily level stays the engine's plan only (idle, mains power, once a day).
function Start-GuardianTick {
    param([datetime]$Now = (Get-Date), $Config = (Get-GuardianConfig), [scriptblock]$Deliver, [switch]$ForceEmergency)
    if (-not $Config.enabled -or $script:GuardianTick) { return }
    $plan = Get-GuardianPlan -Now $Now -Idle (Get-GuardianIdle -Config $Config) -OnAC (Get-GuardianOnAC) -State (Read-GuardianState) -Config $Config
    $tick = @{ Started = $Now; Deliver = $Deliver; Config = $Config; Jobs = @{} }
    if ($plan.Emergency -or $ForceEmergency) {
        $tick.Jobs.emergency = Start-BackgroundJob -Dedicated -Files (Get-GuardianCollectFiles -Level emergency) -Command 'Get-GuardianEmergencyFacts' `
            -Parameters @{ WheaHours = [int]$Config.emergency.wheaHours; MinDataGB = [double](Get-Threshold 'disk.minDataDriveGB') }
    }
    if ($plan.Daily) {
        $tick.Jobs.daily = Start-BackgroundJob -Dedicated -Files (Get-GuardianCollectFiles -Level daily) -Command 'Get-GuardianDailyFacts' `
            -Parameters @{ DeadEndDays = [int](Get-Threshold 'integrity.deadEndDays'); DeadEndCodes = @(Get-SystemFilesConfigList -Name DeadEndCodes); CoreServices = @(Get-SystemFilesConfigList -Name CoreServices)
                ReportDir = [string]$script:Paths.Reports }
    }
    $script:GuardianTick = $tick
    Step-GuardianTick
}

# Polled by the guardian's loop (Guardian.Loop.ps1): when every job of the tick has ended (or ran out of time), the tick is completed.
# A job that failed or ran out of time gives no facts: the engine then sees that level as not read - never as clean.
function Step-GuardianTick {
    param([datetime]$Now = (Get-Date), [int]$TimeoutMs = 600000)
    $tick = $script:GuardianTick
    if (-not $tick) { return }
    foreach ($job in @($tick.Jobs.Values)) {
        if (-not $job.Handle.IsCompleted -and ($Now - $tick.Started).TotalMilliseconds -lt $TimeoutMs) { return }
    }
    $facts = @{}
    foreach ($level in @($tick.Jobs.Keys)) {
        $job = $tick.Jobs[$level]
        $facts[$level] = $null
        try {
            if ($job.Handle.IsCompleted) { $facts[$level] = Receive-BackgroundJob -Job $job }
            else { Stop-BackgroundJob -Job $job; Write-Log -Level WARN -Message "Guardian: the $level reading ran out of time - not read." }
        }
        catch { Write-Log -Level WARN -Message "Guardian: the $level reading failed - not read: $($_.Exception.Message)" }
    }
    $script:GuardianTick = $null
    # a level that was due but gave nothing is passed as "read, nothing readable": every signal unread, never clean
    $emergency = if ($tick.Jobs.ContainsKey('emergency')) { if ($facts.emergency) { $facts.emergency } else { New-GuardianUnreadFacts -Now $Now } } else { $null }
    # counters it could not read without rights: from the SYSTEM disk reader's file, when it is fresh and trusted (3c)
    if ($emergency) { $emergency = Add-DiskCounterReadings -Facts $emergency -Readings @(Read-DiskCounterFile -Now $Now) }
    $daily = if ($tick.Jobs.ContainsKey('daily')) { if ($facts.daily) { $facts.daily } else { [pscustomobject]@{ DriverUpdates = $null; Integrity = $null; Battery = $null } } } else { $null }
    Invoke-GuardianTick -Now $Now -EmergencyFacts $emergency -DailyFacts $daily -Config $tick.Config -Deliver $tick.Deliver
}

# Emergency facts of a reading that did not come back: every part unread, so nothing is claimed and "all good" is not said.
function New-GuardianUnreadFacts {
    param([datetime]$Now)
    [pscustomobject]@{ ReadAt = $Now; Volumes = $null; VolumesError = 'not read'; Disks = $null; DisksError = 'not read'; Smart = @(); SmartError = 'not read'
        Devices = $null; DevicesError = 'not read'; Whea = $null; WheaError = 'not read' }
}
