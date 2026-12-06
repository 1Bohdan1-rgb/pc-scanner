. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Drivers as a step of its own after the scan (1.2): the scan never asks Windows Update; "Check driver updates" in the
# Drivers block runs the same check with its own progress, and its Info cards (with their install buttons) are shown in
# that block. The background job and Windows Update are always fakes here: no test goes to the network.

$script:StepIdA = '11111111-1111-1111-1111-111111111111'
$script:StepIdB = '22222222-2222-2222-2222-222222222222'

function New-StepFacts {
    param([string[]]$Ids = @(), [string]$Failure)
    [pscustomobject]@{
        Online = $true; Error = $(if ($Failure) { $Failure } else { $null }); ResultCode = 2; InstalledError = $null
        Updates = @($Ids | ForEach-Object {
                [pscustomobject]@{ Id = $_; Title = "Contoso - Display - 2.$($_.Substring(0, 1))"; Model = "Device $($_.Substring(0, 1))"; Manufacturer = 'Contoso'; Provider = 'Contoso'
                    Class = 'System'; HardwareId = 'PCI\VEN_1'; Version = "2.$($_.Substring(0, 1))"; Date = (Get-Date '2025-03-10'); Current = $null }
            })
    }
}

# A finished background job, as Start-BackgroundJob returns one.
function New-DoneJob { [pscustomobject]@{ Name = 'driverupdates'; Dedicated = $true; Handle = [pscustomobject]@{ IsCompleted = $true }; State = @{ Started = (Get-Date) } } }
function New-BusyJob { [pscustomobject]@{ Name = 'driverupdates'; Dedicated = $true; Handle = [pscustomobject]@{ IsCompleted = $false }; State = @{ Started = (Get-Date) } } }

Describe 'Drivers step (a): the scan itself never asks Windows Update' {
    It 'driverupdates is a step of its own: in no scan list, still in the registry for the step and the re-check' {
        $check = @($script:CheckRegistry | Where-Object Id -eq 'driverupdates')[0]
        $check.OnDemand | Should Be $true
        foreach ($mode in 'Quick', 'Full') { @(Get-ScanChecks -Mode $mode | Where-Object Id -eq 'driverupdates').Count | Should Be 0 }
        @(Get-OnDemandCheckIds) -join ',' | Should Be 'driverupdates'
        (Get-DriverStepCheck).Background.Command | Should Be 'Get-DriverUpdateFacts'
    }
    It 'the scan that runs is the one scan, without it (also in demo mode)' {
        $ids = @(Get-ScanChecks -Mode (Get-SelectedScanMode) | ForEach-Object Id)
        $ids -contains 'driverupdates' | Should Be $false
        $ids -contains 'integrity' | Should Be $true
        $saved = $script:DemoMode
        try { $script:DemoMode = $true; @(Get-ScanChecks -Mode Full | ForEach-Object Id) -contains 'driverupdates' | Should Be $false }
        finally { $script:DemoMode = $saved }
    }
    It 'no other check of the scan reads Windows Update for drivers' {
        foreach ($check in @(Get-ScanChecks -Mode Full)) {
            foreach ($file in @($check.Background.Files)) { (Get-Content -LiteralPath $file -Raw) | Should Not Match "Type='Driver'" }
        }
    }
}

