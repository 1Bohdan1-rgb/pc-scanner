<#
    REAL check: Hardware health. Read-only. Facts: Get-HardwareHealthFacts (Hardware.Collect.ps1, which reads the
    event log with Read-SystemEvents from Stability.Collect.ps1). Same period as the Stability check
    (stability.periodDays); limits in src\config\thresholds.json "hardware".
      hw-1-whea      WHEA-Logger 17 / 18 / 19 / 47. 18 = fatal (uncorrectable); 17 / 19 / 47 = corrected, which
                     Windows logs routinely on healthy hardware too. Critical: a fatal error (18), or a steady stream:
                     a burst (hardware.wheaBurstCount corrected on one day) on hardware.wheaFloodDays different days
                     within hardware.recentDays. Warning: a burst (wheaBurstCount within hardware.wheaBurstHours), or
                     corrected errors on hardware.wheaRepeatDays different days within recentDays. Otherwise
                     (a few isolated corrected errors) = Info
      hw-2-disk      disk 7 / 11 / 51 / 153, Ntfs 55 / 98 (errors / warnings), grouped into INCIDENTS: events less than
                     hardware.diskIncidentGapMinutes apart are one incident (219 paging errors in 9 seconds = 1).
                     Critical: the disk itself reports a problem (SMART not Healthy, or read / write errors it could
                     not correct); or bad block / file system damage (7, 55, 98) REPEATING: hardware.diskSeriousRecentCount
                     separate incidents in the last hardware.recentDays, or hardware.diskErrorCriticalCount incidents in
                     the period. One such incident alone (the raw log, not confirmed) = Warning.
                     Events of a USB / external disk (bus USB / SD / MMC / 1394) or of a disk that is not here any more
                     (a removed USB disk) never count against this PC's own disks: only those events = Info, Warning
                     from hardware.externalDiskWarningIncidents incidents with more than paging / retry noise; never
                     Critical. Their SMART is not weighed for the PC's own disks either.
                     Paging errors (51) and retried requests (153) are context only: known noise on healthy disks
                     (sleep, paging, a loose cable). Only those + SMART Healthy = Info; otherwise Warning (also for a
                     controller error, 11, while SMART does not report a problem). A disk number the events name that
                     is not among this PC's disks (a removed USB disk, a card reader) is only explained, never Critical.
                     A raw event count alone never makes it Critical.
      hw-3-memory    last Windows Memory Diagnostic result. Errors within hardware.memoryTestRecentDays = Critical;
                     errors in an OLDER test = Info only (the memory may have been replaced or fixed since: test again);
                     WHEA memory errors (47) without a test since: ONE corrected error = Info (can be a one-off; the
                     card still suggests the memory test), two or more, or one after a failed test = Warning; no result = Info. "Schedule memory test" (mdsched) is offered on every memory
                     card: it needs your decision (restart) and is never in "Fix all safe issues"
      hw-4-throttle  The direct measurement: the CPU clock now below hardware.throttleBelowBasePercent of its base clock
                     while the load is hardware.throttleLoadPercent or more, on mains power. One measurement = Info
                     (may be temporary); Warning only when the log confirms it repeats (firmware limits of
                     hardware.throttleEventSeconds or longer). On battery = Info: the power plan does it on purpose. Kernel-Processor-Power 37 reports say nothing about load
                     and count their seconds since the previous report - sleep and power-off included - so each counts
                     at most the time since the last start / wake before it (unknown = not counted); awake time of
                     hardware.throttleEventSeconds or longer = Info only. A long report in which the limit never changed
                     (PpcChanges + TpcChanges + PccChanges = 0: Windows writes one a day while a limit stays) is a
                     firmware / power setting, not heat: Info hwThrottleHeld, and it never makes a measurement a
                     Warning. Temperatures are never shown (WMI is unreliable)
      hw-5-bios      BIOS / UEFI older than hardware.biosWarningYears = Warning on a Work PC, Info on a Home PC. A release
                     date before 1995 is a placeholder (virtual machines report 1980), not a date: shown as unknown
      hw-6-display   "Microsoft Basic Display Adapter" (no graphics driver) or a graphics adapter / monitor with a
                     Device Manager error = Warning
      hw-7-usb       USB devices with a Device Manager error code ("USB device not recognised") = Warning
    Nothing here changes the PC. PRIVACY: device names, counts, disk numbers and drive letters only.
#>

