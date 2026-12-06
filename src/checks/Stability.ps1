<#
    REAL check: Stability / blue screens. Read-only. Facts: Get-StabilityFacts (Stability.Collect.ps1).
    Period and limits: src\config\thresholds.json "stability" (default 30 days).
      stab-1-bsod       System event 1001 (BugCheck): date + stop code
                        Critical: any in the last 7 days, or 2+ in the period; Warning: 1 older one
                        + the likely driver of the latest one from its minidump (Get-BsodCulprit), explained in plain
                        words (stab.driverKind.*); "could not be determined" with the reason when not - never an error
      stab-2-shutdown   Kernel-Power 41 / EventLog 6008. Windows writes both at the next start for ONE shutdown: events
                        up to stability.shutdownMergeMinutes apart are one shutdown. A shutdown that was a blue screen
                        (41 carries its stop code, or a BugCheck 1001 within stability.bsodMatchMinutes) is not counted again: the
                        blue screen card shows it, this card only mentions it.
                        Warning: 3+ other shutdowns in the period; Info: 1-2 (often a forced power-off by the user)
      stab-3-dumps      C:\Windows\Minidump: count + newest (not opened)  Warning if one is from the period
      stab-4-crashes    Application Error 1000 / 1001, top 5 programs in stability.crashDays (7)
                        Warning: one program crashCount (5) times or more; Info: fewer
      stab-5-dumpconfig CrashControl\CrashDumpEnabled: 0 (dumps off) = Warning, never Critical - the next blue screen
                        would leave nothing to find its cause with; fix "enableCrashDumps" (own button, restart).
                        1 / 2 / 3 / 7 = OK (quiet). Value missing or unknown = Info. The minidump folder is only
                        shown: Windows creates it at the first dump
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
    0x154 = 'UNEXPECTED_STORE_EXCEPTION'; 0x7A = 'KERNEL_DATA_INPAGE_ERROR'; 0x77 = 'KERNEL_STACK_INPAGE_ERROR'
    0x24 = 'NTFS_FILE_SYSTEM'; 0xED = 'UNMOUNTABLE_BOOT_VOLUME'; 0x9C = 'MACHINE_CHECK_EXCEPTION'
}

$script:StabilityCommands = @{
    BugCheck = "Get-WinEvent -FilterHashtable @{ LogName='System'; Id=1001; StartTime=(Get-Date).AddDays(-DAYS) } | Where-Object ProviderName -like '*SystemErrorReporting*' | Select-Object TimeCreated, Message"
    Shutdown = "Get-WinEvent -FilterHashtable @{ LogName='System'; Id=41,6008; StartTime=(Get-Date).AddDays(-DAYS) } | Select-Object TimeCreated, Id, ProviderName"
    Dumps    = "Get-ChildItem 'FOLDER' -Filter *.dmp | Sort-Object LastWriteTime -Descending | Select-Object Name, LastWriteTime, Length"
    DumpConfig = "Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl' | Select-Object CrashDumpEnabled, MinidumpDir, DumpFile"
    Crashes  = "Get-WinEvent -FilterHashtable @{ LogName='Application'; ProviderName='Application Error'; Id=1000,1001; StartTime=(Get-Date).AddDays(-CRASHDAYS) } | Group-Object { `$_.Properties[0].Value } | Sort-Object Count -Descending | Select-Object -First 5 Count, Name"
}

# CrashDumpEnabled -> its name (lang "stab.dumpMode.*").
$script:DumpModeKeys = @{ 0 = '@stab.dumpMode.m0'; 1 = '@stab.dumpMode.m1'; 2 = '@stab.dumpMode.m2'; 3 = '@stab.dumpMode.m3'; 7 = '@stab.dumpMode.m7' }

