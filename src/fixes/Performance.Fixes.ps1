<#
    ALLOWLIST - performance fixes. All need your decision; none is in "Fix all safe issues".
      disableStartup   the user ticks startup programs; switched off like Task Manager does (StartupApproved),
                       nothing is deleted. Windows security and driver / system items are never offered.
                       Not offered (card, Quick tools) while "many startup programs" is accepted as "my setting".
      enableStartup    switches back on what PC Scanner switched off on this PC (startup-changes.json);
                       stays on an accepted card: it takes back PC Scanner's own change
      restartPc        shutdown /r /t 60 - offered for a long uptime; a countdown can cancel it (shutdown /a)
#>

# ============================================================================
#  What PC Scanner switched off (startup-changes.json next to Start.bat, per PC; names only)
# ============================================================================
function Get-StartupChanges {
    if (-not (Test-MachineDataUsable)) { return @() }      # an installed copy's machine folder that is not safe: nothing read
    try {
        if (-not (Test-Path -LiteralPath $script:Paths.StartupChanges)) { return @() }
        $parsed = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $script:Paths.StartupChanges -Raw -Encoding UTF8)
        @(foreach ($record in $parsed) { $record })      # PS 5.1 returns a JSON array as ONE object: unroll it
    }
    catch { Write-Log -Level WARN -Message "startup-changes.json could not be read: $($_.Exception.Message)"; @() }
}

function Save-StartupChanges {
    param([object[]]$Changes)
    if (-not (Test-MachineDataUsable)) { Write-Log -Level WARN -Message 'startup-changes.json not saved: the machine data folder is not safe.'; return }
    try {
        $json = if (@($Changes).Count) { ConvertTo-Json -InputObject @($Changes) -Depth 3 } else { '[]' }
        [IO.File]::WriteAllText($script:Paths.StartupChanges, $json, (New-Object Text.UTF8Encoding $false))
    }
    catch { Write-Log -Level WARN -Message "startup-changes.json could not be saved (read-only media?): $($_.Exception.Message)" }
}

# Records of this PC only (the stick travels between PCs).
function Get-MyStartupChanges {
    @(Get-StartupChanges | Where-Object { $_.Pc -eq $env:COMPUTERNAME })
}

# ============================================================================
#  Decisions (pure)
# ============================================================================
# Startup items that may be offered for switching off: enabled, and not Windows security / driver / system.
# Store apps neither: Windows keeps their switch elsewhere, Task Manager handles them.
function Get-DisableableStartupItems {
    param([object[]]$Items)
    @($Items | Where-Object { $_.Enabled -and $_.Kind -ne 'system' -and $_.Location -ne 'Store-App' -and $_.Name -notmatch '^(SecurityHealth|Windows Defender|WindowsDefender)' })
}

function ConvertTo-StartupStep {
    param([Parameter(Mandatory)][string]$Value, [bool]$Enabled)
    $location, $name = $Value -split '\|', 2
    $step = @{ Action = 'Set-StartupItemState'; Arguments = [ordered]@{ Location = $location; Name = $name; Enabled = $Enabled } }
    if (-not $Enabled) { $step.UndoFile = [string]$script:Paths.StartupChanges }          # written by the step itself, as it switches off
    $step
}

# After the run: which steps worked -> update the records, and the plain-language summary.
function Update-StartupChangesAfterRun {
    param([Parameter(Mandatory)]$Context, [bool]$Enabled)
    $changes = New-Object System.Collections.Generic.List[object]
    foreach ($c in @(Get-StartupChanges)) { $changes.Add($c) }
    $done = @(); $failed = @()
    $steps = @($Context.Steps); $results = @($Context.Run.Steps)
    for ($i = 0; $i -lt $steps.Count; $i++) {
        $a = $steps[$i].Arguments
        $ok = $i -lt $results.Count -and $results[$i].ExitCode -eq 0 -and -not $results[$i].Error
        if (-not $ok) { $failed += $a.Name; continue }
        $done += $a.Name
        $same = @($changes | Where-Object { $_.Pc -eq $env:COMPUTERNAME -and $_.Location -eq $a.Location -and $_.Name -eq $a.Name })
        foreach ($s in $same) { [void]$changes.Remove($s) }
        if (-not $Enabled) {
            $changes.Add([pscustomobject]@{ Pc = $env:COMPUTERNAME; Location = $a.Location; Name = $a.Name
                    Time = (Get-Date).ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) })
        }
    }
    Save-StartupChanges -Changes $changes.ToArray()
    $id = if ($Enabled) { 'enableStartup' } else { 'disableStartup' }
    @{
        Key       = "fixes.$id.result"
        Arguments = @{ list = $(if ($done.Count) { $done -join ', ' } else { '-' }); failed = ($failed -join ', ') }
        Notes     = @($(if ($failed.Count) { "fixes.$id.resultFailed" }) | Where-Object { $_ })
        Log       = ('{0}: {1}{2}' -f $(if ($Enabled) { 'enabled' } else { 'disabled' }), $(if ($done.Count) { $done -join ', ' } else { 'nothing' }), $(if ($failed.Count) { '; failed: ' + ($failed -join ', ') } else { '' }))
    }
}

