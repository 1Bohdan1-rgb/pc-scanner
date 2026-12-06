<#
    THE GUARDIAN, stage 3c: the action that comes with a warning. Every finding carries its recommended action (the
    engine: Get-GuardianAdvice); where a tool for it already exists, its button OPENS that tool - on the person's click,
    never by itself. No new repair engine, no licence logic: the tools are PC Scanner's own, with every gate they have.

      windowsBackup           Windows' own backup settings (ms-settings:backup: Windows Backup / File History). The
                              guardian backs up NOTHING itself - it urges, and opens Windows' backup.
      scanner:<tool>          PC Scanner, opened on one of its existing tools. The launcher ("PC Scanner.exe", with its
                              Administrator prompt) takes no arguments, so the guardian leaves a small request next to
                              the app (guardian-open.json: which tool, when) and starts PC Scanner as the desktop
                              shortcut does. PC Scanner reads the request once (allowlisted tools only, a few minutes
                              old at most), deletes it, and ASKS: "Open <tool>?" A yes opens the tool - its own consent
                              dialog, Administrator check, pre-checks and restore point (where it has one) still come
                              first; without the owner's permission box ticked it waits until it is ticked.
        freeDiskSpace         "Free up disk space" (it shows what it can clean and asks)
        repairSystem          "Repair Windows system files" (DISM + SFC)
        repairFromIso         "Repair from a Windows ISO" (asks for the ISO; a restore point first)
        drivers               the Drivers step exists only after a scan of this PC, and nothing here starts a scan:
                              PC Scanner says so ("scan, then Drivers > Check driver updates")
#>

$script:GuardianTools = @('freeDiskSpace', 'repairSystem', 'repairFromIso', 'drivers')
$script:GuardianRequestMinutes = 5          # a request older than this is ignored (the Administrator prompt may take a while)
$script:GuardianPendingTool = $null         # PC Scanner: a tool the person said yes to, waiting for the permission box

# ============================================================================
#  The guardian's side: a click on an action's button
# ============================================================================
<#
    Carries out ONE click on the button of a recommended action. -Open / -Launch stand in for Windows (tests). Returns
    what was done: 'windowsBackup', 'scanner:<tool>', 'notFound' (PC Scanner not found) or 'none' (no such trigger).
#>
function Invoke-GuardianTrigger {
    param([string]$Trigger, [scriptblock]$Open = { param($Uri) Start-Process -FilePath $Uri },
        [scriptblock]$Launch = { param($Target) Start-Process -FilePath $Target -WorkingDirectory (Split-Path -Parent $Target) },
        [string]$RequestPath = $script:Paths.GuardianRequest, [datetime]$Now = (Get-Date))
    if ($Trigger -eq 'windowsBackup') {
        & $Open 'ms-settings:backup'
        Write-Log 'Guardian: Windows'' backup settings opened (on the person''s click).'
        return 'windowsBackup'
    }
    if ($Trigger -match '^scanner:(\w+)$' -and $script:GuardianTools -contains $Matches[1]) {
        $tool = $Matches[1]
        $target = Get-GuardianScannerTarget
        if (-not $target) { Write-Log -Level WARN -Message 'Guardian: PC Scanner itself was not found to open.'; return 'notFound' }
        Write-GuardianToolRequest -Tool $tool -Path $RequestPath -Now $Now
        & $Launch $target
        Write-Log "Guardian: PC Scanner opened for '$tool' (on the person's click; it asks before anything)."
        return "scanner:$tool"
    }
    'none'
}

function Write-GuardianToolRequest {
    param([Parameter(Mandatory)][string]$Tool, [string]$Path = $script:Paths.GuardianRequest, [datetime]$Now = (Get-Date))
    if ($script:GuardianTools -notcontains $Tool) { throw "Not a tool the guardian may open: $Tool" }
    $json = ConvertTo-Json -InputObject ([ordered]@{ tool = $Tool; at = $Now.ToString('o', [Globalization.CultureInfo]::InvariantCulture) })
    [IO.File]::WriteAllText($Path, $json, (New-Object Text.UTF8Encoding $false))
}