Describe 'Drivers step: what the block shows (pure)' {
    $available = { param($Id) New-ScanResult -Id $Id -CheckId 'driverupdates' -Severity Info -TextKey 'drvUpdAvailable' }
    It 'not asked yet: the explanation and "Check driver updates", enabled' {
        $view = Get-DriverStepView -State 'idle' -Allowed $true
        $view.TextKey | Should Be 'driverStep.idle'
        $view.ButtonKey | Should Be 'driverStep.check'
        $view.ButtonEnabled | Should Be $true
        $view.ProgressVisible | Should Be $false
        Get-Text -Key 'driverStep.idle' | Should Match 'not part of the scan'
        Get-Text -Key 'driverStep.idle' | Should Match 'Free'
    }
    It 'running: its own progress (never 100 % before the answer), the button off' {
        $view = Get-DriverStepView -State 'running' -Allowed $false -ElapsedMs 20000 -TimeoutMs 90000
        $view.ProgressVisible | Should Be $true
        $view.ButtonEnabled | Should Be $false
        $view.ButtonKey | Should Be 'driverStep.checking'
        $view.Percent | Should Be 44
        (Get-DriverStepView -State 'running' -ElapsedMs 89000 -TimeoutMs 90000).Percent | Should Be 95
        Get-Text -Key 'driverStep.progress' -Arguments $view.Arguments | Should Be 'Windows Update is searching: 20 s (at most 90 s)'
    }
    It 'done: found (also counting "More driver updates"), none, or "Not checked" - never a problem' {
        $more = New-ScanResult -Id 'drvupd-more' -CheckId 'driverupdates' -Severity Info -TextKey 'drvUpdMore' -TextArgs @{ count = [double]3 }
        $view = Get-DriverStepView -State 'done' -Results @((& $available 'a'), (& $available 'b'), $more) -Allowed $true
        $view.TextKey | Should Be 'driverStep.found'
        $view.Arguments.count | Should Be 5
        $view.ButtonKey | Should Be 'driverStep.checkAgain'
        (Get-DriverStepView -State 'done' -Results @(New-ScanResult -Id 'drvupd-none' -CheckId 'driverupdates' -Severity OK -TextKey 'drvUpdNone')).TextKey | Should Be 'driverStep.none'
        (Get-DriverStepView -State 'done' -Results @(New-ScanResult -Id 'x' -CheckId 'driverupdates' -Severity Unknown -TextKey 'checkFailed')).TextKey | Should Be 'driverStep.notChecked'
        Get-Text -Key 'driverStep.notChecked' | Should Match 'not a problem'
    }
}

