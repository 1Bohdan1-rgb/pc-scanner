. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')

<#
    The paid driver install from start to end, with a MOCKED Windows Update Agent and a simulated device: search ->
    restore point -> download -> install -> the device read again -> the driver taken back when it did not help.
    Nothing here reaches Windows Update, a restore point, pnputil or a real device: every one of them is a mock that
    writes what it was asked into $global:FlowEvents, in order. Runs anywhere, also in the full Pester run.

    The device: $global:FlowDevice (its error code and the driver package it uses). The mocked installer gives it the
    new package (oem42.inf) and the code the scenario says ($global:FlowAfterCode); the mocked pnputil takes it back.
    The real VM test of the same pieces: tests\vm\VmDriverSwap.Integration.ps1 (opt-in, never in this run).
#>

$global:FlowUpdateId = '44444444-4444-4444-4444-444444444444'
$global:FlowCard = 'drv-0123456789'
$global:FlowHardwareIds = @('PCI\VEN_10EC&DEV_525A&SUBSYS_08551028&REV_01', 'PCI\VEN_10EC&DEV_525A')

# A mocked Microsoft.Update.Session: one driver offered for the device's own Hardware ID; every call is an event.
function New-FlowWua {
    param([int]$InstallCode = 2, [bool]$Reboot = $false)
    $update = [pscustomobject]@{ Title = 'Realtek - Extension - 10.0.1'; Identity = [pscustomobject]@{ UpdateID = $global:FlowUpdateId }; EulaAccepted = $true
        IsDownloaded = $false; DriverHardwareID = 'PCI\VEN_10EC&DEV_525A'; DriverClass = 'Extension' }
    $state = @{ Offered = @($update); InstallCode = $InstallCode; Reboot = $Reboot }
    $session = [pscustomobject]@{ ClientApplicationID = $null; State = $state }
    $session | Add-Member -MemberType ScriptMethod -Name CreateUpdateSearcher -Value {
        $s = [pscustomobject]@{ State = $this.State }
        $s | Add-Member -MemberType ScriptMethod -Name Search -Value { param($Criteria) [void]$global:FlowEvents.Add('wua:search'); [pscustomobject]@{ ResultCode = 2; Updates = $this.State.Offered } }
        $s
    }
    $session | Add-Member -MemberType ScriptMethod -Name CreateUpdateDownloader -Value {
        $d = [pscustomobject]@{ Updates = $null }
        $d | Add-Member -MemberType ScriptMethod -Name Download -Value { [void]$global:FlowEvents.Add('wua:download'); foreach ($u in @($this.Updates)) { $u.IsDownloaded = $true }; [pscustomobject]@{ ResultCode = 2 } }
        $d
    }
    $session | Add-Member -MemberType ScriptMethod -Name CreateUpdateInstaller -Value {
        $i = [pscustomobject]@{ State = $this.State; Updates = $null }
        $i | Add-Member -MemberType ScriptMethod -Name Install -Value {
            [void]$global:FlowEvents.Add('wua:install')
            if ($this.State.InstallCode -eq 2) { $global:FlowDevice.InfName = 'oem42.inf'; $global:FlowDevice.Code = $global:FlowAfterCode }
            $one = [pscustomobject]@{ ResultCode = $this.State.InstallCode; RebootRequired = $this.State.Reboot; HResult = 0 }
            $r = [pscustomobject]@{ ResultCode = $this.State.InstallCode; RebootRequired = $this.State.Reboot; One = $one }
            $r | Add-Member -MemberType ScriptMethod -Name GetUpdateResult -Value { param($Index) $this.One }
            $r
        }
        $i
    }
    $session
}

