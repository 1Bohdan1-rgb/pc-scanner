<#
    REAL check: Performance. Read-only. Facts: Get-PerformanceFacts (Performance.Collect.ps1).
    Limits: src\config\thresholds.json, section "performance". The same in the Home and Work profile.
      perf-1-uptime    not restarted for more than uptimeWarningDays (7)            Warning; but switched on with Fast
                       Startup within uptimeWarningDays (Kernel-Boot 27 "hybrid boot" after the last full start) = Info:
                       a shut down with Fast Startup does not reset the counter, the PC was not left running
      perf-2-ram       memory in use > ramWarningPercent (85) / ramCriticalPercent (95): one measurement during the
                       scan = Info ("right now, may be temporary"). Warning ("high" / "full") only when Windows itself
                       reported running low on memory (Resource-Exhaustion-Detector 2004) in the last
                       lowMemoryEventDays (7): then it is a repeating problem. Never Critical
      perf-3-cpu       average CPU over a few seconds > cpuWarningPercent (85)     Info: one measurement, may be temporary
      perf-4-startup   more than startupWarningCount (25) enabled startup items, Store apps included    Warning
      perf-5-power     "Power saver" on a laptop that is plugged in               Info
      perf-6-pagefile  page file off or tiny on a PC with <= smallRamGB (8) RAM   Warning
      perf-7-temp      size of the temp folders                                   Info
      perf-8-faststartup  Fast Startup on (and hibernation available)             Info; the uptime card says so too
    PRIVACY: names only (programs, processes) - no command lines, no paths.
#>

$script:PerfLimits = @{
    UptimeDays      = Get-Threshold 'performance.uptimeWarningDays'
    RamWarning      = Get-Threshold 'performance.ramWarningPercent'
    RamCritical     = Get-Threshold 'performance.ramCriticalPercent'
    CpuWarning      = Get-Threshold 'performance.cpuWarningPercent'
    StartupWarning  = Get-Threshold 'performance.startupWarningCount'
    SmallRamGB      = Get-Threshold 'performance.smallRamGB'
    MinPagefileMB   = Get-Threshold 'performance.minPagefileMB'
    LowMemoryDays   = Get-Threshold 'performance.lowMemoryEventDays'
}
$script:PowerSaverGuid = 'a1841308-3541-4fab-bc81-f71556f20b4a'

