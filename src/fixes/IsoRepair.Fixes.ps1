<#
    ALLOWLIST - repair of the component store DEAD END from an ISO (category 'integrity'). Texts: src\lang\*.json under
    fixes.repairFromIso; the button, the confirmation and the note can be set in thresholds.json "systemFiles".texts.

      repairFromIso   ONLY on the dead-end card (sys-2-deadend: 0x800F0915, the standard online repair cannot get its
                      files) and only when the person presses it - never during a scan, never in "Fix all safe issues".
                      The person names the source: the install.wim / install.esd of a Windows ISO they mounted (or that
                      ISO's drive letter). No source = nothing runs. Nothing is ever downloaded.
                      The images in it are read (Get-WindowsImage) and compared with this Windows: build number,
                      edition (EditionID) and architecture must be the same. Exactly one image that matches = it is
                      ticked; none = it stops and says why; several = listed, none ticked (never a guessed index).
                      Then: a NEW restore point (required, -RequiresRestorePoint), then exactly
                        dism /Online /Cleanup-Image /RestoreHealth /Source:<wim|esd>:<file>:<index> /LimitAccess
                      (shown before it starts; /LimitAccess = not Windows Update, which is blocked anyway). No restart by
                      PC Scanner. The report says what DISM returned (its code as it is) and what the re-check reads;
                      a store that could not be read = "Not checked", never a guess.
    The standard online repair (repairSystem) is not offered on the dead-end card: there it cannot help.
#>

$script:IsoRepairExtensions = @('.wim', '.esd')
$script:IsoRepairStepTimeoutMs = 10800000      # 3 h, as the online DISM of repairSystem

# ============================================================================
#  Reading the source (UI thread, only after the person chose it)
# ============================================================================
# What this Windows is: build number, edition and architecture (for the comparison with the images).
function Get-RunningWindowsIdentity {
    $nt = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
    [pscustomobject]@{
        Build        = [string]$(if ($nt.CurrentBuildNumber) { $nt.CurrentBuildNumber } else { $nt.CurrentBuild })
        EditionID    = [string]$nt.EditionID
        ProductName  = [string]$nt.ProductName
        # AMD64 / x86 / ARM64 of Windows itself, also when this process is 32-bit
        Architecture = [string]$(if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE })
    }
}

# The images of a WIM / ESD, with what is needed for the comparison. Get-WindowsImage only reads the file.
function Get-SourceImages {
    param([Parameter(Mandatory)][string]$Path)
    foreach ($image in @(Get-WindowsImage -ImagePath $Path -ErrorAction Stop)) {
        $detail = Get-WindowsImage -ImagePath $Path -Index $image.ImageIndex -ErrorAction Stop
        [pscustomobject]@{
            Index        = [int]$image.ImageIndex
            Name         = [string]$image.ImageName
            EditionId    = [string]$detail.EditionId
            Version      = [string]$detail.Version
            Architecture = [string]$detail.Architecture
        }
    }
}

# The person's choice -> the install image: a .wim / .esd itself, or a drive / folder with sources\install.wim (or .esd).
# Pure apart from Test-Path. $null = not a usable source.
function Resolve-IsoRepairSource {
    param([string]$Path)
    if (-not $Path -or -not $Path.Trim()) { return $null }
    $Path = $Path.Trim().Trim('"')
    if ($Path -match '^[A-Za-z]:?$') { $Path = $Path.Substring(0, 1) + ':\' }
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        if ([IO.Path]::GetExtension($Path).ToLowerInvariant() -in $script:IsoRepairExtensions) { return [IO.Path]::GetFullPath($Path) }
        return $null
    }
    if (Test-Path -LiteralPath $Path -PathType Container) {
        foreach ($name in 'sources\install.wim', 'sources\install.esd', 'install.wim', 'install.esd') {
            $candidate = Join-Path $Path $name
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return [IO.Path]::GetFullPath($candidate) }
        }
    }
    $null
}

# Get-WindowsImage gives the architecture as a number (0 x86, 5 ARM, 9 x64, 12 ARM64) or a name.
function ConvertTo-ArchitectureName {
    param([string]$Value)
    switch -Regex ($Value) {
        '^(9|x64|amd64)$' { 'AMD64'; break }
        '^(12|arm64)$' { 'ARM64'; break }
        '^(0|x86)$' { 'x86'; break }
        default { [string]$Value }
    }
}