# A scenario: the device before (code 28, driver package oem3.inf or none), what the install leaves it with, what
# pnputil does, the third-party packages already in the store.
function Set-FlowScenario {
    param([int]$AfterCode = 0, [string]$InfBefore = 'oem3.inf', [string[]]$Store = @('oem1.inf', 'oem3.inf'), [int]$PnputilExit = 0, [bool]$PnputilWorks = $true,
        [int]$InstallCode = 2, [bool]$Reboot = $false)
    $global:FlowEvents = New-Object Collections.ArrayList
    $global:FlowDevice = @{ Code = 28; InfName = $InfBefore; Present = $true }
    $global:FlowInfBefore = $InfBefore
    $global:FlowAfterCode = $AfterCode
    $global:FlowStore = @($Store)
    $global:FlowPnputilExit = $PnputilExit
    $global:FlowPnputilWorks = $PnputilWorks
    $global:FlowWua = New-FlowWua -InstallCode $InstallCode -Reboot $Reboot
    $script:StepData = $null
}

# the mocks: the Agent, the device, the driver store, pnputil (bodies see only globals: a Pester 3 mock runs elsewhere)
$setUpMocks = {
    Mock Test-SafeDriverInstallLive { $true }      # the step switched on, as in the release (the tests' default is off)
    Mock New-WuSession { $global:FlowWua }
    Mock New-WuUpdateCollection { , (New-Object Collections.ArrayList) }
    Mock Get-StepErrorDevices {
        [void]$global:FlowEvents.Add('device:errors')
        if ($global:FlowDevice.Code -ne 0) { [pscustomobject]@{ CardId = $global:FlowCard; HardwareIds = $global:FlowHardwareIds; Class = 'MTD'; Code = $global:FlowDevice.Code; Present = $true } }
    }
    Mock Get-StepDeviceState {
        [void]$global:FlowEvents.Add('device:read')
        if ($CardId -eq $global:FlowCard) { [pscustomobject]@{ Code = $global:FlowDevice.Code; Present = $true; InfName = $global:FlowDevice.InfName; Version = '' } }
    }
    Mock Get-StepDriverStore { [void]$global:FlowEvents.Add('store:read'); $global:FlowStore }
    Mock Invoke-StepPnputil {
        [void]$global:FlowEvents.Add('pnputil:' + (@($Arguments) -join ' '))
        if ($global:FlowPnputilWorks) { $global:FlowDevice.InfName = $global:FlowInfBefore; $global:FlowDevice.Code = 28 }
        [pscustomobject]@{ ExitCode = $global:FlowPnputilExit; Output = '' }
    }
    Mock Start-Sleep { }
}

# the summary the person reads, from the step's data and the re-check's device card
function Get-FlowSummary {
    param([bool]$StillCard = $true)
    $step = [pscustomobject]@{ Item = $global:FlowUpdateId; Error = $null; TimedOut = $false; Skipped = $false; Data = $script:StepData }
    $context = @{ Run = [pscustomobject]@{ Steps = @($step); Success = $true }; Chosen = @($global:FlowUpdateId); DriverNames = @{ $global:FlowUpdateId = 'Realtek Card Reader' }
        ResultId = $global:FlowCard; DeviceDisplay = $false }
    $results = if ($StillCard) { @([pscustomobject]@{ Id = $global:FlowCard; TextKey = 'drvProblem'; Severity = 'Warning'; TextArgs = @{ name = 'Realtek Card Reader'; code = 28 } }) }
    else { @([pscustomobject]@{ Id = 'drivers'; TextKey = 'drvOk'; Severity = 'OK'; TextArgs = @{} }) }
    Get-DeviceDriverInstallSummary -Context $context -Results $results
}

