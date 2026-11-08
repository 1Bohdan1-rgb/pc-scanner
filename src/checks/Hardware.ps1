<#
    REAL check: Hardware health. Read-only. Facts: Get-HardwareHealthFacts (Hardware.Collect.ps1, which reads the
    event log with Read-SystemEvents from Stability.Collect.ps1). Same period as the Stability check
    (stability.periodDays); limits in src\config\thresholds.json "hardware".
      hw-1-whea      WHEA-Logger 17 / 18 / 19 / 47. Critical: a fatal error (18), or any in the last
                     hardware.recentDays; Warning: older corrected errors only
      hw-2-disk      disk 7 / 11 / 51 / 153, Ntfs 55 / 98 (errors / warnings). Critical: hardware.diskErrorCriticalCount
                     or more, or a bad block / paging error / file system damage (7, 51, 55, 98) in the last
                     hardware.recentDays; Warning: any other
      hw-3-memory    last Windows Memory Diagnostic result. Errors = Critical; WHEA memory errors (47) without a test
                     since = Warning; no result = Info. "Schedule memory test" (mdsched) is offered on every memory
                     card: it needs your decision (restart) and is never in "Fix all safe issues"
      hw-4-throttle  Kernel-Processor-Power 37 reports of hardware.throttleEventSeconds or longer = Warning (short
                     ones are written at every start-up on many laptops), or the CPU clock measured now below
                     hardware.throttleBelowBasePercent of its base clock while the load is hardware.throttleLoadPercent
                     or more = Warning on mains power, Info on battery. Temperatures are never shown (WMI is unreliable)
      hw-5-bios      BIOS / UEFI older than hardware.biosWarningYears = Warning on a Work PC, Info on a Home PC
      hw-6-display   "Microsoft Basic Display Adapter" (no graphics driver) or a graphics adapter / monitor with a
                     Device Manager error = Warning
      hw-7-usb       USB devices with a Device Manager error code ("USB device not recognised") = Warning
    Nothing here changes the PC. PRIVACY: device names, counts, disk numbers and drive letters only.
#>

$script:HardwareLimits = @{
    RecentDays          = Get-Threshold 'hardware.recentDays'
    DiskCriticalCount   = Get-Threshold 'hardware.diskErrorCriticalCount'
    ThrottleSeconds     = Get-Threshold 'hardware.throttleEventSeconds'
    ThrottleLoad        = Get-Threshold 'hardware.throttleLoadPercent'
    ThrottleBelowBase   = Get-Threshold 'hardware.throttleBelowBasePercent'
    ClockSampleSeconds  = Get-Threshold 'hardware.clockSampleSeconds'
    BiosWarningYears    = Get-Threshold 'hardware.biosWarningYears'
}

# Disk events that mean data is being lost or damaged (not just retried): Critical when recent.
$script:SeriousDiskEventIds = @(7, 51, 55, 98)

