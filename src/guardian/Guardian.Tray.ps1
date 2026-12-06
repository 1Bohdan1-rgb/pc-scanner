<#
    THE GUARDIAN, stage 2a: delivery - a tray icon and a Windows toast. It shows what the engine returned and nothing
    else: no finding of its own, no words of its own for a finding (the engine's texts, Format-GuardianNotification),
    no second "inform once" (the engine's state does that: one notification = one toast).

      tray colour   red      a red finding is open (not muted): its threshold's or Windows' own verdict
                    yellow   something to look at (a yellow finding - an early sign or a trend -, a muted red one), or NOT everything checked
                             (no reading yet, a required signal not read, readings too old) - "Not checked", never red
                    green    nothing open, and every required signal read recently and clean
      menu          the recommended actions of the open findings that have a tool to open (stage 3c: "Open Windows
                    Backup - <finding>", "Free up disk space - <finding>" ...; a click opens it, nothing more) / Open the
                    latest report / Mute this finding (the open ones) / Settings ("All good" messages on / off, the
                    settings file) / Exit
      toast         Windows' own notification (WinRT), with the recommended action in words; a disk that may fail also
                    gets a button that opens Windows' backup (a protocol link Windows itself opens - no code of ours
                    runs). Where it cannot be shown, the tray's balloon (the same words).
    Started by src\guardian\Start-Guardian.ps1 (off by default: nothing is shown while guardian.enabled is false). The
    tray drives the guardian's loop (Guardian.Loop.ps1): one cheap timer that starts the tick on schedule or when a
    Windows event woke it; the readings run in background runspaces (Guardian.Run.ps1). Exit closes the loop and every
    event subscription.
#>

$script:GuardianAppId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'      # PowerShell's own, registered by Windows
$script:GuardianTray = $null
$script:GuardianTooltipMax = 63          # NotifyIcon.Text longer than 63 characters throws (.NET Framework)

# ============================================================================
#  What the tray shows (pure)
# ============================================================================
function Get-GuardianOpenFindings {
    param([Parameter(Mandatory)]$State, [switch]$Unmuted)
    foreach ($finding in @(@($State.Active.emergency) + @($State.Active.daily) | Where-Object { $_ })) {
        if ($Unmuted -and $State.Muted.Contains([string]$finding.Key)) { continue }
        $finding
    }
}

function Get-GuardianTrayStatus {
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][datetime]$Now, $Config = (Get-GuardianConfig))
    # red = an open, unmuted finding whose own colour is red (the threshold's or Windows' verdict - not its level)
    $red = @(Get-GuardianOpenFindings -State $State -Unmuted | Where-Object { (Get-GuardianFindingColor $_) -eq 'red' })
    if ($red.Count) { return [pscustomobject]@{ Color = 'red'; TextKey = 'guardian.tray.red'; Args = @{ count = [double]$red.Count } } }
    $open = @(Get-GuardianOpenFindings -State $State)
    if ($open.Count) { return [pscustomobject]@{ Color = 'yellow'; TextKey = 'guardian.tray.attention'; Args = @{ count = [double]$open.Count } } }
    if (-not $State.LastEmergencyAt) { return [pscustomobject]@{ Color = 'yellow'; TextKey = 'guardian.tray.notYet'; Args = @{} } }
    $fresh = ($Now - $State.LastEmergencyAt).TotalMinutes -le $Config.reassurance.maxSignalAgeMinutes
    $unread = @($Config.reassurance.requiredSources | Where-Object { -not $fresh -or [string]$State.Sources[$_] -ne 'ok' })
    if ($unread.Count) {
        return [pscustomobject]@{ Color = 'yellow'; TextKey = 'guardian.tray.notChecked'; Args = @{ sources = (New-JoinedTextArg -Keys @($unread | ForEach-Object { "guardian.source.$_" })) } }
    }
    [pscustomobject]@{ Color = 'green'; TextKey = 'guardian.tray.green'; Args = @{ time = $State.LastEmergencyAt.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture) } }
}

function Format-GuardianTooltip {
    param([Parameter(Mandatory)]$Status)
    $text = 'PC Scanner - ' + (Get-Text -Key $Status.TextKey -Arguments $Status.Args)
    if ($text.Length -gt $script:GuardianTooltipMax) { $text = $text.Substring(0, $script:GuardianTooltipMax - 3) + '...' }
    $text
}

