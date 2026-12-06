. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')

# Opt-in driver install through the official Windows Update, with a REQUIRED restore point. The Windows Update Agent
# (session, searcher, downloader, installer) and the restore point are always fakes here: no test installs anything,
# creates a restore point or goes to the network.

$script:IdA = '11111111-1111-1111-1111-111111111111'
$script:IdB = '22222222-2222-2222-2222-222222222222'
$script:IdC = '33333333-3333-3333-3333-333333333333'

# A fake IUpdate as the searcher returns it.
function New-FakeWuUpdate {
    param([string]$Id, [string]$Title, [bool]$Eula = $true, [bool]$Downloaded = $false)
    [pscustomobject]@{ Title = $Title; Identity = [pscustomobject]@{ UpdateID = $Id }; EulaAccepted = $Eula; IsDownloaded = $Downloaded }
}

<#
    A fake Microsoft.Update.Session. Everything it is asked is written to $State: the search criteria, the IDs handed to
    the downloader and to the installer. -InstallCode / -DownloadCode: the Agent's result codes (2 = succeeded, 4 = failed).
#>
function New-FakeWuSession {
    param([object[]]$Offered = @(), [int]$InstallCode = 2, [int]$DownloadCode = 2, [bool]$Reboot = $false, [switch]$InstallThrows)
    $state = @{ Criteria = $null; Downloaded = New-Object Collections.ArrayList; Installed = New-Object Collections.ArrayList; Offered = @($Offered)
        InstallCode = $InstallCode; DownloadCode = $DownloadCode; Reboot = $Reboot; InstallThrows = [bool]$InstallThrows }
    $session = [pscustomobject]@{ ClientApplicationID = $null; State = $state }
    $session | Add-Member -MemberType ScriptMethod -Name CreateUpdateSearcher -Value {
        $searcher = [pscustomobject]@{ State = $this.State }
        $searcher | Add-Member -MemberType ScriptMethod -Name Search -Value { param($Criteria) $this.State.Criteria = $Criteria; [pscustomobject]@{ ResultCode = 2; Updates = $this.State.Offered } }
        $searcher
    }
    $session | Add-Member -MemberType ScriptMethod -Name CreateUpdateDownloader -Value {
        $downloader = [pscustomobject]@{ State = $this.State; Updates = $null }
        $downloader | Add-Member -MemberType ScriptMethod -Name Download -Value {
            foreach ($u in @($this.Updates)) {
                [void]$this.State.Downloaded.Add([string]$u.Identity.UpdateID)
                if ($this.State.DownloadCode -eq 2) { $u.IsDownloaded = $true }
            }
            [pscustomobject]@{ ResultCode = $this.State.DownloadCode }
        }
        $downloader
    }
    $session | Add-Member -MemberType ScriptMethod -Name CreateUpdateInstaller -Value {
        $installer = [pscustomobject]@{ State = $this.State; Updates = $null }
        $installer | Add-Member -MemberType ScriptMethod -Name Install -Value {
            foreach ($u in @($this.Updates)) { [void]$this.State.Installed.Add([string]$u.Identity.UpdateID) }
            if ($this.State.InstallThrows) { throw (New-Object Runtime.InteropServices.COMException 'The RPC server is unavailable', -2147023174) }
            $one = [pscustomobject]@{ ResultCode = $this.State.InstallCode; RebootRequired = $this.State.Reboot; HResult = $(if ($this.State.InstallCode -eq 2) { 0 } else { -2145124329 }) }
            $result = [pscustomobject]@{ ResultCode = $this.State.InstallCode; RebootRequired = $this.State.Reboot; One = $one }
            $result | Add-Member -MemberType ScriptMethod -Name GetUpdateResult -Value { param($Index) $this.One }
            $result
        }
        $installer
    }
    $session
}

# The facts of a scan (or a re-check) that offered these updates.
function New-OfferedFacts {
    param([string[]]$Ids = @(), [string]$Failure)
    [pscustomobject]@{
        Online = $true; Error = $(if ($Failure) { $Failure } else { $null }); ResultCode = 2; InstalledError = $null
        Updates = @($Ids | ForEach-Object {
                [pscustomobject]@{ Id = $_; Title = "Contoso - Display - 2.$($_.Substring(0, 1))"; Model = "Device $($_.Substring(0, 1))"; Manufacturer = 'Contoso'; Provider = 'Contoso'
                    Class = 'System'; HardwareId = 'PCI\VEN_1'; Version = "2.$($_.Substring(0, 1))"; Date = (Get-Date '2025-03-10')
                    Current = [pscustomobject]@{ DeviceId = 'D'; Name = 'GPU'; HardwareId = 'PCI\VEN_1'; Version = '1.0'; Date = (Get-Date '2023-01-05') } }
            })
    }
}

# A finished run of install steps, as Invoke-FixSteps returns it: one step per update.
function New-InstallStep {
    param([string]$Id, [switch]$Installed, [switch]$Reboot, [string]$Failure, [string]$Stage = 'done', $ResultCode = 2, [switch]$TimedOut)
    [pscustomobject]@{
        Command = 'Install-DriverUpdate'; Item = $Id; ExitCode = $(if ($Failure -or $TimedOut) { $null } else { 0 }); TimedOut = [bool]$TimedOut; Skipped = $false
        Output = $(if ($Installed) { "Installed: $Id" } else { '' }); Error = $(if ($Failure) { $Failure } elseif ($TimedOut) { 'Failed (the time ran out)' } else { $null })
        Reason = $(if ($TimedOut) { 'timeoutUnverified' } else { $null }); RebootNeeded = [bool]$Reboot
        Data = @{ UpdateId = $Id; Title = "Title $Id"; Stage = $Stage; Installed = [bool]$Installed; RebootRequired = [bool]$Reboot; ResultCode = $ResultCode }
    }
}

function New-InstallContext {
    param([string[]]$Chosen, [object[]]$Steps)
    @{ Chosen = $Chosen; DriverNames = @{ $script:IdA = 'Device A'; $script:IdB = 'Device B'; $script:IdC = 'Device C' }
        Run = [pscustomobject]@{ Steps = @($Steps); Success = -not @($Steps | Where-Object { $_.Error -or $_.TimedOut }).Count } }
}

