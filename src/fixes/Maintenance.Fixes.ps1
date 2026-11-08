<#
    ALLOWLIST - long maintenance fixes. Texts: src\lang\*.json under fixes.<Id>.
      repairSystem    DISM /RestoreHealth, then sfc /scannow (only if DISM succeeded). 20-45 min.
      freeDiskSpace   the user ticks what to clean: temp files, Recycle Bin, Delivery Optimization files,
                      component store cleanup (DISM /StartComponentCleanup - never /ResetBase).
                      Personal folders (Downloads, Documents, Desktop, ...) are never touched.

    The decision functions below (pre-checks, SFC result, summaries) only work on values they are
    given, so tests\Maintenance.Tests.ps1 can feed them fake data.
#>

# ============================================================================
#  Decisions (pure)
# ============================================================================
# Missing conditions for the system file repair, as text keys (empty = can start).
function Get-RepairPrecheckProblems {
    param([bool]$IsAdmin, [bool]$InternetOk, [double]$FreeGB, [double]$MinFreeGB = 10)
    $problems = @()
    if (-not $IsAdmin) { $problems += 'fix.precheck.admin' }
    if (-not $InternetOk) { $problems += 'fix.precheck.internet' }
    if ($FreeGB -lt $MinFreeGB) { $problems += 'fix.precheck.space' }
    return $problems
}

# What SFC found: clean / repaired / partial / failed / unknown.
# 1. its "[SR]" lines in CBS.log - always English, so this works on every Windows language
# 2. else its own message, when Windows is in English
function Get-SfcOutcome {
    param([string]$Output, [string[]]$CbsLines = @())
    $sr = @($CbsLines | Where-Object { $_ -match '\[SR\]' })
    if ($sr.Count) {
        if ($sr -match 'Cannot repair member file|Could not reproject corrupted file|could not be repaired') { return 'partial' }
        if ($sr -match 'Repairing corrupted file|Repaired file|Repairing [1-9]\d* components') { return 'repaired' }
        if ($sr -match 'Verify complete|Repair complete') { return 'clean' }
    }
    $text = ($Output -replace '\s+', ' ')
    if ($text -match 'did not find any integrity violations') { return 'clean' }
    if ($text -match 'found corrupt files and successfully repaired them') { return 'repaired' }
    if ($text -match 'found corrupt files but was unable to fix some of them') { return 'partial' }
    if ($text -match 'could not perform the requested operation|system repair pending|must be an administrator') { return 'failed' }
    return 'unknown'
}

# DISM: the repair files could not be found (source missing / not reachable / wrong version).
$script:DismSourceMissingCodes = @('0x800F081F', '0x800F0906', '0x800F0907', '0x800F0915')

# Exit code as Windows writes it in error messages (0x800F081F).
function Format-ExitCode {
    param($Code)
    if ($null -eq $Code) { return '?' }
    return '0x{0:X8}' -f [int]$Code
}

# Plain-language result of "Repair Windows system files" for the dialog and the log.
function Get-RepairSummary {
    param([Parameter(Mandatory)]$Run, [object[]]$Results)
    $steps = @($Run.Steps)
    $dism = $steps | Select-Object -First 1
    $sfc = $steps | Select-Object -Skip 1 -First 1
    $store = @($Results | Where-Object { $_.CheckId -eq 'integrity' })[0]
    $arguments = @{ store = $(if ($store) { Get-ResultText -Result $store -Field 'title' } else { '@disk.unknown' }) }
    if (-not $dism -or $dism.Error -or $dism.TimedOut -or $dism.ExitCode -ne 0) {
        $arguments.code = $(if ($dism -and $dism.TimedOut) { '@fix.timeout' } elseif ($dism -and $dism.Error) { $dism.Error } else { Format-ExitCode $dism.ExitCode })
        # "repair files not found" (Windows Update has no copy, e.g. preview builds): only an install image helps
        $advice = if ($arguments.code -in $script:DismSourceMissingCodes) { 'fixes.repairSystem.result.dismSourceAdvice' } else { 'fixes.repairSystem.result.dismAdvice' }
        return @{ Key = 'fixes.repairSystem.result.dismFailed'; Arguments = $arguments; Notes = @($advice); Log = "dism failed ($($arguments.code)); sfc not run" }
    }
    $outcome = if ($sfc -and -not $sfc.Skipped -and -not $sfc.Error -and -not $sfc.TimedOut) { Get-SfcOutcome -Output $sfc.Output -CbsLines @($sfc.CbsLines) } else { 'failed' }
    $notes = @()
    if ($outcome -eq 'partial') { $notes += 'fixes.repairSystem.result.partialAdvice' }
    $notes += 'fixes.repairSystem.result.restart'
    return @{ Key = "fixes.repairSystem.result.$outcome"; Arguments = $arguments; Notes = $notes; Log = "dism ok; sfc: $outcome" }
}