# The recommended actions with a button (stage 3c): one per open, unmuted finding whose action has a tool to open.
# A finding kept by an older state without its trigger gets it from its kind (the same mapping).
function Get-GuardianActionChoices {
    param([Parameter(Mandatory)]$State)
    foreach ($finding in @(Get-GuardianOpenFindings -State $State -Unmuted)) {
        $arguments = ConvertTo-GuardianArgs $finding.Args
        $trigger = if ($finding.Trigger) { [string]$finding.Trigger } else { (Get-GuardianAdvice -Kind ([string]$finding.Kind) -Arguments $arguments).Trigger }
        if (-not $trigger) { continue }
        $note = New-GuardianNotification -Kind alert -Level ([string]$finding.Level) -Key ([string]$finding.Key) -TextKey ([string]$finding.TextKey) -Arguments $arguments -Reasons @($finding.Reasons)
        [pscustomobject]@{ Key = [string]$finding.Key; Trigger = $trigger; TextKey = 'guardian.trigger.' + ($trigger -replace '^scanner:', ''); Title = (Format-GuardianNotification -Notification $note).Title }
    }
}

# The toast's XML: the engine's words, and - only for Windows' own backup - a button Windows itself opens. Pure.
function Get-GuardianToastXml {
    param([Parameter(Mandatory)]$Words, $Notification)
    $lines = @($Words.Title, $Words.Text, $Words.Action | Where-Object { $_ })
    $xml = '<toast><visual><binding template="ToastGeneric">' + (($lines | ForEach-Object { '<text>' + [Security.SecurityElement]::Escape([string]$_) + '</text>' }) -join '') + '</binding></visual>'
    if ($Notification -and [string]$Notification.Trigger -eq 'windowsBackup' -and $Words.Button) {
        $xml += '<actions><action content="' + [Security.SecurityElement]::Escape([string]$Words.Button) + '" activationType="protocol" arguments="ms-settings:backup"/></actions>'
    }
    $xml + '</toast>'
}

# The open findings that can be muted, with the engine's own title for each.
function Get-GuardianMuteChoices {
    param([Parameter(Mandatory)]$State)
    foreach ($finding in @(Get-GuardianOpenFindings -State $State -Unmuted)) {
        $note = New-GuardianNotification -Kind alert -Level ([string]$finding.Level) -Key ([string]$finding.Key) -TextKey ([string]$finding.TextKey) -Arguments (ConvertTo-GuardianArgs $finding.Args) -Reasons @($finding.Reasons)
        [pscustomobject]@{ Key = [string]$finding.Key; Title = (Format-GuardianNotification -Notification $note).Title }
    }
}

# The newest HTML report in reports\ (or $null).
function Get-LatestGuardianReport {
    param([string]$Folder = $script:Paths.Reports)
    if (-not $Folder -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $null }
    $newest = @(Get-ChildItem -LiteralPath $Folder -Filter '*.html' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)[0]
    if ($newest) { $newest.FullName } else { $null }
}

# The menu, as data: what is there, what is enabled, what is ticked.
function Get-GuardianMenuModel {
    param([Parameter(Mandatory)]$State, [string]$ReportsFolder = $script:Paths.Reports, $Config = (Get-GuardianConfig))
    $report = Get-LatestGuardianReport -Folder $ReportsFolder
    $choices = @(Get-GuardianMuteChoices -State $State)
    $actions = @(Get-GuardianActionChoices -State $State)
    [pscustomobject]@{
        Actions     = $actions
        OpenReport  = [pscustomobject]@{ TextKey = 'guardian.tray.menu.openReport'; Enabled = [bool]$report; Path = $report }
        Mute        = [pscustomobject]@{ TextKey = 'guardian.tray.menu.mute'; Enabled = [bool]$choices.Count; Choices = $choices }
        Settings    = [pscustomobject]@{ TextKey = 'guardian.tray.menu.settings'
            Reassurance = [pscustomobject]@{ TextKey = 'guardian.tray.menu.reassurance'; Checked = [bool]($Config.reassurance.enabled -and -not $State.ReassuranceOff); Enabled = [bool]$Config.reassurance.enabled }
            File        = [pscustomobject]@{ TextKey = 'guardian.tray.menu.settingsFile'; Path = $script:Paths.Thresholds } }
        Exit        = [pscustomobject]@{ TextKey = 'guardian.tray.menu.exit' }
    }
}

# ============================================================================
#  Delivery
# ============================================================================
# One toast per notification the engine returned, in its order ("skip" is the engine saying: nothing to show).
# -Show gets the engine's words: Title, Text, Action, and the notification itself.
function Send-GuardianNotifications {
    param([object[]]$Notifications, [scriptblock]$Show = { param($Words, $Notification) Show-GuardianToast -Words $Words -Notification $Notification })
    $sent = 0
    foreach ($notification in @($Notifications | Where-Object { $_ -and $_.Kind -ne 'skip' })) {
        & $Show (Format-GuardianNotification -Notification $notification) $notification
        $sent++
    }
    $sent
}

