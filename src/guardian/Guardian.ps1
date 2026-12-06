<#
    THE GUARDIAN, stage 1: the engine of a 24/7 background watch - only WHAT to show and WHEN. Pure and deterministic:
    the time, idle and mains power come from the caller; the engine never reads the PC, never shows anything and never
    changes anything. Off by default (thresholds.json "guardian".enabled); a normal scan never runs any of this.
    Delivery (tray, toast, mascot), start-up and licensing are later stages.

    Levels (thresholds.json "guardian", one part per level):
      emergency    a light, frequent loop (emergency.intervalMinutes): cheap signs of a failure that is close - a drive
                   almost full, a disk that may fail (Windows' health verdict, predictive failure, SMART reallocated /
                   pending sectors, wear at its end), a disk that is too hot (when the disk reports it), a device with
                   a Device Manager error, hardware errors (WHEA). Facts: Get-GuardianEmergencyFacts
                   (Guardian.Collect.ps1, which reuses the scan's collectors). Bypasses the throttle.
      daily        slow / network: driver updates (WUA) and the component store - at most once per daily.intervalHours
                   and only when the PC is idle AND on mains power. Reuses the facts and rules of the checks
                   driverupdates and integrity. Low priority.
      weekly       a soft "lite" summary when nothing important is open.
      reassurance  "all good", at the configured hours - ONLY when no emergency finding is open AND every required
                   emergency signal was really read, recently, and is clean. A signal not read = no confident
                   "all good": a soft, honest "not everything was checked" (or nothing, per config).

    Colour (stage 3b): the threshold's or Windows' own verdict decides it, never the cost of the check - yellow = the
    first sign (early thresholds: thresholds.json "guardian"), red = act now. The trend: free space, bad sectors and disk
    temperatures are kept in the state (History, real readings only); one that gets worse is told in yellow ("heading for
    a failure") before it reaches its threshold. Too few readings = no conclusion.

    Gating: inform-once (a finding is told once, until it is gone and comes back; a WORSE emergency finding alarms
    again), one non-emergency notification per throttle.minIntervalMinutes, mute per finding, reassurance can be switched
    off. Honesty: an alarm only for a signal that was read and is real; never "Critical" for what was not read. A disk that
    may fail asks for a BACKUP now, never a "repair". The guardian changes nothing.

    State: guardian-state.json next to settings.json (Read-GuardianState / Save-GuardianState), deterministic JSON.
#>

# ============================================================================
#  Config (thresholds.json "guardian": one part per level; own reader - not plain numbers)
# ============================================================================
$script:GuardianDefaults = [ordered]@{
    enabled     = [ordered]@{ value = $false }
    throttle    = [ordered]@{ minIntervalMinutes = 120 }
    schedule    = [ordered]@{ lightTickMinutes = 5; fallbackTickMinutes = 2; eventDebounceSeconds = 30 }
    emergency   = [ordered]@{ intervalMinutes = 5; diskFreeYellowPercent = 15; wearRedPercent = 95; badSectors = 1; diskTemperatureRedC = 80; temperatureMarginC = 10; wheaHours = 24; wheaBurstCount = 5 }
    daily       = [ordered]@{ intervalHours = 24; requireIdle = $true; requireAC = $true; idleMinutes = 10; batteryWearYellowPercent = 20; batteryWearRedPercent = 40 }
    # the scan's own thresholds the guardian uses too (by name, never a second copy): resolved into "emergency" on import
    shared      = [ordered]@{ diskFreeRedGB = 'disk.criticalFreeGB'; diskFreeYellowGB = 'disk.warningFreeGB'; wearYellowPercent = 'disk.wearWarningPercent'; diskTemperatureYellowC = 'disk.temperatureWarningC' }
    trend       = [ordered]@{ samples = 24; sampleMinutes = 60; minSamples = 4; minSpanHours = 6; horizonDays = 7; temperatureRiseC = 8 }
    weekly      = [ordered]@{ intervalDays = 7 }
    pet         = [ordered]@{ enabled = $true; heightPx = 110; bottomOffsetPx = 0; idleFrameIndex = [ordered]@{ green = 44; yellow = 34; red = 64 }; enterSeconds = 2.5; showSeconds = 6; alarmSeconds = 60; exitSeconds = 2.5; framesPerSecond = 15; marginPx = 12 }
    reassurance = [ordered]@{ enabled = $true; hours = @('10:00', '18:00'); windowMinutes = 60; maxSignalAgeMinutes = 60; whenUnread = 'soft'; requiredSources = @('diskSpace', 'diskHealth', 'devices', 'hardware') }
}
$script:GuardianSources = @('diskSpace', 'diskHealth', 'wear', 'smart', 'temperature', 'devices', 'hardware', 'battery')

# One value of the config, checked against the kind of its default. $null = not valid (the default is used).
function Test-GuardianConfigValue {
    param([string]$Name, $Default, $Value)
    if ($null -eq $Value) { return $null }
    if ($Default -is [bool]) { if ($Value -is [bool]) { return $Value }; return $null }
    # one whole number (0 or more) per colour, e.g. idleFrameIndex { "green": 44, "yellow": 34, "red": 64 }; all of them, or the default
    if ($Default -is [Collections.IDictionary]) {
        if ($Value -isnot [Management.Automation.PSCustomObject]) { return $null }
        $out = [ordered]@{}
        foreach ($key in $Default.Keys) {
            $item = $Value.$key
            if ($item -isnot [int] -and $item -isnot [long] -or [long]$item -lt 0) { return $null }
            $out[$key] = [int]$item
        }
        return $out
    }
    if ($Default -is [array]) {
        $list = @($Value | Where-Object { $_ -is [string] -and $_.Trim() } | ForEach-Object { $_.Trim() })
        if ($Value -isnot [array] -or $list.Count -ne @($Value).Count) { return $null }
        if ($Name -eq 'hours' -and @($list | Where-Object { $_ -notmatch '^([01]\d|2[0-3]):[0-5]\d$' }).Count) { return $null }
        if ($Name -eq 'requiredSources' -and @($list | Where-Object { $script:GuardianSources -notcontains $_ }).Count) { return $null }
        return , $list
    }
    if ($Default -is [string]) {
        if ($Name -eq 'whenUnread' -and [string]$Value -in 'soft', 'skip') { return [string]$Value }
        # a shared threshold: the name of one of the scan's own (thresholds.json "disk" ...), never a number of its own
        if ($Default -match '^\w+\.\w+$' -and $Value -is [string] -and $script:ThresholdDefaults.Contains($Value)) { return [string]$Value }
        return $null
    }
    $number = 0.0
    # bottomOffsetPx may be below zero (the mascot a little lower); every other number is 0 or more
    if ($Value -isnot [bool] -and [double]::TryParse([string]$Value, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$number) -and ($number -ge 0 -or $Name -eq 'bottomOffsetPx')) { return $number }
    $null
}

function Import-GuardianConfig {
    param($Json)
    $section = if ($Json) { $Json.guardian } else { $null }
    $config = @{}
    foreach ($level in $script:GuardianDefaults.Keys) {
        $values = @{}
        foreach ($name in $script:GuardianDefaults[$level].Keys) {
            $default = $script:GuardianDefaults[$level][$name]
            $node = if ($section) { if ($level -eq 'enabled') { $section.enabled } else { $section.$level.$name } } else { $null }
            $raw = if ($node -is [Management.Automation.PSCustomObject]) { $node.value } else { $node }
            $value = Test-GuardianConfigValue -Name $name -Default $default -Value $raw
            if ($null -eq $value) {
                $value = $default
                if ($section) { Write-Log -Level WARN -Message "thresholds.json: 'guardian.$level$(if ($level -ne 'enabled') { ".$name" })' is missing or not valid - using the default" }
            }
            $values[$name] = $value
        }
        $config[$level] = $values
    }
    $config.enabled = [bool]$config.enabled.value
    # the shared thresholds: the scan's value under its own name (disk.criticalFreeGB ...), one number for both
    foreach ($name in @($config.shared.Keys)) { $config.emergency[$name] = [double](Get-Threshold $config.shared[$name]) }
    $script:GuardianConfig = $config
}

# guardian.enabled from thresholds.json is kept as enabledSetting; the guardian runs only where PRO is unlocked
# (setup\ProUnlock.ps1) - without it, it stays off whatever the file says.
function Get-GuardianConfig {
    if (-not $script:GuardianConfig) { Import-Thresholds }
    if ($null -eq $script:GuardianConfig.enabledSetting) { $script:GuardianConfig.enabledSetting = [bool]$script:GuardianConfig.enabled }
    $script:GuardianConfig.enabled = [bool](Test-ProUnlocked)
    $script:GuardianConfig
}

# ============================================================================
#  Signals: the checks' facts -> findings (pure)
# ============================================================================
# A finding: what it is about (Key, stable), how bad (Rank: higher = worse; a higher rank alarms again), its COLOUR (the
# threshold's or Windows' own verdict: yellow = an early sign, red = act now - never the cost of the check that found
# it), which signal it comes from (Source: it is "gone" only when that signal was read again), and its words.
# Ranks: 1-2 = yellow, 3-4 = red, unless the colour is given.
# Every finding carries its recommended action (Action: words, guardian.action.<Action>) and, where a tool for it
# already exists, what a click on its button opens (Trigger) - see Get-GuardianAdvice. Nothing runs by itself.
function New-GuardianFinding {
    param([string]$Key, [string]$Level, [string]$Kind, [int]$Rank, [string]$Source, [hashtable]$Arguments = @{}, [string[]]$Reasons = @(),
        [ValidateSet('', 'yellow', 'red')][string]$Color = '')
    if (-not $Color) { $Color = if ($Rank -ge 3) { 'red' } else { 'yellow' } }
    $advice = Get-GuardianAdvice -Kind $Kind -Arguments $Arguments
    [ordered]@{ Key = $Key; Level = $Level; Kind = $Kind; Rank = $Rank; Color = $Color; Source = $Source; TextKey = "guardian.$Level.$Kind"; Args = $Arguments; Reasons = @($Reasons)
        Action = $advice.Action; Trigger = $advice.Trigger }
}

<#
    Stage 3c: the recommended action of each kind of finding. Pure. Action = the advice (its words: guardian.action.<Action>);
    Trigger = what its button OPENS, only where a tool for it already exists - '' = advice only, no button:
      a disk that may fail (Windows' / SMART's verdict, wear, bad sectors, sectors that grow)
                          backup         windowsBackup          Windows' own backup (Settings: ms-settings:backup).
                                                                The guardian does NOT back up anything itself.
      free space (the Windows drive)  freeSpace  scanner:freeDiskSpace   PC Scanner's own "Free up disk space"
      free space (another drive)      freeSpaceOther  ''        that tool cleans the Windows drive only: advice
      driver updates      drivers        scanner:drivers        PC Scanner's Drivers step
      component store     repair         scanner:repairSystem   PC Scanner's own repair (DISM + SFC)
      store dead end      repairIso      scanner:repairFromIso  PC Scanner's repair from an ISO (with a restore point)
      too hot / getting hotter   cooling   ''                   advice: vents, fans
      battery wear        battery        ''                     advice: plan a replacement
      a device error      device         ''                     advice: its driver
      hardware errors     hardware       ''                     advice: save work, have it checked if it repeats
#>
function Get-GuardianAdvice {
    param([string]$Kind, [hashtable]$Arguments = @{}, [string]$SystemDrive = $env:SystemDrive)
    $advice = { param($Action, $Trigger) [pscustomobject]@{ Action = $Action; Trigger = $Trigger } }
    switch ($Kind) {
        { $_ -in 'diskRisk', 'diskEarly', 'trendSectors' } { return & $advice 'backup' 'windowsBackup' }
        { $_ -in 'diskFull', 'diskLow', 'trendSpace' } {
            $drive = if ($Arguments.drive) { [string]$Arguments.drive } else { [string]$Arguments.name }
            if ($SystemDrive -and $drive -eq $SystemDrive) { return & $advice 'freeSpace' 'scanner:freeDiskSpace' }
            return & $advice 'freeSpaceOther' ''
        }
        'driverUpdates' { return & $advice 'drivers' 'scanner:drivers' }
        'store' { return & $advice 'repair' 'scanner:repairSystem' }
        'storeDeadEnd' { return & $advice 'repairIso' 'scanner:repairFromIso' }
        { $_ -in 'overheat', 'warm', 'trendTemperature' } { return & $advice 'cooling' '' }
        { $_ -in 'batteryWorn', 'batteryOld' } { return & $advice 'battery' '' }
        'device' { return & $advice 'device' '' }
        'hardware' { return & $advice 'hardware' '' }
    }
    & $advice '' ''
}

# The colour of a finding (one kept in an older state has none: its rank tells, as above).
function Get-GuardianFindingColor {
    param($Finding)
    if ($Finding.Color -in 'yellow', 'red') { return [string]$Finding.Color }
    if ([int]$Finding.Rank -ge 3) { 'red' } else { 'yellow' }
}

# One reading of a metric the trend follows (only values that were really read): Key = which metric of which thing,
# Subject = the threshold finding of the same thing, Red = the red threshold it must not reach.
function New-GuardianMetric {
    param([string]$Key, [ValidateSet('space', 'sectors', 'temperature')][string]$Kind, [string]$Subject, [string]$Name, [double]$Value, [string]$Source, [double]$Red = 0)
    [ordered]@{ Key = $Key; Kind = $Kind; Subject = $Subject; Name = $Name; Value = $Value; Source = $Source; Red = $Red }
}

function Get-GuardianKeyHash {
    param([string]$Text)
    $md5 = [Security.Cryptography.MD5]::Create()
    (($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)) | Select-Object -First 5 | ForEach-Object { $_.ToString('x2') }) -join '')
}