Describe 'Driver install flow (mocked WUA): (a) installed, the device works - no rollback' {
    $saved = @{ View = $script:ViewOnlyMode; Data = $script:StepData; Settle = $script:DeviceSettleSeconds }
    $script:ViewOnlyMode = $false; $script:DeviceSettleSeconds = 0
    . $setUpMocks
    try {
        It 'search -> download -> install -> the device read again: works, nothing taken back' {
            Set-FlowScenario -AfterCode 0
            $out = Install-DeviceDriver -UpdateId $global:FlowUpdateId -CardId $global:FlowCard
            $out | Should Match '^Installed: Realtek - Extension - 10\.0\.1\. The device works now'
            $script:StepData.Installed | Should Be $true
            $script:StepData.Verified | Should Be 'fixed'
            $script:StepData.CodeAfter | Should Be 0
            $script:StepData.RolledBack | Should Be $false
            $script:StepData.Stage | Should Be 'done'
            $events = @($global:FlowEvents)
            ($events -join ',') | Should Be 'device:errors,wua:search,device:read,store:read,wua:download,wua:install,device:read'
            @($events | Where-Object { $_ -like 'pnputil:*' }).Count | Should Be 0
            $global:FlowDevice.InfName | Should Be 'oem42.inf'
        }
        It 'the person reads "fixed", no rollback note' {
            Set-FlowScenario -AfterCode 0
            [void](Install-DeviceDriver -UpdateId $global:FlowUpdateId -CardId $global:FlowCard)
            $s = Get-FlowSummary -StillCard $false
            $s.Key | Should Be 'fixes.installDeviceDriver.result.fixed'
            $s.Notes -contains 'fixes.installDeviceDriver.rollbackFailed' | Should Be $false
        }
        It 'a device that needs a moment: read again until it works, within the time allowed' {
            Set-FlowScenario -AfterCode 28
            $global:FlowReads = 0
            Mock Get-StepDeviceState {
                [void]$global:FlowEvents.Add('device:read'); $global:FlowReads++
                $code = if ($global:FlowReads -ge 4) { 0 } else { $global:FlowDevice.Code }
                [pscustomobject]@{ Code = $code; Present = $true; InfName = $global:FlowDevice.InfName; Version = '' }
            }
            $script:DeviceSettleSeconds = 600
            try { [void](Install-DeviceDriver -UpdateId $global:FlowUpdateId -CardId $global:FlowCard) }
            finally { $script:DeviceSettleSeconds = 0 }
            $script:StepData.Verified | Should Be 'fixed'
            Assert-MockCalled Start-Sleep -Times 2 -Exactly -Scope It
            @($global:FlowEvents | Where-Object { $_ -like 'pnputil:*' }).Count | Should Be 0
        }
        It 'Windows asks for a restart: not read again, nothing taken back (only the restart tells)' {
            Set-FlowScenario -AfterCode 28 -Reboot $true
            $out = Install-DeviceDriver -UpdateId $global:FlowUpdateId -CardId $global:FlowCard
            $out | Should Match 'does not restart by itself'
            $script:StepData.Verified | Should Be 'restart'
            @($global:FlowEvents | Where-Object { $_ -like 'pnputil:*' }).Count | Should Be 0
            (Get-FlowSummary).Key | Should Be 'fixes.installDeviceDriver.result.restart'
        }
    }
    finally { $script:ViewOnlyMode = $saved.View; $script:StepData = $saved.Data; $script:DeviceSettleSeconds = $saved.Settle }
}

