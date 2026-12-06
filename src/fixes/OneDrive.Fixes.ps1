<#
    ALLOWLIST - OneDrive fixes (category 'onedrive'). Texts: src\lang\*.json under fixes.<Id>.
    BOTH need your decision: neither has -BatchSafe, and the category is on the batch never-list (Batch.ps1).
    OneDrive is closed and started as the user signed in at the screen (Start-AsSignedInUser in Fix.Run.ps1),
    never as the administrator PC Scanner may be elevated as. No file is deleted.

      restartOneDrive  OneDrive.exe /shutdown, then OneDrive.exe /background (just starts it when it was not running)
      resetOneDrive    OneDrive.exe /reset: its sync settings are reset and every file is checked again (full re-sync,
                       can take hours); it is started again when it does not start by itself
#>

New-FixDefinition -Id 'restartOneDrive' -Tier 'free' -Reversal noUndo -CheckId 'onedrive' -Risk low -NeedsAdmin `
    -ExpectedMs 15000 -TimeoutMs 90000 -RecheckDelayMs 3000 `
    -Steps @(@{ Action = 'Restart-OneDrive' }) `
    -OfferedFor @('odRunning', 'odNotRunning', 'odPersonalOnly', 'odSyncSigns', 'odSyncConflicts') -AnySeverity `
    -AvailableWhen { Test-FixOfferedInLastScan -FixId 'restartOneDrive' -AnySeverity } `
    -OfferedWhen { param($Result) -not ($Result.TextKey -in 'odNotRunning', 'odPersonalOnly' -and $Result.PSObject.Properties['Acknowledged'] -and $Result.Acknowledged) } `
    -StillKeys @('odNotRunning') `
    -NoteKey 'fixes.restartOneDrive.note'

New-FixDefinition -Id 'resetOneDrive' -Tier 'pro' -Reversal removes -CheckId 'onedrive' -Risk medium -NeedsAdmin `
    -ExpectedMs 60000 -TimeoutMs 180000 -RecheckDelayMs 5000 `
    -Steps @(@{ Action = 'Reset-OneDrive' }) `
    -OfferedFor @('odSyncSigns', 'odSyncFolderMissing') `
    -StillKeys @('odNotRunning') `
    -AvailableWhen { Test-FixOfferedInLastScan -FixId 'resetOneDrive' } `
    -NoteKey 'fixes.resetOneDrive.note' -StillExplainKey 'fixes.resetOneDrive.still'