<#
    Which images can repair THIS Windows. Pure. An image matches only when its build number (the third part of its
    version, 10.0.19045.xxxx -> 19045), its edition and its architecture are those of this Windows. Nothing is guessed:
    an image with a field that cannot be read does not match.
#>
function Select-MatchingImages {
    param([object[]]$Images, [Parameter(Mandatory)]$System)
    foreach ($image in @($Images | Where-Object { $_ })) {
        $parts = ([string]$image.Version).Split('.')
        $build = if ($parts.Count -ge 3) { $parts[2] } else { '' }
        if ($build -and $build -eq [string]$System.Build -and
            [string]$image.EditionId -and [string]$image.EditionId -ieq [string]$System.EditionID -and
            (ConvertTo-ArchitectureName $image.Architecture) -ieq (ConvertTo-ArchitectureName $System.Architecture)) { $image }
    }
}

# "/Source:wim:E:\sources\install.wim:6" (or esd:). Pure.
function Get-IsoRepairSourceArgument {
    param([Parameter(Mandatory)][string]$File, [Parameter(Mandatory)][int]$Index)
    $kind = [IO.Path]::GetExtension($File).TrimStart('.').ToLowerInvariant()
    if ($kind -notin 'wim', 'esd') { throw "Not an install image: $File" }
    '/Source:{0}:{1}:{2}' -f $kind, $File, $Index
}

# The one step: DISM with the chosen image, never Windows Update.
function Get-IsoRepairStep {
    param([Parameter(Mandatory)][string]$File, [Parameter(Mandatory)][int]$Index)
    @{ Item = "$Index"; File = 'dism.exe'; Args = @('/Online', '/Cleanup-Image', '/RestoreHealth', (Get-IsoRepairSourceArgument -File $File -Index $Index), '/LimitAccess')
        Progress = $true; TimeoutMs = $script:IsoRepairStepTimeoutMs }
}

<#
    The choice for the confirmation, from the source the person named. No source, no image file, an image that cannot
    be read, or no image of this Windows in it: nothing to choose, and Context.Nothing* says why (the fix does not start).
#>
function Get-IsoRepairChoices {
    param($Context, [string]$Selected)
    $say = {
        param($Key, $Arguments, $Log)
        if ($Context -is [Collections.IDictionary]) { $Context.NothingKey = $Key; $Context.NothingArgs = $Arguments; $Context.NothingLog = $Log }
    }
    if (-not $Selected) { & $say 'fixes.repairFromIso.noSource' @{} 'not run: no source chosen'; return }
    $file = Resolve-IsoRepairSource -Path $Selected
    if (-not $file) { & $say 'fixes.repairFromIso.notImage' @{ path = $Selected } "not run: not an install image ($Selected)"; return }
    try {
        $system = Get-RunningWindowsIdentity
        $images = @(Get-SourceImages -Path $file)
    }
    catch { & $say 'fixes.repairFromIso.unreadable' @{ path = $file; error = $_.Exception.Message } "not run: the source could not be read ($($_.Exception.Message))"; return }
    $matching = @(Select-MatchingImages -Images $images -System $system)
    $systemText = '{0} ({1}, build {2}, {3})' -f $system.ProductName, $system.EditionID, $system.Build, $system.Architecture
    if (-not $matching.Count) {
        $found = @($images | ForEach-Object { '{0}: {1} ({2}, {3}, {4})' -f $_.Index, $_.Name, $_.EditionId, $_.Version, (ConvertTo-ArchitectureName $_.Architecture) }) -join '; '
        & $say 'fixes.repairFromIso.noMatch' @{ path = $file; system = $systemText; images = $(if ($found) { $found } else { '@fixes.repairFromIso.noImages' }) } "not run: no image of this Windows in $file"
        return
    }
    if ($Context -is [Collections.IDictionary]) { $Context.IsoSource = $file; $Context.IsoSystem = $systemText }
    foreach ($image in $matching) {
        @{ Value = [string]$image.Index; IsChecked = ($matching.Count -eq 1)
            Text = Get-Text -Key 'fixes.repairFromIso.item' -Arguments @{ index = [string]$image.Index; name = $image.Name; edition = $image.EditionId; version = $image.Version; file = $file } }
    }
}

# Exactly one image ticked, of the ones that matched: else nothing runs (never a guessed index).
function Get-IsoRepairSteps {
    param([string[]]$Chosen, $Context)
    $picked = @($Chosen | Where-Object { $_ } | Select-Object -Unique)
    if ($picked.Count -ne 1 -or -not $Context -or -not $Context.IsoSource) { return }
    Get-IsoRepairStep -File $Context.IsoSource -Index ([int]$picked[0])
}