Describe 'Driver install flow (mocked WUA): (b) installed, the device still fails - the driver is taken back' {
    $saved = @{ View = $script:ViewOnlyMode; Data = $script:StepData; Settle = $script:DeviceSettleSeconds }
    $script:ViewOnlyMode = $false; $script:DeviceSettleSeconds = 0
    . $setUpMocks
    try {
        It 'still an error after the install: exactly the new package is removed, the device has its old driver back' {
            Set-FlowScenario -AfterCode 28
            $out = Install-DeviceDriver -UpdateId $global:FlowUpdateId -CardId $global:FlowCard
            $out | Should Match 'still reported error code 28: the driver was taken back'
            $script:StepData.Installed | Should Be $true
            $script:StepData.Verified | Should Be 'still'
            $script:StepData.CodeAfter | Should Be 28
            $script:StepData.RolledBack | Should Be $true
            $script:StepData.RollbackError | Should Be $null
            $events = @($global:FlowEvents)
            ($events -join ',') | Should Be 'device:errors,wua:search,device:read,store:read,wua:download,wua:install,device:read,pnputil:/delete-driver oem42.inf /uninstall /force,device:read'
            $global:FlowDevice.InfName | Should Be 'oem3.inf'          # its driver from before
        }
        It 'the person reads "taken back", what next - and no "go back" promise (it already is back)' {
            Set-FlowScenario -AfterCode 28
            [void](Install-DeviceDriver -UpdateId $global:FlowUpdateId -CardId $global:FlowCard)
            $s = Get-FlowSummary
            $s.Key | Should Be 'fixes.installDeviceDriver.result.rolledBack'
            $s.Notes -contains 'fixes.installDeviceDriver.stillNext' | Should Be $true
            $s.Notes -contains 'fixes.installDeviceDriver.rollback' | Should Be $false
            $s.Log | Should Match 'the driver was taken back'
            foreach ($lang in 'en', 'uk') {
                Set-Language -Code $lang
                try {
                    $text = Get-Text -Key $s.Key -Arguments $s.Arguments
                    $text | Should Match 'Realtek Card Reader'
                    $text | Should Not Match '\{\w+\}'
                }
                finally { Set-Language -Code 'en' }
            }
        }
        It 'a device with no driver before (code 28): the new package is removed, it is back to none' {
            Set-FlowScenario -AfterCode 28 -InfBefore ''
            [void](Install-DeviceDriver -UpdateId $global:FlowUpdateId -CardId $global:FlowCard)
            $script:StepData.RolledBack | Should Be $true
            @($global:FlowEvents) -contains 'pnputil:/delete-driver oem42.inf /uninstall /force' | Should Be $true
        }
        It 'the package was already in the store before (other devices may use it): never removed, the restore point is the way back' {
            Set-FlowScenario -AfterCode 28 -Store @('oem3.inf', 'oem42.inf')
            $out = Install-DeviceDriver -UpdateId $global:FlowUpdateId -CardId $global:FlowCard
            $script:StepData.RolledBack | Should Be $false
            $script:StepData.RollbackError | Should Match 'in the driver store before'
            @($global:FlowEvents | Where-Object { $_ -like 'pnputil:*' }).Count | Should Be 0
            $out | Should Match 'could not be taken back by itself.*restore point is the way back'
            $s = Get-FlowSummary
            $s.Key | Should Be 'fixes.installDeviceDriver.result.still'
            $s.Notes -contains 'fixes.installDeviceDriver.rollbackFailed' | Should Be $true
            $s.Notes -contains 'fixes.installDeviceDriver.rollback' | Should Be $true
        }
        It 'pnputil could not remove it: not claimed as taken back' {
            Set-FlowScenario -AfterCode 28 -PnputilExit 5 -PnputilWorks $false
            [void](Install-DeviceDriver -UpdateId $global:FlowUpdateId -CardId $global:FlowCard)
            $script:StepData.RolledBack | Should Be $false
            $script:StepData.RollbackError | Should Match 'could not remove oem42\.inf \(exit code 5\)'
        }
        It 'the device still on the same driver as before (Windows kept the old one): nothing to take back' {
            Set-FlowScenario -AfterCode 28
            $global:FlowWua.State.Offered[0] | Out-Null
            Mock Get-StepDeviceState { [void]$global:FlowEvents.Add('device:read'); [pscustomobject]@{ Code = 28; Present = $true; InfName = 'oem3.inf'; Version = '' } }
            [void](Install-DeviceDriver -UpdateId $global:FlowUpdateId -CardId $global:FlowCard)
            $script:StepData.RolledBack | Should Be $false
            $script:StepData.RollbackError | Should Match 'still uses the driver it had'
            @($global:FlowEvents | Where-Object { $_ -like 'pnputil:*' }).Count | Should Be 0
        }
        It 'the install itself failed: nothing read again, nothing taken back' {
            Set-FlowScenario -AfterCode 28 -InstallCode 4
            { Install-DeviceDriver -UpdateId $global:FlowUpdateId -CardId $global:FlowCard } | Should Throw 'The driver stays as it was'
            @($global:FlowEvents | Where-Object { $_ -like 'pnputil:*' }).Count | Should Be 0
            $script:StepData.Verified | Should Be $null
        }
        It 'no hardware ID or Device ID in what it says or keeps' {
            Set-FlowScenario -AfterCode 28
            $out = Install-DeviceDriver -UpdateId $global:FlowUpdateId -CardId $global:FlowCard
            "$out $($script:StepData | ConvertTo-Json -Compress)" | Should Not Match 'VEN_|DEV_|SUBSYS'
        }
    }
    finally { $script:ViewOnlyMode = $saved.View; $script:StepData = $saved.Data; $script:DeviceSettleSeconds = $saved.Settle }
}

