<#
    Guardian 24/7 - its start with Windows follows PRO by itself (1.2). No consent box, no start / stop button:
      Automatic  PRO active (a licence, the owner's key, PCSCANNER_DEMO_UNLOCK), an installed copy (Program Files), its
                 start with Windows not registered yet -> registered through ONE Windows confirmation (UAC):
                 Register-GuardianScheduleElevated runs Start-Guardian.ps1 -Schedule on as Administrator. Asked
                   at the start   a moment after the window shows - once per session, and not again after a "No"
                   after the activation of PRO   once, whatever an earlier "No" said (a new activation is a new intent)
                 Never in demo mode, never for a working copy (it would point the tasks at its own folder).
      "No" in UAC, or Windows refuses: nothing breaks, nothing nags - remembered (settings.json
                 guardianScheduleDeclinedAt), and the Premium block says "not on" with "Turn on 24/7 protection", which
                 makes the same call. Registered = that mark is cleared.
      PRO gone   (cancelled / expired) its start with Windows is removed (Invoke-GuardianScheduleFollowPro ->
                 Register-GuardianSchedule -Disable).
    The Premium block (Get-PremiumManageView) shows what really is: "on" only where the Task Scheduler has the tasks.
    $script:SchedulerRegisterLive is ON, switched on for the 1.2 release. It stays a switch: $false = nothing is registered with or removed
    from the Task Scheduler, the automatic call ends as 'notLive', quietly, and the button says so. The tests run with it
    off (tests\TestHelpers.ps1) and turn it on only around their stand-ins.
#>
$script:SchedulerRegisterLive = $true
$script:GuardianScheduleDeclinedKey = 'guardianScheduleDeclinedAt'    # settings.json: the last "No" / refusal (round-trip date)
$script:GuardianScheduleAutoTried = $false                            # the automatic call: once per session
$script:GuardianScheduleState = $null                                 # this session: 'registering' | 'registered' | 'cancelled' | 'failed' | 'notLive'
$script:GuardianScheduleWaitSeconds = 120                             # the elevated registration may take this long, at most

function Test-SchedulerRegisterLive { [bool]$script:SchedulerRegisterLive }

# Guardian's start with Windows is registered (either of its two tasks). Only reads.
function Test-GuardianScheduled {
    try { [bool]@(foreach ($name in $script:GuardianTaskNames.Values) { Get-ScheduledTask -TaskPath $script:GuardianTaskPath -TaskName $name -ErrorAction SilentlyContinue }).Count }
    catch { $false }
}

<#
    Register automatically or not (pure): 'register' / 'none'.
      activation  right after a successful activation - whatever an earlier "No" said, also when tried in this session
      startup     a moment after PC Scanner starts - not after a "No" (the button is there), once per session
    Both: PRO active, not demo mode, an installed copy, not registered yet, not registering right now.
#>
function Get-GuardianScheduleAutoAction {
    param([Parameter(Mandatory)][ValidateSet('activation', 'startup')][string]$Trigger, [bool]$Unlocked, [bool]$Demo, [bool]$Installed,
        [bool]$Scheduled, [bool]$Declined, [bool]$Tried, [bool]$Busy)
    if (-not $Unlocked -or $Demo -or -not $Installed) { return 'none' }
    if ($Scheduled -or $Busy) { return 'none' }
    if ($Trigger -eq 'startup' -and ($Declined -or $Tried)) { return 'none' }
    'register'
}

# When the last "No" / refusal was ($null = never, or not readable).
function Get-GuardianScheduleDeclinedAt {
    $text = if ($script:SettingsExtra) { [string]$script:SettingsExtra[$script:GuardianScheduleDeclinedKey] } else { '' }
    if (-not $text) { return $null }
    try { [datetime]::Parse($text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) } catch { $null }
}

function Save-GuardianScheduleDeclined {
    param([datetime]$At = (Get-Date))
    if (-not $script:SettingsExtra) { $script:SettingsExtra = [ordered]@{} }
    $script:SettingsExtra[$script:GuardianScheduleDeclinedKey] = $At.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
    Save-Settings
}

function Clear-GuardianScheduleDeclined {
    if (-not $script:SettingsExtra -or -not $script:SettingsExtra.Contains($script:GuardianScheduleDeclinedKey)) { return }
    $script:SettingsExtra.Remove($script:GuardianScheduleDeclinedKey)
    Save-Settings
}

<#
    Waits for the elevated process, the window kept alive meanwhile (it paints "Turning on..." and stays responsive -
    a second click is refused by the 'registering' state). Its exit code; throws after -TimeoutSeconds.
#>
function Wait-GuardianElevatedProcess {
    param([Parameter(Mandatory)]$Process, [int]$TimeoutSeconds = $script:GuardianScheduleWaitSeconds)
    $until = (Get-Date).AddSeconds($TimeoutSeconds)
    $dispatcher = [Windows.Threading.Dispatcher]::CurrentDispatcher
    while (-not $Process.HasExited) {
        if ((Get-Date) -gt $until) { throw "the registration did not finish within $TimeoutSeconds s" }
        try { $dispatcher.Invoke([Action] {}, [Windows.Threading.DispatcherPriority]::Background) } catch { }
        Start-Sleep -Milliseconds 50
    }
    $Process.ExitCode
}

<#
    Guardian's start with Windows, registered as Administrator - Start-Guardian.ps1 -Schedule on in its own process
    (-Verb RunAs: Windows' UAC asks, ONCE). Then read back: registered only when the Task Scheduler really has it.
    Returns @{ State = 'registered' | 'notLive' | 'cancelled' | 'failed'; Reason }. -Run / -Verify are stand-ins for tests.
    With $script:SchedulerRegisterLive off: 'notLive', nothing is started.
#>
function Register-GuardianScheduleElevated {
    param([string]$Script = (Join-Path (Split-Path -Parent $PSScriptRoot) 'guardian\Start-Guardian.ps1'),
        [scriptblock]$Run = {
            param($File, $Arguments)
            $process = Start-Process -FilePath $File -ArgumentList $Arguments -Verb RunAs -WindowStyle Hidden -PassThru -ErrorAction Stop
            Wait-GuardianElevatedProcess -Process $process
        },
        [scriptblock]$Verify = { Test-GuardianScheduled })
    if (-not (Test-SchedulerRegisterLive)) {
        Write-Log 'Guardian: its start with Windows is not switched on in this version (SchedulerRegisterLive is off) - nothing was registered.'
        return @{ State = 'notLive'; Reason = $null }
    }
    $arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Schedule on' -f $Script
    try { $code = & $Run (Join-Path $PSHOME 'powershell.exe') $arguments }
    catch {
        $inner = $_.Exception
        while ($inner.InnerException) { $inner = $inner.InnerException }
        # 1223 = ERROR_CANCELLED: "No" in Windows' UAC prompt
        if (($inner -is [ComponentModel.Win32Exception] -and $inner.NativeErrorCode -eq 1223) -or $_.Exception.Message -match 'canceled by the user|cancelled by the user') {
            Write-Log 'Guardian: its start with Windows - Windows'' confirmation was declined; nothing was registered.'
            return @{ State = 'cancelled'; Reason = $null }
        }
        Write-Log -Level WARN -Message "Guardian: its start with Windows could not be registered: $($_.Exception.Message)"
        return @{ State = 'failed'; Reason = $_.Exception.Message }
    }
    if (& $Verify) {
        Write-Log 'Guardian: its start with Windows is registered (at log on, at idle) - Guardian checks PRO each time it starts.'
        return @{ State = 'registered'; Reason = $null }
    }
    $reason = "the Task Scheduler does not have it (exit code $code)"
    Write-Log -Level WARN -Message "Guardian: its start with Windows could not be registered: $reason."
    @{ State = 'failed'; Reason = $reason }
}

<#
    The registration carried out - the automatic call and the button "Turn on 24/7 protection" make the same one.
    While it runs the Premium block says "Turning on..."; then it shows what really is. Registered = an earlier "No"
    forgotten; "No" / refused = remembered (the start asks no more; the button stays). The button says what happened
    when it did not work; the automatic call says nothing (the block shows it). Returns the state ('busy' = already
    running). -Register is a stand-in for tests.
#>
function Invoke-GuardianScheduleRegister {
    param([Parameter(Mandatory)][ValidateSet('auto', 'button')][string]$Trigger, [scriptblock]$Register = { Register-GuardianScheduleElevated })
    if ($script:GuardianScheduleState -eq 'registering') { return 'busy' }
    Write-Log "Guardian: registering its start with Windows ($Trigger)."
    $script:GuardianScheduleState = 'registering'
    Update-GuardianOffer
    $result = $null
    try { $result = & $Register }
    catch { $result = @{ State = 'failed'; Reason = $_.Exception.Message }; Write-Log -Level WARN -Message "Guardian: its start with Windows could not be registered: $($_.Exception.Message)" }
    $state = [string]$result.State
    $script:GuardianScheduleState = $state
    if ($state -eq 'registered') { Clear-GuardianScheduleDeclined }
    elseif ($state -in 'cancelled', 'failed') { Save-GuardianScheduleDeclined }
    Update-GuardianOffer
    if ($Trigger -eq 'button' -and $state -ne 'registered') {
        $message = switch ($state) {
            'notLive' { Get-Text -Key 'premium.schedule.notReady' }
            'cancelled' { Get-Text -Key 'premium.schedule.cancelled' }
            default { Get-Text -Key 'premium.schedule.failed' -Arguments @{ reason = [string]$result.Reason } }
        }
        [void](Show-ConfirmDialog -Title (Get-Text -Key 'premium.schedule.title') -Message $message -ConfirmText (Get-Text -Key 'premium.close'))
    }
    $state
}

# The automatic call, where Get-GuardianScheduleAutoAction says so. Returns 'none' or what the registration did.
function Request-GuardianScheduleAuto {
    param([Parameter(Mandatory)][ValidateSet('activation', 'startup')][string]$Trigger, [scriptblock]$Register = { Register-GuardianScheduleElevated })
    $action = Get-GuardianScheduleAutoAction -Trigger $Trigger -Unlocked (Test-ProUnlocked) -Demo ([bool]$script:DemoMode) -Installed ($script:InstallKind -eq 'installed') `
        -Scheduled (Test-GuardianScheduled) -Declined ([bool](Get-GuardianScheduleDeclinedAt)) -Tried $script:GuardianScheduleAutoTried `
        -Busy ($script:GuardianScheduleState -eq 'registering')
    if ($action -ne 'register') { return 'none' }
    $script:GuardianScheduleAutoTried = $true
    Invoke-GuardianScheduleRegister -Trigger auto -Register $Register
}

# A moment later (the window or the "Activated" state painted first; never inside the start's own events; never over
# the "What's new" card - it waits until that is closed).
function Start-GuardianScheduleAuto {
    param([Parameter(Mandatory)][ValidateSet('activation', 'startup')][string]$Trigger, [int]$DelayMs = 1500)
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds($DelayMs)
    $timer.Tag = $Trigger
    $timer.add_Tick({ param($sender, $e) if ($script:WhatsNewOpen) { return }; $sender.Stop(); $trigger = [string]$sender.Tag; Invoke-UiAction { [void](Request-GuardianScheduleAuto -Trigger $trigger) } })
    $timer.Start()
}

<#
    PRO gone (cancelled, expired, no good check for too long) while Guardian's start with Windows is registered: it is
    removed (Register-GuardianSchedule -Disable). Not while $script:SchedulerRegisterLive is off - then only logged.
    (Even left there, the task harms nothing: Guardian checks PRO first and ends at once.)
#>
function Invoke-GuardianScheduleFollowPro {
    param([bool]$Unlocked = (Test-ProUnlocked), [bool]$Scheduled = (Test-GuardianScheduled))
    if ($Unlocked -or -not $Scheduled) { return 'none' }
    if (-not (Test-SchedulerRegisterLive)) {
        Write-Log 'Guardian: PRO is not active and its start with Windows is registered - not removed in this version (SchedulerRegisterLive is off); Guardian ends at once by itself.'
        return 'notLive'
    }
    $result = Register-GuardianSchedule -Disable
    foreach ($e in @($result.Errors)) { Write-Log -Level WARN -Message "Guardian: $e" }
    Write-Log ('Guardian: PRO is not active - its start with Windows was removed ({0}).' -f (@($result.Removed) -join ', '))
    'removed'
}