Describe 'Driver install (a): no restore point = nothing is installed, and it is said plainly' {
    $saved = @{ Handled = $script:RestorePointHandled; Status = $script:RestorePointStatus }
    Mock Start-FixRun { }
    Mock Complete-FixFlow { $global:DrvOutcome = $OutcomeKey }
    Mock Set-ToolsResult { }
    Mock Write-ActionLog { [void]$global:DrvLog.Add([string]$Result) }
    Mock Show-ConfirmDialog { [void]$global:DrvDialogs.Add(@{ Title = $Title; Message = $Message; Notes = @($Notes); Confirm = $ConfirmText; Cancel = $CancelText }); $global:DrvAnswer }
    $fix = $script:FixRegistry['installDriverUpdate']
    $reset = {
        param([bool]$Answer = $true)
        $global:DrvAnswer = $Answer; $global:DrvOutcome = $null
        $global:DrvDialogs = New-Object Collections.ArrayList; $global:DrvLog = New-Object Collections.ArrayList
        $script:RestorePointHandled = $false; $script:RestorePointStatus = $null
    }
    $cases = @(
        @{ Name = 'Windows reported an error'; Point = @{ Protection = $true; Created = $false; Error = 'VSS failed' }; Reason = 'VSS failed' }
        @{ Name = 'no new point appeared (Created = False)'; Point = @{ Protection = $true; Created = $false }; Reason = 'No new restore point appeared' }
        @{ Name = 'it timed out'; Point = @{ StopUnconfirmed = $false; Error = 'x'; Reason = 'timedOut' }; Reason = 'in the time allowed' }
        @{ Name = 'Windows'' 24 h limit'; Point = @{ Protection = $true; Created = $false; LimitHit = $true; LatestTime = (Get-Date '2026-11-23 06:00') }; Reason = '24 hours.*2026-11-23 06:00' }
    )
    try {
        foreach ($case in $cases) {
            It "$($case.Name): the install does not start, no ""continue without it"", and ""nothing was changed""" {
                & $reset $true          # even a "yes" to any question must not start it
                Complete-RestorePoint -Output ([pscustomobject]$case.Point) -Context @{ Fix = $fix; ResultId = 'drvupd-x'; Command = 'Install-DriverUpdate'; Started = (Get-Date) }
                Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It
                @($global:DrvDialogs | Where-Object { $_.Confirm -eq (Get-Text -Key 'fix.rp.continueWithout') }).Count | Should Be 0
                $last = $global:DrvDialogs[-1]
                $last.Message | Should Be (Get-Text -Key 'fixes.installDriverUpdate.noRestorePoint')
                $last.Message | Should Match 'Nothing was changed'
                ($last.Notes -join ' ') | Should Match $case.Reason
                $global:DrvOutcome | Should Be 'noRestorePoint'
                ($global:DrvLog -join "`n") | Should Match 'restore point is required and was not created'
                $script:RestorePointStatus | Should Be $null           # nothing marked as created, or skipped
            }
        }
        It 'System Protection off and the person does not turn it on: not installed either' {
            & $reset $false         # "Not now"
            Complete-RestorePoint -Output ([pscustomobject]@{ Protection = $false; Enabled = $false; Created = $false }) -Context @{ Fix = $fix; ResultId = 'r'; Command = 'x' }
            Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It
            $global:DrvOutcome | Should Be 'noRestorePoint'
            $global:DrvDialogs[-1].Message | Should Match 'Nothing was changed'
        }
        It 'System Protection was turned on, then the point failed: says protection may be on now' {
            & $reset $true
            Complete-RestorePoint -Output ([pscustomobject]@{ Protection = $true; Enabled = $true; Created = $false; Error = 'x' }) -Context @{ Fix = $fix; ResultId = 'r'; Command = 'x'; EnableTried = $true }
            Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It
            $global:DrvOutcome | Should Be 'cancelledProtection'
            ($global:DrvDialogs[-1].Notes -join ' ') | Should Match 'System Protection may have been turned on'
        }
        It 'a verified new point: the install starts' {
            & $reset $true
            Complete-RestorePoint -Output ([pscustomobject]@{ Protection = $true; Created = $true; LatestTime = (Get-Date) }) -Context @{ Fix = $fix; ResultId = 'r'; Command = 'x' }
            Assert-MockCalled Start-FixRun -Times 1 -Exactly -Scope It
            $script:RestorePointStatus.Key | Should Be 'created'
        }
        It 'another fix (not requiring one) still gets the usual "continue without it?"' {
            & $reset $false
            Complete-RestorePoint -Output ([pscustomobject]@{ Protection = $true; Created = $false; Error = 'x' }) -Context @{ Fix = $script:FixRegistry['syncTime']; ResultId = 'r'; Command = 'x' }
            $global:DrvDialogs[-1].Confirm | Should Be (Get-Text -Key 'fix.rp.continueWithout')
        }
        It 'earlier in the session "skipped" or the 24 h limit: a new point is tried again before a driver install' {
            foreach ($key in 'skipped', 'limit') {
                $script:RestorePointHandled = $true; $script:RestorePointStatus = @{ Key = $key }
                Test-RestorePointNeeded -Fix $fix | Should Be $true
            }
            $script:RestorePointStatus = @{ Key = 'created' }
            Test-RestorePointNeeded -Fix $fix | Should Be $false
            Test-RestorePointNeeded -Fix $script:FixRegistry['syncTime'] | Should Be $false
        }
        It 'Ukrainian: "Нічого не змінено"' {
            try {
                Set-Language -Code 'uk'
                & $reset $true
                Complete-RestorePoint -Output ([pscustomobject]@{ Protection = $true; Created = $false; Error = 'VSS' }) -Context @{ Fix = $script:FixRegistry['installAllDriverUpdates']; ResultId = 'r'; Command = 'x' }
                $global:DrvDialogs[-1].Message | Should Match 'Нічого не змінено'
                Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It
            }
            finally { Set-Language -Code 'en' }
        }
    }
    finally { $script:RestorePointHandled = $saved.Handled; $script:RestorePointStatus = $saved.Status }
}