$script:HardwareCommands = @{
    Whea     = "Get-WinEvent -FilterHashtable @{ LogName='System'; ProviderName='Microsoft-Windows-WHEA-Logger'; Id=17,18,19,47; StartTime=(Get-Date).AddDays(-DAYS) } | Select-Object TimeCreated, Id, LevelDisplayName"
    Disk     = "Get-WinEvent -FilterHashtable @{ LogName='System'; Id=7,11,51,153,55,98; Level=1,2,3; StartTime=(Get-Date).AddDays(-DAYS) } | Where-Object ProviderName -in 'disk','Ntfs','Microsoft-Windows-Ntfs' | Select-Object TimeCreated, ProviderName, Id"
    Memory   = "Get-WinEvent -FilterHashtable @{ LogName='System'; ProviderName='Microsoft-Windows-MemoryDiagnostics-Results' } -MaxEvents 1 | Select-Object TimeCreated, Id, LevelDisplayName"
    Throttle = "Get-WinEvent -FilterHashtable @{ LogName='System'; ProviderName='Microsoft-Windows-Kernel-Processor-Power'; Id=37; StartTime=(Get-Date).AddDays(-DAYS) } | Select-Object TimeCreated, Message; Get-CimInstance Win32_PerfFormattedData_Counters_ProcessorInformation -Filter `"Name='_Total'`" | Select-Object ProcessorFrequency, PercentProcessorTime"
    Bios     = 'Get-CimInstance Win32_BIOS | Select-Object Manufacturer, SMBIOSBIOSVersion, ReleaseDate'
    Display  = "Get-CimInstance Win32_PnPEntity -Filter `"PNPClass='Display' OR PNPClass='Monitor'`" | Select-Object Name, PNPClass, Service, ConfigManagerErrorCode"
    Usb      = "Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' | Where-Object { `$_.PNPDeviceID -like 'USB*' -or `$_.PNPClass -in 'USB','USBDevice' } | Select-Object Name, PNPClass, ConfigManagerErrorCode"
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
        param($Id, $Severity, $Key, $Command, $TextArgs = @{})
        New-ScanResult -Id $Id -CheckId 'hardware' -Severity $Severity -TextKey $Key -Command $Command -TextArgs $TextArgs
    }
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
            $fatal = & $count 18
            $recent = $whea[0].Time -gt $recentSince
            & $new 'hw-1-whea' $(if ($fatal -or $recent) { 'Critical' } else { 'Warning' }) 'hwWhea' $cmd.Whea @{
                count = $whea.Count; days = $Facts.Days; last = Format-HardwareTime $whea[0].Time
                pcie = & $count 17; fatal = $fatal; cpu = & $count 19; memory = & $count 47
            }
        }
    }

    # 2. disk errors in the event log
    if ($Facts.Errors['disk']) { & $failed 'disk' 'hw-2' $cmd.Disk }
    else {
        $disk = @($Facts.DiskEvents | Sort-Object Time -Descending)
        if (-not $disk.Count) { & $new 'hw-2-disk' 'OK' 'hwDiskNone' $cmd.Disk @{ days = $Facts.Days } }
        else {
            $count = { param($Source, $Id) @($disk | Where-Object { $_.Source -eq $Source -and $_.Id -eq $Id }).Count }
            $seriousRecent = @($disk | Where-Object { $_.Time -gt $recentSince -and $script:SeriousDiskEventIds -contains $_.Id }).Count
            $critical = $disk.Count -ge $limits.DiskCriticalCount -or $seriousRecent
            $targets = @($disk | Where-Object { $_.Target } | ForEach-Object { $_.Target } | Select-Object -Unique | Sort-Object)
            & $new 'hw-2-disk' $(if ($critical) { 'Critical' } else { 'Warning' }) 'hwDiskErrors' $cmd.Disk @{
                count = $disk.Count; days = $Facts.Days; last = Format-HardwareTime $disk[0].Time
                targets = $(if ($targets.Count) { $targets -join ', ' } else { '@hw.diskUnknown' })
                badBlock = & $count 'disk' 7; controller = & $count 'disk' 11; paging = & $count 'disk' 51; retried = & $count 'disk' 153
                damaged = & $count 'ntfs' 55; chkdsk = & $count 'ntfs' 98
            }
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
        if ($test -and $test.Errors) { & $new 'hw-3-memory' 'Critical' 'hwMemErrors' $cmd.Memory $memArgs }
        elseif ($memoryErrors.Count) { & $new 'hw-3-memory' 'Warning' 'hwMemAdvised' $cmd.Memory $memArgs }
        elseif ($test) { & $new 'hw-3-memory' 'OK' 'hwMemOK' $cmd.Memory $memArgs }
        else { & $new 'hw-3-memory' 'Info' 'hwMemNone' $cmd.Memory $memArgs }
    }

    # 4. overheating / thermal throttling: firmware limit reports + the CPU clock under load now
    if ($Facts.Errors['throttle'] -and $Facts.Errors['clock']) { & $failed 'throttle' 'hw-4' $cmd.Throttle }
    else {
        $reports = @($Facts.Throttle)
        $long = @($reports | Where-Object { $_.Seconds -ge $limits.ThrottleSeconds } | Sort-Object Time -Descending)
        $clock = $Facts.Clock
        $limitedNow = $clock -and $clock.BaseMHz -gt 0 -and $clock.LoadPercent -ge $limits.ThrottleLoad -and
            $clock.MHz -lt $clock.BaseMHz * $limits.ThrottleBelowBase / 100
        $hours = [double][math]::Round((@($long | ForEach-Object { $_.Seconds }) | Measure-Object -Sum).Sum / 3600, 1)
        $longest = [double][math]::Round((@($long | ForEach-Object { $_.Seconds }) | Measure-Object -Maximum).Maximum / 3600, 1)
        $throttleArgs = @{
            days = $Facts.Days; reports = $reports.Count; long = $long.Count; hours = $hours; longest = $longest
            last = $(if ($long.Count) { Format-HardwareTime $long[0].Time } else { '' })
            minutes = [double][math]::Round($limits.ThrottleSeconds / 60)
            mhz = $(if ($clock) { $clock.MHz } else { '?' }); base = $(if ($clock) { $clock.BaseMHz } else { '?' })
            load = $(if ($clock) { $clock.LoadPercent } else { '?' })
            clockNote = $(if ($Facts.Errors['clock']) { '@hw.clockUnknown' } elseif ($Facts.Errors['throttle']) { '@hw.eventsUnknown' } else { '' })
        }
        if ($limitedNow -and -not $clock.OnBattery) { & $new 'hw-4-throttle' 'Warning' 'hwThrottleNow' $cmd.Throttle $throttleArgs }
        elseif ($long.Count) { & $new 'hw-4-throttle' 'Warning' 'hwThrottleEvents' $cmd.Throttle $throttleArgs }
        elseif ($limitedNow) { & $new 'hw-4-throttle' 'Info' 'hwThrottleBattery' $cmd.Throttle $throttleArgs }
        else { & $new 'hw-4-throttle' 'OK' 'hwThrottleOK' $cmd.Throttle $throttleArgs }
    }

    # 5. BIOS / UEFI age
    if ($Facts.Errors['bios']) { & $failed 'bios' 'hw-5' $cmd.Bios }
    else {
        $bios = $Facts.Bios
        $biosArgs = @{ version = $bios.Version; maker = $bios.Maker; limit = [double]$limits.BiosWarningYears }
        if (-not $bios.ReleaseDate) { & $new 'hw-5-bios' 'Info' 'hwBiosUnknown' $cmd.Bios $biosArgs }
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
        elseif ($basic.Count) { & $new 'hw-6-display' 'Warning' 'hwDisplayBasic' $cmd.Display $displayArgs }
        elseif ($broken.Count) { & $new 'hw-6-display' 'Warning' 'hwDisplayError' $cmd.Display $displayArgs }
        else { & $new 'hw-6-display' 'OK' 'hwDisplayOK' $cmd.Display $displayArgs }
    }

    # 7. USB devices with a Device Manager error
    if ($Facts.Errors['usb']) { & $failed 'usb' 'hw-7' $cmd.Usb }
    else {
        $usb = @($Facts.Usb)
        if ($usb.Count) { & $new 'hw-7-usb' 'Warning' 'hwUsbErrors' $cmd.Usb @{ count = $usb.Count; list = Format-DeviceList -Devices $usb } }
        else { & $new 'hw-7-usb' 'OK' 'hwUsbOK' $cmd.Usb }
    }
}