Describe 'Driver install flow (mocked WUA): what is taken back, and only that (Undo-StepDriverInstall)' {
    Mock Get-StepDeviceState { [pscustomobject]@{ Code = 28; Present = $true; InfName = 'oem3.inf'; Version = '' } }
    Mock Invoke-StepPnputil { $global:FlowPnputilCalls++; [pscustomobject]@{ ExitCode = 0; Output = '' } }
    $state = { param([string]$Inf) [pscustomobject]@{ Code = 28; Present = $true; InfName = $Inf; Version = '' } }
    It 'never a driver that came with Windows (not oem*.inf), never none' {
        foreach ($inf in 'usbstor.inf', 'oem.inf', '', 'oem12.inf.bak', '..\oem12.inf') {
            $global:FlowPnputilCalls = 0
            $r = Undo-StepDriverInstall -CardId 'drv-0123456789' -Before (& $state 'oem3.inf') -After (& $state $inf) -StoreBefore @()
            $r.RolledBack | Should Be $false
            $global:FlowPnputilCalls | Should Be 0
        }
    }
    It 'a new oem package: pnputil removes exactly it, and the device no longer uses it' {
        $global:FlowPnputilCalls = 0
        $r = Undo-StepDriverInstall -CardId 'drv-0123456789' -Before (& $state 'oem3.inf') -After (& $state 'OEM42.INF') -StoreBefore @('oem3.inf')
        $r.RolledBack | Should Be $true
        $global:FlowPnputilCalls | Should Be 1
        Assert-MockCalled Invoke-StepPnputil -Times 1 -Exactly -Scope It -ParameterFilter { (@($Arguments) -join ' ') -eq '/delete-driver oem42.inf /uninstall /force' }
    }
    It 'pnputil only ever from System32' {
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1') -Raw) | Should Match ([regex]::Escape("Join-Path ([Environment]::GetFolderPath('System')) 'pnputil.exe'"))
    }
}

Describe 'Driver install flow (mocked WUA): how a device is read again (Get-StepDeviceState)' {
    $deviceId = 'PCI\VEN_10EC&DEV_525A&SUBSYS_08551028&REV_01\4&2B8260C2&0&00E5'
    $global:FlowDeviceId = $deviceId
    Mock Get-CimInstance { @([pscustomobject]@{ DeviceID = 'ROOT\OTHER\0000'; ConfigManagerErrorCode = 0; Present = $true }, [pscustomobject]@{ DeviceID = $global:FlowDeviceId; ConfigManagerErrorCode = 0; Present = $true }) } -ParameterFilter { $ClassName -eq 'Win32_PnPEntity' }
    Mock Get-CimInstance { $global:FlowFilter = $Filter; @([pscustomobject]@{ InfName = 'oem42.inf'; DriverVersion = '10.0.1.0' }) } -ParameterFilter { $ClassName -eq 'Win32_PnPSignedDriver' }
    It 'found by the card id also with no error any more; its driver package; the Device ID never leaves' {
        $s = Get-StepDeviceState -CardId (Get-DeviceCardId -DeviceId $deviceId)
        $s.Code | Should Be 0
        $s.InfName | Should Be 'oem42.inf'
        $s.Version | Should Be '10.0.1.0'
        ($s | ConvertTo-Json -Compress) | Should Not Match '2B8260C2|VEN_'
        $global:FlowFilter | Should Be "DeviceID = 'PCI\\VEN_10EC&DEV_525A&SUBSYS_08551028&REV_01\\4&2B8260C2&0&00E5'"
    }
    It 'the same id as the device card''s (Get-DeviceCardId)' {
        Get-StepCardKey -DeviceId $deviceId | Should Be (Get-DeviceCardId -DeviceId $deviceId)
    }
    It 'not there: $null (the device is gone)' {
        Get-StepDeviceState -CardId 'drv-ffffffffff' | Should Be $null
    }
}

