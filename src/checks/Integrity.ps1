<#
    REAL check: System files / component store. Read-only: it detects and explains, it never repairs or starts anything.
    Facts: Get-IntegrityFacts (Integrity.Collect.ps1).
      sys-1           Repair-WindowsImage -Online -CheckHealth: Healthy OK, Repairable Warning, NonRepairable Critical;
                      not read or any other value = not checked (never Critical). A damaged store carries the evidence
                      "store" (src\engine\Related.ps1): a failed Windows Update with a dead-end code is the same fault
      sys-2-deadend   the dead end, Info (no points of its own): the store is damaged (sys-1 Repairable / NonRepairable)
                      AND Windows Update or DISM's log name a "no repair source" code (systemFiles.deadEndCodes,
                      0x800F0915) within integrity.deadEndDays. Says plainly that the standard online repair cannot help
                      here and an offline source (ISO) is needed - that repair is a separate step, only on request.
                      Store not read, or no such code: no card (nothing is assumed)
      sys-3-build     a modified / stripped-down Windows build (Tiny10 and the like), Info: a name of such a build in
                      what Windows says about itself (systemFiles.modifiedMarkers), or at least
                      integrity.minMissingCoreServices core components removed (systemFiles.coreServices).
                      One removed component or an edition PC Scanner does not know: "Not checked" (not sure, so no
                      claim). Nothing found: no card (a build is never called "genuine" either)
    Texts: src\lang\*.json under result.sys* and sys.*; reasons and advice can be set in thresholds.json "systemFiles".
#>

$script:IntegrityCommands = @{
    Check   = 'Repair-WindowsImage -Online -CheckHealth | Select-Object ImageHealthState, RestartNeeded'
    DeadEnd = "Get-Content `"`$env:SystemRoot\Logs\DISM\dism.log`" -Tail 20000 | Select-String '0x800f0915' | Select-Object -Last 5"
    Build   = "Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' | Select-Object ProductName, EditionID, RegisteredOwner, RegisteredOrganization; 'TrustedInstaller', 'wuauserv', 'WinDefend', 'msiserver', 'BITS' | ForEach-Object { `"`$_ : `$(Test-Path `"HKLM:\SYSTEM\CurrentControlSet\Services\`$_`")`" }"
}
$script:IntegrityLimits = @{
    DeadEndDays        = [int](Get-Threshold 'integrity.deadEndDays')
    MinMissingServices = [int](Get-Threshold 'integrity.minMissingCoreServices')
}

<#
    Is this a modified build? Pure. Markers are matched as whole words in the names Windows keeps about itself.
      modified  a marker, or at least -MinMissing core services removed (strong, specific signs)
      unsure    one core service removed, or an edition not on the known list (a sign, but not proof)
      none      nothing found        unread   the signs could not be read
    Reasons: what was found, for the card (values from this PC, never interpreted).
#>
function Get-ModifiedBuildVerdict {
    param($Build, [string[]]$Markers = @(), [string[]]$KnownEditions = @(), [int]$MinMissing = 2)
    if (-not $Build -or $Build.Error) { return [pscustomobject]@{ Verdict = 'unread'; Markers = @(); Missing = @(); Edition = $null } }
    $fields = [ordered]@{
        ProductName = $Build.ProductName; EditionID = $Build.EditionID; RegisteredOwner = $Build.Owner; RegisteredOrganization = $Build.Organization
        OEMManufacturer = $Build.OemManufacturer; OEMModel = $Build.OemModel; OEMSupportURL = $Build.OemSupportUrl
    }
    $found = @(foreach ($name in $fields.Keys) {
            $value = [string]$fields[$name]
            if (-not $value) { continue }
            foreach ($marker in @($Markers | Where-Object { $_ })) {
                if ($value -match ('(?i)(^|[^a-z0-9])' + [regex]::Escape($marker) + '([^a-z0-9]|$)')) { '{0} ({1})' -f $marker, $name }
            }
        })
    $missing = @($Build.MissingServices | Where-Object { $_ })
    $edition = [string]$Build.EditionID
    $oddEdition = $edition -and @($KnownEditions | Where-Object { $_ -eq $edition }).Count -eq 0
    $verdict = if ($found.Count -or $missing.Count -ge [math]::Max(1, $MinMissing)) { 'modified' }
    elseif ($missing.Count -or $oddEdition) { 'unsure' }
    else { 'none' }
    [pscustomobject]@{ Verdict = $verdict; Markers = @($found | Select-Object -Unique); Missing = $missing; Edition = $(if ($oddEdition) { $edition } else { $null }) }
}

