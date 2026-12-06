<#
    OPT-IN INTEGRATION TEST - it REALLY changes the driver of a real device. Only on a throwaway VM with a snapshot.

    Never part of the normal Pester run, in three ways:
      - the file is not named *.Tests.ps1 and lives in tests\vm: Invoke-Pester on tests\ (RunTests.bat) does not find it;
      - tests\Run-Tests.ps1 also excludes the tag VmDriverSwap;
      - here, before anything is read or changed: not a virtual machine, not Administrator, or not asked for with
        PCSCANNER_VM_DRIVER_SWAP=yes -> every test is SKIPPED with the reason, and no driver is touched.

    Run on the VM (PowerShell as Administrator, in the copy of the repository):
      $env:PCSCANNER_VM_DRIVER_SWAP = 'yes'
      Invoke-Pester -Script .\tests\vm\VmDriverSwap.Integration.ps1 -Tag VmDriverSwap
      optional: $env:PCSCANNER_VM_DRIVER_DEVICE = '<part of the device name>' to pick the device

    What it does - the same code the paid install runs after Windows Update installed a driver (Fix.Run.ps1:
    Get-StepDeviceState, Get-StepDriverStore, Wait-StepDeviceSettled, Undo-StepDriverInstall, Invoke-StepPnputil),
    on a REAL swap. Windows Update offers no drivers for virtual hardware, so the "new driver" is a third-party driver
    package the VM already has (e.g. VirtualBox Guest Additions, VMware Tools), taken off its device and put back:
      0. the device: working, uses a third-party package (oem*.inf) no other device uses, of a class that does not
         carry the disk, the network, the screen or the input; the package is exported to a temporary folder
      1. the package is taken off the device and out of the store (pnputil /delete-driver /uninstall): the device is now
         as before a driver install (an error such as code 28, or a fallback driver)
      2. FAIL-CLOSED: a real restore point that was not created (Windows' 24 h limit, or System Protection off) goes
         into the app's real Complete-RestorePoint for installDeviceDriver: the install must not start, the device
         must stay without the driver
      3. "install": pnputil /add-driver /install of the exported package - a new package in the store, on the device
      4. verify: Wait-StepDeviceSettled reads the device until it works -> must be code 0 on the new package
      5. ROLLBACK: Undo-StepDriverInstall takes exactly that new package back -> the device is off it, the store too
      6. a package that was in the store before is never taken back (the guard on a real package)
      always at the end: the package is added and installed again, so the device is as it was (only its oem number
      may differ); the temporary folder is removed.
    No Hardware ID or Device ID is printed: the device is named by its friendly name and class.
#>
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
$ErrorActionPreference = 'Continue'

# The classes a driver may be taken off for this test: none carries the disk, the network, the screen or the input.
$script:VmSwapClasses = @('MEDIA', 'SYSTEM', 'PORTS', 'SOFTWAREDEVICE', 'SENSOR', 'BLUETOOTH', 'BIOMETRIC', 'EXTENSION', 'SOFTWARECOMPONENT', 'PRINTER')

# '' = this machine may run the test; otherwise why not (said in the skipped test). Nothing is changed here.
function Get-VmSwapHostProblem {
    if ($env:PCSCANNER_VM_DRIVER_SWAP -ne 'yes') { return 'not asked for: set PCSCANNER_VM_DRIVER_SWAP=yes on a throwaway VM to run it (it changes a real driver)' }
    $system = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
    $bios = Get-CimInstance -ClassName Win32_BIOS -ErrorAction SilentlyContinue
    $text = '{0} {1} {2} {3}' -f $system.Manufacturer, $system.Model, $bios.Manufacturer, $bios.SMBIOSBIOSVersion
    if ($text -notmatch '(?i)VMware|VirtualBox|innotek|Virtual Machine|KVM|QEMU|Xen|Parallels|Bochs') {
        return ('not a virtual machine ({0} / {1}): this test changes a real driver, so it runs only on a throwaway VM' -f $system.Manufacturer, $system.Model)
    }
    $principal = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { return 'not Administrator: changing a driver needs it' }
    ''
}

# The device to swap: working, on a third-party package only it uses, of an allowed class. $null = none on this VM.
function Find-VmSwapDevice {
    $drivers = @(Get-CimInstance -ClassName Win32_PnPSignedDriver -ErrorAction SilentlyContinue | Where-Object { $_.InfName -match '^oem\d+\.inf$' -and $_.DeviceID })
    $byInf = $drivers | Group-Object { ([string]$_.InfName).ToLowerInvariant() }
    $candidates = foreach ($group in $byInf) {
        if ($group.Count -ne 1) { continue }                     # another device uses it too: never taken off
        $d = $group.Group[0]
        $class = ([string]$d.DeviceClass).ToUpperInvariant()
        if ($script:VmSwapClasses -notcontains $class) { continue }
        if ($env:PCSCANNER_VM_DRIVER_DEVICE -and [string]$d.DeviceName -notlike "*$($env:PCSCANNER_VM_DRIVER_DEVICE)*") { continue }
        $card = Get-StepCardKey -DeviceId ([string]$d.DeviceID)
        $state = Get-StepDeviceState -CardId $card
        if (-not $state -or $state.Code -ne 0) { continue }
        [pscustomobject]@{ CardId = $card; Name = [string]$d.DeviceName; Class = $class; InfName = ([string]$d.InfName).ToLowerInvariant(); OriginalInf = ''
            Rank = [array]::IndexOf($script:VmSwapClasses, $class) }
    }
    @($candidates | Sort-Object Rank)[0]
}

# pnputil, the same way the app calls it (Invoke-StepPnputil), written out.
function Invoke-VmSwapPnputil {
    param([string[]]$Arguments)
    $run = Invoke-StepPnputil -Arguments $Arguments
    Write-Host ('    pnputil {0} -> exit code {1}' -f ($Arguments -join ' '), $run.ExitCode)
    $run
}

Describe 'VM driver swap (opt-in, a real driver on a throwaway VM): verify and roll back on a real swap' -Tags 'VmDriverSwap' {
    $problem = Get-VmSwapHostProblem
    if ($problem) {
        Write-Warning "VmDriverSwap skipped: $problem. No driver was touched."
        It "skipped: $problem" -Skip { }
        return
    }
    $device = Find-VmSwapDevice
    if (-not $device) {
        $why = 'no working device on a third-party driver package of its own, of a class this test may touch (install the VM''s guest tools, e.g. VirtualBox Guest Additions or VMware Tools, or pick one with PCSCANNER_VM_DRIVER_DEVICE)'
        Write-Warning "VmDriverSwap skipped: $why. No driver was touched."
        It "skipped: $why" -Skip { }
        return
    }
    Write-Host ("  device: {0} [class {1}, package {2}]" -f $device.Name, $device.Class, $device.InfName)
    $folder = Join-Path $env:TEMP ('PCScanner-vmswap-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $global:VmSwap = @{ Device = $device; Folder = $folder; Inf = $null; Before = $null; StoreBefore = @(); After = $null; NewInf = $null; Ready = $false }
    try {
        It '0. the package is exported, so the device can always get it back' {
            $run = Invoke-VmSwapPnputil -Arguments @('/export-driver', $device.InfName, $folder)
            $run.ExitCode | Should Be 0
            $inf = @(Get-ChildItem -LiteralPath $folder -Filter '*.inf' -File -Recurse)[0]
            $inf | Should Not BeNullOrEmpty
            $global:VmSwap.Inf = $inf.FullName
        }
        It '1. the package is taken off the device: now as before a driver install' {
            $global:VmSwap.Inf | Should Not BeNullOrEmpty
            $run = Invoke-VmSwapPnputil -Arguments @('/delete-driver', $device.InfName, '/uninstall', '/force')
            $run.ExitCode | Should Be 0
            $before = Get-StepDeviceState -CardId $device.CardId
            $before | Should Not BeNullOrEmpty
            $before.InfName | Should Not Be $device.InfName
            (Get-StepDriverStore) -contains $device.InfName | Should Be $false
            Write-Host ("    before: code {0}, driver '{1}'" -f $before.Code, $before.InfName)
            $global:VmSwap.Before = $before
            $global:VmSwap.StoreBefore = @(Get-StepDriverStore)
            $global:VmSwap.Ready = $true
        }
        Context '2. fail-closed: a restore point that was not created - the install does not start' {
            Mock Show-ConfirmDialog { $false }                   # "Not now" to turning System Protection on
            Mock Complete-FixFlow { $global:VmSwapOutcome = $OutcomeKey }
            Mock Set-ToolsResult { }
            Mock Write-ActionLog { }
            # the install, if it ever started: the real one of this test (the package back on the device)
            Mock Start-FixRun { [void](Invoke-StepPnputil -Arguments @('/add-driver', $global:VmSwap.Inf, '/install')) }
            It 'a real restore point that Windows did not create -> Complete-RestorePoint stops, the device stays without the driver' {
                $global:VmSwap.Ready | Should Be $true
                $point = New-RestorePoint -Description 'PC Scanner VM driver swap test'
                if ($point.Created) { $point = New-RestorePoint -Description 'PC Scanner VM driver swap test (2)' }          # within 24 h: Windows refuses
                Write-Host ("    restore point: created {0}, 24 h limit {1}, System Protection {2}, error '{3}'" -f $point.Created, $point.LimitHit, $point.Protection, $point.Error)
                if ($point.Created) { Set-TestInconclusive -Message 'Windows created two restore points in a row (its 24 h limit is off on this VM): a refused one could not be made' ; return }
                $script:RestorePointHandled = $false; $script:RestorePointStatus = $null
                $global:VmSwapOutcome = $null
                Complete-RestorePoint -Output $point -Context @{ Fix = $script:FixRegistry['installDeviceDriver']; ResultId = $device.CardId; Command = 'Install-DeviceDriver'; Started = (Get-Date) }
                Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It
                $global:VmSwapOutcome | Should Be 'noRestorePoint'
                $now = Get-StepDeviceState -CardId $device.CardId
                $now.InfName | Should Be $global:VmSwap.Before.InfName
                @(Get-StepDriverStore).Count | Should Be $global:VmSwap.StoreBefore.Count
            }
        }
        It '3-4. "install" the package, then verify on the real device: it works, on the new package' {
            $global:VmSwap.Ready | Should Be $true
            $run = Invoke-VmSwapPnputil -Arguments @('/add-driver', $global:VmSwap.Inf, '/install')
            if ($run.ExitCode -eq 3010) { Set-TestInconclusive -Message 'Windows asks for a restart to finish the driver: verify after it'; return }
            $run.ExitCode | Should Be 0
            $after = Wait-StepDeviceSettled -CardId $device.CardId -Seconds 60
            $after | Should Not BeNullOrEmpty
            Write-Host ("    after: code {0}, driver '{1}'" -f $after.Code, $after.InfName)
            $after.Code | Should Be 0
            $after.InfName | Should Match '^oem\d+\.inf$'
            $global:VmSwap.StoreBefore -contains $after.InfName | Should Be $false          # a package new in the store
            $global:VmSwap.After = $after
            $global:VmSwap.NewInf = $after.InfName
        }
        It '5. roll back: exactly the new package is taken off the device and out of the store' {
            $global:VmSwap.NewInf | Should Not BeNullOrEmpty
            $undo = Undo-StepDriverInstall -CardId $device.CardId -Before $global:VmSwap.Before -After $global:VmSwap.After -StoreBefore $global:VmSwap.StoreBefore
            Write-Host ("    rolled back: {0}  {1}" -f $undo.RolledBack, $undo.Error)
            $undo.RolledBack | Should Be $true
            $now = Get-StepDeviceState -CardId $device.CardId
            $now.InfName | Should Not Be $global:VmSwap.NewInf
            $now.InfName | Should Be $global:VmSwap.Before.InfName
            (Get-StepDriverStore) -contains $global:VmSwap.NewInf | Should Be $false
        }
        It '6. a package that was in the store before is never taken back' {
            $global:VmSwap.Ready | Should Be $true
            $run = Invoke-VmSwapPnputil -Arguments @('/add-driver', $global:VmSwap.Inf, '/install')
            if ($run.ExitCode -eq 3010) { Set-TestInconclusive -Message 'Windows asks for a restart'; return }
            $on = Wait-StepDeviceSettled -CardId $device.CardId -Seconds 60
            $on.InfName | Should Match '^oem\d+\.inf$'
            $undo = Undo-StepDriverInstall -CardId $device.CardId -Before $global:VmSwap.Before -After $on -StoreBefore @(Get-StepDriverStore)
            $undo.RolledBack | Should Be $false
            $undo.Error | Should Match 'in the driver store before'
            (Get-StepDeviceState -CardId $device.CardId).InfName | Should Be $on.InfName          # untouched
        }
    }
    finally {
        # the device as it was: on its package, working - whatever happened above
        if ($global:VmSwap.Inf) {
            $now = Get-StepDeviceState -CardId $device.CardId
            if (-not $now -or $now.InfName -notmatch '^oem\d+\.inf$' -or (Get-StepDriverStore) -notcontains $now.InfName) {
                Write-Host '  cleanup: the package goes back on the device'
                [void](Invoke-VmSwapPnputil -Arguments @('/add-driver', $global:VmSwap.Inf, '/install'))
            }
            $end = Get-StepDeviceState -CardId $device.CardId
            Write-Host ("  end: code {0}, driver '{1}' (at the start: code 0, '{2}')" -f $end.Code, $end.InfName, $device.InfName)
        }
        Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
        $script:RestorePointHandled = $false; $script:RestorePointStatus = $null
    }
}