<#
    The emergency signals. -Facts: Get-GuardianEmergencyFacts. Each source is 'ok' (read), 'unread' (could not be read:
    nothing is claimed about it - "Not checked", never red) or 'none' (nothing of that kind here: no disk reports a
    temperature, no SSD, no SMART - not a gap). Windows' or the disk's own verdict first, the early thresholds for raw
    values next (thresholds.json "guardian"): the FIRST sign is told (yellow), the last one is red.
      free space   red below diskFreeRedGB (= the scan's disk.criticalFreeGB); yellow below diskFreeYellowPercent % or
                   diskFreeYellowGB (= the scan's disk.warningFreeGB)
      disk health  Windows' HealthStatus: Warning yellow, Unhealthy red; "Predictive Failure" red
      wear (SSD)   yellow from wearYellowPercent (= disk.wearWarningPercent), red from wearRedPercent
      SMART        predictive failure red; any reallocated / pending / offline sector (badSectors) yellow
      temperature  the disk's own limit when it reports one (TemperatureMax): red at it, yellow temperatureMarginC below
                   it; else diskTemperatureYellowC (= disk.temperatureWarningC) / diskTemperatureRedC. CPU / system
                   temperatures are not read: Windows gives no reliable value.
      devices      a Device Manager error: red for a device the PC needs (the scan's Test-CriticalDevice), else yellow
      WHEA         corrected errors yellow, a fatal one (WHEA 18) red
    Metrics: free space, SMART sector counts and disk temperatures that were read - the trend's raw material.
#>
function ConvertTo-GuardianEmergencySignals {
    param([Parameter(Mandatory)]$Facts, $Config = (Get-GuardianConfig))
    $cfg = $Config.emergency
    $sources = [ordered]@{}
    $findings = New-Object Collections.Generic.List[object]
    $metrics = New-Object Collections.Generic.List[object]

    # 1. free space (the scan's own volume list: data drives only)
    if ($Facts.VolumesError -or $null -eq $Facts.Volumes) { $sources.diskSpace = 'unread' }
    else {
        $sources.diskSpace = 'ok'
        foreach ($volume in @($Facts.Volumes | Where-Object { $_ -and [string]$_.kind -eq 'data' })) {
            $drive = [string]$volume.drive
            $free = [double]$volume.freeGB
            $percent = [double]$volume.freePercent
            $metrics.Add((New-GuardianMetric -Key "space:$drive" -Kind space -Subject "diskFull:$drive" -Name $drive -Value $free -Source diskSpace -Red $cfg.diskFreeRedGB))
            if ($free -lt $cfg.diskFreeRedGB) { $rank = if ($free -lt 1) { 4 } else { 3 }; $kind = 'diskFull' }
            elseif ($percent -lt $cfg.diskFreeYellowPercent -or $free -lt $cfg.diskFreeYellowGB) { $rank = 1; $kind = 'diskLow' }
            else { continue }
            $findings.Add((New-GuardianFinding -Key "diskFull:$drive" -Level emergency -Kind $kind -Rank $rank -Source diskSpace `
                        -Arguments @{ drive = $drive; free = [math]::Round($free, 1); size = [math]::Round([double]$volume.sizeGB); percent = [math]::Round($percent) }))
        }
    }

    # 2. disk health, wear, 3. temperature (each internal disk)
    if ($Facts.DisksError -or $null -eq $Facts.Disks) { $sources.diskHealth = 'unread'; $sources.wear = 'unread'; $sources.temperature = 'unread' }
    else {
        $sources.diskHealth = 'ok'
        $temperatures = 0; $solid = 0; $wearRead = 0; $countersUnread = 0
        foreach ($disk in @($Facts.Disks | Where-Object { $_ -and -not $_.External })) {
            $reasons = @()
            $rank = 0
            if ([string]$disk.Health -eq 'Unhealthy') { $reasons += 'reason.unhealthy'; $rank = 3 }
            elseif ([string]$disk.Health -eq 'Warning') { $reasons += 'reason.warning'; $rank = 2 }
            if ([string]$disk.Status -match 'Predictive Failure') { $reasons += 'reason.predictive'; $rank = 3 }
            if ([string]$disk.MediaType -eq 'SSD' -or $null -ne $disk.Wear) { $solid++ }
            if ($disk.Counters -eq $false) { $countersUnread++ }          # its counters not readable (usually: not Administrator)
            if ($null -ne $disk.Wear) {
                $wearRead++
                $wear = [double]$disk.Wear
                if ($wear -ge 100) { $reasons += 'reason.wearEnd'; $rank = [math]::Max($rank, 3) }
                elseif ($wear -ge $cfg.wearRedPercent) { $reasons += 'reason.wear'; $rank = [math]::Max($rank, 3) }
                elseif ($wear -ge $cfg.wearYellowPercent) { $reasons += 'reason.wearEarly'; $rank = [math]::Max($rank, 2) }
            }
            if ($rank -gt 0) {
                $findings.Add((New-GuardianFinding -Key "diskRisk:$($disk.Id)" -Level emergency -Kind $(if ($rank -ge 3) { 'diskRisk' } else { 'diskEarly' }) -Rank $rank -Source diskHealth `
                            -Arguments @{ name = [string]$disk.Name } -Reasons $reasons))
            }
            if ($null -ne $disk.Temperature -and [double]$disk.Temperature -gt 0) {
                $temperatures++
                $t = [double]$disk.Temperature
                # the disk's own limit when it gives one; else the conservative thresholds of the config
                $vendor = $null -ne $disk.TemperatureMax -and [double]$disk.TemperatureMax -gt 0
                $red = if ($vendor) { [double]$disk.TemperatureMax } else { [double]$cfg.diskTemperatureRedC }
                $yellow = if ($vendor) { $red - $cfg.temperatureMarginC } else { [double]$cfg.diskTemperatureYellowC }
                $metrics.Add((New-GuardianMetric -Key "temperature:$($disk.Id)" -Kind temperature -Subject "overheat:$($disk.Id)" -Name ([string]$disk.Name) -Value $t -Source temperature -Red $red))
                $hot = if ($t -ge $red) { if ($t -ge $red + 10) { 4 } else { 3 } } elseif ($t -ge $yellow) { 1 } else { 0 }
                if ($hot) {
                    $findings.Add((New-GuardianFinding -Key "overheat:$($disk.Id)" -Level emergency -Kind $(if ($hot -ge 3) { 'overheat' } else { 'warm' }) -Rank $hot -Source temperature `
                                -Arguments @{ name = [string]$disk.Name; temperature = $t; limit = $red }))
                }
            }
        }
        # no temperature: 'none' only when the counters WERE read and gave none; not readable = 'unread' (not checked)
        $sources.temperature = if ($temperatures) { 'ok' } elseif ($countersUnread) { 'unread' } else { 'none' }
        $sources.wear = if ($wearRead) { 'ok' } elseif ($solid) { 'unread' } else { 'none' }
    }

    # SMART of the disks that report it (root\wmi): predictive failure, reallocated / pending / offline sectors.
    # Not every disk has it (NVMe: no) = 'none'; not readable = 'unread'. Windows' own verdict above still counts.
    if ($Facts.SmartError) { $sources.smart = 'unread' }
    elseif (-not @($Facts.Smart | Where-Object { $_ }).Count) { $sources.smart = 'none' }
    else { $sources.smart = 'ok' }
    foreach ($smart in @($Facts.Smart | Where-Object { $_ })) {
        $reasons = @()
        $rank = 0
        $key = 'smart:' + (Get-GuardianKeyHash -Text ([string]$smart.Instance))
        if ($smart.PredictFailure -eq $true) { $reasons += 'reason.smartPredict'; $rank = 3 }
        $counts = @($smart.Reallocated, $smart.Pending, $smart.Offline | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ })
        $bad = [double](@($counts | Measure-Object -Sum).Sum)
        if ($counts.Count) { $metrics.Add((New-GuardianMetric -Key "sectors:$($key.Substring(6))" -Kind sectors -Subject $key -Name '@guardian.diskUnnamed' -Value $bad -Source smart)) }
        if ($null -ne $smart.Pending -and [double]$smart.Pending -gt 0) { $reasons += 'reason.pending'; $rank = [math]::Max($rank, 2) }
        if ($bad -ge [math]::Max(1, $cfg.badSectors) -and $reasons -notcontains 'reason.pending') { $reasons += 'reason.sectors'; $rank = [math]::Max($rank, 2) }
        if ($rank -gt 0) {
            $findings.Add((New-GuardianFinding -Key $key -Level emergency -Kind $(if ($rank -ge 3) { 'diskRisk' } else { 'diskEarly' }) -Rank $rank -Source smart `
                        -Arguments @{ name = '@guardian.diskUnnamed'; sectors = $bad } -Reasons $reasons))
        }
    }

    # 4. a device with a Device Manager error (the scan's own device list and rules)
    if ($Facts.DevicesError -or $null -eq $Facts.Devices) { $sources.devices = 'unread' }
    else {
        $sources.devices = 'ok'
        foreach ($device in @($Facts.Devices | Where-Object { $_ -and [int]$_.Code -notin 0, 22, 45 -and $_.Present -ne $false })) {
            $findings.Add((New-GuardianFinding -Key "device:$(Get-DeviceCardId -DeviceId ([string]$device.DeviceId))" -Level emergency -Kind device `
                        -Rank $(if (Test-CriticalDevice -Device $device) { 3 } else { 1 }) -Source devices -Arguments @{ name = (Get-DeviceShownName -Device $device); code = [int]$device.Code }))      # never a full Device ID (the state file, the notification)
        }
    }

    # 5. hardware errors Windows logged (WHEA) within emergency.wheaHours of the time the facts were read:
    #    corrected ones yellow (a burst ranks higher), a fatal one red
    if ($Facts.WheaError -or $null -eq $Facts.Whea) { $sources.hardware = 'unread' }
    else {
        $sources.hardware = 'ok'
        $since = ([datetime]$Facts.ReadAt).AddHours(-$cfg.wheaHours)
        $recent = @($Facts.Whea | Where-Object { $_ -and $_.Time -is [datetime] -and $_.Time -ge $since })
        if ($recent.Count) {
            $fatal = @($recent | Where-Object { [int]$_.Id -eq 18 }).Count
            $rank = if ($fatal) { 3 } elseif ($recent.Count -ge $cfg.wheaBurstCount) { 2 } else { 1 }
            $findings.Add((New-GuardianFinding -Key 'whea' -Level emergency -Kind hardware -Rank $rank -Source hardware `
                        -Arguments @{ count = [double]$recent.Count; fatal = [double]$fatal; hours = [double]$cfg.wheaHours }))
        }
    }
    [ordered]@{ Level = 'emergency'; Findings = @($findings.ToArray()); Sources = $sources; Metrics = @($metrics.ToArray()) }
}

<#
    The daily signals, from the facts and rules of the checks driverupdates and integrity (not duplicated here), and the
    battery's wear (the scan's own battery facts: wear = 100 - health %): yellow from daily.batteryWearYellowPercent,
    red above daily.batteryWearRedPercent. No battery (a desktop, a UPS) = 'none'; not readable = 'unread'.
#>
function ConvertTo-GuardianDailySignals {
    param($DriverUpdateFacts, $IntegrityFacts, $BatteryFacts, $Config = (Get-GuardianConfig))
    $sources = [ordered]@{}
    $findings = New-Object Collections.Generic.List[object]
    if (-not $DriverUpdateFacts -or $DriverUpdateFacts.Error) { $sources.driverUpdates = 'unread' }
    else {
        $sources.driverUpdates = 'ok'
        $count = @($DriverUpdateFacts.Updates | Where-Object { $_ }).Count
        if ($count) { $findings.Add((New-GuardianFinding -Key 'driverUpdates' -Level daily -Kind driverUpdates -Rank $count -Color yellow -Source driverUpdates -Arguments @{ count = [double]$count })) }
    }
    $state = if ($IntegrityFacts) { [string]$IntegrityFacts.State } else { '' }
    if ($state -notin 'Healthy', 'Repairable', 'NonRepairable') { $sources.store = 'unread' }
    else {
        $sources.store = 'ok'
        if ($state -ne 'Healthy') {
            $deadEnd = Get-StoreDeadEnd -State $state -Signs $IntegrityFacts.DeadEnd -Codes @((Get-SystemFilesConfigList -Name DeadEndCodes))
            $findings.Add((New-GuardianFinding -Key 'store' -Level daily -Kind $(if ($deadEnd) { 'storeDeadEnd' } else { 'store' }) `
                        -Rank $(if ($state -eq 'NonRepairable') { 2 } else { 1 }) -Color yellow -Source store -Arguments @{ state = "@sys.state.$state" }))
        }
    }
    if ($null -eq $BatteryFacts -or $BatteryFacts.Error) { $sources.battery = 'unread' }
    elseif (-not $BatteryFacts.Present) { $sources.battery = 'none' }
    elseif ($null -eq $BatteryFacts.Health) { $sources.battery = 'unread' }
    else {
        $sources.battery = 'ok'
        $wear = [math]::Max(0, 100 - [double]$BatteryFacts.Health)
        $cfg = $Config.daily
        $rank = if ($wear -gt $cfg.batteryWearRedPercent) { 3 } elseif ($wear -ge $cfg.batteryWearYellowPercent) { 1 } else { 0 }
        if ($rank) {
            $findings.Add((New-GuardianFinding -Key 'battery' -Level daily -Kind $(if ($rank -ge 3) { 'batteryOld' } else { 'batteryWorn' }) -Rank $rank -Source battery `
                        -Arguments @{ wear = $wear; full = [double]$BatteryFacts.FullWh; design = [double]$BatteryFacts.DesignWh }))
        }
    }
    [ordered]@{ Level = 'daily'; Findings = @($findings.ToArray()); Sources = $sources }
}

# ============================================================================
#  The trend (pure): a metric that gets WORSE over time is told before it reaches its threshold
# ============================================================================
<#
    The history of the metrics, kept in the state: per metric its last trend.samples real readings, at most one per
    trend.sampleMinutes. Only what was read is added (a source not read adds nothing); a metric not read for
    trend.horizonDays is dropped. Returns the new history.
#>
function Update-GuardianHistory {
    param($History, [object[]]$Metrics, [Parameter(Mandatory)][datetime]$Now, $Config = (Get-GuardianConfig))
    $cfg = $Config.trend
    $out = [ordered]@{}
    if ($History -is [Collections.IDictionary]) { foreach ($key in $History.Keys) { $out[$key] = $History[$key] } }
    foreach ($metric in @($Metrics | Where-Object { $_ })) {
        $entry = $out[[string]$metric.Key]
        $samples = @(if ($entry) { $entry.Samples | Where-Object { $_ } })          # @() around: one sample stays a list
        if (-not $samples.Count -or ($Now - [datetime]$samples[-1].At).TotalMinutes -ge $cfg.sampleMinutes) {
            $samples += , ([ordered]@{ At = $Now; Value = [double]$metric.Value })
        }
        if ($samples.Count -gt $cfg.samples) { $samples = @($samples | Select-Object -Last ([int]$cfg.samples)) }
        $out[[string]$metric.Key] = [ordered]@{ Kind = [string]$metric.Kind; Name = [string]$metric.Name; Samples = @($samples) }
    }
    foreach ($key in @($out.Keys)) {
        $samples = @($out[$key].Samples | Where-Object { $_ })
        if (-not $samples.Count -or ($Now - [datetime]$samples[-1].At).TotalDays -gt $cfg.horizonDays) { $out.Remove($key) }
    }
    $out
}

<#
    Is this metric getting worse? $null = no (or too little to say: fewer than trend.minSamples readings, or spread over
    less than trend.minSpanHours - nothing is guessed). Real readings only.
      space        the free space falls (least squares over the readings) and would reach the red threshold (-Red) within
                   trend.horizonDays: Days = when, at this pace
      sectors      the bad-sector count grew (from the first reading to the last)
      temperature  the BASELINE rose: the lowest of the later half is at least trend.temperatureRiseC above the lowest of
                   the earlier half (a busy afternoon after a quiet morning is not a trend: its lows stay low)
    Not when the metric is already at its red threshold: the threshold says it then.
#>
function Get-GuardianTrend {
    param([object[]]$Samples, [Parameter(Mandatory)][string]$Kind, [double]$Red = 0, $Config = (Get-GuardianConfig))
    $cfg = $Config.trend
    $points = @($Samples | Where-Object { $_ -and $null -ne $_.Value -and $null -ne $_.At } | ForEach-Object { [pscustomobject]@{ At = [datetime]$_.At; Value = [double]$_.Value } } | Sort-Object At)
    if ($points.Count -lt [math]::Max(2, $cfg.minSamples)) { return $null }
    if (($points[-1].At - $points[0].At).TotalHours -lt $cfg.minSpanHours) { return $null }
    $first = $points[0].Value
    $last = $points[-1].Value
    switch ($Kind) {
        'sectors' {
            if ($last -gt $first) { return [pscustomobject]@{ From = $first; To = $last; Days = $null } }
        }
        'temperature' {
            if ($last -ge $Red) { return $null }
            $half = [int][math]::Floor($points.Count / 2)
            $early = (@($points[0..($half - 1)]) | Measure-Object -Property Value -Minimum).Minimum
            $late = (@($points[$half..($points.Count - 1)]) | Measure-Object -Property Value -Minimum).Minimum
            if ($late - $early -ge $cfg.temperatureRiseC) { return [pscustomobject]@{ From = $early; To = $late; Days = $null } }
        }
        'space' {
            if ($last -le $Red) { return $null }
            $origin = $points[0].At
            $xs = @($points | ForEach-Object { ($_.At - $origin).TotalHours })
            $ys = @($points | ForEach-Object { $_.Value })
            $mx = ($xs | Measure-Object -Average).Average
            $my = ($ys | Measure-Object -Average).Average
            $sxy = 0.0; $sxx = 0.0
            for ($i = 0; $i -lt $xs.Count; $i++) { $sxy += ($xs[$i] - $mx) * ($ys[$i] - $my); $sxx += ($xs[$i] - $mx) * ($xs[$i] - $mx) }
            if ($sxx -le 0) { return $null }
            $slope = $sxy / $sxx                                   # GB per hour
            if ($slope -ge 0) { return $null }
            $hours = ($last - $Red) / (-$slope)
            if ($hours -le $cfg.horizonDays * 24) { return [pscustomobject]@{ From = $first; To = $last; Days = [int][math]::Max(1, [math]::Ceiling($hours / 24)) } }
        }
    }
    $null
}

# The trend findings of this reading: yellow, "heading for a failure", only for metrics read now and not already red.
function Get-GuardianTrendFindings {
    param($History, [object[]]$Metrics, [object[]]$Findings, $Config = (Get-GuardianConfig))
    $red = @($Findings | Where-Object { $_ -and (Get-GuardianFindingColor $_) -eq 'red' } | ForEach-Object { [string]$_.Key })
    foreach ($metric in @($Metrics | Where-Object { $_ })) {
        if ($red -contains [string]$metric.Subject) { continue }
        $entry = if ($History -is [Collections.IDictionary]) { $History[[string]$metric.Key] } else { $null }
        if (-not $entry) { continue }
        $trend = Get-GuardianTrend -Samples @($entry.Samples) -Kind ([string]$metric.Kind) -Red ([double]$metric.Red) -Config $Config
        if (-not $trend) { continue }
        $kind = 'trend' + ([string]$metric.Kind).Substring(0, 1).ToUpperInvariant() + ([string]$metric.Kind).Substring(1)
        $arguments = @{ name = [string]$metric.Name; from = [math]::Round($trend.From, 1); to = [math]::Round($trend.To, 1) }
        if ($null -ne $trend.Days) { $arguments.days = [double]$trend.Days }
        New-GuardianFinding -Key "trend:$($metric.Key)" -Level emergency -Kind $kind -Rank 1 -Color yellow -Source ([string]$metric.Source) -Arguments $arguments
    }
}

function Get-SystemFilesConfigList {
    param([string]$Name)
    if (-not $script:SystemFilesConfig) { Import-Thresholds }
    @($script:SystemFilesConfig[$Name])
}

# ============================================================================
#  State (guardian-state.json): what was told, what is muted, when the levels last ran
# ============================================================================
$script:GuardianTimeFields = @('LastEmergencyAt', 'LastDailyAt', 'LastWeeklyAt', 'LastNotifyAt')

function New-GuardianState {
    [ordered]@{
        Version = 1; LastEmergencyAt = $null; LastDailyAt = $null; LastWeeklyAt = $null; LastNotifyAt = $null; LastReassuranceSlot = $null
        Informed = [ordered]@{}; Muted = [ordered]@{}; ReassuranceOff = $false
        Sources = [ordered]@{}; DailySources = [ordered]@{}; Active = [ordered]@{ emergency = @(); daily = @() }
        History = [ordered]@{}          # the trend's readings: metric -> its last samples (At, Value)
    }
}

# Plain values for JSON, keys sorted, times as ISO 8601 ("o"): the same state always gives the same text.
function ConvertTo-GuardianPlain {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) { return $Value.ToString('o', [Globalization.CultureInfo]::InvariantCulture) }
    if ($Value -is [string] -or $Value -is [ValueType]) { return $Value }
    if ($Value -is [Collections.IDictionary]) {
        $out = [ordered]@{}
        foreach ($key in @($Value.Keys | ForEach-Object { [string]$_ } | Sort-Object)) { $out[$key] = ConvertTo-GuardianPlain $Value[$key] }
        return $out
    }
    if ($Value -is [Management.Automation.PSCustomObject]) {
        $out = [ordered]@{}
        foreach ($p in @($Value.PSObject.Properties | Sort-Object Name)) { $out[$p.Name] = ConvertTo-GuardianPlain $p.Value }
        return $out
    }
    if ($Value -is [Collections.IEnumerable]) { return , @(foreach ($item in $Value) { ConvertTo-GuardianPlain $item }) }
    [string]$Value
}

function ConvertTo-GuardianStateJson {
    param([Parameter(Mandatory)]$State)
    ConvertTo-Json -InputObject (ConvertTo-GuardianPlain $State) -Depth 10
}

# JSON -> hashtables / arrays (ConvertFrom-Json gives objects).
function ConvertFrom-GuardianJsonNode {
    param($Node)
    if ($null -eq $Node) { return $null }
    if ($Node -is [Management.Automation.PSCustomObject]) {
        $out = [ordered]@{}
        foreach ($p in $Node.PSObject.Properties) { $out[$p.Name] = ConvertFrom-GuardianJsonNode $p.Value }
        return $out
    }
    if ($Node -is [array]) { return , @(foreach ($item in $Node) { ConvertFrom-GuardianJsonNode $item }) }
    $Node
}

function ConvertTo-GuardianTime {
    param($Text)
    if ($Text -is [datetime]) { return $Text }
    if (-not $Text) { return $null }
    $time = [datetime]::MinValue
    if ([datetime]::TryParse([string]$Text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$time)) { return $time }
    $null
}

# A state from its JSON; anything missing is filled in, times become [datetime] again. Broken = a new state.
function ConvertFrom-GuardianStateJson {
    param([string]$Json)
    $state = New-GuardianState
    if (-not $Json) { return $state }
    $node = ConvertFrom-GuardianJsonNode ($Json | ConvertFrom-Json)
    foreach ($key in @($node.Keys)) { $state[$key] = $node[$key] }
    foreach ($name in $script:GuardianTimeFields) { $state[$name] = ConvertTo-GuardianTime $state[$name] }
    foreach ($name in 'Informed', 'Muted', 'Sources', 'DailySources', 'Active', 'History') { if ($state[$name] -isnot [Collections.IDictionary]) { $state[$name] = [ordered]@{} } }
    foreach ($key in @($state.Informed.Keys)) { $state.Informed[$key].At = ConvertTo-GuardianTime $state.Informed[$key].At }
    foreach ($key in @($state.History.Keys)) {
        $entry = $state.History[$key]
        if ($entry -isnot [Collections.IDictionary]) { $state.History.Remove($key); continue }
        # a sample without a readable time or value is dropped: the trend uses real readings only
        $entry.Samples = @(@($entry.Samples) | Where-Object { $_ -is [Collections.IDictionary] } | ForEach-Object { [ordered]@{ At = (ConvertTo-GuardianTime $_.At); Value = $_.Value } } |
                Where-Object { $_.At -and $null -ne $_.Value })
    }
    foreach ($level in 'emergency', 'daily') { $state.Active[$level] = @($state.Active[$level] | Where-Object { $_ }) }
    $state.ReassuranceOff = [bool]$state.ReassuranceOff
    $state
}

function Read-GuardianState {
    param([string]$Path = $script:Paths.GuardianState)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return New-GuardianState }
    try { ConvertFrom-GuardianStateJson -Json ([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)) }
    catch {
        Write-Log -Level WARN -Message "guardian-state.json not readable, starting from a new state: $($_.Exception.Message)"
        New-GuardianState
    }
}

function Save-GuardianState {
    param([Parameter(Mandatory)]$State, [string]$Path = $script:Paths.GuardianState)
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))      # an installed copy's guardian folder of the user may be new
    [IO.File]::WriteAllText($Path, (ConvertTo-GuardianStateJson -State $State), (New-Object Text.UTF8Encoding $false))
}

