<#
    ALLOWLIST - System hygiene fixes (category 'hygiene'). Texts: src\lang\*.json under fixes.<Id>.
    Needs your decision: no -BatchSafe, and the category is on the batch never-list (Batch.ps1).

      startAutoService  you tick the services (nothing is ticked first); each one is started by
                        Start-StoppedAutoService, which checks right before that it is still automatic and stopped
      vendorServiceManual  vendor OC utilities of the last scan (thresholds.json vendorUtilities) only: startup to
                        Manual (Set-VendorServiceManual). Nothing is started, stopped or removed. Ticked, as it is
                        the recommended action; not offered while the card is "my setting"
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

function Get-VendorServiceChoices {
    param([object[]]$Services)
    foreach ($service in @($Services | Where-Object { $_ } | Sort-Object DisplayName)) {
        @{ Value = [string]$service.Name; IsChecked = $true
            Text = Get-Text -Key 'fixes.vendorServiceManual.item' -Arguments @{ name = [string]$service.DisplayName; utility = [string](Get-VendorUtilityName -Name $service.Name) } }
    }
}

# Only vendor utilities the last scan listed can be switched, whatever the choice dialog hands over.
function Get-VendorServiceSteps {
    param([string[]]$Chosen, [object[]]$Services)
    $known = @($Services | Where-Object { $_ } | ForEach-Object { [string]$_.Name })
    foreach ($name in @($Chosen | Where-Object { $known -contains $_ })) { @{ Item = $name; Action = 'Set-VendorServiceManual'; Arguments = @{ Name = $name } } }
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
New-FixDefinition -Id 'startAutoService' -Tier 'pro' -Reversal reversible -CheckId 'hygiene' -Risk medium -NeedsAdmin `
    -ExpectedMs 10000 -TimeoutMs 180000 -RecheckDelayMs 2000 -NoteKey 'fixes.startAutoService.note' -Steps @() `
    -OfferedFor @('hygServicesStopped') `
    -AvailableWhen { @(Get-LastStoppedServices).Count -gt 0 -and -not (Test-FindingInLastScan -TextKey 'hygServicesStopped' -Accepted) } `
    -DynamicItems { Get-StoppedServiceChoices -Services @(Get-LastStoppedServices) } `
    -StepsForItems { param($Chosen) Get-StoppedServiceSteps -Chosen $Chosen -Services @(Get-LastStoppedServices) } `
    -Summarize { param($Context, $Results) Get-StoppedServiceSummary -Context $Context }

New-FixDefinition -Id 'vendorServiceManual' -Tier 'pro' -Reversal reversible -CheckId 'hygiene' -Risk low -NeedsAdmin `
    -ExpectedMs 3000 -TimeoutMs 60000 -RecheckDelayMs 1000 -NoteKey 'fixes.vendorServiceManual.note' -Steps @() `
    -OfferedFor @('hygVendorUtility') -AnySeverity -StillKeys @('hygVendorUtility') `
    -OfferedWhen { param($Result) -not ($Result.TextKey -eq 'hygVendorUtility' -and $Result.PSObject.Properties['Acknowledged'] -and $Result.Acknowledged) } `
    -AvailableWhen { @(Get-LastVendorServices).Count -gt 0 -and (Test-FixOfferedInLastScan -FixId 'vendorServiceManual' -AnySeverity) } `
    -DynamicItems { Get-VendorServiceChoices -Services @(Get-LastVendorServices) } `
    -StepsForItems { param($Chosen) Get-VendorServiceSteps -Chosen $Chosen -Services @(Get-LastVendorServices) }