# Startup facts of the last scan (or re-check).
function Get-LastStartupItems {
    if ($script:CheckFacts -and $script:CheckFacts['performance']) { @($script:CheckFacts['performance'].Startup) } else { @() }
}

$script:StartupLocationText = @{ 'HKCU-Run' = 'perf.loc.user'; 'User-Startup' = 'perf.loc.user'; 'HKLM-Run' = 'perf.loc.all'; 'HKLM-Run32' = 'perf.loc.all'; 'Common-Startup' = 'perf.loc.all' }

# ============================================================================
#  The fixes
# ============================================================================
New-FixDefinition -Id 'disableStartup' -Tier 'free' -Reversal reversible -CheckId 'performance' -Risk low -NeedsAdmin `
    -ExpectedMs 3000 -TimeoutMs 60000 -NoteKey 'fixes.disableStartup.note' -Steps @() `
    -OfferedFor @('perfStartupMany', 'perfStartupOK') -AnySeverity `
    -OfferedWhen { param($Result) -not ($Result.TextKey -eq 'perfStartupMany' -and $Result.PSObject.Properties['Acknowledged'] -and $Result.Acknowledged) } `
    -AvailableWhen { @(Get-DisableableStartupItems -Items (Get-LastStartupItems)).Count -gt 0 -and (Test-FixOfferedInLastScan -FixId 'disableStartup' -AnySeverity) } `
    -DynamicItems {
        foreach ($item in @(Get-DisableableStartupItems -Items (Get-LastStartupItems) | Sort-Object Name)) {
            @{ Value = "$($item.Location)|$($item.Name)"; IsChecked = $false
                Text = Get-Text -Key 'fixes.disableStartup.item' -Arguments @{ name = $item.Name; company = $(if ($item.Company) { $item.Company } else { '@disk.unknown' }); where = "@$($script:StartupLocationText[$item.Location])" } }
        }
    } `
    -StepsForItems { param($Chosen) foreach ($value in $Chosen) { ConvertTo-StartupStep -Value $value -Enabled $false } } `
    -Summarize { param($Context, $Results) Update-StartupChangesAfterRun -Context $Context -Enabled $false }

New-FixDefinition -Id 'enableStartup' -Tier 'free' -Reversal reversible -CheckId 'performance' -Risk low -NeedsAdmin `
    -ExpectedMs 3000 -TimeoutMs 60000 -Steps @() `
    -OfferedFor @('perfStartupMany', 'perfStartupOK') -AnySeverity `
    -AvailableWhen { @(Get-MyStartupChanges).Count -gt 0 } `
    -DynamicItems {
        foreach ($c in @(Get-MyStartupChanges | Sort-Object Name)) {
            @{ Value = "$($c.Location)|$($c.Name)"; IsChecked = $true
                Text = Get-Text -Key 'fixes.enableStartup.item' -Arguments @{ name = $c.Name; time = $c.Time; where = "@$($script:StartupLocationText[$c.Location])" } }
        }
    } `
    -StepsForItems { param($Chosen) foreach ($value in $Chosen) { ConvertTo-StartupStep -Value $value -Enabled $true } } `
    -Summarize { param($Context, $Results) Update-StartupChangesAfterRun -Context $Context -Enabled $true }

# Offered on the Info card, so never in "Fix all safe issues" (only Warning and Critical cards count there), and on the
# never-list by id. Not offered when a group policy sets Fast Startup.
New-FixDefinition -Id 'turnOffFastStartup' -Tier 'pro' -Reversal reversible -CheckId 'performance' -Risk low -NeedsAdmin `
    -ExpectedMs 2000 -TimeoutMs 20000 -NoteKey 'fixes.turnOffFastStartup.note' `
    -Steps @(@{ Action = 'Set-FastStartupOff' }) `
    -OfferedFor @('perfFastStartupOn') -AnySeverity `
    -OfferedWhen { param($Result) -not $Result.TextArgs.policy } `
    -AvailableWhen { Test-FixOfferedInLastScan -FixId 'turnOffFastStartup' -AnySeverity }

# Restarting is often what a slow PC needs. Windows shows its own notice too; the countdown can cancel it.
# Not offered while the long uptime is "my setting". The restart that lifts a block (Invoke-PcRestart) does not ask here.
New-FixDefinition -Id 'restartPc' -Tier 'free' -Kind Restart -CheckId 'performance' -Risk medium `
    -ExpectedMs 2000 -TimeoutMs 20000 `
    -Steps @(@{ File = 'shutdown.exe'; Args = @('/r', '/t', '60', '/c', 'PC Scanner') }) `
    -OfferedFor @('perfUptimeLong') `
    -AvailableWhen { -not (Test-FindingInLastScan -TextKey 'perfUptimeLong' -Accepted) }