# A copy the engine may change (the caller's state stays as it is).
function Copy-GuardianState {
    param($State)
    if (-not $State) { return New-GuardianState }
    ConvertFrom-GuardianStateJson -Json (ConvertTo-GuardianStateJson -State $State)
}

# Mute / unmute one finding (by its Key); reassurance on / off. Returns the changed copy.
function Set-GuardianMute {
    param([Parameter(Mandatory)]$State, [Parameter(Mandatory)][string]$Key, [bool]$Muted = $true)
    $copy = Copy-GuardianState $State
    if ($Muted) { $copy.Muted[$Key] = $true } else { $copy.Muted.Remove($Key) }
    $copy
}

function Set-GuardianReassurance {
    param([Parameter(Mandatory)]$State, [bool]$Enabled)
    $copy = Copy-GuardianState $State
    $copy.ReassuranceOff = -not $Enabled
    $copy
}

# ============================================================================
#  The plan and the decision (pure)
# ============================================================================
# What is due now. The caller says whether the PC is idle and on mains power; the engine never reads it.
function Get-GuardianPlan {
    param([Parameter(Mandatory)][datetime]$Now, [bool]$Idle, [bool]$OnAC, $State, $Config = (Get-GuardianConfig))
    $s = if ($State) { $State } else { New-GuardianState }
    if (-not $Config.enabled) { return [pscustomobject]@{ Enabled = $false; Emergency = $false; Daily = $false; DailyWait = 'disabled' } }
    $emergency = -not $s.LastEmergencyAt -or ($Now - $s.LastEmergencyAt).TotalMinutes -ge $Config.emergency.intervalMinutes
    $notDue = $s.LastDailyAt -and ($Now - $s.LastDailyAt).TotalHours -lt $Config.daily.intervalHours
    $wait = if ($notDue) { 'notDue' } elseif ($Config.daily.requireIdle -and -not $Idle) { 'notIdle' } elseif ($Config.daily.requireAC -and -not $OnAC) { 'onBattery' } else { $null }
    [pscustomobject]@{ Enabled = $true; Emergency = [bool]$emergency; Daily = -not $wait; DailyWait = $wait }
}