Describe 'Driver install: the install step through the Windows Update Agent (mocked)' {
    $saved = $script:StepData
    It '(b) installs the update: searched with the driver criteria, downloaded, installed, reported as installed' {
        $fake = New-FakeWuSession -Offered @((New-FakeWuUpdate -Id $script:IdA -Title 'Contoso - Display - 2.0'))
        Mock New-WuSession { $fake }
        Mock New-WuUpdateCollection { , (New-Object Collections.ArrayList) }
        $output = Install-DriverUpdate -UpdateId $script:IdA
        $output | Should Be 'Installed: Contoso - Display - 2.0'
        $fake.State.Criteria | Should BeExactly "IsInstalled=0 and Type='Driver'"
        @($fake.State.Downloaded) -join ',' | Should Be $script:IdA
        @($fake.State.Installed) -join ',' | Should Be $script:IdA
        $script:StepData.Installed | Should Be $true
        $script:StepData.Stage | Should Be 'done'
        $script:StepData.RebootRequired | Should Be $false
    }
    It '(e) only the chosen update is downloaded and installed, never the others offered' {
        $fake = New-FakeWuSession -Offered @((New-FakeWuUpdate -Id $script:IdA -Title 'A'), (New-FakeWuUpdate -Id $script:IdB -Title 'B'), (New-FakeWuUpdate -Id $script:IdC -Title 'C'))
        Mock New-WuSession { $fake }
        Mock New-WuUpdateCollection { , (New-Object Collections.ArrayList) }
        [void](Install-DriverUpdate -UpdateId $script:IdB)
        @($fake.State.Downloaded) -join ',' | Should Be $script:IdB
        @($fake.State.Installed) -join ',' | Should Be $script:IdB
    }
    It '(c) Windows Update fails to install it: an error that says the driver stays as it was' {
        $fake = New-FakeWuSession -Offered @(New-FakeWuUpdate -Id $script:IdA -Title 'A') -InstallCode 4
        Mock New-WuSession { $fake }
        Mock New-WuUpdateCollection { , (New-Object Collections.ArrayList) }
        { Install-DriverUpdate -UpdateId $script:IdA } | Should Throw 'The driver stays as it was'
        $script:StepData.Installed | Should Be $false
        $script:StepData.ResultCode | Should Be 4
    }
    It '(g) Windows Update asks for a restart: reported in the data, and the step does nothing about it' {
        $fake = New-FakeWuSession -Offered @(New-FakeWuUpdate -Id $script:IdA -Title 'A') -Reboot $true
        Mock New-WuSession { $fake }
        Mock New-WuUpdateCollection { , (New-Object Collections.ArrayList) }
        Mock Restart-Computer { throw 'must never be called' }
        $output = Install-DriverUpdate -UpdateId $script:IdA
        $script:StepData.RebootRequired | Should Be $true
        $output | Should Match 'does not restart by itself'
        Assert-MockCalled Restart-Computer -Times 0 -Exactly -Scope It
    }
    It 'no longer offered by Windows Update: nothing is downloaded or installed' {
        $fake = New-FakeWuSession -Offered @(New-FakeWuUpdate -Id $script:IdB -Title 'B')
        Mock New-WuSession { $fake }
        { Install-DriverUpdate -UpdateId $script:IdA } | Should Throw 'Nothing was installed'
        $fake.State.Downloaded.Count | Should Be 0
        $fake.State.Installed.Count | Should Be 0
    }
    It 'the download fails: the installer is never called' {
        $fake = New-FakeWuSession -Offered @(New-FakeWuUpdate -Id $script:IdA -Title 'A') -DownloadCode 4
        Mock New-WuSession { $fake }
        Mock New-WuUpdateCollection { , (New-Object Collections.ArrayList) }
        { Install-DriverUpdate -UpdateId $script:IdA } | Should Throw 'Nothing was installed'
        $fake.State.Installed.Count | Should Be 0
        $script:StepData.Stage | Should Be 'download'
    }
    It 'a licence to accept: never accepted for the person, not installed' {
        $fake = New-FakeWuSession -Offered @(New-FakeWuUpdate -Id $script:IdA -Title 'A' -Eula $false)
        Mock New-WuSession { $fake }
        { Install-DriverUpdate -UpdateId $script:IdA } | Should Throw 'licence'
        $fake.State.Installed.Count | Should Be 0
    }
    It 'not an update ID: refused before Windows Update is even asked' {
        Mock New-WuSession { throw 'must not be called' }
        { Install-DriverUpdate -UpdateId "x'; Restart-Computer" } | Should Throw 'Not a Windows Update ID'
        Assert-MockCalled New-WuSession -Times 0 -Exactly -Scope It
    }
    It 'already downloaded: not downloaded again, only installed' {
        $fake = New-FakeWuSession -Offered @(New-FakeWuUpdate -Id $script:IdA -Title 'A' -Downloaded $true)
        Mock New-WuSession { $fake }
        Mock New-WuUpdateCollection { , (New-Object Collections.ArrayList) }
        [void](Install-DriverUpdate -UpdateId $script:IdA)
        $fake.State.Downloaded.Count | Should Be 0
        @($fake.State.Installed) -join ',' | Should Be $script:IdA
    }
    It 'the code never restarts, never accepts a licence and never uses another source' {
        $text = (Get-Command Install-DriverUpdate).Definition
        $text | Should Not Match 'Restart-Computer|shutdown|AcceptEula|ServerSelection|ServiceID'
        $AllowedActions -contains 'Install-SafeDriverUpdate' | Should Be $true
        Test-StopConfirmable -Kind Action -Name 'Install-SafeDriverUpdate' | Should Be $false       # Windows does the work
        Test-StepBlocks -Kind Action -Name 'Install-SafeDriverUpdate' | Should Be $false
    }
    $script:StepData = $saved
}

