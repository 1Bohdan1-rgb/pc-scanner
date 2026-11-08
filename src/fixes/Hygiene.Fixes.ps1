<#
    ALLOWLIST - System hygiene fixes (category 'hygiene'). Texts: src\lang\*.json under fixes.<Id>.
    Needs your decision: no -BatchSafe, and the category is on the batch never-list (Batch.ps1).

      startAutoService  you tick the services (nothing is ticked first); each one is started by
                        Start-StoppedAutoService, which checks right before that it is still automatic and stopped
#>

# ============================================================================
#  Decisions (pure)
# ============================================================================
function Get-StoppedServiceChoices {
    param([object[]]$Services)
    foreach ($service in @($Services | Where-Object { $_ } | Sort-Object DisplayName)) {
        @{ Value = [string]$service.Name; IsChecked = $false; Text = Get-Text -Key 'fixes.startAutoService.item' -Arguments @{ name = [string]$service.DisplayName } }
    }
}

# Only services the last scan listed can be started, whatever the choice dialog hands over.
function Get-StoppedServiceSteps {
    param([string[]]$Chosen, [object[]]$Services)
    $known = @($Services | Where-Object { $_ } | ForEach-Object { [string]$_.Name })
    foreach ($name in @($Chosen | Where-Object { $known -contains $_ })) { @{ Item = $name; Action = 'Start-StoppedAutoService'; Arguments = @{ Name = $name } } }
}

# Result per service: display names of those that did not start.
function Get-StoppedServiceSummary {
    param([Parameter(Mandatory)]$Context, [object[]]$Services = @(Get-LastStoppedServices))
    $failed = @(@($Context.Run.Steps) | Where-Object { $_.Error -or $_.TimedOut -or $_.ExitCode -ne 0 } | ForEach-Object { [string]$_.Item } | Where-Object { $_ })
    $names = @($failed | ForEach-Object { $name = $_; $known = @($Services | Where-Object { $_.Name -eq $name })[0]; if ($known) { $known.DisplayName } else { $name } })
    @{
        Key       = $(if ($failed.Count) { 'fixes.startAutoService.result.failed' } else { 'fixes.startAutoService.result.done' })
        Arguments = @{ services = ($names -join ', ') }
        Log       = $(if ($failed.Count) { 'did not start: {0}' -f ($failed -join ', ') } else { 'started: {0}' -f (@($Context.Chosen) -join ', ') })
    }
}

# ============================================================================
#  The fix
# ============================================================================
New-FixDefinition -Id 'startAutoService' -CheckId 'hygiene' -Risk medium -NeedsAdmin `
    -ExpectedMs 10000 -TimeoutMs 180000 -RecheckDelayMs 2000 -NoteKey 'fixes.startAutoService.note' -Steps @() `
    -OfferedFor @('hygServicesStopped') `
    -AvailableWhen { @(Get-LastStoppedServices).Count -gt 0 } `
    -DynamicItems { Get-StoppedServiceChoices -Services @(Get-LastStoppedServices) } `
    -StepsForItems { param($Chosen) Get-StoppedServiceSteps -Chosen $Chosen -Services @(Get-LastStoppedServices) } `
    -Summarize { param($Context, $Results) Get-StoppedServiceSummary -Context $Context }