$script:HardwareLimits = @{
    RecentDays          = Get-Threshold 'hardware.recentDays'
    DiskCriticalCount   = Get-Threshold 'hardware.diskErrorCriticalCount'
    DiskIncidentGap     = Get-Threshold 'hardware.diskIncidentGapMinutes'
    ThrottleSeconds     = Get-Threshold 'hardware.throttleEventSeconds'
    ThrottleLoad        = Get-Threshold 'hardware.throttleLoadPercent'
    ThrottleBelowBase   = Get-Threshold 'hardware.throttleBelowBasePercent'
    ClockSampleSeconds  = Get-Threshold 'hardware.clockSampleSeconds'
    BiosWarningYears    = Get-Threshold 'hardware.biosWarningYears'
    WheaBurstCount      = Get-Threshold 'hardware.wheaBurstCount'
    WheaBurstHours      = Get-Threshold 'hardware.wheaBurstHours'
    WheaRepeatDays      = Get-Threshold 'hardware.wheaRepeatDays'
    WheaFloodDays       = Get-Threshold 'hardware.wheaFloodDays'
    DiskSeriousRecent   = Get-Threshold 'hardware.diskSeriousRecentCount'
    ExternalDiskWarning = Get-Threshold 'hardware.externalDiskWarningIncidents'
    MemoryTestRecentDays = Get-Threshold 'hardware.memoryTestRecentDays'
}

# WHEA-Logger 18 = fatal / uncorrectable hardware error. 17 (PCIe), 19 (CPU / cache) and 47 (memory) = corrected:
# the hardware repaired it, and Windows logs these routinely on healthy machines too.
$script:WheaFatalId = 18

# The most corrected errors inside any window of -Hours (sliding, events in any order).
function Get-WheaBurstSize {
    param([object[]]$Events, [double]$Hours = 24)
    $times = @($Events | Where-Object { $_ } | ForEach-Object { $_.Time } | Sort-Object)
    $best = 0; $start = 0
    for ($end = 0; $end -lt $times.Count; $end++) {
        while (($times[$end] - $times[$start]).TotalHours -gt $Hours) { $start++ }
        $best = [math]::Max($best, $end - $start + 1)
    }
    $best
}

# Disk events that mean data on the disk is lost or damaged: Critical when recent, whatever SMART says.
$script:SeriousDiskEventIds = @(7, 55, 98)
# Paging error (51) and retried request (153): flood the log on healthy NVMe disks around sleep and paging, or come
# from a loose cable. Context only - never a reason for Critical on their own.
$script:NoiseDiskEventIds = @(51, 153)

# Events close in time are one incident: a burst of 219 events in 9 seconds is one failure, not 219.
# Events sorted by time; a new incident starts when the gap to the previous event is longer than -GapMinutes.
function Group-DiskIncidents {
    param([object[]]$Events, [double]$GapMinutes = 10)
    $incidents = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($e in @($Events | Where-Object { $_ } | Sort-Object Time)) {
        if ($current -and ($e.Time - $current.End).TotalMinutes -le $GapMinutes) {
            $current.End = $e.Time; $current.Count++; $current.Events.Add($e)
            continue
        }
        $current = [pscustomobject]@{ Start = $e.Time; End = $e.Time; Count = 1; Events = (New-Object System.Collections.Generic.List[object]) }
        $current.Events.Add($e)
        $incidents.Add($current)
    }
    $incidents.ToArray()
}

# A USB / external disk (USB stick, SD card, external drive): unplugging it writes disk errors; never this PC's own disk.
function Test-ExternalDisk { param($Disk) [bool]($Disk -and $Disk.PSObject.Properties['External'] -and $Disk.External -eq $true) }

