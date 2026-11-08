<#
    ALLOWLIST - Defender and Windows Update fixes. Only what is defined here can ever be run.
    Texts: src\lang\*.json under fixes.<Id> (title, short, what; plus note / blocked where used).
    Windows updates are never installed by PC Scanner: there is deliberately no fix for that.
#>

New-FixDefinition -Id 'defenderSignatures' -CheckId 'defender' -Risk low -NeedsAdmin -BatchSafe `
    -ExpectedMs 30000 -TimeoutMs 300000 `
    -Steps @(@{ Cmdlet = 'Update-MpSignature'; Parameters = @{} }) `
    -OfferedFor @('defSigOld', 'defSigVeryOld')

New-FixDefinition -Id 'defenderQuickScan' -CheckId 'defender' -Risk low -NeedsAdmin -BatchSafe `
    -ExpectedMs 240000 -TimeoutMs 1800000 `
    -Steps @(@{ Cmdlet = 'Start-MpScan'; Parameters = @{ ScanType = 'QuickScan' } }) `
    -OfferedFor @('defScanOld', 'defScanNever')

# "Threats found in the last 30 days" is HISTORY: no scan or other fix changes it, so it gets no fix (and is never in
# "Fix all safe issues"), only a way to read it - Windows Security > Protection history. Opens a window, changes nothing.
# -AnySeverity: also on the Info card (every threat removed). defThreats is never an OK card, so nothing else changes.
New-FixDefinition -Id 'openProtectionHistory' -Kind Open -CheckId 'defender' -AnySeverity -ExpectedMs 1500 -TimeoutMs 15000 `
    -Steps @(@{ Action = 'Open-WindowsSecurityPage'; Arguments = @{ Page = 'threathistory' } }) `
    -OfferedFor @('defThreats')

# Tamper protection or a policy can refuse this - or accept it and change nothing. The re-check
# shows the truth; if it is still off, StillExplainKey tells the user why and where to change it.
New-FixDefinition -Id 'defenderRealtime' -CheckId 'defender' -Risk low -NeedsAdmin -BatchSafe `
    -ExpectedMs 5000 -TimeoutMs 60000 `
    -Steps @(@{ Cmdlet = 'Set-MpPreference'; Parameters = @{ DisableRealtimeMonitoring = $false } }) `
    -OfferedFor @('defRealtimeOff') `
    -NoteKey 'fixes.defenderRealtime.note' -StillExplainKey 'fixes.defenderRealtime.blocked'

New-FixDefinition -Id 'restartWuService' -CheckId 'updates' -Risk low -NeedsAdmin -BatchSafe `
    -ExpectedMs 8000 -TimeoutMs 90000 `
    -Steps @(@{ Cmdlet = 'Restart-Service'; Parameters = @{ Name = 'wuauserv' } }) `
    -OfferedFor @('wuLastOld', 'wuLastVeryOld') `
    -StillExplainKey 'fixes.restartWuService.blocked'
