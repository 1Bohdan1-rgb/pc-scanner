<#
    ALLOWLIST - hardware fixes and tools (devices, stability, battery).
    Texts: src\lang\*.json under fixes.<Id>.
      Fix    pnputil re-detects devices, then the Drivers check runs again
      Open   only opens a Windows tool (no restore point, no re-check)
      App    starts something of PC Scanner that only reads: findDeviceDriver starts the Drivers step
      Report writes into PC Scanner's own reports\ folder - never to C:\ - and opens the file
      enableCrashDumps  memory dumps back on (CrashDumpEnabled = 7, automatic), own button on the "dumps off"
               card: a restart is needed, so never in "Fix all safe issues"; restore point + re-check as every Fix
      memoryTest opens Windows Memory Diagnostic, where the user chooses "Restart now" or "next start":
               needs your decision (restart), never in "Fix all safe issues" (BatchNeverFixes + category
               'hardware' on the never-list). PC Scanner itself never restarts the PC for it.
#>

New-FixDefinition -Id 'scanHardware' -Tier 'pro' -Reversal noUndo -CheckId 'drivers' -Risk low -NeedsAdmin -BatchSafe `
    -ExpectedMs 8000 -TimeoutMs 120000 -RecheckDelayMs 2000 `
    -Steps @(@{ File = 'pnputil.exe'; Args = @('/scan-devices') }) `
    -OfferedFor @('drvProblem', 'drvProblemMore')

New-FixDefinition -Id 'openDeviceManager' -Tier 'filler' -Kind Open -CheckId 'drivers' `
    -ExpectedMs 1500 -TimeoutMs 15000 `
    -Steps @(@{ File = 'mmc.exe'; Args = @('{system}\devmgmt.msc'); NoWait = $true }) `
    -OfferedFor @('drvProblem', 'drvProblemMore', 'hwDisplayBasic', 'hwDisplayError', 'hwUsbErrors')

# A driver for the device with an error (1.2): starts the Drivers step - the official Windows Update is asked which
# drivers it offers, and each device card then says what there is for it (DriverStep.ps1). Reads only (Kind App):
# no confirmation, nothing installed. Only while the step has not run for this scan, and only when it may start now.
New-FixDefinition -Id 'findDeviceDriver' -Tier 'filler' -Kind App -CheckId 'drivers' -AnySeverity `
    -Steps @() -AppAction { param($ResultId) Start-DriverStep } `
    -AvailableWhen { Test-DriverStepAllowed } `
    -OfferedWhen { param($Result) $script:DriverStep -and $script:DriverStep.State -eq 'idle' } `
    -OfferedFor @('drvProblem', 'drvProblemMore')

New-FixDefinition -Id 'openReliability' -Tier 'filler' -Kind Open -CheckId 'stability' `
    -ExpectedMs 1500 -TimeoutMs 15000 `
    -Steps @(@{ File = 'perfmon.exe'; Args = @('/rel'); NoWait = $true }) `
    -OfferedFor @('stabBsod', 'stabBsodOnce', 'stabShutdowns', 'stabDumps', 'hwWhea', 'hwWheaStream', 'hwWheaBurst', 'hwWheaCorrected', 'hwDiskErrors', 'hwDiskErrorsMild', 'hwDiskErrorsInfo')

# Dumps off: the next blue screen leaves no trace of its cause. One registry value; Windows applies it after a restart,
# so it needs your decision (NeedsReboot keeps it out of "Fix all safe issues").
New-FixDefinition -Id 'enableCrashDumps' -Tier 'pro' -Reversal reversible -CheckId 'stability' -Risk low -NeedsAdmin -NeedsReboot `
    -ExpectedMs 2000 -TimeoutMs 20000 -NoteKey 'fixes.enableCrashDumps.note' `
    -Steps @(@{ Action = 'Set-CrashDumpAuto' }) `
    -OfferedFor @('stabDumpsOff') `
    -AvailableWhen { Test-FixOfferedInLastScan -FixId 'enableCrashDumps' }

New-FixDefinition -Id 'batteryReport' -Tier 'free' -Kind Report -CheckId 'battery' `
    -ExpectedMs 3000 -TimeoutMs 60000 `
    -Steps @(@{ File = 'powercfg.exe'; Args = @('/batteryreport', '/output', '{reports}\battery-report-{date}.html') }) `
    -ReportFile '{reports}\battery-report-{date}.html' `
    -OfferedFor @('batHealthWorn', 'batHealthBad')

# Faulty RAM looks like "random" crashes: offered on every memory card (also OK / Info, so a technician can
# test after a crash). Windows' own window asks "Restart now" or "next start" - nothing restarts before that.
New-FixDefinition -Id 'memoryTest' -Tier 'filler' -Kind Open -CheckId 'hardware' -Risk medium -NeedsAdmin -NeedsReboot -AnySeverity `
    -ExpectedMs 2000 -TimeoutMs 15000 -NoteKey 'fixes.memoryTest.note' `
    -Steps @(@{ File = 'mdsched.exe'; Args = @(); NoWait = $true }) `
    -OfferedFor @('hwMemNone', 'hwMemOK', 'hwMemErrors', 'hwMemErrorsOld', 'hwMemAdvised')