function New-GuardianNotification {
    param([string]$Kind, [string]$Level, [string]$Key, [string]$TextKey, [hashtable]$Arguments = @{}, [string[]]$Reasons = @(), [string]$Action = '', [bool]$Worsened = $false, [int]$Rank = 0,
        [string]$Trigger = '')
    [pscustomobject]@{ Kind = $Kind; Level = $Level; Key = $Key; TextKey = $TextKey; Args = $Arguments; Reasons = @($Reasons); Action = $Action; Worsened = $Worsened; Rank = $Rank; Trigger = $Trigger }
}

function ConvertTo-GuardianArgs {
    param($Value)
    $out = @{}
    if ($Value -is [Collections.IDictionary]) { foreach ($k in $Value.Keys) { $out[[string]$k] = $Value[$k] } }
    $out
}

<#
    One decision. -Emergency / -Daily: the signals of a run that just happened (none = that level did not run now). Returns
    Notifications (what to show, most urgent first) and the new State (to be saved). The caller's state is not changed.
#>
function Invoke-GuardianDecision {
    param([Parameter(Mandatory)][datetime]$Now, $State, $Emergency, $Daily, $Config = (Get-GuardianConfig))
    $s = Copy-GuardianState $State
    $out = New-Object Collections.Generic.List[object]
    if (-not $Config.enabled) { return [pscustomobject]@{ Notifications = @(); State = $s } }

    # one level's findings against what was told: new = told once; worse = told again; better = remembered quietly
    $inform = {
        param($Finding)
        $key = [string]$Finding.Key
        if ($s.Muted.Contains($key)) { return $null }
        $told = $s.Informed[$key]
        $worse = $told -and [int]$Finding.Rank -gt [int]$told.Rank
        if ($told -and -not $worse) {
            if ([int]$Finding.Rank -lt [int]$told.Rank) { $told.Rank = [int]$Finding.Rank }
            return $null
        }
        $kind = if ($Finding.Level -eq 'emergency') { 'alert' } else { 'info' }
        New-GuardianNotification -Kind $kind -Level $Finding.Level -Key $key -TextKey $Finding.TextKey -Arguments (ConvertTo-GuardianArgs $Finding.Args) `
            -Reasons @($Finding.Reasons) -Action ([string]$Finding.Action) -Worsened ([bool]$worse) -Rank ([int]$Finding.Rank) -Trigger ([string]$Finding.Trigger)
    }
    $remember = { param($Finding) $s.Informed[[string]$Finding.Key] = [ordered]@{ Rank = [int]$Finding.Rank; Level = [string]$Finding.Level; Source = [string]$Finding.Source; At = $Now } }
    # a told finding is gone only when its signal was read again and it is not there; not read = not "gone"
    $forget = {
        param($Level, $Findings, $Sources)
        $present = @($Findings | ForEach-Object { [string]$_.Key })
        foreach ($key in @($s.Informed.Keys)) {
            $told = $s.Informed[$key]
            if ($told.Level -ne $Level -or $present -contains $key) { continue }
            if ([string]$Sources[[string]$told.Source] -eq 'ok' -or ($told.Source -eq 'temperature' -and [string]$Sources.temperature -eq 'none')) { $s.Informed.Remove($key) }
        }
    }

    # 1. emergency: every new or worse finding at once - no throttle
    if ($Emergency) {
        $s.LastEmergencyAt = $Now
        $s.Sources = [ordered]@{}
        foreach ($k in $Emergency.Sources.Keys) { $s.Sources[$k] = [string]$Emergency.Sources[$k] }
        # the trend: this reading's metrics join the history; a metric that gets worse adds a yellow finding
        $s.History = Update-GuardianHistory -History $s.History -Metrics @($Emergency.Metrics) -Now $Now -Config $Config
        $trend = @(Get-GuardianTrendFindings -History $s.History -Metrics @($Emergency.Metrics) -Findings @($Emergency.Findings) -Config $Config)
        $findings = @(@($Emergency.Findings) + $trend | Where-Object { $_ } | Sort-Object @{ Expression = { [int]$_.Rank }; Descending = $true }, @{ Expression = { [string]$_.Key } })
        & $forget 'emergency' $findings $s.Sources
        foreach ($finding in $findings) {
            $note = & $inform $finding
            if ($note) { $out.Add($note); & $remember $finding; $s.LastNotifyAt = $Now }
        }
        $s.Active.emergency = @($findings | ForEach-Object { ConvertTo-GuardianPlain $_ })
    }

    # 2. daily: kept as open findings; told one at a time, within the throttle (below)
    if ($Daily) {
        $s.LastDailyAt = $Now
        $s.DailySources = [ordered]@{}
        foreach ($k in $Daily.Sources.Keys) { $s.DailySources[$k] = [string]$Daily.Sources[$k] }
        $findings = @($Daily.Findings | Where-Object { $_ } | Sort-Object @{ Expression = { [int]$_.Rank }; Descending = $true }, @{ Expression = { [string]$_.Key } })
        & $forget 'daily' $findings $s.DailySources
        $s.Active.daily = @($findings | ForEach-Object { ConvertTo-GuardianPlain $_ })
    }

    # 3. one non-emergency notification per throttle.minIntervalMinutes: a daily finding, else the weekly summary, else
    #    the reassurance. What does not fit waits (it is not marked as told).
    $openEmergency = @($s.Active.emergency | Where-Object { $_ })
    $free = -not $s.LastNotifyAt -or ($Now - $s.LastNotifyAt).TotalMinutes -ge $Config.throttle.minIntervalMinutes
    if (-not $s.LastWeeklyAt) { $s.LastWeeklyAt = $Now }          # the first week starts now: no summary on the first run
    if ($free) {
        $pending = $null
        foreach ($finding in @($s.Active.daily | Where-Object { $_ })) {
            $note = & $inform $finding
            if ($note) { $pending = $note; & $remember $finding; break }
        }
        if ($pending) { $out.Add($pending); $s.LastNotifyAt = $Now }
        elseif (($Now - $s.LastWeeklyAt).TotalDays -ge $Config.weekly.intervalDays -and -not $openEmergency.Count) {
            $open = @($s.Active.daily | Where-Object { $_ }).Count
            $out.Add((New-GuardianNotification -Kind weekly -Level weekly -Key 'weekly' -TextKey $(if ($open) { 'guardian.weekly.open' } else { 'guardian.weekly.clear' }) -Arguments @{ open = [double]$open }))
            $s.LastWeeklyAt = $Now; $s.LastNotifyAt = $Now
        }
        else {
            $note = Get-GuardianReassurance -Now $Now -State $s -Config $Config
            if ($note) {
                $s.LastReassuranceSlot = $note.Args.slot
                if ($note.Kind -ne 'skip') { $out.Add($note); $s.LastNotifyAt = $Now }
            }
        }
    }
    [pscustomobject]@{ Notifications = @($out.ToArray()); State = $s }
}

<#
    "All good" at a configured hour, once per slot. Only with no open emergency finding (a muted one is still open), and
    every required emergency signal read within reassurance.maxSignalAgeMinutes and clean. A signal not read (or too
    old) = the soft, honest variant that names what was not checked - or nothing (whenUnread = skip). Pure.
#>
function Get-GuardianReassurance {
    param([Parameter(Mandatory)][datetime]$Now, [Parameter(Mandatory)]$State, $Config = (Get-GuardianConfig))
    $cfg = $Config.reassurance
    if (-not $cfg.enabled -or $State.ReassuranceOff) { return $null }
    $slot = $null
    foreach ($hour in @($cfg.hours)) {
        $start = $Now.Date.Add([TimeSpan]::ParseExact($hour, 'hh\:mm', [Globalization.CultureInfo]::InvariantCulture))
        if ($Now -ge $start -and $Now -lt $start.AddMinutes($cfg.windowMinutes)) { $slot = $start.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture); break }
    }
    if (-not $slot -or $State.LastReassuranceSlot -eq $slot) { return $null }
    if (@($State.Active.emergency | Where-Object { $_ }).Count) { return $null }          # something is open: never "all good"
    $fresh = $State.LastEmergencyAt -and ($Now - $State.LastEmergencyAt).TotalMinutes -le $cfg.maxSignalAgeMinutes
    $unread = @($cfg.requiredSources | Where-Object { -not $fresh -or [string]$State.Sources[$_] -ne 'ok' })
    $time = if ($State.LastEmergencyAt) { $State.LastEmergencyAt.ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture) } else { '' }
    if (-not $unread.Count) {
        return New-GuardianNotification -Kind reassurance -Level reassurance -Key 'reassurance' -TextKey 'guardian.reassurance.clear' -Arguments @{ slot = $slot; time = $time }
    }
    if ($cfg.whenUnread -eq 'skip') { return New-GuardianNotification -Kind skip -Level reassurance -Key 'reassurance' -TextKey '' -Arguments @{ slot = $slot } }
    New-GuardianNotification -Kind reassuranceSoft -Level reassurance -Key 'reassurance' -TextKey 'guardian.reassurance.notChecked' `
        -Arguments @{ slot = $slot; time = $time } -Reasons @($unread | ForEach-Object { "source.$_" })
}

# ============================================================================
#  Words of a notification (for the later delivery stages; the engine itself returns keys)
# ============================================================================
function Format-GuardianNotification {
    param([Parameter(Mandatory)]$Notification)
    $arguments = ConvertTo-GuardianArgs $Notification.Args
    $arguments.reasons = (@($Notification.Reasons | ForEach-Object { Get-Text -Key "guardian.$_" }) -join ', ')
    $title = Get-Text -Key "$($Notification.TextKey).title" -Arguments $arguments
    if ($Notification.Worsened) { $title = (Get-Text -Key 'guardian.worse') + ' ' + $title }
    [pscustomobject]@{
        Title  = $title
        Text   = Get-Text -Key "$($Notification.TextKey).text" -Arguments $arguments
        Action = $(if ($Notification.Action) { Get-Text -Key "guardian.action.$($Notification.Action)" } else { '' })
        # the button of the recommended action, only where a tool exists to open (a click opens it - nothing more)
        Trigger = [string]$Notification.Trigger
        Button = $(if ($Notification.Trigger) { Get-Text -Key "guardian.trigger.$(([string]$Notification.Trigger) -replace '^scanner:', '')" } else { '' })
    }
}
