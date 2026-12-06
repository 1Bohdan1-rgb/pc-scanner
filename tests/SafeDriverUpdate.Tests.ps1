. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')

<#
    1.2: "Update driver" - the button on a driver update card, its route and the SAFE install behind it.
      PRO not active  the Premium panel (the paywall), nothing runs
      PRO active      the safe install: (a) restore point, (b) install, (c) the device checked, (d) rolled back when worse
    Switched on for the 1.2 release; switched off (the tests' default), the window says so and starts nothing and the
    step refuses.
    Everything here is mocked: no Windows Update, no restore point, no pnputil, no real device.
#>

$global:SafeUpdateId = '55555555-5555-5555-5555-555555555555'
$global:SafeCard = 'drv-abcdef0123'

function New-SafeWua {
    param([int]$InstallCode = 2, [bool]$Reboot = $false)
    $update = [pscustomobject]@{ Title = 'Intel - Bluetooth - 23.1'; Identity = [pscustomobject]@{ UpdateID = $global:SafeUpdateId }; EulaAccepted = $true
        IsDownloaded = $true; DriverHardwareID = 'USB\VID_8087&PID_0026'; DriverClass = 'Bluetooth' }
    $state = @{ Offered = @($update); InstallCode = $InstallCode; Reboot = $Reboot }
    $session = [pscustomobject]@{ ClientApplicationID = $null; State = $state }
    $session | Add-Member -MemberType ScriptMethod -Name CreateUpdateSearcher -Value {
        $s = [pscustomobject]@{ State = $this.State }
        $s | Add-Member -MemberType ScriptMethod -Name Search -Value { param($Criteria) [void]$global:SafeEvents.Add('wua:search'); [pscustomobject]@{ ResultCode = 2; Updates = $this.State.Offered } }
        $s
    }
    $session | Add-Member -MemberType ScriptMethod -Name CreateUpdateInstaller -Value {
        $i = [pscustomobject]@{ State = $this.State; Updates = $null }
        $i | Add-Member -MemberType ScriptMethod -Name Install -Value {
            [void]$global:SafeEvents.Add('wua:install')
            if ($global:SafeChangesDriver) { $global:SafeDevice.InfName = 'oem77.inf'; $global:SafeDevice.Code = $global:SafeAfterCode }
            $one = [pscustomobject]@{ ResultCode = $this.State.InstallCode; RebootRequired = $this.State.Reboot; HResult = 0 }
            $r = [pscustomobject]@{ ResultCode = $this.State.InstallCode; RebootRequired = $this.State.Reboot; One = $one }
            $r | Add-Member -MemberType ScriptMethod -Name GetUpdateResult -Value { param($Index) $this.One }
            $r
        }
        $i
    }
    $session
}

function Set-SafeScenario {
    param([int]$AfterCode = 0, [int]$InstallCode = 2, [bool]$Reboot = $false, [bool]$RestorePoint = $true, [string]$Card = $global:SafeCard, [bool]$PnputilWorks = $true,
        [bool]$ChangesDriver = $true)
    $global:SafeEvents = New-Object Collections.ArrayList
    $global:SafeDevice = @{ Code = 0; InfName = 'oem5.inf' }
    $global:SafeAfterCode = $AfterCode
    $global:SafeRestorePoint = $RestorePoint
    $global:SafeFoundCard = $Card
    $global:SafePnputilWorks = $PnputilWorks
    $global:SafeChangesDriver = $ChangesDriver
    $global:SafeWua = New-SafeWua -InstallCode $InstallCode -Reboot $Reboot
    $script:StepData = $null
}

$setUpSafeMocks = {
    Mock Test-SafeDriverInstallLive { $true }
    Mock Confirm-StepRestorePoint { [void]$global:SafeEvents.Add('restorePoint:check'); $global:SafeRestorePoint }
    Mock New-WuSession { $global:SafeWua }
    Mock New-WuUpdateCollection { , (New-Object Collections.ArrayList) }
    Mock Find-StepDeviceForHardwareId { [void]$global:SafeEvents.Add('device:find'); $global:SafeFoundCard }
    Mock Get-StepDeviceState { [void]$global:SafeEvents.Add('device:read'); [pscustomobject]@{ Code = $global:SafeDevice.Code; Present = $true; InfName = $global:SafeDevice.InfName; Version = '' } }
    Mock Get-StepDriverStore { [void]$global:SafeEvents.Add('store:read'); @('oem1.inf', 'oem5.inf') }
    Mock Invoke-StepPnputil {
        [void]$global:SafeEvents.Add('pnputil:' + (@($Arguments) -join ' '))
        if ($global:SafePnputilWorks) { $global:SafeDevice.InfName = 'oem5.inf'; $global:SafeDevice.Code = 0 }
        [pscustomobject]@{ ExitCode = 0; Output = '' }
    }
    Mock Start-Sleep { }
}

Describe 'Update driver: the button on a driver update card' {
    It 'the words: "Update driver" / "Оновити драйвер" (and "Update all drivers"), also from thresholds.json' {
        Get-Text -Key 'fixes.installDriverUpdate.title' | Should Be 'Update driver'
        Get-Text -Key 'fixes.installAllDriverUpdates.title' | Should Be 'Update all drivers'
        Set-Language -Code 'uk'
        try {
            Get-Text -Key 'fixes.installDriverUpdate.title' | Should Be 'Оновити драйвер'
            Get-Text -Key 'fixes.installAllDriverUpdates.title' | Should Be 'Оновити всі драйвери'
        }
        finally { Set-Language -Code 'en' }
        $json = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\config\thresholds.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $json.driverUpdateTexts.installOneButton.en | Should Be 'Update driver'
        $json.driverUpdateTexts.installOneButton.uk | Should Be 'Оновити драйвер'
    }
    It 'offered on a "Driver update available" card, only where that card''s update can be installed' {
        $fix = $script:FixRegistry['installDriverUpdate']
        @($fix.OfferedFor) -contains 'drvUpdAvailable' | Should Be $true
        $fix.RequiresRestorePoint | Should Be $true
        $fix.OfferedWhen | Should Not BeNullOrEmpty
    }
    It 'honest words: free = the scan finds the drivers; PRO = the safe install with automatic roll-back - in both languages' {
        $note = Get-Text -Key 'fixes.installDriverUpdate.note'
        $note | Should Match 'Free: the scan finds'
        $note | Should Match 'PRO: the safe install with automatic roll-back'
        Get-Text -Key 'fixes.installDriverUpdate.what' | Should Match 'checks that the device works'
        Set-Language -Code 'uk'
        try {
            $note = Get-Text -Key 'fixes.installDriverUpdate.note'
            $note | Should Match 'Безкоштовно: сканування знаходить'
            $note | Should Match 'PRO: безпечна установка з авто-відкатом'
            Get-Text -Key 'drvUpd.install.notReady' | Should Match 'Нічого не встановлено й не змінено'
        }
        finally { Set-Language -Code 'en' }
    }
    It 'each driver update is one step of the SAFE install' {
        $updates = @([pscustomobject]@{ Id = $global:SafeUpdateId; Class = 'Bluetooth'; HardwareId = 'USB\VID_8087&PID_0026'; ForDevices = @() })
        $steps = @(Get-DriverUpdateSteps -Chosen @($global:SafeUpdateId) -Updates $updates -StepTimeoutMs 60000)
        $steps.Count | Should Be 1
        $steps[0].Action | Should Be 'Install-SafeDriverUpdate'
        $steps[0].Arguments.UpdateId | Should Be $global:SafeUpdateId
        $AllowedActions -contains 'Install-SafeDriverUpdate' | Should Be $true
        $AllowedActions -contains 'Install-DriverUpdate' | Should Be $false
    }
}

Describe 'Update driver: the route of a click (Invoke-Fix)' {
    $saved = @{ Unlock = $script:ProUnlock; Progress = $script:FixInProgress; Scanning = $script:IsScanning }
    Mock Test-AgentFixContext { $false }
    Mock Test-FixesAllowed { $true }
    Mock Show-PremiumPanel { }
    Mock Show-SafeDriverInstallNotReady { }
    Mock Write-ActionLog { $global:SafeRouteLog = $Result }
    Mock Set-ToolsResult { throw 'proceeded' }          # the first thing a fix that runs does
    Mock Start-RestorePoint { throw 'a restore point was started' }
    try {
        foreach ($id in 'installDriverUpdate', 'installAllDriverUpdates', 'installDeviceDriver') {
            It "${id}, PRO not active: the Premium panel (trial / payment -> activation), nothing runs" {
                $script:ProUnlock = [pscustomobject]@{ Unlocked = $false }; $script:FixInProgress = $false; $script:IsScanning = $false
                { Invoke-Fix -FixId $id -ResultId 'drvupd-x' } | Should Not Throw
                Assert-MockCalled Show-PremiumPanel -Times 1 -Exactly -Scope It
                Assert-MockCalled Show-SafeDriverInstallNotReady -Times 0 -Exactly -Scope It
                Assert-MockCalled Start-RestorePoint -Times 0 -Exactly -Scope It
            }
            It "${id}, PRO active, the safe install switched off: said honestly - no restore point, no install" {
                $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
                { Invoke-Fix -FixId $id -ResultId 'drvupd-x' } | Should Not Throw
                Assert-MockCalled Show-SafeDriverInstallNotReady -Times 1 -Exactly -Scope It
                Assert-MockCalled Show-PremiumPanel -Times 0 -Exactly -Scope It
                Assert-MockCalled Start-RestorePoint -Times 0 -Exactly -Scope It
                Assert-MockCalled Set-ToolsResult -Times 0 -Exactly -Scope It
                $global:SafeRouteLog | Should Match 'not switched on'
            }
        }
        It 'once switched on (PRO active): it goes on to the confirmation and the restore point' {
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
            Test-SafeDriverInstallBlocked -Fix $script:FixRegistry['installDriverUpdate'] -Enabled $true | Should Be $false
            Test-SafeDriverInstallBlocked -Fix $script:FixRegistry['installDriverUpdate'] | Should Be $true
            Test-SafeDriverInstallBlocked -Fix $script:FixRegistry['installDeviceDriver'] | Should Be $true
            Test-SafeDriverInstallBlocked -Fix $script:FixRegistry['installDeviceDriver'] -Enabled $true | Should Be $false
            Test-SafeDriverInstallBlocked -Fix $script:FixRegistry['clearPrintQueue'] | Should Be $false
        }
    }
    finally { $script:ProUnlock = $saved.Unlock; $script:FixInProgress = $saved.Progress; $script:IsScanning = $saved.Scanning }
}

Describe 'Update driver: live in the 1.2 release - and still a switch' {
    $savedLive = $script:SafeDriverInstallLive
    $script:SafeDriverInstallLive = $false      # the "off" path below: never a real Windows Update on this PC
    It 'the window''s switch and the step''s switch: both ON in the release, both the same; no TODO left' {
        $windowFile = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\fixes\DriverUpdates.Fixes.ps1') -Raw -Encoding UTF8
        $runFile = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1') -Raw -Encoding UTF8
        $windowFile | Should Match ([regex]::Escape('$script:SafeDriverInstallEnabled = $true'))
        $runFile | Should Match ([regex]::Escape('$script:SafeDriverInstallLive = $true'))
        $runFile | Should Not Match 'TODO: перевірити на VM'
        $windowFile | Should Not Match 'TODO: перевірити на VM'
    }
    It 'in the tests both are off (tests\TestHelpers.ps1): nothing is installed on this PC' {
        $script:SafeDriverInstallEnabled | Should Be $false
        Test-SafeDriverInstallLive | Should Be $false
    }
    It 'switched off, the step refuses before anything: no Windows Update, no device, nothing installed' {
        Mock New-WuSession { throw 'Windows Update was asked' }
        Mock Confirm-StepRestorePoint { throw 'the restore point was read' }
        $savedView = $script:ViewOnlyMode; $script:ViewOnlyMode = $false
        try { { Install-SafeDriverUpdate -UpdateId $global:SafeUpdateId } | Should Throw 'not switched on in this version' }
        finally { $script:ViewOnlyMode = $savedView }
        $script:StepData.Stage | Should Be 'live'
        $script:StepData.Installed | Should Be $false
        Assert-MockCalled New-WuSession -Times 0 -Exactly -Scope It
        Assert-MockCalled Confirm-StepRestorePoint -Times 0 -Exactly -Scope It
    }
    It 'the driver for a device with an error: the same switch - refused before anything' {
        Mock New-WuSession { throw 'Windows Update was asked' }
        Mock Get-StepErrorDevices { throw 'the devices were read' }
        $savedView = $script:ViewOnlyMode; $script:ViewOnlyMode = $false
        try { { Install-DeviceDriver -UpdateId $global:SafeUpdateId -CardId $global:SafeCard } | Should Throw 'not switched on in this version' }
        finally { $script:ViewOnlyMode = $savedView }
        $script:StepData.Stage | Should Be 'live'
        Assert-MockCalled New-WuSession -Times 0 -Exactly -Scope It
        Assert-MockCalled Get-StepErrorDevices -Times 0 -Exactly -Scope It
    }
    $script:SafeDriverInstallLive = $savedLive
}

Describe 'Update driver: the safe install, switched on (mocked)' {
    $saved = @{ View = $script:ViewOnlyMode; Data = $script:StepData; Settle = $script:DeviceSettleSeconds }
    $script:ViewOnlyMode = $false; $script:DeviceSettleSeconds = 0
    . $setUpSafeMocks
    try {
        It '(a) -> (b) -> (c): restore point, install, the device works - nothing taken back' {
            Set-SafeScenario -AfterCode 0
            $out = Install-SafeDriverUpdate -UpdateId $global:SafeUpdateId
            $out | Should Match 'The device works'
            ($global:SafeEvents -join ',') | Should Be 'restorePoint:check,wua:search,device:find,device:read,store:read,wua:install,device:read'
            $script:StepData.RestorePoint | Should Be $true
            $script:StepData.Installed | Should Be $true
            $script:StepData.Verified | Should Be 'works'
            $script:StepData.RolledBack | Should Be $false
            $script:StepData.Stage | Should Be 'done'
        }
        It '(a) no restore point of PC Scanner''s: nothing is installed' {
            Set-SafeScenario -RestorePoint $false
            { Install-SafeDriverUpdate -UpdateId $global:SafeUpdateId } | Should Throw 'No restore point'
            $script:StepData.Stage | Should Be 'restorePoint'
            @($global:SafeEvents | Where-Object { $_ -like 'wua:*' }).Count | Should Be 0
        }
        It '(b) its device not found exactly once: nothing is installed (it could not be checked afterwards)' {
            Set-SafeScenario -Card $null
            { Install-SafeDriverUpdate -UpdateId $global:SafeUpdateId } | Should Throw 'was not found exactly once'
            @($global:SafeEvents | Where-Object { $_ -eq 'wua:install' }).Count | Should Be 0
        }
        It '(c) -> (d) worse: the device reports an error - exactly the new package is taken back at once' {
            Set-SafeScenario -AfterCode 10
            $out = Install-SafeDriverUpdate -UpdateId $global:SafeUpdateId
            $out | Should Match 'reported error code 10: the driver was taken back'
            @($global:SafeEvents | Where-Object { $_ -like 'pnputil:*' }) -join ',' | Should Be 'pnputil:/delete-driver oem77.inf /uninstall /force'
            $script:StepData.Verified | Should Be 'error'
            $script:StepData.RolledBack | Should Be $true
            $global:SafeDevice.InfName | Should Be 'oem5.inf'
        }
        It '(d) the rollback does not work: said so, the restore point is the way back' {
            Set-SafeScenario -AfterCode 10 -PnputilWorks $false
            $out = Install-SafeDriverUpdate -UpdateId $global:SafeUpdateId
            $out | Should Match 'could not be taken back by itself'
            $script:StepData.RolledBack | Should Be $false
            $script:StepData.RollbackError | Should Not BeNullOrEmpty
        }
        It '(b) the install fails but the driver changed anyway: taken back, the failure still reported' {
            Set-SafeScenario -InstallCode 4 -AfterCode 10
            { Install-SafeDriverUpdate -UpdateId $global:SafeUpdateId } | Should Throw 'it was taken back'
            $script:StepData.RolledBack | Should Be $true
        }
        It '(b) the install fails and nothing changed: nothing to take back' {
            Set-SafeScenario -InstallCode 4 -ChangesDriver $false
            { Install-SafeDriverUpdate -UpdateId $global:SafeUpdateId } | Should Throw 'could not install it'
            @($global:SafeEvents | Where-Object { $_ -like 'pnputil:*' }).Count | Should Be 0
        }
        It 'Windows asks for a restart: nothing can be checked before it - reported, nothing taken back' {
            Set-SafeScenario -AfterCode 10 -Reboot $true
            [void](Install-SafeDriverUpdate -UpdateId $global:SafeUpdateId)
            $script:StepData.Verified | Should Be 'restart'
            @($global:SafeEvents | Where-Object { $_ -like 'pnputil:*' }).Count | Should Be 0
        }
        It 'never restarts, never accepts a licence, never another source' {
            (Get-Command Install-SafeDriverUpdate).Definition | Should Not Match 'Restart-Computer|shutdown|AcceptEula|ServerSelection|ServiceID'
        }
    }
    finally { $script:ViewOnlyMode = $saved.View; $script:StepData = $saved.Data; $script:DeviceSettleSeconds = $saved.Settle }
}

Describe 'Update driver: (a) the restore point read back (Confirm-StepRestorePoint)' {
    $now = Get-Date '2026-12-03 12:00'
    $point = { param($Description, $Time) [pscustomobject]@{ Description = $Description; CreationTime = [Management.ManagementDateTimeConverter]::ToDmtfDateTime($Time); SequenceNumber = 1 } }
    It 'one of PC Scanner''s from the last hour: yes' {
        Mock Get-RestorePointSnapshot { [pscustomobject]@{ Readable = $true; Points = @((& $point 'PC Scanner - before installDriverUpdate' $now.AddMinutes(-3))) } }
        Confirm-StepRestorePoint -Now $now | Should Be $true
    }
    It 'too old, someone else''s, or a list that cannot be read: no' {
        Mock Get-RestorePointSnapshot { [pscustomobject]@{ Readable = $true; Points = @((& $point 'PC Scanner - before installDriverUpdate' $now.AddHours(-3)), (& $point 'Windows Update' $now.AddMinutes(-1))) } }
        Confirm-StepRestorePoint -Now $now | Should Be $false
        Mock Get-RestorePointSnapshot { [pscustomobject]@{ Readable = $false; Points = @() } }
        Confirm-StepRestorePoint -Now $now | Should Be $false
    }
}

Describe 'Update driver: the report after a rollback' {
    $step = { param($Data) [pscustomobject]@{ Item = $global:SafeUpdateId; Error = $null; TimedOut = $false; Skipped = $false; Data = $Data } }
    $context = { param($Step) @{ Run = [pscustomobject]@{ Steps = @($Step) }; Chosen = @($global:SafeUpdateId); DriverNames = @{ $global:SafeUpdateId = 'Intel Bluetooth' } } }
    It 'taken back: not counted as installed, "taken back" said, never "nothing was changed"' {
        $s = Get-DriverInstallSummary -Context (& $context (& $step @{ Installed = $true; RolledBack = $true; Verified = 'error' })) -Facts $null
        $s.Arguments.count | Should Be 0
        $s.Notes -contains 'drvUpd.install.rolledBack' | Should Be $true
        $s.Notes -contains 'drvUpd.install.nothingChanged' | Should Be $false
        $s.Notes -contains 'drvUpd.install.rollback' | Should Be $true
        Get-Text -Key 'drvUpd.install.rolledBack' -Arguments $s.Arguments | Should Match 'taken back automatically.*Intel Bluetooth'
    }
    It 'worse and not taken back: said so, with the way back' {
        $s = Get-DriverInstallSummary -Context (& $context (& $step @{ Installed = $true; RolledBack = $false; Verified = 'error'; RollbackError = 'x' })) -Facts $null
        $s.Notes -contains 'drvUpd.install.worse' | Should Be $true
        Set-Language -Code 'uk'
        try { Get-Text -Key 'drvUpd.install.worse' -Arguments $s.Arguments | Should Match 'точку відновлення' } finally { Set-Language -Code 'en' }
    }
    It 'installed and the device works: as before' {
        $s = Get-DriverInstallSummary -Context (& $context (& $step @{ Installed = $true; RolledBack = $false; Verified = 'works' })) -Facts $null
        $s.Key | Should Be 'drvUpd.install.result.done'
        $s.Notes -contains 'drvUpd.install.rolledBack' | Should Be $false
    }
}

Describe 'Update driver: readability (the PRO tag, the card''s explanation)' {
    $xaml = Get-Content -LiteralPath $script:Paths.MainXaml -Raw -Encoding UTF8
    $card = Get-Content -LiteralPath $script:Paths.CardXaml -Raw -Encoding UTF8
    $color = { param($Key) [regex]::Match($xaml, ('x:Key="{0}"\s+Color="#([0-9A-Fa-f]{{6}})"' -f $Key)).Groups[1].Value }
    $luminance = { param($Hex) $c = foreach ($i in 0, 2, 4) { $v = [Convert]::ToInt32($Hex.Substring($i, 2), 16) / 255; if ($v -le 0.03928) { $v / 12.92 } else { [Math]::Pow(($v + 0.055) / 1.055, 2.4) } }; 0.2126 * $c[0] + 0.7152 * $c[1] + 0.0722 * $c[2] }
    $ratio = { param($A, $B) $la = & $luminance $A; $lb = & $luminance $B; ([Math]::Max($la, $lb) + 0.05) / ([Math]::Min($la, $lb) + 0.05) }
    It 'the PRO tag: a solid dark chip with light text - readable (WCAG AA) whatever button it sits on' {
        & $ratio (& $color 'ProTagTextBrush') (& $color 'ProTagBrush') | Should BeGreaterThan 7
        & $ratio (& $color 'ProTagBrush') (& $color 'AccentBrush') | Should BeGreaterThan 4.5      # the chip stands out on the accent button
        $fix = (Get-Command New-FixButton).Definition
        $fix | Should Match "'ProTagBrush'"
        $fix | Should Match "'ProTagTextBrush'"
        $fix | Should Not Match "BackgroundProperty, 'OKSoftBrush'"
    }
    It 'both driver buttons carry the same tag' {
        foreach ($id in 'installDriverUpdate', 'installAllDriverUpdates') { $script:GuardianOfferFixIds -contains $id | Should Be $true }
    }
    It 'the explanation: section titles lighter than the usual caption, the text a little larger and crisp' {
        & $ratio (& $color 'CardCaptionBrush') (& $color 'SurfaceBrush') | Should BeGreaterThan 7
        & $ratio (& $color 'TextTertiaryBrush') (& $color 'SurfaceBrush') | Should BeLessThan 4.5      # what it was
        $details = [regex]::Match($card, '(?s)<StackPanel x:Name="Details".*?x:Name="CommandSection"').Value
        $details | Should Match 'TextElement\.FontSize="13"'
        $details | Should Match 'TextOptions\.TextFormattingMode="Display"'
        $details | Should Not Match '\{DynamicResource CaptionText\}'
        ([regex]::Matches($details, 'CardSectionCaption\}')).Count | Should Be 3
    }
}
