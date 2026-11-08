<#
    REAL check: Stability / blue screens. Read-only. Facts: Get-StabilityFacts (Stability.Collect.ps1).
    Period and limits: src\config\thresholds.json "stability" (default 30 days, Quick and Full scan).
      stab-1-bsod       System event 1001 (BugCheck): date + stop code
                        Critical: any in the last 7 days, or 2+ in the period; Warning: 1 older one
      stab-2-shutdown   Kernel-Power 41 / EventLog 6008
                        Warning: 3+ in the period; Info: 1-2 (often a forced power-off by the user)
      stab-3-dumps      C:\Windows\Minidump: count + newest (not opened)  Warning if one is from the period
      stab-4-crashes    Application Error 1000 / 1001, top 5 programs in stability.crashDays (7)
                        Warning: one program crashCount (5) times or more; Info: fewer
    Texts: src\lang\*.json under result.stab*; stop code meanings under stop.x<hex>.
#>

# Technical names of the most common stop codes (meanings in plain words: lang "stop.x<hex>").
$script:StopCodes = @{
    0x0A = 'IRQL_NOT_LESS_OR_EQUAL'; 0x19 = 'BAD_POOL_HEADER'; 0x1A = 'MEMORY_MANAGEMENT'
    0x1E = 'KMODE_EXCEPTION_NOT_HANDLED'; 0x3B = 'SYSTEM_SERVICE_EXCEPTION'; 0x50 = 'PAGE_FAULT_IN_NONPAGED_AREA'
    0x7B = 'INACCESSIBLE_BOOT_DEVICE'; 0x7E = 'SYSTEM_THREAD_EXCEPTION_NOT_HANDLED'; 0x9F = 'DRIVER_POWER_STATE_FAILURE'
    0xC2 = 'BAD_POOL_CALLER'; 0xD1 = 'DRIVER_IRQL_NOT_LESS_OR_EQUAL'; 0xEF = 'CRITICAL_PROCESS_DIED'
    0xF4 = 'CRITICAL_OBJECT_TERMINATION'; 0x101 = 'CLOCK_WATCHDOG_TIMEOUT'; 0x116 = 'VIDEO_TDR_FAILURE'
    0x124 = 'WHEA_UNCORRECTABLE_ERROR'; 0x133 = 'DPC_WATCHDOG_VIOLATION'; 0x139 = 'KERNEL_SECURITY_CHECK_FAILURE'
    0x154 = 'UNEXPECTED_STORE_EXCEPTION'
}

$script:StabilityCommands = @{
    BugCheck = "Get-WinEvent -FilterHashtable @{ LogName='System'; Id=1001; StartTime=(Get-Date).AddDays(-DAYS) } | Where-Object ProviderName -like '*SystemErrorReporting*' | Select-Object TimeCreated, Message"
    Shutdown = "Get-WinEvent -FilterHashtable @{ LogName='System'; Id=41,6008; StartTime=(Get-Date).AddDays(-DAYS) } | Select-Object TimeCreated, Id, ProviderName"
    Dumps    = "Get-ChildItem 'FOLDER' -Filter *.dmp | Sort-Object LastWriteTime -Descending | Select-Object Name, LastWriteTime, Length"
    Crashes  = "Get-WinEvent -FilterHashtable @{ LogName='Application'; ProviderName='Application Error'; Id=1000,1001; StartTime=(Get-Date).AddDays(-CRASHDAYS) } | Group-Object { `$_.Properties[0].Value } | Sort-Object Count -Descending | Select-Object -First 5 Count, Name"
}

# From src\config\thresholds.json (section "stability").
$script:StabilityLimits = @{
    PeriodDays           = [int](Get-Threshold 'stability.periodDays')
    BsodRecentDays       = [int](Get-Threshold 'stability.bsodRecentDays')
    BsodCriticalCount    = [int](Get-Threshold 'stability.bsodCriticalCount')
    ShutdownWarningCount = [int](Get-Threshold 'stability.shutdownWarningCount')
    CrashDays            = [int](Get-Threshold 'stability.crashDays')
    CrashWarningCount    = [int](Get-Threshold 'stability.crashWarningCount')
}

# "0x0000009F" plus the text keys for its name/meaning (unknown codes get a general explanation).
function Get-StopCodeInfo {
    param([string]$Code)
    $value = try { [Convert]::ToInt64($Code.Substring(2), 16) } catch { $null }
    $hex = if ($null -ne $value) { '0x{0:X8}' -f $value } else { '?' }
    # 0x1000007E = 0x7E with the "extended" flag; codes above 0x7FFFFFFF (0xC000021A) do not fit [int]
    $lookup = if ($null -ne $value) { $value -band 0x0FFFFFFF } else { $null }
    $known = $null -ne $lookup -and $lookup -le [int]::MaxValue -and $script:StopCodes.ContainsKey([int]$lookup)
    @{
        Code    = $hex
        Name    = $(if ($known) { $script:StopCodes[[int]$lookup] } else { '@stop.unknownName' })
        Meaning = $(if ($known) { '@stop.x{0:X}' -f $lookup } else { '@stop.unknown' })
    }
}

