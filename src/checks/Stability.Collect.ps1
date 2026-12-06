<#
    Data collection for the Stability (BSOD) check. Read-only, BACKGROUND worker, built-in only.
    Event log query is limited by time (StartTime) and count (MaxEvents) so it stays fast.
    Minidump files: the 1-3 newest are read for the stop code and the likely driver (Read-KernelMinidump) - only
    driver names and address ranges, never memory contents.
    Read-SystemEvents is shared with the Hardware health check (Hardware.Collect.ps1 is loaded after this file).
#>

# Events from an event log (System by default), or an empty list when there are none: Get-WinEvent reports
# "no events found" as an error - that is the good case. Any other error is thrown to the caller.
function Read-SystemEvents {
    param([Parameter(Mandatory)][hashtable]$Filter, [int]$MaxEvents = 300)
    $query = $Filter.Clone()
    if (-not $query.ContainsKey('LogName')) { $query.LogName = 'System' }
    try { @(Get-WinEvent -FilterHashtable $query -MaxEvents $MaxEvents -ErrorAction Stop) }
    catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { @() }
        else { throw }
    }
}

# Crashed programs from Application Error events: file name and count, most crashes first. Pure.
# Only the first event field (the program's file name) is looked at: other fields hold paths with the user name.
function Select-CrashedApps {
    param([object[]]$Events, [int]$Top = 5)
    $names = @(foreach ($event in @($Events | Where-Object { $_ })) {
            $name = [string]@($event.Properties)[0].Value -replace '^.*[\\/]', ''
            if ($name -match '\.exe$') { $name }
        })
    [pscustomobject]@{
        Total = $names.Count
        Apps  = @($names | Group-Object | Sort-Object Count, Name -Descending | Select-Object -First $Top | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Count = $_.Count } })
    }
}

