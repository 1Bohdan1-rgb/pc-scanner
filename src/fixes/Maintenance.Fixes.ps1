<#
    ALLOWLIST - long maintenance fixes. Texts: src\lang\*.json under fixes.<Id>.
      repairSystem    DISM /RestoreHealth, then sfc /scannow (only if DISM succeeded). 20-45 min.
                      Less than repair.minFreeGB free: "Free up space now" runs freeDiskSpace (its plan, one
                      confirmation), then the free space is read again - enough: the repair can start; not: advice
                      and "What's using space".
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

# Never "Freed 0 GB": failed, partly and "done, but no more free space" each say what they are.
function Get-CleanupSummary {
    param([Parameter(Mandatory)]$Run)
    $freed = if ($null -ne $Run.FreeBefore -and $null -ne $Run.FreeAfter) { [math]::Max([double]0, [double]$Run.FreeAfter - [double]$Run.FreeBefore) } else { $null }
    $steps = @($Run.Steps | Where-Object { $_ })
    $failedSteps = @($steps | Where-Object { $_.Skipped -or $_.Error -or $_.TimedOut -or ($null -ne $_.ExitCode -and $_.ExitCode -ne 0 -and -not $_.RebootNeeded) })
    $partlySteps = @($steps | Where-Object { $_.Data -and $_.Data.Partial })
    $notDone = @(@($failedSteps) + @($partlySteps) | Where-Object { $_.Item } | ForEach-Object { [string]$_.Item } | Select-Object -Unique)
    $grew = $null -ne $freed -and [math]::Round($freed / 1GB, 2) -gt 0
    $result = if ($steps.Count -and $failedSteps.Count -eq $steps.Count) { 'failed' }
    elseif ($failedSteps.Count -or $partlySteps.Count) { if ($grew) { 'partial' } else { 'partialNoGain' } }
    elseif ($grew) { 'done' }
    elseif ($null -eq $freed) { 'notMeasured' }
    else { 'noGain' }
    $arguments = @{
        freed = $(if ($grew) { [double][math]::Round($freed / 1GB, 2) } else { '?' })
        free  = $(if ($null -ne $Run.FreeAfter) { [double][math]::Round([double]$Run.FreeAfter / 1GB, 1) } else { '?' })
        items = (@($notDone | ForEach-Object { Get-Text -Key "fixes.freeDiskSpace.name.$_" }) -join ', ')
    }
    $notes = @()
    if ($notDone.Count) { $notes += 'fixes.freeDiskSpace.result.someFailed' }
    if ($failedSteps.Count) { $notes += $script:FixFailureTexts[(Get-FixFailureReason -Run $Run)][1] }
    $now = if ($null -ne $Run.FreeAfter) { [math]::Round([double]$Run.FreeAfter / 1GB, 1).ToString([Globalization.CultureInfo]::InvariantCulture) } else { '?' }
    $gain = if ($grew) { [math]::Round($freed / 1GB, 2).ToString([Globalization.CultureInfo]::InvariantCulture) }
    $log = switch ($result) {
        'failed' { "FAILED, cleanup not done; $now GB free" }
        'partial' { "PARTLY done: free space grew by $gain GB, now $now GB free" }
        'partialNoGain' { "PARTLY done, no more free space: now $now GB free" }
        'done' { "freed $gain GB, now $now GB free" }
        'notMeasured' { 'cleanup ended, free space could not be measured' }
        default { "cleanup ended, no more free space: now $now GB free" }
    }
    if ($notDone.Count) { $log += '; not done: ' + ($notDone -join ', ') }
    return @{ Key = "fixes.freeDiskSpace.result.$result"; Arguments = $arguments; Notes = $notes; Log = $log }
}

# ----------------------------------------------------------------------------
#  "Free up space now" when the repair is blocked by too little space
# ----------------------------------------------------------------------------
# The repair needs repair.minFreeGB (10 GB) free on C:. When less is free, the pre-check dialog offers the disk
# cleanup (freeDiskSpace) right there: its own plan (what, how much) and ONE confirmation, as from its card - nothing
# runs without it, nothing chains by itself. Afterwards the free space is read again: enough -> "start the repair"
# (with the repair's own confirmation); still too little -> honest advice and "What's using space".

