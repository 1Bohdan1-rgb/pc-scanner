<#
    ALLOWLIST - hardware fixes and tools (devices, stability, battery).
    Texts: src\lang\*.json under fixes.<Id>.
      Fix    pnputil re-detects devices, then the Drivers check runs again
      Open   only opens a Windows tool (no restore point, no re-check)
      Report writes into PC Scanner's own reports\ folder - never to C:\ - and opens the file
      memoryTest opens Windows Memory Diagnostic, where the user chooses "Restart now" or "next start":
               needs your decision (restart), never in "Fix all safe issues" (BatchNeverFixes + category
               'hardware' on the never-list). PC Scanner itself never restarts the PC for it.
#>

New-FixDefinition -Id 'scanHardware' -CheckId 'drivers' -Risk low -NeedsAdmin -BatchSafe `
    -ExpectedMs 8000 -TimeoutMs 120000 -RecheckDelayMs 2000 `
    -Steps @(@{ File = 'pnputil.exe'; Args = @('/scan-devices') }) `
    -OfferedFor @('drvProblem')

New-FixDefinition -Id 'openDeviceManager' -Kind Open -CheckId 'drivers' `
    -ExpectedMs 1500 -TimeoutMs 15000 `
    -Steps @(@{ File = 'mmc.exe'; Args = @('{system}\devmgmt.msc'); NoWait = $true }) `
    -OfferedFor @('drvProblem', 'hwDisplayBasic', 'hwDisplayError', 'hwUsbErrors')

New-FixDefinition -Id 'openReliability' -Kind Open -CheckId 'stability' `
    -ExpectedMs 1500 -TimeoutMs 15000 `
    -Steps @(@{ File = 'perfmon.exe'; Args = @('/rel'); NoWait = $true }) `
    -OfferedFor @('stabBsod', 'stabBsodOnce', 'stabShutdowns', 'stabDumps', 'hwWhea', 'hwDiskErrors')

New-FixDefinition -Id 'batteryReport' -Kind Report -CheckId 'battery' `
    -ExpectedMs 3000 -TimeoutMs 60000 `
    -Steps @(@{ File = 'powercfg.exe'; Args = @('/batteryreport', '/output', '{reports}\battery-report-{date}.html') }) `
    -ReportFile '{reports}\battery-report-{date}.html' `
    -OfferedFor @('batHealthWorn', 'batHealthBad')

# Faulty RAM looks like "random" crashes: offered on every memory card (also OK / Info, so a technician can
# test after a crash). Windows' own window asks "Restart now" or "next start" - nothing restarts before that.
New-FixDefinition -Id 'memoryTest' -Kind Open -CheckId 'hardware' -Risk medium -NeedsAdmin -NeedsReboot -AnySeverity `
    -ExpectedMs 2000 -TimeoutMs 15000 -NoteKey 'fixes.memoryTest.note' `
    -Steps @(@{ File = 'mdsched.exe'; Args = @(); NoWait = $true }) `
    -OfferedFor @('hwMemNone', 'hwMemOK', 'hwMemErrors', 'hwMemAdvised')