# ============================================================================
#  PC Scanner's side: the request, read once
# ============================================================================
<#
    The tool the guardian asked for, or $null. Read ONCE: the file is deleted whatever it holds. Only an allowlisted
    tool, and only when the request is at most $GuardianRequestMinutes old (a forgotten one never opens anything later).
#>
function Read-GuardianToolRequest {
    param([string]$Path = $script:Paths.GuardianRequest, [datetime]$Now = (Get-Date))
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $request = $null
    try { $request = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { }
    try { Remove-Item -LiteralPath $Path -Force -ErrorAction Stop } catch { Write-Log -Level WARN -Message "guardian-open.json could not be removed: $($_.Exception.Message)" }
    if (-not $request -or $script:GuardianTools -notcontains [string]$request.tool) { return $null }
    $at = ConvertTo-GuardianTime ([string]$request.at)
    if (-not $at) { return $null }
    $age = ($Now - $at).TotalMinutes
    if ($age -lt -1 -or $age -gt $script:GuardianRequestMinutes) { return $null }
    [string]$request.tool
}

# What PC Scanner does with a request. Pure. fix = it asks, then opens that fix's own flow; scanFirst = it explains.
function Get-GuardianToolPlan {
    param([Parameter(Mandatory)][string]$Tool)
    if ($Tool -eq 'drivers') { return [pscustomobject]@{ Kind = 'scanFirst'; FixId = $null; TextKey = 'guardian.open.drivers' } }
    [pscustomobject]@{ Kind = 'fix'; FixId = $Tool; TextKey = "guardian.open.$Tool" }
}

<#
    Called once the window is shown. Asks first ("The guardian recommends: ... Open it?"); a yes opens the tool through
    Invoke-Fix (every gate of the fix stays: its consent dialog, Administrator, pre-checks, restore point). Without the
    owner's permission box ticked it waits: ticking the box is the second step, and only then the tool opens. Returns
    what happened (tests): none / scanFirst / declined / opened / pending.
#>
function Show-GuardianToolRequest {
    param([string]$Path = $script:Paths.GuardianRequest, [datetime]$Now = (Get-Date),
        [scriptblock]$Ask = { param($Title, $Message, $Notes, $Confirm, $Cancel) Show-ConfirmDialog -Title $Title -Message $Message -Notes $Notes -ConfirmText $Confirm -CancelText $Cancel },
        [scriptblock]$Open = { param($FixId) Invoke-Fix -FixId $FixId },
        [scriptblock]$Permitted = { [bool]$script:UI.PermissionCheck.IsChecked })
    $tool = Read-GuardianToolRequest -Path $Path -Now $Now
    if (-not $tool -or $script:DemoMode) { return 'none' }
    $plan = Get-GuardianToolPlan -Tool $tool
    $title = Get-Text -Key 'guardian.open.title'
    if ($plan.Kind -eq 'scanFirst') {
        [void](& $Ask $title (Get-Text -Key $plan.TextKey) @() (Get-Text -Key 'dialog.ok') '')
        return 'scanFirst'
    }
    $allowed = [bool](& $Permitted)          # (not $permitted: PowerShell names ignore case - that is the parameter)
    $notes = if ($allowed) { @() } else { @(Get-Text -Key 'guardian.open.permission') }
    $yes = & $Ask $title (Get-Text -Key $plan.TextKey) $notes (Get-Text -Key 'guardian.open.confirm' -Arguments @{ tool = "@fixes.$($plan.FixId).title" }) (Get-Text -Key 'dialog.cancel')
    if (-not $yes) { Write-Log "Guardian request '$tool': not opened (the person said no)."; return 'declined' }
    if ($allowed) { & $Open $plan.FixId; return 'opened' }
    $script:GuardianPendingTool = $plan.FixId
    Write-Log "Guardian request '$tool': waits for the owner's permission box."
    'pending'
}

# The permission box was ticked: a tool the person already said yes to opens now (once).
function Invoke-GuardianPendingTool {
    param([scriptblock]$Open = { param($FixId) Invoke-Fix -FixId $FixId })
    $fixId = $script:GuardianPendingTool
    if (-not $fixId) { return $false }
    $script:GuardianPendingTool = $null
    & $Open $fixId
    $true
}