# Free space before / after the cleanup against what the repair needs. Pure. Bytes in, GB out (one decimal).
function Get-SpaceUnblockOutcome {
    param($FreeBefore, $FreeAfter, [double]$MinFreeGB = 10)
    $before = if ($null -ne $FreeBefore) { [double]$FreeBefore } else { $null }
    $after = if ($null -ne $FreeAfter) { [double]$FreeAfter } else { $before }
    $freed = if ($null -ne $before -and $null -ne $after) { [math]::Max([double]0, $after - $before) } else { [double]0 }
    $enough = $null -ne $after -and $after -ge $MinFreeGB * 1GB
    $round = { param($Bytes) if ($null -eq $Bytes) { '?' } else { [double][math]::Round([double]$Bytes / 1GB, 1) } }
    [pscustomobject]@{
        Enough     = [bool]$enough
        FreedBytes = $freed
        Arguments  = @{
            before  = & $round $before
            after   = & $round $after
            freed   = [double][math]::Round($freed / 1GB, 2)
            need    = [double]$MinFreeGB
            missing = $(if ($null -ne $after -and -not $enough) { [double][math]::Max(0.1, [math]::Ceiling(($MinFreeGB * 1GB - $after) / 1GB * 10) / 10) } else { [double]0 })
        }
    }
}

# Is "Free up space now" offered for this blocked fix? Too little space is one of the missing conditions, the fix
# names a cleanup that exists, and that cleanup may run here (not view-only, not another PC's results).
function Test-SpaceUnblockOffered {
    param([Parameter(Mandatory)]$Fix, [string[]]$Missing)
    [bool]($Fix.SpaceFixId -and @($Missing) -contains 'fix.precheck.space' -and $script:FixRegistry.Contains($Fix.SpaceFixId) -and
        -not (Test-ViewOnlyBlocksFix -Fix $script:FixRegistry[$Fix.SpaceFixId]))
}

# The pre-check dialog with the offer: what is missing, how much space, and "Free up space now". Nothing is cleaned
# here - the cleanup asks for its own confirmation, with its plan, before it deletes anything.
function Request-SpaceUnblock {
    param([Parameter(Mandatory)]$Fix, [string[]]$Missing, [string]$ResultId, [double]$FreeGB = (Get-SystemDriveFreeGB),
        [double]$MinFreeGB = (Get-Threshold 'repair.minFreeGB'))
    $state = Get-SpaceUnblockOutcome -FreeBefore ($FreeGB * 1GB) -FreeAfter ($FreeGB * 1GB) -MinFreeGB $MinFreeGB
    $lines = @($Missing | ForEach-Object { [string][char]0x2022 + ' ' + (Get-Text -Key $_) })
    $lines += Get-Text -Key 'fix.precheck.spaceNumbers' -Arguments @{ free = $state.Arguments.after; need = $state.Arguments.need; missing = $state.Arguments.missing }
    $lines += Get-Text -Key 'fix.precheck.spaceOffer' -Arguments @{ cleanup = "@fixes.$($Fix.SpaceFixId).title" }
    $go = Show-ConfirmDialog -Title (Get-Text -Key 'fix.precheck.title' -Arguments @{ title = "@fixes.$($Fix.Id).title" }) `
        -Message (Get-Text -Key 'fix.precheck.text') -Notes $lines `
        -ConfirmText (Get-Text -Key 'fix.precheck.freeSpaceNow') -CancelText (Get-Text -Key 'fix.precheck.close')
    if (-not $go) {
        Write-ActionLog -FixId $Fix.Id -Result 'too little space: "Free up space now" not chosen'
        return
    }
    Write-ActionLog -FixId $Fix.Id -Result ([string]::Format([Globalization.CultureInfo]::InvariantCulture,
            'too little space ({0} GB free, {1} GB needed): "Free up space now" chosen, the cleanup asks for its own confirmation', $state.Arguments.after, $MinFreeGB))
    Invoke-Fix -FixId $Fix.SpaceFixId -FollowUp @{
        Kind = 'spaceUnblock'; BlockedFixId = $Fix.Id; ResultId = $ResultId; FreeBefore = $FreeGB * 1GB; MinFreeGB = $MinFreeGB
    }
}