Describe 'Driver install (g): a restart Windows asks for is passed on, never done' {
    It 'a step whose data says RebootRequired makes the run "restart needed" - and it still counts as success' {
        Mock Invoke-AllowedAction { [pscustomobject]@{ Command = 'Install-DriverUpdate'; ExitCode = 0; TimedOut = $false; Output = 'Installed: A'; Error = $null; Data = @{ Installed = $true; RebootRequired = $true } } }
        $run = Invoke-FixStepList -Steps @(@{ Item = $script:IdA; Action = 'Install-DriverUpdate'; Arguments = @{ UpdateId = $script:IdA }; TimeoutMs = 60000 }) -TimeoutMs 60000 -Clock ([Diagnostics.Stopwatch]::StartNew())
        $run.Success | Should Be $true
        $run.RebootNeeded | Should Be $true
        $run.Steps[0].RebootNeeded | Should Be $true
    }
    It 'without RebootRequired: no restart' {
        Mock Invoke-AllowedAction { [pscustomobject]@{ Command = 'Install-DriverUpdate'; ExitCode = 0; TimedOut = $false; Output = 'Installed: A'; Error = $null; Data = @{ Installed = $true; RebootRequired = $false } } }
        $run = Invoke-FixStepList -Steps @(@{ Item = $script:IdA; Action = 'Install-DriverUpdate'; Arguments = @{ UpdateId = $script:IdA } }) -TimeoutMs 60000 -Clock ([Diagnostics.Stopwatch]::StartNew())
        $run.RebootNeeded | Should Be $false
    }
    It 'the report warns about the restart and says PC Scanner does not do it' {
        $summary = Get-DriverInstallSummary -Context (New-InstallContext -Chosen @($script:IdA) -Steps @(New-InstallStep -Id $script:IdA -Installed -Reboot)) -Facts (New-OfferedFacts)
        $summary.Restart | Should Be $true
        $summary.Notes -contains 'drvUpd.install.reboot' | Should Be $true
        Get-Text -Key 'drvUpd.install.reboot' | Should Match 'PC Scanner does not restart the PC'
        $summary.Log | Should Match 'restart asked: yes \(not restarted by PC Scanner\)'
    }
    It 'no fix step can restart: the driver fixes have no restart step and are of kind Fix' {
        foreach ($id in 'installDriverUpdate', 'installAllDriverUpdates') {
            $fix = $script:FixRegistry[$id]
            $fix.Kind | Should Be 'Fix'
            $fix.NeedsReboot | Should Be $false
            @(Get-DriverUpdateSteps -Chosen @($script:IdA) -Updates @((New-OfferedFacts -Ids @($script:IdA)).Updates) | Where-Object { $_.File -eq 'shutdown.exe' -or $_.Action -ne 'Install-SafeDriverUpdate' }).Count | Should Be 0
        }
    }
}