# "850 MB", "1.2 GB"; $null = only known after cleaning.
function Format-CleanupSize {
    param($Bytes)
    if ($null -eq $Bytes) { return Get-Text -Key 'fixes.freeDiskSpace.sizeUnknown' }
    $mb = [double]$Bytes / 1MB
    if ($mb -lt 1024) { return Get-Text -Key 'fixes.freeDiskSpace.sizeMB' -Arguments @{ mb = [double][math]::Round($mb) } }
    return Get-Text -Key 'fixes.freeDiskSpace.sizeGB' -Arguments @{ gb = [double][math]::Round($mb / 1024, 1) }
}

# Ticked by default: items that free something. Never ticked by default: the Recycle Bin (the user's own
# deleted files - emptying cannot be undone) and the component store cleanup (5-15 minutes, size unknown).
function Get-CleanupItemDefault {
    param([string]$Item, $Bytes)
    if ($Item -in 'wuCleanup', 'recycle') { return $false }
    return ($null -ne $Bytes -and [double]$Bytes -gt 0)
}

function Get-CleanupSummary {
    param([Parameter(Mandatory)]$Run)
    $freed = if ($null -ne $Run.FreeBefore -and $null -ne $Run.FreeAfter) { [math]::Max([double]0, [double]$Run.FreeAfter - [double]$Run.FreeBefore) } else { $null }
    $failedItems = @($Run.Steps | Where-Object { $_.Error -or $_.TimedOut -or ($null -ne $_.ExitCode -and $_.ExitCode -ne 0) } | ForEach-Object { $_.Item })
    $arguments = @{
        freed = $(if ($null -ne $freed) { [double][math]::Round($freed / 1GB, 2) } else { '?' })
        free  = $(if ($null -ne $Run.FreeAfter) { [double][math]::Round([double]$Run.FreeAfter / 1GB, 1) } else { '?' })
        items = (@($failedItems | ForEach-Object { Get-Text -Key "fixes.freeDiskSpace.name.$_" }) -join ', ')
    }
    $notes = if ($failedItems.Count) { @('fixes.freeDiskSpace.result.someFailed') } else { @() }
    return @{ Key = 'fixes.freeDiskSpace.result.done'; Arguments = $arguments; Notes = $notes
        Log = ('freed {0} GB, now {1} GB free{2}' -f $(if ($null -ne $freed) { [math]::Round($freed / 1GB, 2).ToString([Globalization.CultureInfo]::InvariantCulture) } else { '?' }),
            $(if ($null -ne $Run.FreeAfter) { [math]::Round([double]$Run.FreeAfter / 1GB, 1).ToString([Globalization.CultureInfo]::InvariantCulture) } else { '?' }),
            $(if ($failedItems.Count) { '; not done: ' + ($failedItems -join ', ') } else { '' })) }
}

# Disk cleanup frees space on the system drive only: offered on that drive's card.
function Test-IsSystemDriveResult {
    param([Parameter(Mandatory)]$Result)
    return ([string]$Result.TextArgs.drive) -eq $env:SystemDrive
}