# Whether Windows writes a memory dump at a blue screen (HKLM\...\CrashControl, readable without Administrator).
#   Enabled   CrashDumpEnabled: 0 off, 1 complete, 2 kernel, 3 small (minidump), 7 automatic; $null = value missing
#   Folder    where minidumps go (MinidumpDir, expanded; default %SystemRoot%\Minidump)
#   FolderExists  Windows creates the folder at the first dump, so "missing" is normal before any blue screen
function Get-CrashDumpConfig {
    param([string]$KeyPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl')
    $key = Get-Item -LiteralPath $KeyPath -ErrorAction Stop
    $enabled = $key.GetValue('CrashDumpEnabled')
    $folder = [string]$key.GetValue('MinidumpDir')      # REG_EXPAND_SZ comes back expanded
    if (-not $folder) { $folder = Join-Path $env:SystemRoot 'Minidump' }
    [pscustomobject]@{
        Enabled      = $(if ($null -ne $enabled) { [int]$enabled } else { $null })
        Folder       = $folder
        FolderExists = [bool](Test-Path -LiteralPath $folder -PathType Container)
    }
}

# ============================================================================
#  Minidumps: the likely driver behind a blue screen (offline, no tools)
# ============================================================================
# A Windows small memory dump (C:\Windows\Minidump\*.dmp, 64-bit) is a kernel "triage" dump:
#   0x0000  DUMP_HEADER64: 'PAGE' 'DU64', BugCheckCode (0x38), BugCheckParameter1..4 (0x40..0x58), DumpType (0xF98) = 4
#   0x2000  TRIAGE_DUMP64: DriverListOffset (+0x30), DriverCount (+0x34), StringPoolOffset (+0x38), StringPoolSize (+0x3C)
#   driver list: DUMP_DRIVER_ENTRY64 = DriverNameOffset (ULONG) + KLDR_DATA_TABLE_ENTRY64 (8-aligned):
#           DllBase at entry +0x38, SizeOfImage at entry +0x48; the size of one entry differs between Windows versions,
#           so it is found by checking that EVERY entry reads as a real kernel module
#   string pool: DUMP_STRING = ULONG length in characters + UTF-16 text
# Only the stop code, its four parameters and the driver NAMES with their address ranges are read - nothing of the
# memory contents. Anything that does not look exactly like this is "not determined", never a guess.
# Debugging Tools (kd.exe !analyze) are NOT run here: the check has 20 s, kd needs minutes and symbols from the internet.

# Which bug check parameter holds the address of the code that failed (Microsoft's bug check reference).
$script:BugCheckAddressParam = @{
    0x0A = 4; 0xD1 = 4; 0xC5 = 4                    # IRQL_NOT_LESS_OR_EQUAL, DRIVER_IRQL_..., DRIVER_CORRUPTED_EXPOOL
    0x50 = 3; 0xD5 = 3; 0xD6 = 3                    # PAGE_FAULT_IN_NONPAGED_AREA, DRIVER_PAGE_FAULT_IN_FREED_SPECIAL_POOL / _BEYOND_END
    0x1E = 2; 0x7E = 2; 0x8E = 2; 0x3B = 2          # exception not handled (address of the exception), SYSTEM_SERVICE_EXCEPTION
    0x116 = 2; 0x117 = 2                            # VIDEO_TDR_FAILURE / _TIMEOUT_DETECTED: pointer into the display driver
}
# Stop codes that name hardware, not a driver: no driver is named for them.
$script:BugCheckHardware = @(0x124, 0x9C, 0x101)       # WHEA_UNCORRECTABLE_ERROR, MACHINE_CHECK_EXCEPTION, CLOCK_WATCHDOG_TIMEOUT

$script:MinidumpMaxBytes = 64MB
$script:KernelAddressStart = [uint64]::Parse('FFFF800000000000', 'HexNumber')     # a hex literal this big would be negative

# A file name a driver can have; anything else from a dump is not used (it ends up in card texts).
function Test-DriverFileName { param([string]$Name) $Name -match '^[A-Za-z0-9_.\-]{1,64}\.(sys|exe|dll)$' }

# Reads one 64-bit kernel minidump from its bytes. Pure. Never throws.
# Out: Ok; Error ('format' | 'broken'); Code; Params (4 x uint64); Modules (Name, Base, Size)
function Read-KernelMinidump {
    param([byte[]]$Bytes)
    $fail = { param($Why) [pscustomobject]@{ Ok = $false; Error = $Why; Code = $null; Params = @(); Modules = @() } }
    try {
        if (-not $Bytes -or $Bytes.Length -lt 0x2040) { return & $fail 'format' }
        if ([Text.Encoding]::ASCII.GetString($Bytes, 0, 8) -ne 'PAGEDU64') { return & $fail 'format' }
        if ([BitConverter]::ToUInt32($Bytes, 0xF98) -ne 4) { return & $fail 'format' }          # 4 = triage (small) dump
        $code = [BitConverter]::ToUInt32($Bytes, 0x38)
        $params = @(0..3 | ForEach-Object { [BitConverter]::ToUInt64($Bytes, 0x40 + 8 * $_) })
        $listOffset = [BitConverter]::ToUInt32($Bytes, 0x2030)
        $count = [BitConverter]::ToUInt32($Bytes, 0x2034)
        $poolOffset = [BitConverter]::ToUInt32($Bytes, 0x2038)
        if ($count -lt 1 -or $count -gt 4096) { return [pscustomobject]@{ Ok = $false; Error = 'broken'; Code = $code; Params = $params; Modules = @() } }

        $readName = {
            param([long]$At)
            if ($At -lt 0 -or $At + 4 -gt $Bytes.Length) { return $null }
            $chars = [BitConverter]::ToUInt32($Bytes, [int]$At)
            if ($chars -lt 5 -or $chars -gt 260 -or $At + 4 + 2 * $chars -gt $Bytes.Length) { return $null }
            $text = [Text.Encoding]::Unicode.GetString($Bytes, [int]($At + 4), [int](2 * $chars))
            $name = ($text -split '\\')[-1]
            if (Test-DriverFileName $name) { $name } else { $null }
        }
        $strides = New-Object System.Collections.Generic.List[int]
        if ($poolOffset -gt $listOffset -and (($poolOffset - $listOffset) % $count) -eq 0) {
            $s = [int](($poolOffset - $listOffset) / $count)
            if ($s -ge 0x88 -and $s -le 0x100) { $strides.Add($s) }
        }
        foreach ($s in 0xA8, 0xA0, 0xB0, 0x98, 0x90) { if (-not $strides.Contains($s)) { $strides.Add($s) } }
        foreach ($base in 0, 0x2000) {
            foreach ($stride in $strides) {
                $first = [long]$base + $listOffset
                if ($first + [long]$stride * $count -gt $Bytes.Length) { continue }
                $modules = New-Object System.Collections.Generic.List[object]
                $ok = $true
                for ($i = 0; $i -lt $count; $i++) {
                    $e = [int]($first + [long]$stride * $i)
                    $dllBase = [BitConverter]::ToUInt64($Bytes, $e + 0x38)
                    $size = [BitConverter]::ToUInt32($Bytes, $e + 0x48)
                    $name = & $readName ([long]$base + [BitConverter]::ToUInt32($Bytes, $e))
                    # a kernel module: kernel address (upper half), page aligned, a sane size, a driver file name
                    if (-not $name -or $dllBase -lt $script:KernelAddressStart -or ($dllBase % 0x1000) -ne 0 -or $size -lt 0x1000 -or $size -gt 0x20000000) { $ok = $false; break }
                    $modules.Add([pscustomobject]@{ Name = $name; Base = $dllBase; Size = [uint64]$size })
                }
                # .ToArray(): @($list) inside a hashtable literal fails in Windows PowerShell 5.1 ("Argument types do not match")
                if ($ok) { return [pscustomobject]@{ Ok = $true; Error = $null; Code = $code; Params = $params; Modules = $modules.ToArray() } }
            }
        }
        [pscustomobject]@{ Ok = $false; Error = 'broken'; Code = $code; Params = $params; Modules = @() }
    }
    catch { & $fail 'broken' }
}

# The likely driver of one read dump. Pure.
# Out: Driver (file name or $null); Reason when $null: 'hardware' (the stop code names hardware), 'code' (the stop
# code does not say which code failed), 'notInModule' (the address is in no loaded driver), or the read error.
function Find-MinidumpCulprit {
    param([Parameter(Mandatory)]$Dump)
    if (-not $Dump.Ok -and -not $Dump.Code) { return [pscustomobject]@{ Driver = $null; Reason = $Dump.Error } }
    $code = [long]$Dump.Code -band 0x0FFFFFFF           # 0x1000007E = 0x7E
    if ($script:BugCheckHardware -contains $code) { return [pscustomobject]@{ Driver = $null; Reason = 'hardware' } }
    if (-not $Dump.Ok) { return [pscustomobject]@{ Driver = $null; Reason = $Dump.Error } }
    if (-not $script:BugCheckAddressParam.ContainsKey([int]$code)) { return [pscustomobject]@{ Driver = $null; Reason = 'code' } }
    $address = [uint64]@($Dump.Params)[$script:BugCheckAddressParam[[int]$code] - 1]
    foreach ($m in @($Dump.Modules)) {
        if ($address -ge $m.Base -and ($address - $m.Base) -lt $m.Size) { return [pscustomobject]@{ Driver = $m.Name; Reason = $null } }
    }
    [pscustomobject]@{ Driver = $null; Reason = 'notInModule' }
}

# The bytes of one dump file, read-only and shared (Windows may still be writing it). Throws on any error.
function Read-MinidumpBytes {
    param([Parameter(Mandatory)][string]$Path)
    $stream = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
    try {
        $bytes = New-Object byte[] ([int]$stream.Length)
        $read = 0
        while ($read -lt $bytes.Length) { $n = $stream.Read($bytes, $read, $bytes.Length - $read); if ($n -le 0) { break }; $read += $n }
        if ($read -lt $bytes.Length) { throw 'The dump file is shorter than its size.' }
        , $bytes
    }
    finally { $stream.Dispose() }
}

# The 1-3 newest minidumps: when, which stop code, which driver. A dump that cannot be read is one entry with its
# reason ('noAccess' without Administrator rights, 'denied' with them, 'format', 'broken', 'tooLarge') - never an error for the scan.
# Out per dump: Time; Code ('0x0000009F' or $null); Driver; Reason
function Get-MinidumpCulprits {
    param([Parameter(Mandatory)][string]$Folder, [int]$Newest = 3)
    $files = @(Get-ChildItem -LiteralPath $Folder -Filter '*.dmp' -File -ErrorAction Stop | Sort-Object LastWriteTime -Descending | Select-Object -First $Newest)
    foreach ($file in $files) {
        $reason = $null; $dump = $null
        try {
            if ($file.Length -gt $script:MinidumpMaxBytes) { $reason = 'tooLarge' }
            else { $dump = Read-KernelMinidump -Bytes (Read-MinidumpBytes -Path $file.FullName) }
        }
        catch {
            $reason = if ($_.Exception.GetBaseException() -isnot [UnauthorizedAccessException]) { 'broken' }
            elseif (([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { 'denied' }          # with the rights there: not for want of them
            else { 'noAccess' }
        }
        $culprit = if ($dump) { Find-MinidumpCulprit -Dump $dump } else { [pscustomobject]@{ Driver = $null; Reason = $reason } }
        [pscustomobject]@{
            Time   = $file.LastWriteTime
            Code   = $(if ($dump -and $null -ne $dump.Code) { '0x{0:X8}' -f [long]$dump.Code } else { $null })
            Driver = $culprit.Driver
            Reason = $culprit.Reason
        }
    }
}

# Stop code and its four parameters from the text of a BugCheck 1001 event - there even without any dump file:
# "0x0000007a (0x0000000000000004, 0xffffffffc000009c, 0x..., 0x...)". Pure. Hex strings, $null when not there.
function ConvertFrom-BugCheckText {
    param([string]$Text)
    $hex = '0x[0-9A-Fa-f]{1,16}'
    if ($Text -match "($hex)\s*\(\s*($hex)\s*,\s*($hex)\s*,\s*($hex)\s*,\s*($hex)\s*\)") {
        return [pscustomobject]@{ Code = $Matches[1]; Params = @($Matches[2], $Matches[3], $Matches[4], $Matches[5]) }
    }
    [pscustomobject]@{ Code = $(if ($Text -match "0x[0-9A-Fa-f]{1,8}\b") { $Matches[0] } else { $null }); Params = @() }
}

# Kernel-Power 41 values 1..4 (BugcheckParameter1..4) as hex strings; empty when the event has none.
function ConvertTo-HexParams {
    param([object[]]$Values)
    @(foreach ($v in @($Values)) {
            try { '0x{0:X}' -f [uint64]$v } catch { try { '0x{0:X}' -f [long]$v } catch { } }
        })
}

function Get-StabilityFacts {
    param([int]$Days = 7, [int]$CrashDays = 7)
    $since = (Get-Date).AddDays(-$Days)
    $facts = [pscustomobject]@{
        Days = $Days; Since = $since; Now = Get-Date
        BugChecks = @(); Shutdowns = @(); EventsError = $null
        CrashDays = $CrashDays; Crashes = $null; CrashesError = $null
        DumpCount = 0; DumpNewest = $null; DumpFolder = (Join-Path $env:SystemRoot 'Minidump'); DumpsError = $null
        DumpRecentCount = $null      # dumps written in the period (for matching each one to its blue screen)
        DumpConfig = $null; DumpConfigError = $null
        DumpCulprits = @(); DumpCulpritsError = $null
        DiskSmart = $null; DiskSmartError = $null
    }
    try { $events = @(Read-SystemEvents -Filter @{ Id = 41, 1001, 6008; StartTime = $since }) }
    catch { $events = @(); $facts.EventsError = $_.Exception.Message }
    $facts.BugChecks = @($events | Where-Object { $_.Id -eq 1001 -and $_.ProviderName -in 'Microsoft-Windows-WER-SystemErrorReporting', 'BugCheck' } | ForEach-Object {
            $text = @($_.Properties | ForEach-Object { [string]$_.Value }) -join ' '
            if (-not $text) { $text = [string]$_.Message }
            $parsed = ConvertFrom-BugCheckText -Text $text
            [pscustomobject]@{ Time = $_.TimeCreated; Code = $parsed.Code; Params = @($parsed.Params) }
        })
    # Kernel-Power 41 keeps the stop code of a blue screen as its first value (0 = no blue screen): only that number.
    $facts.Shutdowns = @($events | Where-Object {
            ($_.Id -eq 41 -and $_.ProviderName -eq 'Microsoft-Windows-Kernel-Power') -or ($_.Id -eq 6008 -and $_.ProviderName -eq 'EventLog')
        } | ForEach-Object {
            $bugcheck = $null; $params = @()
            if ($_.Id -eq 41) {
                try { $bugcheck = [long]@($_.Properties)[0].Value } catch { }
                if ($bugcheck) { $params = @(ConvertTo-HexParams -Values @(@($_.Properties)[1..4] | ForEach-Object { $_.Value })) }
            }
            [pscustomobject]@{ Time = $_.TimeCreated; Id = $_.Id; Bugcheck = $bugcheck; Params = $params }
        })

    # SMART verdict of the disks (Hardware.Collect.ps1), only when there was a blue screen: a disk stop code is weighed
    # against it ("probably the disk"). Never fails the scan.
    $hadBsod = $facts.BugChecks.Count -or @($facts.Shutdowns | Where-Object { $_.Bugcheck }).Count
    if ($hadBsod -and (Get-Command -Name Get-DiskSmartFacts -ErrorAction SilentlyContinue)) {
        try { $facts.DiskSmart = @(Get-DiskSmartFacts) }
        catch { $facts.DiskSmartError = $_.Exception.Message }
    }

    try {
        if (Test-Path -LiteralPath $facts.DumpFolder) {
            $dumps = @(Get-ChildItem -LiteralPath $facts.DumpFolder -Filter '*.dmp' -File -ErrorAction Stop)
            $facts.DumpCount = $dumps.Count
            if ($dumps.Count) { $facts.DumpNewest = ($dumps | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime }
            $facts.DumpRecentCount = @($dumps | Where-Object { $_.LastWriteTime -gt $since }).Count
        }
    }
    catch { $facts.DumpsError = $_.Exception.Message }

    # the likely driver of the newest blue screens: never fails the scan, a dump that cannot be read says why
    if ($facts.DumpCount -and -not $facts.DumpsError) {
        try { $facts.DumpCulprits = @(Get-MinidumpCulprits -Folder $facts.DumpFolder) }
        catch { $facts.DumpCulpritsError = $_.Exception.Message }
    }

    try { $facts.DumpConfig = Get-CrashDumpConfig }
    catch { $facts.DumpConfigError = $_.Exception.Message }

    # Provider 'Application Error' only: 'Windows Error Reporting' 1001 also logs reports that are not crashes
    try { $facts.Crashes = Select-CrashedApps -Events @(Read-SystemEvents -Filter @{ LogName = 'Application'; ProviderName = 'Application Error'; Id = 1000, 1001; StartTime = (Get-Date).AddDays(-$CrashDays) } -MaxEvents 500) }
    catch { $facts.CrashesError = $_.Exception.Message }
    return $facts
}