# Windows' own toast; the tray's balloon where it cannot be shown. Returns which one was used.
function Show-GuardianToast {
    param([Parameter(Mandatory)]$Words, $Notification)
    try {
        [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        [void][Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
        $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
        $xml.LoadXml((Get-GuardianToastXml -Words $Words -Notification $Notification))
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($script:GuardianAppId).Show((New-Object Windows.UI.Notifications.ToastNotification $xml))
        return 'toast'
    }
    catch {
        if ($script:GuardianTray -and $script:GuardianTray.Icon) {
            $icon = if ($Notification -and $Notification.Kind -eq 'alert') { [Windows.Forms.ToolTipIcon]::Warning } else { [Windows.Forms.ToolTipIcon]::Info }
            $script:GuardianTray.Icon.ShowBalloonTip(15000, [string]$Words.Title, (@($Words.Text, $Words.Action | Where-Object { $_ }) -join "`n"), $icon)
            return 'balloon'
        }
        Write-Log -Level WARN -Message "Guardian: a notification could not be shown: $($_.Exception.Message)"
        return 'none'
    }
}

# Mute one finding from the tray: the engine's state, saved; nothing else changes.
function Invoke-GuardianMute {
    param([Parameter(Mandatory)][string]$Key, [string]$StatePath = $script:Paths.GuardianState, [bool]$Muted = $true)
    $state = Set-GuardianMute -State (Read-GuardianState -Path $StatePath) -Key $Key -Muted $Muted
    Save-GuardianState -State $state -Path $StatePath
    $state
}

function Invoke-GuardianReassuranceSwitch {
    param([bool]$Enabled, [string]$StatePath = $script:Paths.GuardianState)
    $state = Set-GuardianReassurance -State (Read-GuardianState -Path $StatePath) -Enabled $Enabled
    Save-GuardianState -State $state -Path $StatePath
    $state
}

# ============================================================================
#  The tray (Windows Forms)
# ============================================================================
# A plain round icon in the colour of the state, drawn here (no image file needed).
function New-GuardianTrayIcon {
    param([ValidateSet('green', 'yellow', 'red')][string]$Color)
    Add-Type -AssemblyName System.Drawing
    $rgb = @{ green = @(46, 160, 67); yellow = @(219, 171, 9); red = @(207, 34, 46) }[$Color]
    $bitmap = New-Object Drawing.Bitmap 16, 16
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    try {
        $graphics.SmoothingMode = 'AntiAlias'
        $graphics.Clear([Drawing.Color]::Transparent)
        $brush = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(255, $rgb[0], $rgb[1], $rgb[2]))
        $graphics.FillEllipse($brush, 1, 1, 14, 14)
        $brush.Dispose()
    }
    finally { $graphics.Dispose() }
    [Drawing.Icon]::FromHandle($bitmap.GetHicon())
}

function Update-GuardianTray {
    $tray = $script:GuardianTray
    if (-not $tray) { return }
    $state = Read-GuardianState
    $status = Get-GuardianTrayStatus -State $state -Now (Get-Date)
    if (-not $tray.Icons.ContainsKey($status.Color)) { $tray.Icons[$status.Color] = New-GuardianTrayIcon -Color $status.Color }
    $tray.Icon.Icon = $tray.Icons[$status.Color]
    $tray.Icon.Text = Format-GuardianTooltip -Status $status
    $tray.Status = $status
    try { Update-GuardianPetForState -TrayColor $status.Color } catch { }      # a red mascot walks away when red is gone (mute, fixed)
}

# The context menu, rebuilt each time it opens (the open findings change).
function Update-GuardianMenu {
    $tray = $script:GuardianTray
    $model = Get-GuardianMenuModel -State (Read-GuardianState)
    $menu = $tray.Menu
    $menu.Items.Clear()
    # the recommended actions first: a click opens the tool (Invoke-GuardianTrigger) - nothing runs by itself
    foreach ($action in @($model.Actions)) {
        $item = $menu.Items.Add(('{0} - {1}' -f (Get-Text -Key $action.TextKey), $action.Title))
        $item.Tag = $action.Trigger
        $item.add_Click({ param($sender, $e) try { [void](Invoke-GuardianTrigger -Trigger ([string]$sender.Tag)) } catch { Write-Log -Level WARN -Message "Guardian: the action could not be opened: $($_.Exception.Message)" } })
    }
    if (@($model.Actions).Count) { [void]$menu.Items.Add((New-Object Windows.Forms.ToolStripSeparator)) }
    $report = $menu.Items.Add((Get-Text -Key $model.OpenReport.TextKey))
    $report.Enabled = $model.OpenReport.Enabled
    $report.Tag = $model.OpenReport.Path
    $report.add_Click({ param($sender, $e) if ($sender.Tag) { Start-Process -FilePath $sender.Tag } })
    $mute = New-Object Windows.Forms.ToolStripMenuItem (Get-Text -Key $model.Mute.TextKey)
    $mute.Enabled = $model.Mute.Enabled
    foreach ($choice in $model.Mute.Choices) {
        $item = $mute.DropDownItems.Add([string]$choice.Title)
        $item.Tag = $choice.Key
        $item.add_Click({ param($sender, $e) [void](Invoke-GuardianMute -Key ([string]$sender.Tag)); Update-GuardianTray })
    }
    [void]$menu.Items.Add($mute)
    $settings = New-Object Windows.Forms.ToolStripMenuItem (Get-Text -Key $model.Settings.TextKey)
    $reassurance = New-Object Windows.Forms.ToolStripMenuItem (Get-Text -Key $model.Settings.Reassurance.TextKey)
    $reassurance.Checked = $model.Settings.Reassurance.Checked
    $reassurance.Enabled = $model.Settings.Reassurance.Enabled
    $reassurance.add_Click({ param($sender, $e) [void](Invoke-GuardianReassuranceSwitch -Enabled (-not $sender.Checked)); Update-GuardianTray })
    [void]$settings.DropDownItems.Add($reassurance)
    $file = $settings.DropDownItems.Add((Get-Text -Key $model.Settings.File.TextKey))
    $file.Tag = $model.Settings.File.Path
    $file.add_Click({ param($sender, $e) Start-Process -FilePath 'notepad.exe' -ArgumentList ('"{0}"' -f $sender.Tag) })
    [void]$menu.Items.Add($settings)
    [void]$menu.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
    $exit = $menu.Items.Add((Get-Text -Key $model.Exit.TextKey))
    $exit.add_Click({ Stop-GuardianTray })
}

# Runs until "Exit". Nothing is shown while the guardian is off.
function Start-GuardianTray {
    param($Config = (Get-GuardianConfig))
    if (-not $Config.enabled) { return $false }
    $icon = New-Object Windows.Forms.NotifyIcon
    $menu = New-Object Windows.Forms.ContextMenuStrip
    $icon.ContextMenuStrip = $menu
    $script:GuardianTray = @{ Icon = $icon; Menu = $menu; Icons = @{}; Status = $null; Loop = $null }
    $menu.add_Opening({ Update-GuardianMenu })
    Update-GuardianTray
    $icon.Visible = $true
    # one delivery for the tray, the toasts and the mascot (Guardian.Pet.ps1): the same notifications, the same state
    $deliver = {
        param($Notifications)
        [void](Send-GuardianNotifications -Notifications $Notifications)
        Update-GuardianTray
        try { [void](Invoke-GuardianPetDelivery -Notifications $Notifications) } catch { Write-Log -Level WARN -Message "Guardian: the mascot could not be shown: $($_.Exception.Message)" }
    }
    # the living loop: subscriptions to Windows' events, and one cheap timer every 2 s that starts the tick when it is due
    # (schedule.lightTickMinutes) or an event woke it, and moves a running tick on
    [void](Start-GuardianLoop -Config $Config)
    $loop = New-Object Windows.Forms.Timer
    $loop.Interval = 2000
    $loop.Tag = $deliver
    $loop.add_Tick({ param($sender, $e) try { [void](Step-GuardianLoop -Deliver $sender.Tag) } catch { $script:GuardianTick = $null; Write-Log -Level ERROR -Message "Guardian tick: $($_.Exception.Message)" } })
    $script:GuardianTray.Loop = $loop
    $loop.Start()
    [void](Step-GuardianLoop -Deliver $deliver)          # the first tick at once
    [Windows.Forms.Application]::Run()
    $true
}

function Stop-GuardianTray {
    $tray = $script:GuardianTray
    if (-not $tray) { return }
    if ($tray.Loop) { $tray.Loop.Stop(); $tray.Loop.Dispose() }
    try { Stop-GuardianLoop } catch { Write-Log -Level WARN -Message "Guardian: the loop could not be closed: $($_.Exception.Message)" }
    try { Close-GuardianPet } catch { }
    $tray.Icon.Visible = $false
    $tray.Icon.Dispose()
    $script:GuardianTray = $null
    [Windows.Forms.Application]::Exit()
}