# What the disks the events name say about themselves (USB / external disks are never judged for this PC's disks). State: 'Unhealthy' when any of them (or, with no disk number /
# only disks that are not here, any disk) is Warning / Unhealthy or has read / write errors it could not correct;
# 'Healthy' when all of them report Healthy; else 'Unknown' (not read, RAID, VM).
# Errors = uncorrected read + write errors of those disks ($null = not readable). Phantom = disk numbers in the events
# that are not among this PC's disks: explained on the card, never a reason for Critical.
function Get-DiskSmartReport {
    param([object[]]$Smart, [string[]]$Targets)
    $all = @($Smart | Where-Object { $_ -and $_.Health })
    $diskTargets = @($Targets | Where-Object { $_ -like 'disk *' })
    $phantom = @($diskTargets | Where-Object { $all.Count -and @($all | ForEach-Object Target) -notcontains $_ })
    $known = @($all | Where-Object { -not (Test-ExternalDisk $_) })
    if (-not $known.Count) { return [pscustomobject]@{ State = 'Unknown'; Errors = $null; Phantom = $phantom } }
    $relevant = @(if ($diskTargets.Count) { $known | Where-Object { $diskTargets -contains $_.Target } } else { $known })
    if (-not $relevant.Count) { $relevant = $known }      # the named disk is not here (or external): judge by this PC's disks
    $counted = @($relevant | Where-Object { $null -ne $_.ReadErrors -or $null -ne $_.WriteErrors })
    $errors = if ($counted.Count) { [long](($counted | ForEach-Object { [long]$_.ReadErrors + [long]$_.WriteErrors }) | Measure-Object -Sum).Sum } else { $null }
    $state = if (@($relevant | Where-Object { $_.Health -in 'Warning', 'Unhealthy' }).Count -or $errors -gt 0) { 'Unhealthy' }
    elseif (@($relevant | Where-Object { $_.Health -ne 'Healthy' }).Count) { 'Unknown' }
    else { 'Healthy' }
    [pscustomobject]@{ State = $state; Errors = $errors; Phantom = $phantom }
}

function Get-DiskSmartState {
    param([object[]]$Smart, [string[]]$Targets)
    (Get-DiskSmartReport -Smart $Smart -Targets $Targets).State
}

$script:HardwareCommands = @{
    Whea     = "Get-WinEvent -FilterHashtable @{ LogName='System'; ProviderName='Microsoft-Windows-WHEA-Logger'; Id=17,18,19,47; StartTime=(Get-Date).AddDays(-DAYS) } | Select-Object TimeCreated, Id, LevelDisplayName"
    Disk     = "Get-WinEvent -FilterHashtable @{ LogName='System'; Id=7,11,51,153,55,98; Level=1,2,3; StartTime=(Get-Date).AddDays(-DAYS) } | Where-Object ProviderName -in 'disk','Ntfs','Microsoft-Windows-Ntfs' | Select-Object TimeCreated, ProviderName, Id"
    Memory   = "Get-WinEvent -FilterHashtable @{ LogName='System'; ProviderName='Microsoft-Windows-MemoryDiagnostics-Results' } -MaxEvents 1 | Select-Object TimeCreated, Id, LevelDisplayName"
    Throttle = "Get-WinEvent -FilterHashtable @{ LogName='System'; ProviderName='Microsoft-Windows-Kernel-Processor-Power'; Id=37; StartTime=(Get-Date).AddDays(-DAYS) } | Select-Object TimeCreated, Message; Get-CimInstance Win32_PerfFormattedData_Counters_ProcessorInformation -Filter `"Name='_Total'`" | Select-Object ProcessorFrequency, PercentProcessorTime"
    Bios     = 'Get-CimInstance Win32_BIOS | Select-Object Manufacturer, SMBIOSBIOSVersion, ReleaseDate'
    Display  = "Get-CimInstance Win32_PnPEntity -Filter `"PNPClass='Display' OR PNPClass='Monitor'`" | Select-Object Name, PNPClass, Service, ConfigManagerErrorCode"
    Usb      = "Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' | Where-Object { `$_.PNPDeviceID -like 'USB*' -or `$_.PNPClass -in 'USB','USBDevice' } | Select-Object Name, PNPClass, ConfigManagerErrorCode"
}

# A 37 report's seconds, cut to the time since the last start / wake before it: the part that can have been awake.
# Wake times are matched up to 2 min after the report (both are written at the same start). $null = no start / wake
# known before it: the report is not counted. Pure.
function Get-AwakeThrottleSeconds {
    param([Parameter(Mandatory)]$Report, [object[]]$Wakes)
    $times = @($Wakes | Where-Object { $_ } | ForEach-Object { [datetime]$_ } | Where-Object { $_ -le $Report.Time.AddMinutes(2) })
    if (-not $times.Count) { return $null }
    $last = ($times | Measure-Object -Maximum).Maximum
    $awake = [math]::Max(0, ($Report.Time - $last).TotalSeconds)
    [math]::Min([double]$Report.Seconds, $awake)
}

function Format-HardwareTime {
    param([datetime]$Time)
    $Time.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
}