Describe 'Driver install flow (mocked WUA): (c) the whole flow - no restore point, the install never starts (fail-closed)' {
    $saved = @{ View = $script:ViewOnlyMode; Data = $script:StepData; Settle = $script:DeviceSettleSeconds; Handled = $script:RestorePointHandled; Status = $script:RestorePointStatus }
    $script:ViewOnlyMode = $false; $script:DeviceSettleSeconds = 0
    . $setUpMocks
    # the real flow of the app from "Install" on: Start-RestorePoint -> (the restore point's own process) -> Complete-RestorePoint
    # -> Start-FixRun -> the step. The restore point's process and the dialogs are mocks; the step is the real one.
    Mock Get-ChangeState { 'free' }
    Mock Set-FixStage { }
    Mock Start-BackgroundJob { [void]$global:FlowEvents.Add("job:$Command"); [pscustomobject]@{ Command = $Command } }
    Mock Start-UiTask { [void]$global:FlowEvents.Add('restorePoint:' + $(if ($global:FlowPoint.Created) { 'created' } else { 'notCreated' })); & $OnDone -Output $global:FlowPoint -ErrorText $null -Context $Context }
    Mock Start-FixRun { [void]$global:FlowEvents.Add('fix:start'); $global:FlowOutput = Install-DeviceDriver -UpdateId $global:FlowUpdateId -CardId $global:FlowCard }
    Mock Complete-FixFlow { $global:FlowOutcome = $OutcomeKey }
    Mock Set-ToolsResult { }
    Mock Write-ActionLog { }
    Mock Show-ConfirmDialog { [void]$global:FlowEvents.Add('dialog:' + $Message); $false }
    $fix = $script:FixRegistry['installDeviceDriver']
    $start = {
        param($Point)
        $global:FlowPoint = [pscustomobject]$Point; $global:FlowOutcome = $null; $global:FlowOutput = $null
        $script:RestorePointHandled = $false; $script:RestorePointStatus = $null
        Start-RestorePoint -Context @{ Fix = $fix; ResultId = $global:FlowCard; Command = 'Install-DeviceDriver'; Started = (Get-Date) }
    }
    try {
        It 'the fix requires a restore point (no "continue without it")' {
            $fix.RequiresRestorePoint | Should Be $true
            $fix.Tier | Should Be 'pro'
        }
        It 'a verified restore point: in order - restore point, search, download, install, read again, take back' {
            Set-FlowScenario -AfterCode 28
            & $start @{ Protection = $true; Created = $true; LatestTime = (Get-Date) }
            $events = @($global:FlowEvents)
            $events[0] | Should Be 'job:Invoke-ContainedRestorePoint'
            $events[1] | Should Be 'restorePoint:created'
            $events[2] | Should Be 'fix:start'
            $order = @('restorePoint:created', 'wua:search', 'wua:download', 'wua:install', 'device:read', 'pnputil:/delete-driver oem42.inf /uninstall /force')
            $at = 0
            foreach ($name in $order) {          # each one after the one before
                $next = [array]::IndexOf($events, $name, $at)
                $next | Should BeGreaterThan ($at - 1)
                $at = $next + 1
            }
            $script:StepData.RolledBack | Should Be $true
        }
        foreach ($case in @(
                @{ Name = 'Windows reported an error'; Point = @{ Protection = $true; Created = $false; Error = 'VSS failed' } }
                @{ Name = 'no new point appeared'; Point = @{ Protection = $true; Created = $false } }
                @{ Name = 'Windows'' 24 h limit'; Point = @{ Protection = $true; Created = $false; LimitHit = $true; LatestTime = (Get-Date) } }
                @{ Name = 'System Protection off, not turned on'; Point = @{ Protection = $false; Enabled = $false; Created = $false } })) {
            It "$($case.Name): Windows Update is never asked, nothing downloaded or installed, the device untouched" {
                Set-FlowScenario -AfterCode 0
                & $start $case.Point
                Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It
                Assert-MockCalled New-WuSession -Times 0 -Exactly -Scope It
                Assert-MockCalled Get-StepErrorDevices -Times 0 -Exactly -Scope It
                Assert-MockCalled Invoke-StepPnputil -Times 0 -Exactly -Scope It
                @($global:FlowEvents | Where-Object { $_ -like 'wua:*' -or $_ -like 'pnputil:*' -or $_ -eq 'fix:start' }).Count | Should Be 0
                $global:FlowDevice.InfName | Should Be 'oem3.inf'
                $global:FlowDevice.Code | Should Be 28
                $global:FlowOutcome | Should Be 'noRestorePoint'
                $script:StepData | Should Be $null
                $script:RestorePointStatus | Should Be $null
            }
        }
    }
    finally {
        $script:ViewOnlyMode = $saved.View; $script:StepData = $saved.Data; $script:DeviceSettleSeconds = $saved.Settle
        $script:RestorePointHandled = $saved.Handled; $script:RestorePointStatus = $saved.Status
    }
}