function ConvertTo-StabilityResults {
    param([Parameter(Mandatory)]$Facts)
    $days = [string]$Facts.Days
    $cmd = @{}
    foreach ($k in $script:StabilityCommands.Keys) { $cmd[$k] = $script:StabilityCommands[$k].Replace('DAYS', $days).Replace('FOLDER', $Facts.DumpFolder) }

    if ($Facts.EventsError) {
        New-CheckFailedResult -CheckId 'stability' -Id 'stab-1-error' -PartKey 'stab.part.events' -Message $Facts.EventsError -Command $cmd.BugCheck
    }
    else {
        # 1. blue screens
        $bsods = @($Facts.BugChecks | Sort-Object Time -Descending)
        if ($bsods.Count) {
            $last = Get-StopCodeInfo -Code $bsods[0].Code
            $limits = $script:StabilityLimits
            $recent = $bsods[0].Time -gt $Facts.Now.AddDays(-$limits.BsodRecentDays)
            $critical = $recent -or $bsods.Count -ge $limits.BsodCriticalCount
            New-ScanResult -Id 'stab-1-bsod' -CheckId 'stability' -Severity $(if ($critical) { 'Critical' } else { 'Warning' }) `
                -TextKey $(if ($critical) { 'stabBsod' } else { 'stabBsodOnce' }) -Command $cmd.BugCheck `
                -TextArgs @{
                    count   = $bsods.Count; days = $Facts.Days
                    last    = $bsods[0].Time.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
                    code    = $last.Code; name = $last.Name; meaning = $last.Meaning
                    list    = (@($bsods | Select-Object -First 5 | ForEach-Object { [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:yyyy-MM-dd HH:mm} {1}', $_.Time, (Get-StopCodeInfo -Code $_.Code).Code) }) -join '; ')
                }
        }
        else {
            New-ScanResult -Id 'stab-1-bsod' -CheckId 'stability' -Severity OK -TextKey 'stabBsodNone' -Command $cmd.BugCheck -TextArgs @{ days = $Facts.Days }
        }

        # 2. unexpected shutdowns
        $downs = @($Facts.Shutdowns | Sort-Object Time -Descending)
        if ($downs.Count) {
            $many = $downs.Count -ge $script:StabilityLimits.ShutdownWarningCount
            New-ScanResult -Id 'stab-2-shutdown' -CheckId 'stability' -Severity $(if ($many) { 'Warning' } else { 'Info' }) `
                -TextKey $(if ($many) { 'stabShutdowns' } else { 'stabShutdownsFew' }) -Command $cmd.Shutdown `
                -TextArgs @{
                    count = $downs.Count; days = $Facts.Days; last = $downs[0].Time.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
                    list  = (@($downs | Select-Object -First 5 | ForEach-Object { [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:yyyy-MM-dd HH:mm} (ID {1})', $_.Time, $_.Id) }) -join '; ')
                }
        }
        else {
            New-ScanResult -Id 'stab-2-shutdown' -CheckId 'stability' -Severity OK -TextKey 'stabShutdownsNone' -Command $cmd.Shutdown -TextArgs @{ days = $Facts.Days }
        }
    }

    # 3. minidump files (only counted)
    if ($Facts.DumpsError) {
        New-CheckFailedResult -CheckId 'stability' -Id 'stab-3-error' -PartKey 'stab.part.dumps' -Message $Facts.DumpsError -Command $cmd.Dumps
    }
    elseif ($Facts.DumpCount -eq 0) {
        New-ScanResult -Id 'stab-3-dumps' -CheckId 'stability' -Severity OK -TextKey 'stabDumpsNone' -Command $cmd.Dumps -TextArgs @{ folder = $Facts.DumpFolder }
    }
    else {
        $recent = $Facts.DumpNewest -gt $Facts.Since
        New-ScanResult -Id 'stab-3-dumps' -CheckId 'stability' -Severity $(if ($recent) { 'Warning' } else { 'OK' }) `
            -TextKey $(if ($recent) { 'stabDumps' } else { 'stabDumpsOld' }) -Command $cmd.Dumps `
            -TextArgs @{ count = $Facts.DumpCount; newest = $Facts.DumpNewest.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture); folder = $Facts.DumpFolder; days = $Facts.Days }
    }

    # 4. program crashes (names and counts only)
    $crashCommand = $script:StabilityCommands.Crashes.Replace('CRASHDAYS', [string]$Facts.CrashDays)
    if ($Facts.CrashesError) {
        New-CheckFailedResult -CheckId 'stability' -Id 'stab-4-error' -PartKey 'stab.part.crashes' -Message $Facts.CrashesError -Command $crashCommand
    }
    elseif ($Facts.Crashes) {
        $apps = @($Facts.Crashes.Apps)
        $crashArgs = @{ days = $Facts.CrashDays; total = [int]$Facts.Crashes.Total; list = (@($apps | ForEach-Object { '{0} x{1}' -f $_.Name, $_.Count }) -join ', ') }
        $key = if (-not $apps.Count) { 'stabCrashesNone' } elseif ([int]$apps[0].Count -ge $script:StabilityLimits.CrashWarningCount) { 'stabCrashesMany' } else { 'stabCrashes' }
        New-ScanResult -Id 'stab-4-crashes' -CheckId 'stability' -Severity @{ stabCrashesNone = 'OK'; stabCrashes = 'Info'; stabCrashesMany = 'Warning' }[$key] -TextKey $key -Command $crashCommand -TextArgs $crashArgs
    }
}