# After the cleanup's re-check: the free space read again, before / after, and what next.
function Complete-SpaceUnblock {
    param([Parameter(Mandatory)]$Context, $FreeAfter = $(if ($Context.Run -and $null -ne $Context.Run.FreeAfter) { [double]$Context.Run.FreeAfter } else { (Get-SystemDriveFreeGB) * 1GB }))
    $follow = $Context.FollowUp
    $outcome = Get-SpaceUnblockOutcome -FreeBefore $follow.FreeBefore -FreeAfter $FreeAfter -MinFreeGB $follow.MinFreeGB
    $blockedTitle = "@fixes.$($follow.BlockedFixId).title"
    $arguments = $outcome.Arguments.Clone()
    $arguments.repair = $blockedTitle
    $failed = @($Context.Run.Steps | Where-Object { $_.Error -or $_.TimedOut -or ($null -ne $_.ExitCode -and $_.ExitCode -ne 0) }).Count -gt 0 -or $Context.RunError
    $notes = @()
    if ($failed) {
        $items = @($Context.Run.Steps | Where-Object { $_ -and $_.Item -and ($_.Skipped -or $_.Error -or $_.TimedOut -or ($null -ne $_.ExitCode -and $_.ExitCode -ne 0)) } |
                ForEach-Object { Get-Text -Key "fixes.freeDiskSpace.name.$($_.Item)" }) -join ', '
        $notes += Get-Text -Key 'fixes.freeDiskSpace.result.someFailed' -Arguments @{ items = $items }
        $notes += Get-Text -Key $script:FixFailureTexts[(Get-FixFailureReason -Run $Context.Run)][1]
    }
    # "Freed" only for space that grew through a cleanup that did something
    $steps = @($Context.Run.Steps | Where-Object { $_ })
    $allFailed = $steps.Count -and -not @($steps | Where-Object { -not $_.Skipped -and -not $_.Error -and -not $_.TimedOut -and ($null -eq $_.ExitCode -or $_.ExitCode -eq 0) }).Count
    $noGain = if ($arguments.freed -le 0 -or $allFailed) { 'NoGain' } else { '' }
    $what = if (-not $noGain) { [string]::Format([Globalization.CultureInfo]::InvariantCulture, 'freed {0} GB', $arguments.freed) }
    elseif ($failed) { 'cleanup FAILED, no more free space' }
    else { 'no more free space' }
    $log = [string]::Format([Globalization.CultureInfo]::InvariantCulture, 'space unblock: {0} GB -> {1} GB free ({2}, {3} GB needed): {4}',
        $arguments.before, $arguments.after, $what, $arguments.need, $(if ($outcome.Enough) { 'enough' } else { 'still too little' }))
    Write-ActionLog -FixId $Context.Fix.Id -Result $log
    if ($outcome.Enough) {
        $start = Show-ConfirmDialog -Title (Get-Text -Key 'fix.spaceUnblock.enoughTitle') -Message (Get-Text -Key "fix.spaceUnblock.enoughText$noGain" -Arguments $arguments) `
            -Notes $notes -ConfirmText (Get-Text -Key 'fix.spaceUnblock.startRepair' -Arguments $arguments) -CancelText (Get-Text -Key 'fix.spaceUnblock.later')
        # the repair goes through its own pre-check (internet, ...) and its own confirmation
        if ($start) { Invoke-Fix -FixId $follow.BlockedFixId -ResultId $follow.ResultId }
        return 'enough'
    }
    $notes += @(Get-Text -Key 'fix.spaceUnblock.tips')
    $show = Show-ConfirmDialog -Title (Get-Text -Key 'fix.spaceUnblock.stillLowTitle') -Message (Get-Text -Key "fix.spaceUnblock.stillLowText$noGain" -Arguments $arguments) `
        -Notes $notes -ConfirmText (Get-Text -Key 'fix.spaceUnblock.showSpace') -CancelText (Get-Text -Key 'fix.precheck.close')
    if ($show) { Show-SpaceDialog -Drive $env:SystemDrive }      # "What's using space": only shows, never deletes
    'stillLow'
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
New-FixDefinition -Id 'repairSystem' -Tier 'pro' -Reversal noUndo -CheckId 'integrity' -Risk medium -NeedsAdmin -NeedsReboot `
    -ExpectedMs 1800000 -TimeoutMs 18000000 -NoteKey 'fixes.repairSystem.note' `
    -Steps @(
        @{ File = 'dism.exe'; Args = @('/Online', '/Cleanup-Image', '/RestoreHealth'); Progress = $true; TimeoutMs = 10800000 }
        @{ File = 'sfc.exe'; Args = @('/scannow'); Progress = $true; Encoding = 'Unicode'; RequiresPrevious = $true; TimeoutMs = 7200000; ReadCbs = $true }
    ) `
    -OfferedFor @('sysRepairable', 'sysBroken') `
    -PreCheck {
        Get-RepairPrecheckProblems -IsAdmin (Test-IsAdmin) -InternetOk (Test-InternetQuick) `
            -FreeGB (Get-SystemDriveFreeGB) -MinFreeGB (Get-Threshold 'repair.minFreeGB')
    } -SpaceFixId 'freeDiskSpace' `
    -Summarize { param($Context, $Results) Get-RepairSummary -Run $Context.Run -Results $Results }

New-FixDefinition -Id 'freeDiskSpace' -Tier 'free' -Reversal deletes -CheckId 'disk' -Risk low -NeedsAdmin `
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
    $work = @($Run.Steps | Where-Object { $_ -and $_.Command -ne 'Start-Service' })
    $workFailed = @($work | Where-Object { $_.Skipped -or $_.Error -or $_.TimedOut -or $_.ExitCode -ne 0 }).Count -gt 0
    $partly = @($work | Where-Object { $_.Data -and $_.Data.Partial }).Count -gt 0
    $result = if ($workFailed -or -not $work.Count) { 'failed' }
    elseif ($partly) { if ($freedGB) { 'partial' } else { 'partialNoGain' } }
    elseif ($freedGB) { 'done' }
    elseif ($null -eq $freedGB) { 'notMeasured' }
    else { 'noGain' }
    $notes = @($(if ($servicesBack) { 'fixes.cleanWuCache.result.servicesOk' } else { 'fixes.cleanWuCache.result.servicesFailed' }))
    if ($workFailed) { $notes += $script:FixFailureTexts[(Get-FixFailureReason -Run $Run)][1] }
    $gain = if ($freedGB) { $freedGB.ToString([Globalization.CultureInfo]::InvariantCulture) }
    $did = switch ($result) {
        'failed' { 'FAILED, cache not cleaned' }
        'partial' { "PARTLY cleaned: free space grew by $gain GB" }
        'partialNoGain' { 'PARTLY cleaned, no more free space' }
        'done' { "freed $gain GB" }
        'notMeasured' { 'cleaned, free space could not be measured' }
        default { 'cleanup ended, no more free space' }
    }
    @{
        Key       = "fixes.cleanWuCache.result.$result"
        Arguments = @{ freed = $(if ($freedGB) { [double]$freedGB } else { '?' }); free = $(if ($null -ne $Run.FreeAfter) { [double][math]::Round([double]$Run.FreeAfter / 1GB, 1) } else { '?' }) }
        Notes     = $notes
        Log       = ('{0}; services {1}' -f $did, $(if ($servicesBack) { 'started again' } else { 'NOT started again' }))
    }
}

# Stop Windows Update + BITS (they hold the files), delete only the contents of SoftwareDistribution\Download,
# start both again - the start steps always run, also when an earlier step failed.
New-FixDefinition -Id 'cleanWuCache' -Tier 'pro' -Reversal deletes -CheckId 'disk' -Risk medium -NeedsAdmin `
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