$script:PerfCommands = @{
    Uptime   = '(Get-CimInstance Win32_OperatingSystem).LastBootUpTime'
    Memory   = "Get-CimInstance Win32_OperatingSystem | Select-Object TotalVisibleMemorySize, FreePhysicalMemory, TotalVirtualMemorySize, FreeVirtualMemory; Get-Process | Group-Object ProcessName | Sort-Object { (`$_.Group | Measure-Object WorkingSet64 -Sum).Sum } -Descending | Select-Object -First 5 Name"
    Cpu      = "Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter `"Name='_Total'`" | Select-Object PercentProcessorTime"
    Startup  = "Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'; Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'; Get-ChildItem 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData\*\*' | Get-ItemProperty -Name State -ErrorAction SilentlyContinue | Select-Object PSPath, State"
    Power    = 'powercfg /getactivescheme'
    Pagefile = 'Get-CimInstance Win32_PageFileUsage | Select-Object Name, AllocatedBaseSize, CurrentUsage; (Get-CimInstance Win32_ComputerSystem).AutomaticManagedPagefile'
    Temp     = "Get-ChildItem `$env:TEMP, `"`$env:windir\Temp`" -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum"
    Fast     = "(Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power').HiberbootEnabled; (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power').HibernateEnabled"
}

# 'on' / 'off' / 'noHibernate' (switched on, but without hibernation Windows cannot use it) / $null = not known.
function Get-FastStartupState {
    param($Info)
    if (-not $Info) { return $null }
    $setting = if ($null -ne $Info.Policy) { $Info.Policy } else { $Info.Setting }
    if ($null -eq $setting) { return $null }
    if ([int]$setting -eq 0) { return 'off' }
    if (-not $Info.Hibernate) { return 'noHibernate' }
    'on'
}

# Lists shown on the cards, computed when shown (units and decimals follow the language).
$script:PerfShown = @{ Memory = @(); Cpu = @(); Startup = @() }
function Format-PerfList {
    param([ValidateSet('Memory', 'Cpu', 'Startup')][string]$Kind)
    $items = @($script:PerfShown[$Kind])
    if (-not $items.Count) { return Get-Text -Key 'perf.none' }
    $parts = foreach ($i in $items) {
        switch ($Kind) {
            'Memory'  { Get-Text -Key 'perf.itemMB' -Arguments @{ name = $i.Name; mb = [double]$i.MB } }
            'Cpu'     { Get-Text -Key 'perf.itemPercent' -Arguments @{ name = $i.Name; percent = [double]$i.Percent } }
            'Startup' { if ($i.Kind -eq 'system') { Get-Text -Key 'perf.itemSystem' -Arguments @{ name = $i.Name } } else { $i.Name } }
        }
    }
    $parts -join ', '
}

function ConvertTo-PerformanceResults {
    param([Parameter(Mandatory)]$Facts)
    $l = $script:PerfLimits
    $cmd = $script:PerfCommands
    $new = { param($Id, $Severity, $Key, $Command, $TextArgs = @{}) New-ScanResult -Id $Id -CheckId 'performance' -Severity $Severity -TextKey $Key -Command $Command -TextArgs $TextArgs }
    $fast = Get-FastStartupState -Info $Facts.FastStartup

    # 1. uptime
    if ($Facts.BootTime) {
        $days = ($Facts.Now - $Facts.BootTime).TotalDays
        $long = $days -gt $l.UptimeDays
        # Fast Startup: switched on again (hybrid boot) after the last full start, recently = not a PC left running
        $fastBoot = if ($Facts.PSObject.Properties['LastFastBoot'] -and $Facts.LastFastBoot -is [datetime]) { $Facts.LastFastBoot } else { $null }
        $poweredOnRecently = $fastBoot -and $fastBoot -gt $Facts.BootTime -and ($Facts.Now - $fastBoot).TotalDays -le $l.UptimeDays
        $severity, $key = if (-not $long) { 'OK', 'perfUptimeOK' } elseif ($poweredOnRecently) { 'Info', 'perfUptimeFastStartup' } else { 'Warning', 'perfUptimeLong' }
        & $new 'perf-1-uptime' $severity $key $cmd.Uptime `
            @{
                days = [double][math]::Round($days, 1); boot = $Facts.BootTime.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
                poweredOn = $(if ($fastBoot) { $fastBoot.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) } else { '' })
                fast = $(if ($fast -eq 'on') { '@perf.fastOn' } elseif ($fast) { '@perf.fastOff' } else { '@perf.fastUnknown' })
            }
    }
    elseif ($Facts.Errors['memory']) { New-CheckFailedResult -CheckId 'performance' -Id 'perf-1-error' -PartKey 'perf.part.uptime' -Message $Facts.Errors['memory'] -Command $cmd.Uptime }

    # 2. memory
    if ($Facts.MemoryKB -gt 0) {
        $usedPct = 100 * ($Facts.MemoryKB - $Facts.FreeKB) / $Facts.MemoryKB
        $key = if ($usedPct -gt $l.RamCritical) { 'perfRamCritical' } elseif ($usedPct -gt $l.RamWarning) { 'perfRamHigh' } else { 'perfRamOK' }
        # one measurement is a moment: a Warning only when Windows also reported running low on memory recently
        $lowMemory = if ($Facts.PSObject.Properties['LowMemoryEvents'] -and $null -ne $Facts.LowMemoryEvents) { [int]$Facts.LowMemoryEvents } else { $null }
        if ($key -ne 'perfRamOK' -and -not ($lowMemory -gt 0)) { $key = 'perfRamBusyNow' }
        $script:PerfShown.Memory = @($Facts.TopMemory)
        & $new 'perf-2-ram' (@{ perfRamCritical = 'Warning'; perfRamHigh = 'Warning'; perfRamBusyNow = 'Info'; perfRamOK = 'OK' }[$key]) $key $cmd.Memory @{
            lowMemory = $(if ($null -ne $lowMemory) { [double]$lowMemory } else { '@perf.lowMemoryUnknown' })
            total  = [double][math]::Round($Facts.MemoryKB / 1MB, 1)
            used   = [double][math]::Round(($Facts.MemoryKB - $Facts.FreeKB) / 1MB, 1)
            pct    = [double][math]::Round($usedPct)
            commit = [double][math]::Round(($Facts.CommitLimitKB - $Facts.CommitFreeKB) / 1MB, 1)
            limit  = [double][math]::Round($Facts.CommitLimitKB / 1MB, 1)
            top    = [scriptblock]::Create('Format-PerfList -Kind Memory')
        }
    }

    # 3. CPU
    if ($Facts.Errors['cpu']) { New-CheckFailedResult -CheckId 'performance' -Id 'perf-3-error' -PartKey 'perf.part.cpu' -Message $Facts.Errors['cpu'] -Command $cmd.Cpu }
    elseif ($null -ne $Facts.CpuPercent) {
        $busy = $Facts.CpuPercent -gt $l.CpuWarning
        $script:PerfShown.Cpu = @($Facts.TopCpu)
        # a few seconds during the scan: an update or a virus scan may be running right now - Info, never a Warning
        & $new 'perf-3-cpu' $(if ($busy) { 'Info' } else { 'OK' }) $(if ($busy) { 'perfCpuHigh' } else { 'perfCpuOK' }) $cmd.Cpu `
            @{ avg = [double]$Facts.CpuPercent; top = [scriptblock]::Create('Format-PerfList -Kind Cpu') }
    }

    # 4. startup programs
    if ($Facts.Errors['startup']) { New-CheckFailedResult -CheckId 'performance' -Id 'perf-4-error' -PartKey 'perf.part.startup' -Message $Facts.Errors['startup'] -Command $cmd.Startup }
    else {
        $enabled = @($Facts.Startup | Where-Object { $_.Enabled })
        $many = $enabled.Count -gt $l.StartupWarning
        $script:PerfShown.Startup = $enabled
        & $new 'perf-4-startup' $(if ($many) { 'Warning' } else { 'OK' }) $(if ($many) { 'perfStartupMany' } else { 'perfStartupOK' }) $cmd.Startup `
            @{ enabled = $enabled.Count; disabled = @($Facts.Startup).Count - $enabled.Count; list = [scriptblock]::Create('Format-PerfList -Kind Startup') }
    }

    # 5. power plan
    if ($Facts.PowerPlan) {
        $saver = $Facts.PowerPlan.Guid -eq $script:PowerSaverGuid -and $Facts.IsLaptop -and $Facts.OnAC
        & $new 'perf-5-power' $(if ($saver) { 'Info' } else { 'OK' }) $(if ($saver) { 'perfPowerSaver' } else { 'perfPowerOK' }) $cmd.Power @{ plan = $Facts.PowerPlan.Name }
    }

    # 6. page file
    if ($Facts.Errors['pagefile']) { New-CheckFailedResult -CheckId 'performance' -Id 'perf-6-error' -PartKey 'perf.part.pagefile' -Message $Facts.Errors['pagefile'] -Command $cmd.Pagefile }
    elseif ($null -ne $Facts.PagefileMB -and $Facts.MemoryKB -gt 0) {
        $ramGB = $Facts.MemoryKB / 1MB
        $smallRam = $ramGB -le $l.SmallRamGB + 0.5          # "8 GB" PCs report a little less than 8
        $off = -not $Facts.PagefileAuto -and $Facts.PagefileMB -le 0
        $tiny = -not $Facts.PagefileAuto -and $Facts.PagefileMB -gt 0 -and $Facts.PagefileMB -lt $l.MinPagefileMB
        $key = if ($off -and $smallRam) { 'perfPagefileOff' } elseif ($off) { 'perfPagefileOffBigRam' } elseif ($tiny -and $smallRam) { 'perfPagefileSmall' } else { 'perfPagefileOK' }
        & $new 'perf-6-pagefile' (@{ perfPagefileOff = 'Warning'; perfPagefileOffBigRam = 'Info'; perfPagefileSmall = 'Warning'; perfPagefileOK = 'OK' }[$key]) $key $cmd.Pagefile `
            @{ mb = [double]$Facts.PagefileMB; ram = [double][math]::Round($ramGB, 1); auto = $(if ($Facts.PagefileAuto) { '@perf.auto' } else { '@perf.manual' }) }
    }

    # 7. temp folders (information; cleaning = "Free up disk space")
    if ($Facts.Temp) {
        & $new 'perf-7-temp' 'Info' 'perfTemp' $cmd.Temp @{
            size    = [scriptblock]::Create('Format-CleanupSize -Bytes {0}' -f [long]$Facts.Temp.Bytes)     # "850 MB" / "2.5 GB" in the current language
            partial = $(if (-not $Facts.Temp.Partial) { '' } elseif ($Facts.Temp.Denied) { '@' + (Get-RightsTextKey 'perf.partial') } else { '@perf.partialElevated' })
            drive   = $(if ($Facts.SystemDrive) { $Facts.SystemDrive } else { $env:SystemDrive })
        }
    }

    # 8. Fast Startup ("Turn off Fast Startup" needs your decision; not offered when a group policy sets it)
    if ($Facts.Errors['faststartup']) { New-CheckFailedResult -CheckId 'performance' -Id 'perf-8-error' -PartKey 'perf.part.faststartup' -Message $Facts.Errors['faststartup'] -Command $cmd.Fast }
    elseif ($fast) {
        $key = @{ on = 'perfFastStartupOn'; off = 'perfFastStartupOff'; noHibernate = 'perfFastStartupNoHibernate' }[$fast]
        & $new 'perf-8-faststartup' $(if ($fast -eq 'on') { 'Info' } else { 'OK' }) $key $cmd.Fast @{ policy = $null -ne $Facts.FastStartup.Policy }
    }
}