# The person names the source: a window that explains, then the file dialog. $null = nothing chosen.
function Select-IsoRepairSource {
    $go = Show-ConfirmDialog -Title (Get-Text -Key 'fixes.repairFromIso.title') -Message (Get-Text -Key 'fixes.repairFromIso.choose') `
        -ConfirmText (Get-Text -Key 'fixes.repairFromIso.chooseButton') -CancelText (Get-Text -Key 'dialog.cancel')
    if (-not $go) { return $null }
    $dialog = New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Title = Get-Text -Key 'fixes.repairFromIso.chooseButton'
    $dialog.Filter = 'install.wim / install.esd|install.wim;install.esd;*.wim;*.esd'
    $dialog.CheckFileExists = $true
    if ($dialog.ShowDialog()) { return $dialog.FileName }
    $null
}

# ============================================================================
#  The report (after the re-check of the System files check)
# ============================================================================
<#
    DISM's code as it is, and what the re-check reads. Never "repaired" without the re-check saying so:
      done           DISM 0 / 3010 and the store reads healthy
      stillDamaged   DISM 0 / 3010, but the store still reads damaged
      notVerified    DISM 0 / 3010, the store could not be read ("Not checked")
      failed         DISM did not end with 0 / 3010: its code (or why it has none) as it is
#>
function Get-IsoRepairSummary {
    param([Parameter(Mandatory)]$Run, [object[]]$Results)
    $dism = @($Run.Steps)[0]
    $store = @($Results | Where-Object { $_ -and $_.Id -in 'sys-1', 'sys-1-error' })[0]
    $arguments = @{ store = $(if ($store -and $store.Id -eq 'sys-1') { Get-ResultText -Result $store -Field 'title' } else { '@fixes.repairFromIso.storeUnknown' }) }
    $notes = @('fixes.repairFromIso.result.rollback')
    if (-not $dism -or $dism.Skipped -or $dism.Error -or $dism.TimedOut -or $null -eq $dism.ExitCode -or $dism.ExitCode -notin 0, 3010) {
        $arguments.code = if (-not $dism -or $dism.Skipped) { '@fixes.repairFromIso.notStarted' }
        elseif ($dism.TimedOut) { '@fix.timeout' }
        elseif ($null -ne $dism.ExitCode) { Format-ExitCode $dism.ExitCode }
        elseif ($dism.Error) { [string]$dism.Error }
        else { '?' }
        return @{ Key = 'fixes.repairFromIso.result.failed'; Arguments = $arguments; Notes = $notes; Log = "dism from ISO failed ($($arguments.code))" }
    }
    if ($dism.ExitCode -eq 3010) { $notes = @('fixes.repairFromIso.result.restart') + $notes }
    $state = if (-not $store -or $store.Id -ne 'sys-1') { 'notVerified' } elseif ($store.TextKey -eq 'sysHealthy') { 'done' } else { 'stillDamaged' }
    @{ Key = "fixes.repairFromIso.result.$state"; Arguments = $arguments; Notes = $notes; Log = "dism from ISO exit $($dism.ExitCode); store: $state" }
}

# ============================================================================
#  The fix
# ============================================================================
New-FixDefinition -Id 'repairFromIso' -Tier 'pro' -Reversal noUndo -CheckId 'integrity' -Risk medium -NeedsAdmin -RequiresRestorePoint `
    -ExpectedMs 1800000 -TimeoutMs $script:IsoRepairStepTimeoutMs -NoteKey 'fixes.repairFromIso.note' -Steps @() `
    -OfferedFor @('sysDeadEnd') -AnySeverity `
    -PreCheck {
        $problems = @(Get-DriverInstallPrecheckProblems -IsAdmin (Test-IsAdmin) -InternetOk $true -RestoreAvailable (Test-SystemRestoreAvailable))
        if ((Get-SystemDriveFreeGB) -lt (Get-Threshold 'repair.minFreeGB')) { $problems += 'fix.precheck.space' }
        $problems
    } `
    -DynamicItems { param($Context) Get-IsoRepairChoices -Context $Context -Selected (Select-IsoRepairSource) } `
    -StepsForItems { param($Chosen, $Context) Get-IsoRepairSteps -Chosen $Chosen -Context $Context } `
    -Summarize { param($Context, $Results) Get-IsoRepairSummary -Run $Context.Run -Results $Results }