# "Name (code 43); Name 2 (code 10)" - device names only.
function Format-DeviceList {
    param([object[]]$Devices, [int]$Max = 5)
    @($Devices | Select-Object -First $Max | ForEach-Object { [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0} (code {1})', $_.Name, $_.Code) }) -join '; '
}

function ConvertTo-HardwareResults {
    param([Parameter(Mandatory)]$Facts)
    $limits = $script:HardwareLimits
    $days = [string]$Facts.Days
    $cmd = @{}
    foreach ($k in $script:HardwareCommands.Keys) { $cmd[$k] = $script:HardwareCommands[$k].Replace('DAYS', $days) }
    $recentSince = $Facts.Now.AddDays(-[double]$limits.RecentDays)
    $new = {
        param($Id, $Severity, $Key, $Command, $TextArgs = @{}, [object[]]$Evidence = @())
        New-ScanResult -Id $Id -CheckId 'hardware' -Severity $Severity -TextKey $Key -Command $Command -TextArgs $TextArgs -Evidence $Evidence
    }
    # evidence for "one fault, one penalty" (src\engine\Related.ps1): a device without a key cannot be matched
    $deviceEvidence = { param([object[]]$Devices) @($Devices | ForEach-Object {
                if ($_.PSObject.Properties['Key'] -and $_.Key) { [pscustomobject]@{ Type = 'device'; Key = [string]$_.Key } } else { [pscustomobject]@{ Type = 'self' } } }) }
    $wheaEvidence = { param([object[]]$Events) @($Events | ForEach-Object { [pscustomobject]@{ Type = 'whea'; Time = $_.Time; Id = [int]$_.Id } }) }
    $failed = {
        param($Part, $Id, $Command)
        New-CheckFailedResult -CheckId 'hardware' -Id "$Id-error" -PartKey "hw.part.$Part" -Message $Facts.Errors[$Part] -Command $Command
    }

    # 1. WHEA hardware errors
    if ($Facts.Errors['whea']) { & $failed 'whea' 'hw-1' $cmd.Whea }
    else {
        $whea = @($Facts.Whea | Sort-Object Time -Descending)
        if (-not $whea.Count) { & $new 'hw-1-whea' 'OK' 'hwWheaNone' $cmd.Whea @{ days = $Facts.Days } }
        else {
            $count = { param($Id) @($whea | Where-Object { $_.Id -eq $Id }).Count }
            $fatal = & $count $script:WheaFatalId
            $corrected = @($whea | Where-Object { $_.Id -ne $script:WheaFatalId })
            $burst = Get-WheaBurstSize -Events $corrected -Hours $limits.WheaBurstHours
            # this week: on how many days were there corrected errors at all, and on how many a whole burst
            $byDay = @($corrected | Where-Object { $_.Time -gt $recentSince } | Group-Object { $_.Time.Date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) })
            $repeatDays = $byDay.Count
            $floodDays = @($byDay | Where-Object { $_.Count -ge $limits.WheaBurstCount }).Count
            $key = if ($fatal) { 'hwWhea' }
            elseif ($floodDays -ge $limits.WheaFloodDays) { 'hwWheaStream' }
            elseif ($burst -ge $limits.WheaBurstCount -or $repeatDays -ge $limits.WheaRepeatDays) { 'hwWheaBurst' }
            else { 'hwWheaCorrected' }
            $severity = @{ hwWhea = 'Critical'; hwWheaStream = 'Critical'; hwWheaBurst = 'Warning'; hwWheaCorrected = 'Info' }[$key]
            & $new 'hw-1-whea' $severity $key $cmd.Whea @{
                count = $whea.Count; days = $Facts.Days; last = Format-HardwareTime $whea[0].Time
                pcie = & $count 17; fatal = $fatal; cpu = & $count 19; memory = & $count 47
                burst = $burst; repeatDays = $repeatDays; floodDays = $floodDays
            } (& $wheaEvidence $whea)
        }
    }

    # 2. disk errors in the event log
    if ($Facts.Errors['disk']) { & $failed 'disk' 'hw-2' $cmd.Disk }
    else {
        $disk = @($Facts.DiskEvents | Sort-Object Time -Descending)
        if (-not $disk.Count) { & $new 'hw-2-disk' 'OK' 'hwDiskNone' $cmd.Disk @{ days = $Facts.Days } }
        else {
            $count = { param($Source, $Id) @($disk | Where-Object { $_.Source -eq $Source -and $_.Id -eq $Id }).Count }
            $isSerious = { param($Events) @($Events | Where-Object { $script:SeriousDiskEventIds -contains $_.Id }).Count -gt 0 }
            $incidents = @(Group-DiskIncidents -Events $disk -GapMinutes $limits.DiskIncidentGap)
            $targets = @($disk | Where-Object { $_.Target } | ForEach-Object { $_.Target } | Select-Object -Unique | Sort-Object)
            # which disk each event is about: "disk N", or a drive letter of a disk SMART names; anything else has no key
            $driveDisk = @{}
            $smartDisks = if ($Facts.PSObject.Properties['DiskSmart']) { @($Facts.DiskSmart | Where-Object { $_ }) } else { @() }
            foreach ($d in @($smartDisks | Where-Object { $_.PSObject.Properties['Drives'] })) {
                foreach ($letter in @($d.Drives)) { if ($letter) { $driveDisk[([string]$letter).ToUpperInvariant()] = ([string]$d.Target) -replace '^disk ', '' } }
            }
            $diskOf = { param($Target) $t = [string]$Target
                if ($t -match '^disk (\d+)$') { "disk $($Matches[1])" } elseif ($t -and $driveDisk.ContainsKey($t.ToUpperInvariant())) { "disk $($driveDisk[$t.ToUpperInvariant()])" } else { $null } }
            # outside = a USB / external disk, or a disk that is not among this PC's disks (a removed USB disk)
            $externalDisks = @($smartDisks | Where-Object { Test-ExternalDisk $_ } | ForEach-Object { [string]$_.Target })
            $knownDisks = @($smartDisks | Where-Object { $_.Health } | ForEach-Object { [string]$_.Target })
            $isOutside = { param($Event) $d = & $diskOf $Event.Target
                # a drive letter that none of this PC's disks has (SMART read, with their letters): a removed USB disk
                if (-not $d) { return [bool]($driveDisk.Count -and ([string]$Event.Target) -match '^[A-Za-z]:$') }
                [bool](($externalDisks -contains $d) -or ($knownDisks.Count -and $knownDisks -notcontains $d)) }
            $outside = @($disk | Where-Object { & $isOutside $_ })
            $inside = @($disk | Where-Object { -not (& $isOutside $_) })
            $insideTargets = @($inside | Where-Object { $_.Target } | ForEach-Object { $_.Target } | Select-Object -Unique)
            $report = if ($Facts.PSObject.Properties['DiskSmart']) { Get-DiskSmartReport -Smart $Facts.DiskSmart -Targets $(if ($inside.Count) { $insideTargets } else { $targets }) } else { [pscustomobject]@{ State = 'Unknown'; Errors = $null; Phantom = @() } }
            $phantom = if ($Facts.PSObject.Properties['DiskSmart']) { @((Get-DiskSmartReport -Smart $Facts.DiskSmart -Targets $targets).Phantom) } else { @() }
            $externalNamed = @($outside | ForEach-Object { & $diskOf $_.Target } | Where-Object { $externalDisks -contains $_ } | Select-Object -Unique | Sort-Object)
            $smart = $report.State
            if ($inside.Count) {
                # Log versus the disk itself: the disk wins. A bad block / file system damage must REPEAT to be Critical
                # without the disk confirming it; paging errors / retried requests alone are never Critical.
                $insideIncidents = @(Group-DiskIncidents -Events $inside -GapMinutes $limits.DiskIncidentGap)
                $seriousIncidents = @($insideIncidents | Where-Object { & $isSerious $_.Events }).Count
                $seriousRecent = @(Group-DiskIncidents -Events @($inside | Where-Object { $_.Time -gt $recentSince -and $script:SeriousDiskEventIds -contains $_.Id }) -GapMinutes $limits.DiskIncidentGap).Count
                $critical = $smart -eq 'Unhealthy' -or $seriousRecent -ge $limits.DiskSeriousRecent -or $seriousIncidents -ge $limits.DiskCriticalCount
                $noiseOnly = -not @($inside | Where-Object { $script:NoiseDiskEventIds -notcontains $_.Id }).Count
                $severity, $key = if ($critical) { 'Critical', 'hwDiskErrors' }
                elseif ($noiseOnly -and $smart -eq 'Healthy') { 'Info', 'hwDiskErrorsInfo' }
                else { 'Warning', 'hwDiskErrorsMild' }
            }
            else {
                # only a USB stick / external disk / a disk no longer here: unplugging writes such errors - never Critical
                $real = @(Group-DiskIncidents -Events $outside -GapMinutes $limits.DiskIncidentGap | Where-Object { @($_.Events | Where-Object { $script:NoiseDiskEventIds -notcontains $_.Id }).Count }).Count
                $severity, $key = if ($real -ge $limits.ExternalDiskWarning) { 'Warning', 'hwDiskErrorsExternal' } else { 'Info', 'hwDiskErrorsExternal' }
            }
            $burst = @($incidents | Sort-Object Count -Descending)[0]
            $notes = @()
            if ($phantom.Count) { $notes += "(Get-Text -Key 'hw.diskPhantomNote' -Arguments @{ disks = '$($phantom -join ', ')' })" }
            if ($externalNamed.Count) { $notes += "(Get-Text -Key 'hw.diskExternalNote' -Arguments @{ disks = '$($externalNamed -join ', ')' })" }
            $diskEvidence = @($disk | ForEach-Object {
                    $t = [string]$_.Target
                    $n = if ($t -match '^disk (\d+)$') { $Matches[1] } elseif ($driveDisk.ContainsKey($t.ToUpperInvariant())) { $driveDisk[$t.ToUpperInvariant()] } else { $null }
                    if ($null -ne $n) { [pscustomobject]@{ Type = 'disk'; Disk = [string]$n } } else { [pscustomobject]@{ Type = 'self' } }
                })
            & $new 'hw-2-disk' $severity $key $cmd.Disk @{
                count = $disk.Count; incidents = $incidents.Count; days = $Facts.Days; last = Format-HardwareTime $disk[0].Time
                burst = $burst.Count; burstSeconds = [int][math]::Ceiling(($burst.End - $burst.Start).TotalSeconds)
                smart = "@hw.smart.$smart"
                rwErrors = $(if ($null -ne $report.Errors) { [double]$report.Errors } else { '@' + (Get-RightsTextKey 'hw.rwErrorsUnknown') })
                phantomNote = $(if ($notes.Count) { [scriptblock]::Create((@($notes | ForEach-Object { "$_ + ' '" }) -join ' + ')) } else { '' })
                targets = $(if ($targets.Count) { $targets -join ', ' } else { '@hw.diskUnknown' })
                badBlock = & $count 'disk' 7; controller = & $count 'disk' 11; paging = & $count 'disk' 51; retried = & $count 'disk' 153
                damaged = & $count 'ntfs' 55; chkdsk = & $count 'ntfs' 98
            } $diskEvidence
        }
    }

    # 3. memory test result (+ memory errors WHEA reported since the last test)
    if ($Facts.Errors['memory']) { & $failed 'memory' 'hw-3' $cmd.Memory }
    else {
        $test = $Facts.MemoryTest
        $memoryErrors = @($Facts.Whea | Where-Object { $_.Id -eq 47 -and (-not $test -or $_.Time -gt $test.Time) })
        $memArgs = @{
            date        = $(if ($test) { Format-HardwareTime $test.Time } else { '@hw.never' })
            daysAgo     = $(if ($test) { [int][math]::Floor(($Facts.Now - $test.Time).TotalDays) } else { 0 })
            whea        = $memoryErrors.Count
            days        = $Facts.Days
        }
        $testRecent = $test -and ($Facts.Now - $test.Time).TotalDays -le $script:HardwareLimits.MemoryTestRecentDays
        if ($test -and $test.Errors -and $testRecent) { & $new 'hw-3-memory' 'Critical' 'hwMemErrors' $cmd.Memory $memArgs @([pscustomobject]@{ Type = 'memtest'; Time = $test.Time }) }
        # one corrected memory error can be a one-off: Info, the card still suggests the memory test. More of them, or
        # one after a test that already found errors = Warning
        elseif ($memoryErrors.Count) {
            $repeated = $memoryErrors.Count -ge 2 -or ($test -and $test.Errors)
            & $new 'hw-3-memory' $(if ($repeated) { 'Warning' } else { 'Info' }) 'hwMemAdvised' $cmd.Memory $memArgs (& $wheaEvidence $memoryErrors)
        }
        # an old failed test: the memory may have been replaced or fixed since - a reason to test again, not a fault now
        elseif ($test -and $test.Errors) { & $new 'hw-3-memory' 'Info' 'hwMemErrorsOld' $cmd.Memory ($memArgs + @{ recentDays = $script:HardwareLimits.MemoryTestRecentDays }) }
        elseif ($test) { & $new 'hw-3-memory' 'OK' 'hwMemOK' $cmd.Memory $memArgs }
        else { & $new 'hw-3-memory' 'Info' 'hwMemNone' $cmd.Memory $memArgs }
    }

    # 4. overheating / thermal throttling: firmware limit reports + the CPU clock under load now
    if ($Facts.Errors['throttle'] -and $Facts.Errors['clock']) { & $failed 'throttle' 'hw-4' $cmd.Throttle }
    else {
        $reports = @($Facts.Throttle)
        $wakes = if ($Facts.PSObject.Properties['Wakes'] -and -not $Facts.Errors['wakes']) { @($Facts.Wakes) } else { @() }
        # sleep and power-off taken out: only time that can have been awake counts
        $awake = @($reports | ForEach-Object {
                $seconds = Get-AwakeThrottleSeconds -Report $_ -Wakes $wakes
                $changes = if ($_.PSObject.Properties['Changes']) { $_.Changes } else { $null }
                if ($null -ne $seconds) { [pscustomobject]@{ Time = $_.Time; Seconds = $seconds; Changes = $changes } }
            })
        $allLong = @($awake | Where-Object { $_.Seconds -ge $limits.ThrottleSeconds } | Sort-Object Time -Descending)
        # a limit that did not change once in all that time is a firmware / power setting (it often stays until a
        # restart), not heat: its own Info, and it never makes a measurement a Warning. Not known = counted as before.
        $held = @($allLong | Where-Object { $null -ne $_.Changes -and [double]$_.Changes -eq 0 })
        $long = @($allLong | Where-Object { $null -eq $_.Changes -or [double]$_.Changes -ne 0 })
        $clock = $Facts.Clock
        # a clock of 0 MHz (some virtual machines, a missing counter) is not a measurement
        $clockOk = $clock -and [double]$clock.BaseMHz -gt 0 -and [double]$clock.MHz -gt 0
        $limitedNow = $clockOk -and $clock.LoadPercent -ge $limits.ThrottleLoad -and
            $clock.MHz -lt $clock.BaseMHz * $limits.ThrottleBelowBase / 100
        $hours = [double][math]::Round((@($long | ForEach-Object { $_.Seconds }) | Measure-Object -Sum).Sum / 3600, 1)
        $longest = [double][math]::Round((@($long | ForEach-Object { $_.Seconds }) | Measure-Object -Maximum).Maximum / 3600, 1)
        $heldHours = [double][math]::Round((@($held | ForEach-Object { $_.Seconds }) | Measure-Object -Sum).Sum / 3600, 1)
        $heldLongest = [double][math]::Round((@($held | ForEach-Object { $_.Seconds }) | Measure-Object -Maximum).Maximum / 3600, 1)
        $heldLast = if ($held.Count) { Format-HardwareTime $held[0].Time } else { '' }
        $heldNote = if ($held.Count) { [scriptblock]::Create("Get-Text -Key 'hw.heldNote' -Arguments @{ hours = $heldHours; last = '$heldLast' }") } else { '' }
        # "now": at low load a lower clock is power saving - said so, so it does not read like a fault
        $clockNow = if (-not $clockOk) { '' }
        elseif ($clock.LoadPercent -lt $limits.ThrottleLoad) { [scriptblock]::Create("Get-Text -Key 'hw.clockIdle' -Arguments @{ mhz = $([int]$clock.MHz); base = $([int]$clock.BaseMHz); load = $([int]$clock.LoadPercent) }") }
        else { [scriptblock]::Create("Get-Text -Key 'hw.clockLoaded' -Arguments @{ mhz = $([int]$clock.MHz); base = $([int]$clock.BaseMHz); load = $([int]$clock.LoadPercent) }") }
        $throttleArgs = @{
            days = $Facts.Days; reports = $reports.Count; long = $long.Count; hours = $hours; longest = $longest
            last = $(if ($long.Count) { Format-HardwareTime $long[0].Time } else { '' })
            minutes = [double][math]::Round($limits.ThrottleSeconds / 60)
            mhz = $(if ($clockOk) { $clock.MHz } else { '@hw.notMeasured' }); base = $(if ($clockOk) { $clock.BaseMHz } else { '@hw.notMeasured' })
            load = $(if ($clockOk) { $clock.LoadPercent } else { '@hw.notMeasured' })
            clockNote = $(if ($Facts.Errors['clock'] -or ($clock -and -not $clockOk)) { '@hw.clockUnknown' } elseif ($Facts.Errors['throttle']) { '@hw.eventsUnknown' } elseif ($reports.Count -and -not $wakes.Count) { '@hw.wakesUnknown' } else { '' })
            clockNow = $clockNow
            held = $held.Count; heldHours = $heldHours; heldLongest = $heldLongest; heldLast = $heldLast; heldNote = $heldNote
        }
        # Warning only from the measurement under load; the event log alone is never more than Info
        if ($limitedNow -and -not $clock.OnBattery -and $long.Count) { & $new 'hw-4-throttle' 'Warning' 'hwThrottleNow' $cmd.Throttle $throttleArgs }
        elseif ($limitedNow -and -not $clock.OnBattery) { & $new 'hw-4-throttle' 'Info' 'hwThrottleNowOnce' $cmd.Throttle $throttleArgs }
        elseif ($limitedNow) { & $new 'hw-4-throttle' 'Info' 'hwThrottleBattery' $cmd.Throttle $throttleArgs }
        elseif ($long.Count) { & $new 'hw-4-throttle' 'Info' 'hwThrottleEvents' $cmd.Throttle $throttleArgs }
        elseif ($held.Count) { & $new 'hw-4-throttle' 'Info' 'hwThrottleHeld' $cmd.Throttle $throttleArgs }
        else { & $new 'hw-4-throttle' 'OK' 'hwThrottleOK' $cmd.Throttle $throttleArgs }
    }

    # 5. BIOS / UEFI age
    if ($Facts.Errors['bios']) { & $failed 'bios' 'hw-5' $cmd.Bios }
    else {
        $bios = $Facts.Bios
        $biosArgs = @{ version = $bios.Version; maker = $bios.Maker; limit = [double]$limits.BiosWarningYears }
        # before 1995 there was no BIOS of a PC that runs Windows 10 / 11: a placeholder date (virtual machines report
        # 1980-01-01), not "BIOS 46 years old"
        if (-not $bios.ReleaseDate -or ([datetime]$bios.ReleaseDate).Year -lt 1995) { & $new 'hw-5-bios' 'Info' 'hwBiosUnknown' $cmd.Bios $biosArgs }
        else {
            $years = ($Facts.Now - [datetime]$bios.ReleaseDate).TotalDays / 365.25
            $biosArgs.date = ([datetime]$bios.ReleaseDate).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
            $biosArgs.years = [double][math]::Round($years, 1)
            if ($years -lt $limits.BiosWarningYears) { & $new 'hw-5-bios' 'OK' 'hwBiosOK' $cmd.Bios $biosArgs }
            else { & $new 'hw-5-bios' $(if ($script:Profile -eq 'home') { 'Info' } else { 'Warning' }) 'hwBiosOld' $cmd.Bios $biosArgs }
        }
    }

    # 6. display: graphics driver and monitors
    if ($Facts.Errors['display']) { & $failed 'display' 'hw-6' $cmd.Display }
    else {
        $adapters = @($Facts.Display.Adapters)
        $monitors = @($Facts.Display.Monitors)
        $basic = @($adapters | Where-Object { $_.Basic })
        $broken = @(@($adapters) + @($monitors) | Where-Object { $_.Code -notin 0, 22 })
        $displayArgs = @{
            adapters = $(if ($adapters.Count) { @($adapters | ForEach-Object { $_.Name }) -join '; ' } else { '-' })
            monitors = $monitors.Count
            errors   = Format-DeviceList -Devices $broken
        }
        if (-not $adapters.Count) { & $new 'hw-6-display' 'Info' 'hwDisplayNone' $cmd.Display $displayArgs }
        elseif ($basic.Count) { & $new 'hw-6-display' 'Warning' 'hwDisplayBasic' $cmd.Display $displayArgs (& $deviceEvidence (@($basic) + @($broken))) }
        elseif ($broken.Count) { & $new 'hw-6-display' 'Warning' 'hwDisplayError' $cmd.Display $displayArgs (& $deviceEvidence $broken) }
        else { & $new 'hw-6-display' 'OK' 'hwDisplayOK' $cmd.Display $displayArgs }
    }

    # 7. USB devices with a Device Manager error
    if ($Facts.Errors['usb']) { & $failed 'usb' 'hw-7' $cmd.Usb }
    else {
        $usb = @($Facts.Usb)
        if ($usb.Count) { & $new 'hw-7-usb' 'Warning' 'hwUsbErrors' $cmd.Usb @{ count = $usb.Count; list = Format-DeviceList -Devices $usb } (& $deviceEvidence $usb) }
        else { & $new 'hw-7-usb' 'OK' 'hwUsbOK' $cmd.Usb }
    }
}
