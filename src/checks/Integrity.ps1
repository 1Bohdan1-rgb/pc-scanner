<#
    REAL check: System files / component store (Full scan only). Read-only.
    Facts: Get-IntegrityFacts (Integrity.Collect.ps1).
      sys-1   Repair-WindowsImage -Online -CheckHealth: Healthy OK, Repairable Warning, NonRepairable Critical
#>

$script:IntegrityCommands = @{ Check = 'Repair-WindowsImage -Online -CheckHealth | Select-Object ImageHealthState, RestartNeeded' }

function ConvertTo-IntegrityResults {
    param([Parameter(Mandatory)]$Facts)
    $command = $script:IntegrityCommands.Check
    if (-not $Facts.State) {
        New-CheckFailedResult -CheckId 'integrity' -Id 'sys-1-error' -PartKey 'sys.part.store' -Message $Facts.Error -Command $command
        return
    }
    $key = switch ($Facts.State) { 'Healthy' { 'sysHealthy' } 'Repairable' { 'sysRepairable' } default { 'sysBroken' } }
    New-ScanResult -Id 'sys-1' -CheckId 'integrity' -Severity @{ sysHealthy = 'OK'; sysRepairable = 'Warning'; sysBroken = 'Critical' }[$key] `
        -TextKey $key -Command $command -TextArgs @{ state = Get-TextRef -Prefix 'sys.state' -Value $Facts.State }
}
