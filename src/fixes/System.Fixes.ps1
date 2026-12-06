<#
    ALLOWLIST - time and domain fixes. Texts: src\lang\*.json under fixes.<Id>.
#>

# Start-Service does nothing if w32time already runs; w32tm /resync then asks the time source now.
New-FixDefinition -Id 'syncTime' -Tier 'free' -Reversal noUndo -CheckId 'time' -Risk low -NeedsAdmin -BatchSafe `
    -ExpectedMs 5000 -TimeoutMs 60000 -RecheckDelayMs 1000 `
    -Steps @(
        @{ Cmdlet = 'Start-Service'; Parameters = @{ Name = 'w32time' } }
        @{ File = 'w32tm.exe'; Args = @('/resync') }
    ) `
    -OfferedFor @('timeOffsetWarn', 'timeOffsetBad')

# Group policy exists only on domain members (domain or hybrid joined): hidden everywhere else.
New-FixDefinition -Id 'refreshPolicy' -Tier 'pro' -Reversal noUndo -CheckId 'identity' -Risk low -NeedsAdmin -BatchSafe `
    -ExpectedMs 30000 -TimeoutMs 180000 `
    -Steps @(@{ File = 'gpupdate.exe'; Args = @('/force') }) `
    -OfferedFor @('joinDomain', 'joinHybrid', 'joinChannelBroken') -AnySeverity `
    -AvailableWhen { Test-PolicyAvailable }