Describe 'Drivers step (b) and (c): on the real window' {
    $script:ProUnlock = [pscustomobject]@{ Unlocked = $true; Source = 'test'; Detail = $null }      # runs a PRO install: unlocked here (the lock: ProUnlock.Tests.ps1)
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Last = $script:LastScan; Facts = $script:CheckFacts; Step = $script:DriverStep; Scanning = $script:IsScanning; Busy = $script:FixInProgress
        Handled = $script:RestorePointHandled; Status = $script:RestorePointStatus }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
    Update-UiStrings
    Mock Initialize-ToolsPanel { }
    Mock Update-BatchButton { }
    Mock Test-ScanIsThisPc { $true }
    Mock Test-FixesAllowed { $true }
    Mock Get-BackgroundJobRunningMs { 1500 }
    Mock Write-Log { }
    $warning = { New-ScanResult -Id 'wu-1-last' -CheckId 'updates' -Severity Warning -TextKey 'wuLastOld' -TextArgs @{ days = 45; date = '2026-09-01'; id = 'KB1' } }
    $newScan = {
        $script:IsScanning = $false; $script:FixInProgress = $false; $script:DemoMode = $false
        $script:CheckFacts = @{}
        $script:DriverStep = @{ State = 'idle' }
        $results = @(& $warning)
        foreach ($r in $results) { $r | Add-Member -NotePropertyName ProducedBy -NotePropertyValue $r.CheckId -Force }
        $script:LastScan = [pscustomobject]@{ Context = [pscustomobject]@{ Source = 'Local' }; Results = $results; Profile = 'work'; Mode = 'Full'; Started = (Get-Date); Finished = (Get-Date) }
        Show-ScanResults -Results $results
        $script:UI.PermissionCheck.IsChecked = $true
    }
    $mainIds = { @($script:UI.ResultsPanel.Children | ForEach-Object { $_.Tag.Id }) }
    $blockIds = { @($script:UI.DriversCards.Children | ForEach-Object { $_.Tag.Id }) }
    try {
        It 'after a scan of this PC the Drivers block is there, not asked yet, with its icon place and its own progress bar' {
            & $newScan
            $script:UI.DriversSection.Visibility | Should Be 'Visible'
            $script:UI.DriversCheckButton.IsEnabled | Should Be $true
            $script:UI.DriversCheckText.Text | Should Be 'Check driver updates'
            $script:UI.DriversProgressArea.Visibility | Should Be 'Collapsed'
            $script:UI.ContainsKey('DriversIconImage') | Should Be $true
            $script:UI.ContainsKey('DriversProgress') | Should Be $true
            [object]::ReferenceEquals($script:UI.DriversProgress, $script:UI.ScanProgress) | Should Be $false
            $script:UI.DriversIconGlyph.Visibility | Should Be 'Visible'           # no asset yet: the glyph
        }
        It 'not during a scan, not without a scan, not for another PC' {
            & $newScan
            $script:IsScanning = $true; Update-DriversSection
            $script:UI.DriversSection.Visibility | Should Be 'Collapsed'
            $script:IsScanning = $false; $script:LastScan = $null; Update-DriversSection
            $script:UI.DriversSection.Visibility | Should Be 'Collapsed'
            & $newScan
            Mock Test-ScanIsThisPc { $false }
            Update-DriversSection
            $script:UI.DriversSection.Visibility | Should Be 'Collapsed'
            Test-DriverStepAllowed | Should Be $false
            Mock Test-ScanIsThisPc { $true }          # a mock made in an It stays for the whole Describe (Pester 3)
        }
        It '(b) the button starts the check on its own: one job, its own progress, the scan untouched' {
            & $newScan
            Mock Start-BackgroundJob { New-BusyJob }
            $script:UI.ScanProgress.Value = 100
            Start-DriverStep
            Assert-MockCalled Start-BackgroundJob -Times 1 -Exactly -Scope It -ParameterFilter { $Command -eq 'Get-DriverUpdateFacts' -and $Parameters.Online -eq $true -and $Dedicated }
            $script:DriverStep.State | Should Be 'running'
            $script:IsScanning | Should Be $false
            $script:UI.ScanProgress.Value | Should Be 100
            $script:UI.DriversProgressArea.Visibility | Should Be 'Visible'
            $script:UI.DriversCheckButton.IsEnabled | Should Be $false
            $script:UI.DriversCheckText.Text | Should Be 'Checking...'
            Start-DriverStep          # a second press while it runs starts nothing
            Assert-MockCalled Start-BackgroundJob -Times 1 -Exactly -Scope It
            Reset-DriverStep
        }
        It '(b) the answer: Info cards in the Drivers block, never in the main list, and the health score stays' {
            & $newScan
            $before = Get-HealthScore -Results $script:LastScan.Results
            Mock Start-BackgroundJob { New-DoneJob }
            Mock Receive-BackgroundJob { New-StepFacts -Ids @($script:StepIdA, $script:StepIdB) }
            Start-DriverStep
            Step-DriverStep
            $script:DriverStep.State | Should Be 'done'
            $cards = @(Get-DriverStepResults -Results $script:LastScan.Results)
            $cards.Count | Should Be 2
            @($cards | Where-Object { $_.Severity -ne 'Info' -or $_.TextKey -ne 'drvUpdAvailable' }).Count | Should Be 0
            @($cards | Where-Object { $_.ProducedBy -ne 'driverupdates' }).Count | Should Be 0
            (& $blockIds) -join ',' | Should Be (@($cards | ForEach-Object Id) -join ',')
            @(& $mainIds | Where-Object { $_ -like 'drvupd-*' }).Count | Should Be 0
            (& $mainIds) -contains 'wu-1-last' | Should Be $true
            Get-HealthScore -Results $script:LastScan.Results | Should Be $before
            $script:HealthScore | Should Be $before
            $script:UI.DriversText.Text | Should Match 'Windows Update offers 2 driver update'
            $script:UI.DriversCheckText.Text | Should Be 'Check again'
            $script:UI.DriversProgressArea.Visibility | Should Be 'Collapsed'
            $script:CheckFacts['driverupdates'].Updates.Count | Should Be 2
            @(Get-ResultCards | Where-Object { $_.Tag.Id -like 'drvupd-*' }).Count | Should Be 2      # filter, language, fixes see them
        }
        It '(b) none offered: one OK card in the block' {
            & $newScan
            Mock Start-BackgroundJob { New-DoneJob }
            Mock Receive-BackgroundJob { New-StepFacts }
            Start-DriverStep; Step-DriverStep
            (& $blockIds) -join ',' | Should Be 'drvupd-none'
            $script:UI.DriversText.Text | Should Be 'Windows Update offers no driver update for this PC.'
        }
        It 'Windows Update not reachable, no answer, or no answer in time: "Not checked", score and its "~" untouched' {
            foreach ($case in @(
                    @{ Receive = { New-StepFacts -Failure '0x8024402C: no connection' }; Job = { New-DoneJob }; Timeout = $false }
                    @{ Receive = { throw 'the job broke' }; Job = { New-DoneJob }; Timeout = $false }
                    @{ Receive = { $null }; Job = { New-BusyJob }; Timeout = $true })) {
                & $newScan
                $before = Get-HealthScore -Results $script:LastScan.Results
                $gaps = @(Get-HealthScoreGaps -Results $script:LastScan.Results -Context $null -Demo $false).Count
                Mock Start-BackgroundJob $case.Job
                Mock Receive-BackgroundJob $case.Receive
                Mock Stop-BackgroundJob { }
                if ($case.Timeout) { Mock Get-BackgroundJobRunningMs { 999999 } } else { Mock Get-BackgroundJobRunningMs { 1500 } }
                Start-DriverStep; Step-DriverStep
                $cards = @(Get-DriverStepResults -Results $script:LastScan.Results)
                $cards.Count | Should Be 1
                $cards[0].Severity | Should Be 'Unknown'
                @($cards | Where-Object { $_.Severity -in 'Critical', 'Warning' }).Count | Should Be 0
                Get-HealthScore -Results $script:LastScan.Results | Should Be $before
                @(Get-HealthScoreGaps -Results $script:LastScan.Results -Context $null -Demo $false).Count | Should Be $gaps
                $script:UI.DriversText.Text | Should Match '^Not checked'
            }
            Mock Get-BackgroundJobRunningMs { 1500 }
        }
        It 'a new scan meanwhile: the late answer is dropped, and the step starts again from "not asked"' {
            & $newScan
            Mock Start-BackgroundJob { New-BusyJob }
            Mock Stop-BackgroundJob { }
            Start-DriverStep
            $first = $script:DriverStep
            & $newScan                                      # (Start-Scan calls Reset-DriverStep; here: a new LastScan)
            $script:DriverStep = $first
            Complete-DriverStep -Output (New-StepFacts -Ids @($script:StepIdA))
            @(Get-DriverStepResults -Results $script:LastScan.Results).Count | Should Be 0
            $script:DriverStep.State | Should Be 'idle'
            (Get-Command Start-Scan).Definition | Should Match 'Reset-DriverStep'
            (Get-Command Stop-ScanAfterError).Definition | Should Match 'Reset-DriverStep'
        }
        It '(c) the install buttons are on the step''s cards, exactly as before' {
            & $newScan
            Mock Start-BackgroundJob { New-DoneJob }
            Mock Receive-BackgroundJob { New-StepFacts -Ids @($script:StepIdA, $script:StepIdB) }
            Start-DriverStep; Step-DriverStep
            $card = $script:UI.DriversCards.Children[0]
            (@($card.FindName('FixButtons').Children | Where-Object { $_.Tag -is [hashtable] -and $_.Tag.FixId } | ForEach-Object { $_.Tag.FixId }) -join ',') | Should Be 'installDriverUpdate,installAllDriverUpdates'
        }
        It '(c) installing from the block: the same flow - that one update listed, restore point first, nothing runs before it' {
            & $newScan
            Mock Start-BackgroundJob { New-DoneJob }
            Mock Receive-BackgroundJob { New-StepFacts -Ids @($script:StepIdA, $script:StepIdB) }
            Start-DriverStep; Step-DriverStep
            $cardId = Get-DriverUpdateCardId -Key $script:StepIdB
            Mock Test-IsAdmin { $true }
            Mock Test-InternetQuick { $true }
            Mock Test-SystemRestoreAvailable { $true }
            Mock Get-ChangeState { 'free' }
            Mock Write-ActionLog { }
            Mock Show-ConfirmDialog { $global:StepChecks = @($Checks); $true }
            Mock Start-RestorePoint { $global:StepContext = $Context }
            Mock Start-FixRun { }
            $script:RestorePointHandled = $false; $script:RestorePointStatus = $null
            $savedEnabled = $script:SafeDriverInstallEnabled
            $script:SafeDriverInstallEnabled = $true      # the flow as it runs once the safe install is switched on
            try {
                Invoke-Fix -FixId 'installDriverUpdate' -ResultId $cardId
                (@($global:StepChecks | ForEach-Object { $_.Value }) -join ',') | Should Be $script:StepIdB
                Assert-MockCalled Start-RestorePoint -Times 1 -Exactly -Scope It
                Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It
                @($global:StepContext.Steps).Count | Should Be 1
                @($global:StepContext.Steps)[0].Action | Should Be 'Install-SafeDriverUpdate'
                @($global:StepContext.Steps)[0].Arguments.UpdateId | Should Be $script:StepIdB
            }
            finally { $script:SafeDriverInstallEnabled = $savedEnabled; Set-FixBusy $false; $script:FixBannerState = $null; Remove-Variable -Name StepChecks, StepContext -Scope Global -ErrorAction SilentlyContinue }
        }
        It '(c) the re-check after an install puts its cards back into the Drivers block' {
            & $newScan
            Mock Start-BackgroundJob { New-DoneJob }
            Mock Receive-BackgroundJob { New-StepFacts -Ids @($script:StepIdA) }
            Start-DriverStep; Step-DriverStep
            $again = @(ConvertTo-DriverUpdateResults -Facts (New-StepFacts))
            foreach ($r in $again) { $r | Add-Member -NotePropertyName ProducedBy -NotePropertyValue 'driverupdates' -Force }
            Update-CategoryResults -CheckId 'driverupdates' -Results $again          # what Complete-FixRecheck does
            (& $blockIds) -join ',' | Should Be 'drvupd-none'
            @(& $mainIds | Where-Object { $_ -like 'drvupd-*' }).Count | Should Be 0
        }
        It 'a fix running: the button waits' {
            & $newScan
            $script:FixInProgress = $true
            Update-DriversSection
            $script:UI.DriversCheckButton.IsEnabled | Should Be $false
            $script:FixInProgress = $false
        }
        It 'the icon: assets\drivers.png when it is there, else the glyph' {
            & $newScan
            Set-DriversIcon -Path (Join-Path $TestDrive 'missing.png')
            $script:UI.DriversIconGlyph.Visibility | Should Be 'Visible'
            $png = Join-Path $TestDrive 'drivers.png'
            [IO.File]::WriteAllBytes($png, [Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=='))
            Set-DriversIcon -Path $png
            $script:UI.DriversIconImage.Visibility | Should Be 'Visible'
            $script:UI.DriversIconGlyph.Visibility | Should Be 'Collapsed'
            $script:Paths.DriversIcon | Should Match 'assets\\drivers\.png$'
        }
        It 'Ukrainian' {
            & $newScan
            Set-Language -Code 'uk'
            try {
                Update-UiStrings; Update-DriversSection
                $script:UI.DriversCheckText.Text | Should Be 'Перевірити оновлення драйверів'
                $script:UI.DriversText.Text | Should Match 'не частина перевірки'
            }
            finally { Set-Language -Code 'en'; Update-UiStrings }
        }
    }
    finally {
        $script:UI = $saved.UI; $script:LastScan = $saved.Last; $script:CheckFacts = $saved.Facts; $script:DriverStep = $saved.Step
        $script:IsScanning = $saved.Scanning; $script:FixInProgress = $saved.Busy; $script:DemoMode = $false
        $script:RestorePointHandled = $saved.Handled; $script:RestorePointStatus = $saved.Status
    }
}