Describe 'Driver install: the honest report after the re-check' {
    It '(b) all installed: "Installed 2 of 2", the way back, and nothing left in the list' {
        $summary = Get-DriverInstallSummary -Context (New-InstallContext -Chosen @($script:IdA, $script:IdB) -Steps @((New-InstallStep -Id $script:IdA -Installed), (New-InstallStep -Id $script:IdB -Installed))) -Facts (New-OfferedFacts)
        $summary.Key | Should Be 'drvUpd.install.result.done'
        Get-Text -Key $summary.Key -Arguments $summary.Arguments | Should Be 'Installed 2 of 2 driver update(s): Device A; Device B. Windows Update confirmed each install.'
        $summary.Notes -contains 'drvUpd.install.rollback' | Should Be $true
        $summary.Notes -contains 'drvUpd.install.left' | Should Be $false
        $summary.Notes -contains 'drvUpd.install.nothingChanged' | Should Be $false
        Get-Text -Key 'drvUpd.install.rollback' | Should Match 'restore point'
    }
    It '(c) nothing installed: "No driver update was installed" + "Nothing was changed", and it is still in the list' {
        $step = New-InstallStep -Id $script:IdA -Failure 'Windows Update could not install it (result code 4). The driver stays as it was.' -Stage 'install' -ResultCode 4
        $summary = Get-DriverInstallSummary -Context (New-InstallContext -Chosen @($script:IdA) -Steps @($step)) -Facts (New-OfferedFacts -Ids @($script:IdA))
        $summary.Key | Should Be 'drvUpd.install.result.nothing'
        Get-Text -Key $summary.Key -Arguments $summary.Arguments | Should Be 'No driver update was installed (1 of 1 not installed): Device A.'
        $summary.Notes -contains 'drvUpd.install.nothingChanged' | Should Be $true
        Get-Text -Key 'drvUpd.install.nothingChanged' | Should Match '^Nothing was changed'
        $summary.Notes -contains 'drvUpd.install.left' | Should Be $true
        Get-Text -Key 'drvUpd.install.left' -Arguments $summary.Arguments | Should Be 'Still offered by Windows Update after the re-check (1): Device A.'
        $summary.Notes -contains 'drvUpd.install.rollback' | Should Be $false
    }
    It '(c) partly: "Installed 1 of 3", the other two named, and how many are left' {
        $steps = @((New-InstallStep -Id $script:IdA -Installed), (New-InstallStep -Id $script:IdB -Failure 'x' -Stage 'install' -ResultCode 4), (New-InstallStep -Id $script:IdC -Failure 'gone' -Stage 'search' -ResultCode $null))
        $summary = Get-DriverInstallSummary -Context (New-InstallContext -Chosen @($script:IdA, $script:IdB, $script:IdC) -Steps $steps) -Facts (New-OfferedFacts -Ids @($script:IdB, $script:IdC))
        $summary.Key | Should Be 'drvUpd.install.result.partial'
        Get-Text -Key $summary.Key -Arguments $summary.Arguments | Should Be 'Installed 1 of 3 driver update(s): Device A. Not installed: Device B; Device C.'
        $summary.Arguments.leftCount | Should Be 2
    }
    It 'a step that broke off inside the install: "not confirmed", never "nothing was changed"' {
        $summary = Get-DriverInstallSummary -Context (New-InstallContext -Chosen @($script:IdA) -Steps @(New-InstallStep -Id $script:IdA -TimedOut -Stage 'install' -ResultCode $null)) -Facts $null
        $summary.Key | Should Be 'drvUpd.install.result.unknown'
        $summary.Notes -contains 'drvUpd.install.nothingChanged' | Should Be $false
        $summary.Notes -contains 'drvUpd.install.rollback' | Should Be $true
        $summary.Notes -contains 'drvUpd.install.leftUnknown' | Should Be $true
    }
    It 'reported installed, but Windows Update still offers it at the re-check: said so, not hidden' {
        $summary = Get-DriverInstallSummary -Context (New-InstallContext -Chosen @($script:IdA) -Steps @(New-InstallStep -Id $script:IdA -Installed)) -Facts (New-OfferedFacts -Ids @($script:IdA))
        $summary.Notes -contains 'drvUpd.install.left' | Should Be $true
    }
    It 'the re-check could not ask Windows Update: what is left is "not known", not "none"' {
        $summary = Get-DriverInstallSummary -Context (New-InstallContext -Chosen @($script:IdA) -Steps @(New-InstallStep -Id $script:IdA -Installed)) -Facts (New-OfferedFacts -Failure 'offline')
        $summary.Notes -contains 'drvUpd.install.leftUnknown' | Should Be $true
        $summary.Log | Should Match 'still offered: not known'
    }
    It 'cancelled before a driver ("Close anyway"): that one is "not installed", known' {
        $skipped = [pscustomobject]@{ Command = 'Install-DriverUpdate'; Item = $script:IdB; ExitCode = $null; TimedOut = $false; Output = 'not started (cancelled)'; Error = $null; Reason = 'cancelled'; Skipped = $true; Data = $null }
        $summary = Get-DriverInstallSummary -Context (New-InstallContext -Chosen @($script:IdA, $script:IdB) -Steps @((New-InstallStep -Id $script:IdA -Installed), $skipped)) -Facts (New-OfferedFacts -Ids @($script:IdB))
        $summary.Key | Should Be 'drvUpd.install.result.partial'
        $summary.Arguments.failed | Should Be 'Device B'
    }
    It 'Ukrainian report' {
        try {
            Set-Language -Code 'uk'
            $summary = Get-DriverInstallSummary -Context (New-InstallContext -Chosen @($script:IdA) -Steps @(New-InstallStep -Id $script:IdA -Failure 'x' -Stage 'install' -ResultCode 4)) -Facts (New-OfferedFacts -Ids @($script:IdA))
            Get-Text -Key 'drvUpd.install.nothingChanged' | Should Match '^Нічого не змінено'
            Get-Text -Key $summary.Key -Arguments $summary.Arguments | Should Match 'Жодного оновлення драйвера не встановлено'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Driver install (e): only what the person chose, only what Windows Update offered' {
    $facts = New-OfferedFacts -Ids @($script:IdA, $script:IdB, $script:IdC)
    It 'the card''s button lists only that card''s update, ticked; the names are kept for the report' {
        $context = @{ ResultId = (Get-DriverUpdateCardId -Key $script:IdB) }
        $choices = @(Get-DriverUpdateChoices -Updates $facts.Updates -Context $context)
        $choices.Count | Should Be 1
        $choices[0].Value | Should Be $script:IdB
        $choices[0].IsChecked | Should Be $true
        $choices[0].Text | Should Be 'Device 2: 1.0 (2023-01-05) → 2.2 (2025-03-10)'
        $context.DriverNames[$script:IdB] | Should Be 'Device 2'
    }
    It '"Install all" lists every offered update (the confirmation shows exactly what will be installed)' {
        $choices = @(Get-DriverUpdateChoices -Updates $facts.Updates -Context @{ ResultId = 'drvupd-more' } -All)
        (@($choices | ForEach-Object { $_.Value }) -join ',') | Should Be "$($script:IdA),$($script:IdB),$($script:IdC)"
        @($choices | Where-Object { -not $_.IsChecked }).Count | Should Be 0
    }
    It 'steps only for the ticked updates the scan listed - an ID from anywhere else is dropped' {
        $steps = @(Get-DriverUpdateSteps -Chosen @($script:IdB, '44444444-4444-4444-4444-444444444444', $script:IdB) -Updates $facts.Updates -StepTimeoutMs 1000)
        $steps.Count | Should Be 1
        $steps[0].Item | Should Be $script:IdB
        $steps[0].Action | Should Be 'Install-SafeDriverUpdate'
        $steps[0].Arguments.UpdateId | Should Be $script:IdB
        $steps[0].TimeoutMs | Should Be 1000
    }
    It 'nothing ticked from the scan: no step at all' {
        @(Get-DriverUpdateSteps -Chosen @() -Updates $facts.Updates).Count | Should Be 0
        @(Get-DriverUpdateSteps -Chosen @($script:IdA) -Updates @()).Count | Should Be 0
    }
    It 'the last scan could not ask Windows Update: nothing can be chosen, and the buttons are not offered' {
        $saved = $script:CheckFacts
        try {
            $script:CheckFacts = @{ driverupdates = (New-OfferedFacts -Failure 'offline') }
            @(Get-LastDriverUpdates).Count | Should Be 0
            Test-FixAvailable -Fix $script:FixRegistry['installDriverUpdate'] | Should Be $false
            $script:CheckFacts = @{ driverupdates = $facts }
            @(Get-LastDriverUpdates).Count | Should Be 3
        }
        finally { $script:CheckFacts = $saved }
    }
}

Describe 'Driver install: the fixes, pre-checks and opt-in' {
    $script:ProUnlock = [pscustomobject]@{ Unlocked = $true; Source = 'test'; Detail = $null }      # runs a PRO install: unlocked here (the lock: ProUnlock.Tests.ps1)
    It 'both fixes: admin, restore point required, not batch-safe, not in the Quick tools strip, on the Info cards' {
        foreach ($id in 'installDriverUpdate', 'installAllDriverUpdates') {
            $fix = $script:FixRegistry[$id]
            $fix.NeedsAdmin | Should Be $true
            $fix.RequiresRestorePoint | Should Be $true
            $fix.BatchSafe | Should Be $false
            $fix.Tier | Should Be 'pro'
            $fix.AnySeverity | Should Be $true
            $fix.CheckId | Should Be 'driverupdates'
            Test-FixBatchSafe -Fix $fix | Should Be $false
        }
        $script:FixRegistry['installDriverUpdate'].OfferedFor -join ',' | Should Be 'drvUpdAvailable'
        $script:FixRegistry['installAllDriverUpdates'].OfferedFor -join ',' | Should Be 'drvUpdAvailable,drvUpdMore'
    }
    It 'offered on a "Driver update available" Info card of this PC (not on an OK or Not checked card)' {
        $saved = $script:CheckFacts
        try {
            $script:CheckFacts = @{ driverupdates = (New-OfferedFacts -Ids @($script:IdA)) }
            $card = @(ConvertTo-DriverUpdateResults -Facts $script:CheckFacts['driverupdates'])[0]
            (@(Get-OfferedFixes -Result $card | ForEach-Object { $_.Id }) -join ',') | Should Be 'installDriverUpdate,installAllDriverUpdates'
            @(Get-OfferedFixes -Result (@(ConvertTo-DriverUpdateResults -Facts (New-OfferedFacts)))[0]).Count | Should Be 0
            @(Get-OfferedFixes -Result (@(ConvertTo-DriverUpdateResults -Facts (New-OfferedFacts -Failure 'x')))[0]).Count | Should Be 0
        }
        finally { $script:CheckFacts = $saved }
    }
    It 'a graphics driver (class Display) is never installed from "Driver updates": not on its card, not listed, never a step' {
        $saved = $script:CheckFacts
        try {
            $offered = New-OfferedFacts -Ids @($script:IdA, $script:IdB)
            $offered.Updates[0].Class = 'Display'          # IdA: a graphics driver
            $script:CheckFacts = @{ driverupdates = $offered }
            $cards = @(ConvertTo-DriverUpdateResults -Facts $offered)
            $gpuCard = @($cards | Where-Object { $_.Id -eq (Get-DriverUpdateCardId -Key $script:IdA) })[0]
            $otherCard = @($cards | Where-Object { $_.Id -eq (Get-DriverUpdateCardId -Key $script:IdB) })[0]
            $gpuCard | Should Not Be $null                   # the card itself still tells what Windows Update offers
            @(Get-OfferedFixes -Result $gpuCard | ForEach-Object { $_.Id }) -contains 'installDriverUpdate' | Should Be $false
            @(Get-OfferedFixes -Result $otherCard | ForEach-Object { $_.Id }) -contains 'installDriverUpdate' | Should Be $true
            # "Install all": only the others listed, and a graphics driver handed over anyway gives no step
            @(& $script:FixRegistry['installAllDriverUpdates'].DynamicItems @{ ResultId = $otherCard.Id } | ForEach-Object { $_.Value }) -join ',' | Should Be $script:IdB
            @(& $script:FixRegistry['installAllDriverUpdates'].StepsForItems @($script:IdA, $script:IdB) | ForEach-Object { $_.Item }) -join ',' | Should Be $script:IdB
            @(& $script:FixRegistry['installDriverUpdate'].StepsForItems @($script:IdA)).Count | Should Be 0
            # only graphics drivers offered: neither button at all
            $offered.Updates[1].Class = 'Display'
            Test-FixAvailable -Fix $script:FixRegistry['installAllDriverUpdates'] | Should Be $false
            Test-FixAvailable -Fix $script:FixRegistry['installDriverUpdate'] | Should Be $false
        }
        finally { $script:CheckFacts = $saved }
    }
    It 'pre-checks: administrator, System Restore available, internet - each says what is missing' {
        @(Get-DriverInstallPrecheckProblems -IsAdmin $true -InternetOk $true -RestoreAvailable $true).Count | Should Be 0
        (Get-DriverInstallPrecheckProblems -IsAdmin $false -InternetOk $true -RestoreAvailable $true) | Should Be 'fix.precheck.admin'
        (Get-DriverInstallPrecheckProblems -IsAdmin $true -InternetOk $true -RestoreAvailable $false) | Should Be 'fixes.installDriverUpdate.precheck.restore'
        (Get-DriverInstallPrecheckProblems -IsAdmin $true -InternetOk $false -RestoreAvailable $true) | Should Be 'fixes.installDriverUpdate.precheck.internet'
        Get-PrecheckOutcome -Missing @('fixes.installDriverUpdate.precheck.internet') | Should Be 'noInternet'
        Get-Text -Key 'fix.precheck.text' | Should Match 'Nothing was changed'
    }
    It 'a failed pre-check starts nothing (no restore point, no install)' {
        Mock Test-IsAdmin { $true }
        Mock Test-InternetQuick { $false }
        Mock Test-SystemRestoreAvailable { $true }
        Mock Get-ChangeState { 'free' }
        Mock Show-ConfirmDialog { $false }
        Mock Write-ActionLog { }
        Mock Set-ToolsResult { }
        Mock Start-RestorePoint { }
        Mock Start-FixRun { }
        Mock Test-FixesAllowed { $true }
        $savedEnabled = $script:SafeDriverInstallEnabled
        $script:SafeDriverInstallEnabled = $true      # the pre-check as it will run once the safe install is switched on
        try { Invoke-Fix -FixId 'installDriverUpdate' -ResultId 'drvupd-x' } finally { $script:SafeDriverInstallEnabled = $savedEnabled }
        Assert-MockCalled Start-RestorePoint -Times 0 -Exactly -Scope It
        Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It
        Assert-MockCalled Write-ActionLog -Scope It -ParameterFilter { $Result -match 'pre-check failed \(internet\)' }
    }
    It 'the confirmation says the restore point is required (and not the usual "continue without it")' {
        Get-Text -Key 'fix.note.restorePointRequired' | Should Match 'required: if Windows cannot create one, nothing is installed'
    }
}

Describe 'Driver install: texts from thresholds.json' {
    $original = $script:Paths.Thresholds
    $temp = Join-Path $script:TestTemp 'thresholds-driverinstall.json'
    try {
        It 'the button, the restart warning and "nothing changed" can be worded in thresholds.json' {
            $text = (Get-Content -LiteralPath $original -Raw -Encoding UTF8).Replace('"en": "Update driver"', '"en": "Update this driver"').Replace(
                '"en": "Nothing was changed: the drivers stay as they were, and the updates stay in the list."', '"en": "Nothing was changed at all."')
            Set-Content -LiteralPath $temp -Value $text -Encoding UTF8
            $script:Paths.Thresholds = $temp
            Import-Thresholds
            Set-Language -Code 'en'
            Get-Text -Key 'fixes.installDriverUpdate.title' | Should Be 'Update this driver'
            Get-Text -Key 'drvUpd.install.nothingChanged' | Should Be 'Nothing was changed at all.'
        }
    }
    finally {
        $script:Paths.Thresholds = $original
        Import-Thresholds
        Set-Language -Code 'en'
        Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue
    }
    It 'the step''s time limit comes from thresholds.json "driverUpdates.installTimeoutMs"' {
        $script:DriverInstallLimits.StepTimeoutMs | Should Be ([int](Get-Threshold 'driverUpdates.installTimeoutMs'))
    }
}

Describe 'Device driver (E2): the install step checks the device again, right before it (mocked)' {
    Mock Test-SafeDriverInstallLive { $true }      # the step switched on, as in the release (the tests' default is off)
    $savedData = $script:StepData
    $savedView = $script:ViewOnlyMode
    $script:ViewOnlyMode = $false
    $card = 'drv-0123456789'
    # the device now, as Get-StepErrorDevices gives it (the Device ID is never in it)
    $device = {
        param([int]$Code = 28, [string]$Class = 'MTD', [string[]]$HardwareIds = @('PCI\VEN_10EC&DEV_525A&SUBSYS_08551028&REV_01', 'PCI\VEN_10EC&DEV_525A'), $Present = $true, [string]$CardId = $card)
        [pscustomobject]@{ CardId = $CardId; HardwareIds = $HardwareIds; Class = $Class; Code = $Code; Present = $Present }
    }
    # an offered driver update as the Windows Update Agent gives it
    $wuDriver = {
        param([string]$Id = $script:IdA, [string]$HardwareId = 'PCI\VEN_10EC&DEV_525A', [string]$Class = 'Extension', [bool]$Eula = $true)
        $u = New-FakeWuUpdate -Id $Id -Title "Realtek - $Class - 10.0.1" -Eula $Eula
        $u | Add-Member -NotePropertyName DriverHardwareID -NotePropertyValue $HardwareId
        $u | Add-Member -NotePropertyName DriverClass -NotePropertyValue $Class
        $u
    }
    $setUp = {
        param([object[]]$Devices, [object[]]$Offered)
        $script:Devices = @($Devices)
        $script:Fake = New-FakeWuSession -Offered $Offered
        Mock Get-StepErrorDevices { $script:Devices }
        Mock New-WuSession { $script:Fake }
        Mock New-WuUpdateCollection { , (New-Object Collections.ArrayList) }
        # after the install the device is read again (DriverInstallFlow.Tests.ps1): here it works
        Mock Get-StepDeviceState { [pscustomobject]@{ Code = 0; Present = $true; InfName = 'oem42.inf'; Version = '' } }
        Mock Get-StepDriverStore { @() }
        Mock Invoke-StepPnputil { throw 'must not be called' }
    }
    $nothingDone = {
        $script:Fake.State.Downloaded.Count | Should Be 0
        $script:Fake.State.Installed.Count | Should Be 0
        $script:StepData.Installed | Should Be $false
    }
    try {
        It 'the device still fails and the driver is made for one of its own Hardware IDs: exactly that one is installed' {
            & $setUp @(& $device) @((& $wuDriver), (& $wuDriver -Id $script:IdB))
            $output = Install-DeviceDriver -UpdateId $script:IdA -CardId $card
            $output | Should Be 'Installed: Realtek - Extension - 10.0.1. The device works now (no error in Device Manager).'
            @($script:Fake.State.Installed) -join ',' | Should Be $script:IdA
            $script:Fake.State.Criteria | Should BeExactly "IsInstalled=0 and Type='Driver'"
            $script:StepData.Installed | Should Be $true
            $script:StepData.CardId | Should Be $card
            $script:StepData.Code | Should Be 28
            $script:StepData.Display | Should Be $false
        }
        It 'the match is exact but without case or surrounding spaces, as Windows compares device IDs' {
            & $setUp @(& $device) @(& $wuDriver -HardwareId ' pci\ven_10ec&dev_525a ')
            [void](Install-DeviceDriver -UpdateId $script:IdA -CardId $card)
            $script:StepData.Installed | Should Be $true
        }
        It 'the device has no error any more (or is gone): nothing installed, Windows Update not even asked' {
            & $setUp @(& $device -CardId 'drv-ffffffffff') @(& $wuDriver)
            { Install-DeviceDriver -UpdateId $script:IdA -CardId $card } | Should Throw 'no longer has a Device Manager error'
            Assert-MockCalled New-WuSession -Times 0 -Exactly -Scope It
            & $nothingDone
        }
        It 'disabled (22), not connected (45 / not present): nothing installed' {
            foreach ($d in @((& $device -Code 22), (& $device -Code 45), (& $device -Present $false))) {
                & $setUp @($d) @(& $wuDriver)
                { Install-DeviceDriver -UpdateId $script:IdA -CardId $card } | Should Throw 'disabled or not connected'
                & $nothingDone
            }
        }
        It 'a driver not made for one of the device''s own Hardware IDs (a generic one, another device, none): nothing installed' {
            foreach ($id in 'PCI\CC_FF0000', 'PCI\VEN_10EC', 'PCI\VEN_10EC&DEV_52', 'PCI\VEN_8086&DEV_A370', '') {
                & $setUp @(& $device) @(& $wuDriver -HardwareId $id)
                { Install-DeviceDriver -UpdateId $script:IdA -CardId $card } | Should Throw 'not made for one of this device''s own hardware IDs'
                & $nothingDone
            }
        }
        It 'Windows Update no longer offers it: nothing installed' {
            & $setUp @(& $device) @(& $wuDriver -Id $script:IdB)
            { Install-DeviceDriver -UpdateId $script:IdA -CardId $card } | Should Throw 'no longer offers'
            & $nothingDone
        }
        It 'a display adapter: only on code 43 or 28, never on another error' {
            foreach ($code in 43, 28) {
                & $setUp @(& $device -Code $code -Class 'Display') @(& $wuDriver -Class 'Display')
                [void](Install-DeviceDriver -UpdateId $script:IdA -CardId $card)
                $script:StepData.Installed | Should Be $true
                $script:StepData.Display | Should Be $true
            }
            foreach ($code in 1, 10, 12, 18, 31, 39, 52) {
                & $setUp @(& $device -Code $code -Class 'Display') @(& $wuDriver)
                { Install-DeviceDriver -UpdateId $script:IdA -CardId $card } | Should Throw 'only installed when the display adapter fails with code 43 or 28'
                & $nothingDone
            }
        }
        It 'a graphics driver offered for a device of another class counts as a display adapter too' {
            & $setUp @(& $device -Code 10 -Class 'Net') @(& $wuDriver -Class 'Display')
            { Install-DeviceDriver -UpdateId $script:IdA -CardId $card } | Should Throw 'code 43 or 28'
            & $nothingDone
        }
        It 'a licence to accept, a failed download or install: as for any driver update, never accepted, nothing claimed' {
            & $setUp @(& $device) @(& $wuDriver -Eula $false)
            { Install-DeviceDriver -UpdateId $script:IdA -CardId $card } | Should Throw 'licence'
            & $nothingDone
            $script:Devices = @(& $device); $script:Fake = New-FakeWuSession -Offered @(& $wuDriver) -InstallCode 4
            { Install-DeviceDriver -UpdateId $script:IdA -CardId $card } | Should Throw 'The driver stays as it was'
            $script:StepData.Installed | Should Be $false
            $script:StepData.ResultCode | Should Be 4
        }
        It 'a restart Windows asks for is only reported' {
            & $setUp @(& $device) @(& $wuDriver)
            $script:Fake = New-FakeWuSession -Offered @(& $wuDriver) -Reboot $true
            Mock Restart-Computer { throw 'must never be called' }
            Install-DeviceDriver -UpdateId $script:IdA -CardId $card | Should Match 'does not restart by itself'
            $script:StepData.RebootRequired | Should Be $true
            Assert-MockCalled Restart-Computer -Times 0 -Exactly -Scope It
        }
        It 'not an update ID, not a device card: refused before anything is read' {
            Mock Get-StepErrorDevices { throw 'must not be called' }
            Mock New-WuSession { throw 'must not be called' }
            { Install-DeviceDriver -UpdateId "x'; Restart-Computer" -CardId $card } | Should Throw 'Not a Windows Update ID'
            { Install-DeviceDriver -UpdateId $script:IdA -CardId 'PCI\VEN_10EC&DEV_525A' } | Should Throw 'Not a device card'
            { Install-DeviceDriver -UpdateId $script:IdA -CardId 'drvupd-0123456789' } | Should Throw 'Not a device card'
            Assert-MockCalled Get-StepErrorDevices -Times 0 -Exactly -Scope It
            Assert-MockCalled New-WuSession -Times 0 -Exactly -Scope It
        }
        It '"view only": refused, nothing read or installed' {
            Mock Get-StepErrorDevices { throw 'must not be called' }
            $script:ViewOnlyMode = $true
            try { { Install-DeviceDriver -UpdateId $script:IdA -CardId $card } | Should Throw 'View-only' }
            finally { $script:ViewOnlyMode = $false }
            Assert-MockCalled Get-StepErrorDevices -Times 0 -Exactly -Scope It
        }
        It 'no hardware ID in what it says or keeps: messages and step data' {
            $said = @()
            foreach ($case in @(@{ D = (& $device -CardId 'drv-ffffffffff'); U = (& $wuDriver) }, @{ D = (& $device); U = (& $wuDriver -HardwareId 'PCI\CC_FF0000') },
                    @{ D = (& $device -Code 10 -Class 'Display'); U = (& $wuDriver) }, @{ D = (& $device); U = (& $wuDriver) })) {
                & $setUp @($case.D) @($case.U)
                try { $said += [string](Install-DeviceDriver -UpdateId $script:IdA -CardId $card) } catch { $said += $_.Exception.Message }
                ($script:StepData | ConvertTo-Json -Compress) | Should Not Match 'VEN_|CC_FF'
            }
            ($said -join ' ') | Should Not Match 'VEN_|CC_FF'
        }
        It 'the code never restarts, never accepts a licence, never uses another source; allowlisted, Windows does the work' {
            foreach ($name in 'Install-DeviceDriver', 'Install-OfferedDriverUpdate', 'Find-OfferedDriverUpdate', 'Install-DriverUpdate') {
                (Get-Command $name).Definition | Should Not Match 'Restart-Computer|shutdown|AcceptEula|ServerSelection|ServiceID'
            }
            $AllowedActions -contains 'Install-DeviceDriver' | Should Be $true
            $ViewOnlyActions -contains 'Install-DeviceDriver' | Should Be $false
            Test-StopConfirmable -Kind Action -Name 'Install-DeviceDriver' | Should Be $false
            Test-StepBlocks -Kind Action -Name 'Install-DeviceDriver' | Should Be $false
        }
        It 'the step E1 builds is exactly what this action takes' {
            $step = @(Get-DeviceDriverSteps -Chosen @($script:IdA) -CardId $card -Install ([pscustomobject]@{ Offers = @([pscustomobject]@{ Id = $script:IdA }) }) -StepTimeoutMs 1000)[0]
            $step.Action | Should Be 'Install-DeviceDriver'
            $parameters = @((Get-Command Install-DeviceDriver).Parameters.Keys | Where-Object { $_ -in 'UpdateId', 'CardId' })
            @($step.Arguments.Keys | Sort-Object) -join ',' | Should Be (@($parameters | Sort-Object) -join ',')
        }
    }
    finally { $script:StepData = $savedData; $script:ViewOnlyMode = $savedView }
}

# its own Describe: the device read is mocked in the one above for the whole Describe (a Pester 3 mock lasts that long)
Describe 'Device driver (E2): how the step reads the devices with an error' {
    It 'the devices are read with the card''s own id (the same hash as the device card), the Device ID is dropped' {
        $deviceId = 'PCI\VEN_10EC&DEV_525A&SUBSYS_08551028&REV_01\4&2B8260C2&0&00E5'
        Mock Get-CimInstance { @([pscustomobject]@{ DeviceID = 'PCI\VEN_10EC&DEV_525A&SUBSYS_08551028&REV_01\4&2B8260C2&0&00E5'; HardwareID = @(' PCI\VEN_10EC&DEV_525A ', $null); PNPClass = 'MTD'; ConfigManagerErrorCode = 28; Present = $true }) } -ParameterFilter { $ClassName -eq 'Win32_PnPEntity' }
        $read = @(Get-StepErrorDevices)
        $read.Count | Should Be 1
        $read[0].CardId | Should Be (Get-DeviceCardId -DeviceId $deviceId)
        @($read[0].HardwareIds) -join '|' | Should Be 'PCI\VEN_10EC&DEV_525A'
        $read[0].Code | Should Be 28
        $read[0].Class | Should Be 'MTD'
        @($read[0].PSObject.Properties.Name) -contains 'DeviceID' | Should Be $false
        ($read[0] | ConvertTo-Json -Compress) | Should Not Match '2B8260C2'
    }
}