Describe 'Driver install flow: the VM test that swaps a real driver is never part of this run' {
    $file = Join-Path $script:RepoRoot 'tests\vm\VmDriverSwap.Integration.ps1'
    $text = Get-Content -LiteralPath $file -Raw -Encoding UTF8
    $hostCheck = [regex]::Match($text, '(?s)function Get-VmSwapHostProblem \{.*?\n\}').Value
    It 'not found by Invoke-Pester on tests\ (not *.Tests.ps1), and its tag excluded by the runner' {
        @(Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'tests') -Recurse -Filter '*.Tests.ps1' | Where-Object { $_.FullName -eq $file }).Count | Should Be 0
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'tests\Run-Tests.ps1') -Raw) | Should Match ([regex]::Escape("-ExcludeTag 'VmDriverSwap'"))
        $text | Should Match ([regex]::Escape("-Tags 'VmDriverSwap'"))
    }
    It 'nothing is read or changed before the checks: asked for, a VM, Administrator - otherwise skipped with the reason' {
        $describe = $text.Substring($text.IndexOf("-Tags 'VmDriverSwap'"))
        $guard = $describe.IndexOf('$problem = Get-VmSwapHostProblem')
        $skip = $describe.IndexOf('It "skipped: $problem" -Skip')
        $guard | Should BeGreaterThan 0
        $skip | Should BeGreaterThan $guard
        foreach ($call in 'Find-VmSwapDevice', 'Invoke-VmSwapPnputil', 'New-RestorePoint', 'Undo-StepDriverInstall') { $describe.IndexOf($call) | Should BeGreaterThan $skip }
        $hostCheck | Should Match ([regex]::Escape("`$env:PCSCANNER_VM_DRIVER_SWAP -ne 'yes'"))
        $hostCheck | Should Match 'not a virtual machine'
        $hostCheck | Should Match 'BuiltInRole\]::Administrator'
        $hostCheck | Should Not Match 'pnputil|Invoke-Step|Checkpoint|Remove-|Set-'
    }
    It 'here it skips (the variable is not set), and it never picks a device carrying the disk, the network, the screen or input' {
        $saved = $env:PCSCANNER_VM_DRIVER_SWAP
        try {
            $env:PCSCANNER_VM_DRIVER_SWAP = $null
            . ([scriptblock]::Create($hostCheck))
            Get-VmSwapHostProblem | Should Match '^not asked for'
        }
        finally { $env:PCSCANNER_VM_DRIVER_SWAP = $saved }
        foreach ($class in 'DISPLAY', 'NET', 'SCSIADAPTER', 'HDC', 'DISKDRIVE', 'MOUSE', 'KEYBOARD', 'HIDCLASS', 'USB', 'VOLUME') { $text | Should Not Match "'$class'" }
    }
    It 'fail-closed is checked on the VM too: a refused restore point into the real Complete-RestorePoint, the install must not start' {
        $text | Should Match ([regex]::Escape('Complete-RestorePoint -Output $point'))
        $text | Should Match ([regex]::Escape('Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It'))
    }
}
