<#
    ALLOWLIST - printer fixes. Texts: src\lang\*.json under fixes.<Id>.
#>

# Stop the spooler (it holds the job files open), delete the waiting job files ONLY in
# C:\Windows\System32\spool\PRINTERS (Clear-SpoolFolder in Fix.Run.ps1), start the spooler again.
# The delete step is skipped if the spooler did not stop; the start step always runs.
# Needs your decision, never in "Fix all safe issues": the waiting documents are gone for good.
New-FixDefinition -Id 'clearPrintQueue' -Tier 'free' -Reversal deletes -CheckId 'printers' -Risk low -NeedsAdmin `
    -ExpectedMs 8000 -TimeoutMs 90000 -RecheckDelayMs 2000 -NoteKey 'fixes.clearPrintQueue.note' `
    -Steps @(
        @{ Cmdlet = 'Stop-Service'; Parameters = @{ Name = 'Spooler'; Force = $true } }
        @{ Action = 'Clear-SpoolFolder'; RequiresPrevious = $true }
        @{ Cmdlet = 'Start-Service'; Parameters = @{ Name = 'Spooler' } }
    ) `
    -OfferedFor @('prnJobsStuck')

# Only starts the spooler (deletes nothing). Needs your decision - it may have been stopped on purpose.
New-FixDefinition -Id 'startSpooler' -Tier 'free' -Reversal reversible -CheckId 'printers' -Risk low -NeedsAdmin `
    -ExpectedMs 5000 -TimeoutMs 60000 -RecheckDelayMs 2000 `
    -Steps @(@{ Cmdlet = 'Start-Service'; Parameters = @{ Name = 'Spooler' } }) `
    -OfferedFor @('prnSpoolerStopped', 'prnSpoolerStoppedVirtual')