# The dead-end signs that count: the store is damaged, and a "no repair source" code was really seen. Pure.
function Get-StoreDeadEnd {
    param([string]$State, $Signs, [string[]]$Codes = @('0x800F0915'))
    if ($State -notin 'Repairable', 'NonRepairable' -or -not $Signs) { return $null }
    $updates = @($Signs.Updates | Where-Object { $_ -and $Codes -contains [string]$_.Code })
    $dism = [int]$Signs.DismCount
    if (-not $updates.Count -and $dism -le 0) { return $null }
    [pscustomobject]@{ Updates = $updates; DismCount = $dism; DismLast = $Signs.DismLast; Days = [int]$Signs.Days }
}

function ConvertTo-IntegrityResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:IntegrityCommands
    $config = $script:SystemFilesConfig
    $date = { param($Time) if ($Time -is [datetime]) { $Time.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) } else { '?' } }

    # 1. the store: not read, or a state PC Scanner does not know: not checked - only NonRepairable is Critical
    $state = [string]$Facts.State
    if ($state -notin 'Healthy', 'Repairable', 'NonRepairable') {
        $message = if ($Facts.Error) { $Facts.Error } else { '@sys.unreadable' }
        New-CheckFailedResult -CheckId 'integrity' -Id 'sys-1-error' -PartKey 'sys.part.store' -Message $message -Command $cmd.Check
    }
    else {
        $key = @{ Healthy = 'sysHealthy'; Repairable = 'sysRepairable'; NonRepairable = 'sysBroken' }[$state]
        # a damaged store is ONE fault: a Windows Update that fails on it (dead-end code) does not cost points again
        $evidence = if ($state -ne 'Healthy') { @([pscustomobject]@{ Type = 'store' }) } else { @() }
        New-ScanResult -Id 'sys-1' -CheckId 'integrity' -Severity @{ sysHealthy = 'OK'; sysRepairable = 'Warning'; sysBroken = 'Critical' }[$key] `
            -TextKey $key -Command $cmd.Check -TextArgs @{ state = Get-TextRef -Prefix 'sys.state' -Value $state } -Evidence $evidence
    }

    # 2. the dead end: only when the store IS damaged and a dead-end code was really seen
    $deadEnd = Get-StoreDeadEnd -State $state -Signs $Facts.DeadEnd -Codes @($config.DeadEndCodes)
    if ($deadEnd) {
        New-ScanResult -Id 'sys-2-deadend' -CheckId 'integrity' -Severity Info -TextKey 'sysDeadEnd' -Command $cmd.DeadEnd -TextArgs @{
            code      = (@($config.DeadEndCodes | Where-Object { $_ }) -join ', ')
            updates   = $(if ($deadEnd.Updates.Count) { Format-FailedUpdates -Failed $deadEnd.Updates } else { '@sys.deadEnd.noUpdates' })
            dismCount = [double]$deadEnd.DismCount
            dismLast  = & $date $deadEnd.DismLast
            days      = [double]$deadEnd.Days
            store     = Get-TextRef -Prefix 'sys.state' -Value $state
        }
    }

    # 3. a modified build: said only on strong signs; a weak one is "not checked", nothing found says nothing
    if ($null -eq $Facts.Build) { return }      # not collected (facts of an older version): nothing to say
    $verdict = Get-ModifiedBuildVerdict -Build $Facts.Build -Markers $config.Markers -KnownEditions $config.KnownEditions -MinMissing $script:IntegrityLimits.MinMissingServices
    $buildArgs = @{
        markers  = $(if ($verdict.Markers.Count) { $verdict.Markers -join ', ' } else { '@sys.build.noneFound' })
        services = $(if ($verdict.Missing.Count) { $verdict.Missing -join ', ' } else { '@sys.build.noneFound' })
        edition  = $(if ($verdict.Edition) { $verdict.Edition } else { '@sys.build.editionKnown' })
    }
    switch ($verdict.Verdict) {
        'modified' { New-ScanResult -Id 'sys-3-build' -CheckId 'integrity' -Severity Info -TextKey 'sysModifiedBuild' -Command $cmd.Build -TextArgs $buildArgs }
        'unsure' { New-ScanResult -Id 'sys-3-build' -CheckId 'integrity' -Severity Unknown -TextKey 'sysBuildUnsure' -Command $cmd.Build -TextArgs $buildArgs }
        'unread' {
            $message = if ($Facts.Build -and $Facts.Build.Error) { [string]$Facts.Build.Error } else { '@sys.unreadable' }
            New-CheckFailedResult -CheckId 'integrity' -Id 'sys-3-error' -PartKey 'sys.part.build' -Message $message -Command $cmd.Build
        }
    }
}