# ============================================================================
#  Quick facts for the pre-check (UI thread, at most ~2 s)
# ============================================================================
function Test-InternetQuick {
    foreach ($target in '1.1.1.1', '8.8.8.8') {
        try { if ((New-Object Net.NetworkInformation.Ping).Send($target, 1000).Status -eq 'Success') { return $true } } catch { }
    }
    return $false
}

function Get-SystemDriveFreeGB {
    try { return (New-Object IO.DriveInfo $env:SystemDrive).AvailableFreeSpace / 1GB } catch { return 0 }
}

# ============================================================================
#  The fixes
# ============================================================================
# DISM repairs the component store from Windows Update; SFC then repairs system files from that store,
# so SFC only makes sense after a successful DISM. Re-check: component store state.
# Own time budget per step (DISM 3 h, SFC 2 h): a slow DISM must not leave SFC only the rest.
New-FixDefinition -Id 'repairSystem' -CheckId 'integrity' -Risk medium -NeedsAdmin -NeedsReboot `
    -ExpectedMs 1800000 -TimeoutMs 18000000 -NoteKey 'fixes.repairSystem.note' `
    -Steps @(
        @{ File = 'dism.exe'; Args = @('/Online', '/Cleanup-Image', '/RestoreHealth'); Progress = $true; TimeoutMs = 10800000 }
        @{ File = 'sfc.exe'; Args = @('/scannow'); Progress = $true; Encoding = 'Unicode'; RequiresPrevious = $true; TimeoutMs = 7200000; ReadCbs = $true }
    ) `
    -OfferedFor @('sysRepairable', 'sysBroken') `
    -PreCheck {
        Get-RepairPrecheckProblems -IsAdmin (Test-IsAdmin) -InternetOk (Test-InternetQuick) `
            -FreeGB (Get-SystemDriveFreeGB) -MinFreeGB (Get-Threshold 'repair.minFreeGB')
    } `
    -Summarize { param($Context, $Results) Get-RepairSummary -Run $Context.Run -Results $Results }

New-FixDefinition -Id 'freeDiskSpace' -CheckId 'disk' -Risk low -NeedsAdmin `
    -ExpectedMs 60000 -TimeoutMs 9000000 -NoteKey 'fixes.freeDiskSpace.note' `
    -Items @('temp', 'recycle', 'deliveryOpt', 'wuCleanup') -MeasureCommand 'Measure-CleanupItems' `
    -Steps @(
        @{ Item = 'temp'; Action = 'Clear-TempFolders' }
        @{ Item = 'recycle'; Action = 'Clear-UserRecycleBin' }
        @{ Item = 'deliveryOpt'; Cmdlet = 'Delete-DeliveryOptimizationCache'; Parameters = @{ Force = $true } }
        @{ Item = 'wuCleanup'; File = 'dism.exe'; Args = @('/Online', '/Cleanup-Image', '/StartComponentCleanup'); Progress = $true; TimeoutMs = 7200000 }
    ) `
    -OfferedFor @('diskSpaceWarning', 'diskSpaceCritical') -OfferedWhen { param($Result) Test-IsSystemDriveResult -Result $Result } `
    -Summarize { param($Context, $Results) Get-CleanupSummary -Run $Context.Run }

# ============================================================================
#  Windows Update download cache (needs your decision - never in "Fix all safe issues")
# ============================================================================
# Offered only when the cache measured by the last disk check is larger than updates.downloadCacheOfferGB.
function Test-WuCacheWorthCleaning {
    param($Bytes = $(if ($script:CheckFacts -and $script:CheckFacts['disk']) { $script:CheckFacts['disk'].WuCacheBytes }), [double]$MinGB = (Get-Threshold 'updates.downloadCacheOfferGB'))
    return ($null -ne $Bytes -and [double]$Bytes -gt $MinGB * 1GB)
}

# Missing conditions as text keys: a restart Windows is waiting for, or updates being installed right now.
function Get-WuCachePrecheckProblems {
    param([bool]$RebootPending, [bool]$InstallRunning)
    $problems = @()
    if ($RebootPending) { $problems += 'fixes.cleanWuCache.precheck.reboot' }
    if ($InstallRunning) { $problems += 'fixes.cleanWuCache.precheck.installing' }
    return $problems
}

function Test-RebootPending {
    (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or
    (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
}

# TiWorker / TrustedInstaller = Windows Modules Installer is installing or removing updates now.
function Test-UpdateInstallRunning {
    return [bool](@(Get-Process -Name 'TiWorker', 'TrustedInstaller' -ErrorAction SilentlyContinue).Count)
}

# Freed space and whether both services are running again.
function Get-WuCacheSummary {
    param([Parameter(Mandatory)]$Run)
    $freed = if ($null -ne $Run.FreeBefore -and $null -ne $Run.FreeAfter) { [math]::Max([double]0, [double]$Run.FreeAfter - [double]$Run.FreeBefore) } else { $null }
    $startSteps = @($Run.Steps | Where-Object { $_.Command -eq 'Start-Service' })
    $servicesBack = $startSteps.Count -eq 2 -and -not @($startSteps | Where-Object { $_.Error -or $_.TimedOut -or $_.ExitCode -ne 0 }).Count
    $freedGB = if ($null -ne $freed) { [math]::Round($freed / 1GB, 2) } else { $null }
    @{
        Key       = 'fixes.cleanWuCache.result.done'
        Arguments = @{ freed = $(if ($null -ne $freedGB) { [double]$freedGB } else { '?' }); free = $(if ($null -ne $Run.FreeAfter) { [double][math]::Round([double]$Run.FreeAfter / 1GB, 1) } else { '?' }) }
        Notes     = $(if ($servicesBack) { @('fixes.cleanWuCache.result.servicesOk') } else { @('fixes.cleanWuCache.result.servicesFailed') })
        Log       = ('freed {0} GB; services {1}' -f $(if ($null -ne $freedGB) { $freedGB.ToString([Globalization.CultureInfo]::InvariantCulture) } else { '?' }), $(if ($servicesBack) { 'started again' } else { 'NOT started again' }))
    }
}

# Stop Windows Update + BITS (they hold the files), delete only the contents of SoftwareDistribution\Download,
# start both again - the start steps always run, also when an earlier step failed.
New-FixDefinition -Id 'cleanWuCache' -CheckId 'disk' -Risk medium -NeedsAdmin `
    -ExpectedMs 45000 -TimeoutMs 600000 -NoteKey 'fixes.cleanWuCache.note' `
    -Items @('wuDownload') -MeasureCommand 'Measure-WuDownloadCache' `
    -Steps @(
        @{ Cmdlet = 'Stop-Service'; Parameters = @{ Name = 'wuauserv'; Force = $true } }
        @{ Cmdlet = 'Stop-Service'; Parameters = @{ Name = 'bits'; Force = $true } }
        @{ Item = 'wuDownload'; Action = 'Clear-WuDownloadCache'; RequiresPrevious = $true }
        @{ Cmdlet = 'Start-Service'; Parameters = @{ Name = 'wuauserv' } }
        @{ Cmdlet = 'Start-Service'; Parameters = @{ Name = 'bits' } }
    ) `
    -OfferedFor @('diskSpaceWarning', 'diskSpaceCritical') -OfferedWhen { param($Result) Test-IsSystemDriveResult -Result $Result } `
    -AvailableWhen { Test-WuCacheWorthCleaning } `
    -PreCheck { Get-WuCachePrecheckProblems -RebootPending (Test-RebootPending) -InstallRunning (Test-UpdateInstallRunning) } `
    -Summarize { param($Context, $Results) Get-WuCacheSummary -Run $Context.Run }