# From src\config\thresholds.json (section "stability").
$script:StabilityLimits = @{
    PeriodDays           = [int](Get-Threshold 'stability.periodDays')
    BsodRecentDays       = [int](Get-Threshold 'stability.bsodRecentDays')
    BsodCriticalCount    = [int](Get-Threshold 'stability.bsodCriticalCount')
    ShutdownWarningCount = [int](Get-Threshold 'stability.shutdownWarningCount')
    ShutdownMergeMinutes = [double](Get-Threshold 'stability.shutdownMergeMinutes')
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

# Driver file name -> what it is, in plain words (lang "stab.driverKind.<kind>"). First match wins. Pure data.
$script:DriverKinds = @(
    , @('^nvlddmkm\.sys$|^nvkflt\.sys$', 'nvidia')
    , @('^(atikmdag|atikmpag|amdkmdag|amdkmpfd)\.sys$', 'amd')
    , @('^igdkmd(64|n64|nd64)?\.sys$|^igfxn?\.sys$', 'intelGpu')
    , @('^(dxgkrnl|dxgmms[12]|watchdog|win32k|win32kbase|win32kfull|cdd|basicdisplay|basicrender)\.sys$', 'graphics')
    , @('^(ntoskrnl|ntkrnlmp|ntkrnlpa|ntkrpamp)\.exe$|^hal\.dll$', 'kernel')
    , @('^(netwtw\d+|netwbw\d+|netwlv64|rtwlan[ae]?\d*|athw\w*|qcamain\d*|mrvlpcie\w*|bcmwl\d+)\.sys$', 'wifi')
    , @('^(rt640x64|rt68cx21x64|rtux64w10|e1[cdirs]\w*|b57nd60a|ixgbe\w*|netadaptercx|kill\w*)\.sys$', 'ethernet')
    , @('^(tcpip|ndis|netio|afd|http|mrxsmb\d*|rdbss|wfplwfs)\.sys$', 'network')
    , @('^(storport|stornvme|storahci|iastor\w*|nvme\w*|disk|classpnp|ataport|msahci|secnvme)\.sys$', 'storage')
    , @('^(ntfs|refs|fastfat|exfat)\.sys$', 'filesystem')
    , @('^(wdfilter|wdboot|wdnisdrv|mpkslbe\w*)\.sys$', 'defender')
    , @('^(fltmgr|cldflt)\.sys$', 'filter')
    , @('^(usbxhci|ucx01000|usbhub3|usbport|usbhub|usbccgp|usbstor)\.sys$', 'usb')
    , @('^(hdaudbus|hdaudio|rtkvhd64|intcaudiobus|portcls|ks|ksthunk)\.sys$', 'audio')
    , @('^(bthport|bthusb|bthmini|ibtusb)\.sys$', 'bluetooth')
    , @('^(vgk|easyanticheat\w*|bedaisy|faceit\w*|eac\w*)\.sys$', 'anticheat')
)
# Why no driver is named (lang "stab.culpritReason.<reason>"); anything else from the facts counts as 'broken'.
$script:CulpritReasons = @('noDump', 'noMatch', 'noAccess', 'denied', 'format', 'broken', 'tooLarge', 'code', 'notInModule', 'hardware')

function Get-DriverKind {
    param([string]$Name)
    foreach ($pair in $script:DriverKinds) { if ($Name -match $pair[0]) { return $pair[1] } }
    'other'
}

# The likely driver of the LATEST blue screen, from the minidumps the collector read. Pure.
# The dump of that blue screen: written at the same restart (within 15 min of event 1001), else one with the same stop
# code. Out: Driver (or $null); Kind; Reason (stab.culpritReason.<reason>); Same / Total = dumps naming the same driver.
function Get-BsodCulprit {
    param([Parameter(Mandatory)]$Facts, [Parameter(Mandatory)]$Bsod)
    $none = { param($Why) [pscustomobject]@{ Driver = $null; Kind = $null; Reason = $Why; Same = 0; Total = 0 } }
    if ($Facts.PSObject.Properties['DumpCulpritsError'] -and $Facts.DumpCulpritsError) { return & $none 'broken' }
    $dumps = @(if ($Facts.PSObject.Properties['DumpCulprits']) { @($Facts.DumpCulprits | Where-Object { $_ }) })
    if (-not $dumps.Count) { return & $none 'noDump' }
    $code = try { [Convert]::ToInt64(([string]$Bsod.Code).Substring(2), 16) } catch { $null }
    $match = @($dumps | Where-Object { $_.Time -and [math]::Abs(($_.Time - $Bsod.Time).TotalMinutes) -le 15 })[0]
    if (-not $match -and $null -ne $code) {
        $match = @($dumps | Where-Object { $_.Code -and ([Convert]::ToInt64(([string]$_.Code).Substring(2), 16) -band 0xFFFFFFFF) -eq ($code -band 0xFFFFFFFF) })[0]
    }
    if (-not $match) { return & $none 'noMatch' }
    # a name that came from a file is shown on the card: only a plain driver file name is used
    if (-not $match.Driver -or [string]$match.Driver -notmatch '^[A-Za-z0-9_.\-]{1,64}\.(sys|exe|dll)$') {
        return & $none $(if ($script:CulpritReasons -contains [string]$match.Reason) { [string]$match.Reason } else { 'broken' })
    }
    $driver = [string]$match.Driver
    $read = @($dumps | Where-Object { $_.Driver })
    [pscustomobject]@{
        Driver = $driver; Kind = Get-DriverKind -Name $driver; Reason = $null
        Same   = @($read | Where-Object { [string]$_.Driver -eq $driver }).Count; Total = $read.Count
    }
}

# ---------- without a dump: what the event log and SMART still say ----------
# Event 1001 (and Kernel-Power 41) keep the stop code and its 4 parameters even when there is no dump file. Without
# the dump no driver can be NAMED - only the kind of cause, from the stop code (Microsoft's bug check reference).
$script:StopCodeFamilies = [ordered]@{
    hardware = @(0x124, 0x9C, 0x101, 0x80, 0x12B)                       # WHEA, machine check, clock watchdog, NMI, faulty page
    storage  = @(0x7A, 0x77, 0xF4, 0x7B, 0x24, 0x23, 0xED, 0x154)       # in-page errors, boot device / volume, NTFS / FAT, store
    memory   = @(0x1A, 0x19, 0x4E)                                      # MEMORY_MANAGEMENT, BAD_POOL_HEADER, PFN_LIST_CORRUPT
    driver   = @(0xD1, 0x0A, 0x50, 0x7E, 0x8E, 0x1E, 0x3B, 0x9F, 0xC2, 0xC4, 0xC5, 0xD5, 0xD6, 0x116, 0x117, 0x119, 0x133, 0xCE, 0xEA, 0x10D, 0xFC)
}
# 0x7A (parameter 2) / 0x77 (parameter 1): the status of the disk read that failed - these say "the disk" directly.
$script:DiskStatusCodes = @('C000009C', 'C000009D', 'C000016A', 'C0000185', 'C000000E', 'C0000483')   # data error, not connected, disk failed, I/O error, no device, hardware error
$script:DiskStatusParam = @{ 0x7A = 1; 0x77 = 0 }

function ConvertFrom-HexValue {
    param([string]$Text)
    if ($Text -match '^0x([0-9A-Fa-f]{1,16})$') { [uint64]::Parse($Matches[1], 'HexNumber') } else { $null }
}

# 'hardware' / 'storage' / 'memory' / 'driver', or $null when the stop code says nothing about the kind of cause. Pure.
function Get-StopCodeFamily {
    param([string]$Code)
    $value = ConvertFrom-HexValue $Code
    if ($null -eq $value) { return $null }
    $lookup = [long]($value -band 0x0FFFFFFF)            # 0x1000007E = 0x7E
    foreach ($family in $script:StopCodeFamilies.Keys) { if ($script:StopCodeFamilies[$family] -contains $lookup) { return $family } }
    $null
}

# Does the stop code's own parameter say the disk could not be read (0x7A / 0x77 with a disk error status)? Pure.
function Test-DiskStatusInParams {
    param([string]$Code, [string[]]$Params)
    $value = ConvertFrom-HexValue $Code
    if ($null -eq $value) { return $false }
    $lookup = [int]($value -band 0x0FFFFFFF)
    if (-not $script:DiskStatusParam.ContainsKey($lookup)) { return $false }
    $param = ConvertFrom-HexValue (@($Params)[$script:DiskStatusParam[$lookup]])
    if ($null -eq $param) { return $false }
    # the low 32 bits (an NTSTATUS); [uint32]::MaxValue - the literal 0xFFFFFFFF would be -1 in PowerShell
    $script:DiskStatusCodes -contains ('{0:X8}' -f ($param -band [uint64][uint32]::MaxValue))
}

# The disks' SMART verdict from the collector: 'bad' (a disk reports a problem or uncorrected errors), 'good' (all
# healthy), 'unknown' (not read, not readable, or no answer). Pure.
function Get-SmartVerdict {
    param([Parameter(Mandatory)]$Facts)
    if (-not $Facts.PSObject.Properties['DiskSmart'] -or $null -eq $Facts.DiskSmart) { return 'unknown' }
    # a USB stick / external disk is never the system disk a blue screen is about
    $disks = @($Facts.DiskSmart | Where-Object { $_ -and -not ($_.PSObject.Properties['External'] -and $_.External -eq $true) })
    if (-not $disks.Count) { return 'unknown' }
    $bad = @($disks | Where-Object { [string]$_.Health -in 'Warning', 'Unhealthy' -or [long]$_.ReadErrors -gt 0 -or [long]$_.WriteErrors -gt 0 })
    if ($bad.Count) { return 'bad' }
    if (@($disks | Where-Object { [string]$_.Health -eq 'Healthy' }).Count -eq $disks.Count) { return 'good' }
    'unknown'
}

# What the event log (+ SMART for a disk stop code) says about the cause of one blue screen, without a dump. Pure.
# Kind: hardware / disk (SMART bad, or the disk error in the stop code) / storage (a disk stop code, the disk looks
# fine or unknown) / memory / driver / unknown. Smart: the SMART verdict (only weighed for disk stop codes).
function Get-BsodClassification {
    param([Parameter(Mandatory)]$Facts, [Parameter(Mandatory)]$Bsod)
    $family = Get-StopCodeFamily -Code ([string]$Bsod.Code)
    $params = @(if ($Bsod.PSObject.Properties['Params']) { $Bsod.Params })
    $smart = Get-SmartVerdict -Facts $Facts
    $diskStatus = $family -eq 'storage' -and (Test-DiskStatusInParams -Code ([string]$Bsod.Code) -Params $params)
    $kind = if (-not $family) { 'unknown' }
    elseif ($family -eq 'storage') { if ($smart -eq 'bad' -or $diskStatus) { 'disk' } else { 'storage' } }
    else { $family }
    [pscustomobject]@{ Kind = $kind; Smart = $smart; DiskStatus = [bool]$diskStatus }
}

# How to get the driver's NAME next time: Administrator rights (a dump is there but unreadable) or turning dumps on.
function Get-BsodDumpHint {
    param([Parameter(Mandatory)]$Facts, [Parameter(Mandatory)]$Culprit)
    if ($Culprit.Reason -eq 'noAccess') { return 'admin' }
    $config = if ($Facts.PSObject.Properties['DumpConfig']) { $Facts.DumpConfig } else { $null }
    if ($config -and $null -ne $config.Enabled -and [int]$config.Enabled -eq 0) { return 'dumpsOff' }
    if ($Culprit.Reason -in 'noDump', 'noMatch', 'broken', 'format', 'tooLarge') { return 'noDump' }
    $null
}

# Card arguments for the likely driver: culprit (a sentence for details), culpritShort (for the summary line).
# No driver: the reason, then - clearly marked as less accurate - what the stop code / SMART say, and how to get the name.
function Get-BsodCulpritArgs {
    param([Parameter(Mandatory)]$Culprit, $Classification, [string]$Hint)
    if ($Culprit.Driver) {
        $repeat = if ($Culprit.Total -gt 1) { " + ' ' + (Get-Text -Key 'stab.culprit.repeat' -Arguments @{{ same = {0}; total = {1} }})" -f [int]$Culprit.Same, [int]$Culprit.Total } else { '' }
        return @{
            culprit      = [scriptblock]::Create("(Get-Text -Key 'stab.culprit.found' -Arguments @{ driver = '$($Culprit.Driver)'; kind = '@stab.driverKind.$($Culprit.Kind)' })$repeat")
            culpritShort = [scriptblock]::Create("Get-Text -Key 'stab.culprit.short' -Arguments @{ driver = '$($Culprit.Driver)' }")
            driver       = [string]$Culprit.Driver
        }
    }
    # every name below comes from a fixed list, never from the facts: safe inside the script block
    $reason = if ($script:CulpritReasons -contains [string]$Culprit.Reason) { [string]$Culprit.Reason } else { 'broken' }
    $kind = if ($Classification -and [string]$Classification.Kind -in 'hardware', 'disk', 'storage', 'memory', 'driver') { [string]$Classification.Kind } else { 'unknown' }
    if ($reason -eq 'hardware') { $kind = 'hardware' }      # the dump itself said "hardware": nothing less accurate to add
    $smart = if ($Classification -and [string]$Classification.Smart -in 'bad', 'good') { [string]$Classification.Smart } else { 'unknown' }
    $parts = @("(Get-Text -Key 'stab.culprit.none' -Arguments @{ reason = '@stab.culpritReason.$reason' })")
    if ($reason -ne 'hardware') {
        if ($kind -eq 'unknown') { $parts += "(Get-Text -Key 'stab.estimate.unknown')" }
        else {
            $parts += "(Get-Text -Key 'stab.estimate.line' -Arguments @{ kind = '@stab.estimate.kind.$kind' })"
            if ($kind -in 'disk', 'storage') {
                $diskWhy = if ($Classification.DiskStatus) { 'status' } else { $smart }
                $parts += "(Get-Text -Key 'stab.estimate.smart.$diskWhy')"
            }
        }
    }
    if ($Hint -in 'admin', 'dumpsOff', 'noDump') { $parts += "(Get-Text -Key 'stab.estimate.hint.$Hint')" }
    @{
        culprit      = [scriptblock]::Create(($parts -join " + ' ' + "))
        culpritShort = $(if ($kind -eq 'unknown') { '@stab.culprit.noneShort' } else { "@stab.estimate.short.$kind" })
        driver       = ''
        cause        = $kind          # what the card says without a dump (for tests and the summary)
    }
}

# The blue screens: every BugCheck 1001, plus a Kernel-Power 41 with a stop code that has no 1001 at the same start
# (when Windows wrote no dump, often no 1001 either). Code and parameters as hex strings. Pure.
function Get-BsodEvents {
    param([Parameter(Mandatory)]$Facts)
    $events = @(foreach ($b in @($Facts.BugChecks | Where-Object { $_ })) {
            [pscustomobject]@{ Time = $b.Time; Code = $b.Code; Params = @(if ($b.PSObject.Properties['Params']) { $b.Params }); Source = '1001' }
        })
    # the 1001 of the same blue screen: the nearest one within the window that no other 41 has taken yet (one to one:
    # two blue screens of a restart loop, minutes apart, stay two)
    $taken = @{}
    foreach ($s in @($Facts.Shutdowns | Where-Object { $_ -and [int]$_.Id -eq 41 -and $_.PSObject.Properties['Bugcheck'] -and $_.Bugcheck } | Sort-Object Time)) {
        $same = @(@(for ($i = 0; $i -lt $events.Count; $i++) {
                $gap = [math]::Abs(($events[$i].Time - $s.Time).TotalMinutes)
                if ($events[$i].Source -eq '1001' -and -not $taken.ContainsKey($i) -and $gap -le $script:ShutdownBsodMatchMinutes) { [pscustomobject]@{ Index = $i; Gap = $gap } }
            }) | Sort-Object Gap)
        if ($same.Count) { $taken[$same[0].Index] = $true; continue }
        $events += [pscustomobject]@{
            Time = $s.Time; Code = ('0x{0:X8}' -f [long]$s.Bugcheck)
            Params = @(if ($s.PSObject.Properties['Params']) { $s.Params }); Source = '41'
        }
    }
    $events
}

# A shutdown next to a blue screen (BugCheck 1001 written at the same start, after the dump was saved) is that blue
# screen. thresholds.json "stability.bsodMatchMinutes": on a slow hard disk the 1001 comes many minutes after the 41.
$script:ShutdownBsodMatchMinutes = [double](Get-Threshold 'stability.bsodMatchMinutes')

# Kernel-Power 41 and EventLog 6008 close in time = ONE unexpected shutdown. Pure.
# Out: one entry per shutdown: Time (earliest), Ids ("41 + 6008"), Bugcheck (stop code if 41 had one), Bsod.
function Group-ShutdownEvents {
    param([object[]]$Events, [double]$MergeMinutes = 2, [object[]]$BugChecks = @(), [double]$BsodMinutes = $script:ShutdownBsodMatchMinutes)
    $groups = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($e in @($Events | Where-Object { $_ } | Sort-Object Time)) {
        if ($current -and [math]::Abs(($e.Time - $current.Last).TotalMinutes) -le $MergeMinutes) {
            $current.Last = $e.Time; $current.Events.Add($e)
            continue
        }
        $current = [pscustomobject]@{ Time = $e.Time; Last = $e.Time; Events = (New-Object System.Collections.Generic.List[object]) }
        $current.Events.Add($e)
        $groups.Add($current)
    }
    # each blue screen (1001) marks only the shutdown nearest to it: a real power-off minutes later stays a shutdown
    $marked = @{}
    foreach ($b in @($BugChecks | Where-Object { $_ })) {
        $nearest = @(@(for ($i = 0; $i -lt $groups.Count; $i++) {
                $gap = [math]::Abs(($b.Time - $groups[$i].Time).TotalMinutes)
                if ($gap -le $BsodMinutes) { [pscustomobject]@{ Index = $i; Gap = $gap } }
            }) | Sort-Object Gap)
        if ($nearest.Count) { $marked[$nearest[0].Index] = $true }
    }
    for ($i = 0; $i -lt $groups.Count; $i++) {
        $g = $groups[$i]
        $code = @($g.Events | Where-Object { $_.PSObject.Properties['Bugcheck'] -and $_.Bugcheck } | ForEach-Object { [long]$_.Bugcheck })[0]
        $near = $marked.ContainsKey($i)
        [pscustomobject]@{
            Time     = $g.Time
            Ids      = (@($g.Events | ForEach-Object { [int]$_.Id } | Sort-Object -Unique) -join ' + ')
            Bugcheck = $code
            Bsod     = [bool]($code -or $near)
        }
    }
}

# Evidence for "one fault, one penalty" (src\engine\Related.ps1). Pure.
# Each blue screen: time + stop code + family. A storage stop code names the disk only when the PC has exactly ONE disk.
function Get-BsodEvidence {
    param([Parameter(Mandatory)]$Facts, [object[]]$Bsods)
    $smart = @(if ($Facts.PSObject.Properties['DiskSmart']) { @($Facts.DiskSmart | Where-Object { $_ }) })
    $onlyDisk = if ($smart.Count -eq 1 -and [string]$smart[0].Target -match '^disk (\d+)$') { $Matches[1] } else { $null }
    @($Bsods | ForEach-Object {
            $family = Get-StopCodeFamily -Code ([string]$_.Code)
            [pscustomobject]@{ Type = 'crash'; Time = $_.Time; Code = [string]$_.Code; Family = $family; Disk = $(if ($family -eq 'storage') { $onlyDisk } else { $null }) }
        })
}

# Each minidump written in the period, with its stop code. When not every one of them was read (only the newest few
# are), the card gets an item without a key: it is then never counted as "the same crash".
function Get-DumpEvidence {
    param([Parameter(Mandatory)]$Facts)
    $read = @(if ($Facts.PSObject.Properties['DumpCulprits']) { @($Facts.DumpCulprits | Where-Object { $_ -and $_.Time -is [datetime] -and $_.Time -gt $Facts.Since }) })
    $items = @($read | ForEach-Object { if ($_.Code) { [pscustomobject]@{ Type = 'dump'; Time = $_.Time; Code = [string]$_.Code } } else { [pscustomobject]@{ Type = 'self' } } })
    $inPeriod = if ($Facts.PSObject.Properties['DumpRecentCount'] -and $null -ne $Facts.DumpRecentCount) { [int]$Facts.DumpRecentCount } else { $null }
    if ($null -eq $inPeriod -or $read.Count -lt $inPeriod -or -not $read.Count) { $items += [pscustomobject]@{ Type = 'self' } }
    $items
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
        $bsods = @(Get-BsodEvents -Facts $Facts | Sort-Object Time -Descending)
        if ($bsods.Count) {
            $last = Get-StopCodeInfo -Code $bsods[0].Code
            $limits = $script:StabilityLimits
            $recent = $bsods[0].Time -gt $Facts.Now.AddDays(-$limits.BsodRecentDays)
            $critical = $recent -or $bsods.Count -ge $limits.BsodCriticalCount
            # the likely driver from the minidumps; whatever goes wrong there, the card keeps its stop code
            $culprit = try { Get-BsodCulprit -Facts $Facts -Bsod $bsods[0] } catch { [pscustomobject]@{ Driver = $null; Kind = $null; Reason = 'broken'; Same = 0; Total = 0 } }
            $bsodArgs = @{
                count   = $bsods.Count; days = $Facts.Days
                last    = $bsods[0].Time.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
                code    = $last.Code; name = $last.Name; meaning = $last.Meaning
                list    = (@($bsods | Select-Object -First 5 | ForEach-Object { [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:yyyy-MM-dd HH:mm} {1}', $_.Time, (Get-StopCodeInfo -Code $_.Code).Code) }) -join '; ')
            }
            # no driver from a dump: the event log and SMART still give the kind of cause (marked as less accurate)
            $classification = $null; $hint = $null
            if (-not $culprit.Driver) {
                try { $classification = Get-BsodClassification -Facts $Facts -Bsod $bsods[0]; $hint = Get-BsodDumpHint -Facts $Facts -Culprit $culprit } catch { }
            }
            $culpritArgs = Get-BsodCulpritArgs -Culprit $culprit -Classification $classification -Hint $hint
            foreach ($k in $culpritArgs.Keys) { $bsodArgs[$k] = $culpritArgs[$k] }
            New-ScanResult -Id 'stab-1-bsod' -CheckId 'stability' -Severity $(if ($critical) { 'Critical' } else { 'Warning' }) `
                -TextKey $(if ($critical) { 'stabBsod' } else { 'stabBsodOnce' }) -Command $cmd.BugCheck -TextArgs $bsodArgs `
                -Evidence (Get-BsodEvidence -Facts $Facts -Bsods $bsods)
        }
        else {
            New-ScanResult -Id 'stab-1-bsod' -CheckId 'stability' -Severity OK -TextKey 'stabBsodNone' -Command $cmd.BugCheck -TextArgs @{ days = $Facts.Days }
        }

        # 2. unexpected shutdowns: 41 + 6008 of one shutdown counted once; blue screens are on their own card
        $shutdowns = @(Group-ShutdownEvents -Events $Facts.Shutdowns -MergeMinutes $script:StabilityLimits.ShutdownMergeMinutes -BugChecks $Facts.BugChecks)
        $downs = @($shutdowns | Where-Object { -not $_.Bsod } | Sort-Object Time -Descending)
        $crashes = @($shutdowns | Where-Object { $_.Bsod }).Count
        $bsodNote = if ($crashes) { [scriptblock]::Create("' ' + (Get-Text -Key 'stab.shutdownBsodNote' -Arguments @{ count = $crashes })") } else { '' }
        if ($downs.Count) {
            $many = $downs.Count -ge $script:StabilityLimits.ShutdownWarningCount
            New-ScanResult -Id 'stab-2-shutdown' -CheckId 'stability' -Severity $(if ($many) { 'Warning' } else { 'Info' }) `
                -TextKey $(if ($many) { 'stabShutdowns' } else { 'stabShutdownsFew' }) -Command $cmd.Shutdown `
                -TextArgs @{
                    count = $downs.Count; days = $Facts.Days; last = $downs[0].Time.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
                    list  = (@($downs | Select-Object -First 5 | ForEach-Object { [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:yyyy-MM-dd HH:mm} ({1})', $_.Time, $_.Ids) }) -join '; ')
                    bsodNote = $bsodNote
                }
        }
        elseif ($crashes) {
            New-ScanResult -Id 'stab-2-shutdown' -CheckId 'stability' -Severity OK -TextKey 'stabShutdownsBsodOnly' -Command $cmd.Shutdown `
                -TextArgs @{ days = $Facts.Days; bsodNote = $bsodNote }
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
            -TextKey $(if ($recent) { 'stabDumps' } else { 'stabDumpsOld' }) -Command $cmd.Dumps -Evidence (Get-DumpEvidence -Facts $Facts) `
            -TextArgs @{ count = $Facts.DumpCount; newest = $Facts.DumpNewest.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture); folder = $Facts.DumpFolder; days = $Facts.Days }
    }

    # 5. is a memory dump written at a blue screen at all?
    if ($Facts.PSObject.Properties['DumpConfigError'] -and $Facts.DumpConfigError) {
        New-CheckFailedResult -CheckId 'stability' -Id 'stab-5-error' -PartKey 'stab.part.dumpConfig' -Message $Facts.DumpConfigError -Command $cmd.DumpConfig
    }
    elseif ($Facts.PSObject.Properties['DumpConfig'] -and $Facts.DumpConfig) {
        $config = $Facts.DumpConfig
        $dumpArgs = @{
            mode   = $(if ($null -ne $config.Enabled -and $script:DumpModeKeys.ContainsKey([int]$config.Enabled)) { $script:DumpModeKeys[[int]$config.Enabled] } else { '@stab.dumpMode.unknown' })
            value  = $(if ($null -ne $config.Enabled) { [string]$config.Enabled } else { '-' })
            folder = [string]$config.Folder
            exists = $(if ($config.FolderExists) { '@stab.dumpFolder.yes' } else { '@stab.dumpFolder.no' })
        }
        $key, $severity = if ($config.Enabled -eq 0) { 'stabDumpsOff', 'Warning' }
        elseif ($config.Enabled -in 1, 2, 3, 7) { 'stabDumpsOn', 'OK' }
        else { 'stabDumpsUnknown', 'Info' }
        New-ScanResult -Id 'stab-5-dumpconfig' -CheckId 'stability' -Severity $severity -TextKey $key -Command $cmd.DumpConfig -TextArgs $dumpArgs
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
