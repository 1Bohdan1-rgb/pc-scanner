. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')

# "Repair from a Windows ISO" on the component store dead-end card: opt-in, a source the person names, an image that
# matches this Windows, a required restore point, DISM /Source /LimitAccess, no restart, an honest report.
# DISM, Get-WindowsImage, Checkpoint-Computer and the dialogs are fakes: nothing runs, is created or is read on this PC.

$script:ThisWindows = [pscustomobject]@{ Build = '19045'; EditionID = 'Professional'; ProductName = 'Windows 10 Pro'; Architecture = 'AMD64' }

# A fake install.wim: a real file (the person chose it), its images given by the Get-WindowsImage mock.
function New-FakeImageFile {
    param([string]$Name = 'install.wim')
    $folder = Join-Path $TestDrive 'iso\sources'
    [void](New-Item -ItemType Directory -Path $folder -Force)
    $path = Join-Path $folder $Name
    Set-Content -LiteralPath $path -Value 'not a real image' -Encoding ASCII
    $path
}

# Get-WindowsImage as it answers: the list without -Index, the details of one image with -Index.
function Set-FakeImages {
    param([object[]]$Images)
    $global:IsoFakeImages = @($Images)
    Mock Get-WindowsImage {
        # Pester 3 gives a mock its parameters as variables ($PSBoundParameters stays empty)
        if ($Index) { $wanted = [int]$Index; @($global:IsoFakeImages | Where-Object { $_.ImageIndex -eq $wanted })[0] }
        else { $global:IsoFakeImages | ForEach-Object { [pscustomobject]@{ ImageIndex = $_.ImageIndex; ImageName = $_.ImageName } } }
    }
}

function New-FakeImage {
    param([int]$Index, [string]$Name, [string]$Edition, [string]$Version = '10.0.19045.2965', $Arch = 9)
    [pscustomobject]@{ ImageIndex = $Index; ImageName = $Name; EditionId = $Edition; Version = $Version; Architecture = $Arch }
}

function Get-StoreCard {
    param([string]$State)
    @(ConvertTo-IntegrityResults -Facts ([pscustomobject]@{ State = $State; Error = $(if ($State) { $null } else { 'DISM not available' }) }))[0]
}

function New-DismRun {
    param($ExitCode = 0, [switch]$TimedOut, [string]$Failure, [switch]$Skipped)
    [pscustomobject]@{ Success = ($ExitCode -in 0, 3010 -and -not $TimedOut -and -not $Failure -and -not $Skipped); Steps = @([pscustomobject]@{
                Command = 'dism'; ExitCode = $(if ($TimedOut -or $Failure -or $Skipped) { $null } else { $ExitCode }); TimedOut = [bool]$TimedOut
                Error = $(if ($Failure) { $Failure } else { $null }); Skipped = [bool]$Skipped; Output = '' }) }
}

Describe 'ISO repair: only on the dead-end card, only on request' {
    $deadEnd = New-ScanResult -Id 'sys-2-deadend' -CheckId 'integrity' -Severity Info -TextKey 'sysDeadEnd'
    $repairable = New-ScanResult -Id 'sys-1' -CheckId 'integrity' -Severity Warning -TextKey 'sysRepairable'
    $broken = New-ScanResult -Id 'sys-1' -CheckId 'integrity' -Severity Critical -TextKey 'sysBroken'
    Mock Test-FixesAllowed { $true }
    It 'the dead-end card: the ISO repair, and NOT the standard online repair (it cannot help there)' {
        (@(Get-OfferedFixes -Result $deadEnd | ForEach-Object Id) -join ',') | Should Be 'repairFromIso'
    }
    It 'the damaged-store cards keep the standard online repair, and get no ISO repair' {
        foreach ($card in $repairable, $broken) {
            $ids = @(Get-OfferedFixes -Result $card | ForEach-Object Id)
            $ids -contains 'repairSystem' | Should Be $true
            $ids -contains 'repairFromIso' | Should Be $false
        }
    }
    It 'opt-in: never batch-safe, a restore point required, administrator, no restart by PC Scanner' {
        $fix = $script:FixRegistry['repairFromIso']
        $fix.BatchSafe | Should Be $false
        Test-FixBatchSafe -Fix $fix | Should Be $false
        $fix.RequiresRestorePoint | Should Be $true
        $fix.NeedsAdmin | Should Be $true
        $fix.NeedsReboot | Should Be $false
        $fix.Kind | Should Be 'Fix'
        @($fix.Steps).Count | Should Be 0          # the step exists only once the person chose a source
    }
    It 'never during a scan: the press does nothing, not even the source dialog' {
        $saved = $script:IsScanning
        try {
            $script:IsScanning = $true
            Mock Select-IsoRepairSource { throw 'must not be asked' }
            Invoke-Fix -FixId 'repairFromIso' -ResultId 'sys-2-deadend'
            Assert-MockCalled Select-IsoRepairSource -Times 0 -Exactly -Scope It
        }
        finally { $script:IsScanning = $saved }
    }
    It 'the dead-end card points to the button now, and still says nothing starts by itself' {
        Get-Text -Key 'result.sysDeadEnd.next' | Should Match 'Nothing is started by itself'
        (@(Get-ResultText -Result $deadEnd -Field 'steps') -join ' ') | Should Match 'Repair from a Windows ISO'
    }
}

Describe 'ISO repair: the source and the image (pure, mocked)' {
    Mock Get-RunningWindowsIdentity { $script:ThisWindows }
    It 'no source chosen: nothing to choose, and it says so' {
        $context = @{}
        @(Get-IsoRepairChoices -Context $context -Selected $null).Count | Should Be 0
        $context.NothingKey | Should Be 'fixes.repairFromIso.noSource'
        Get-Text -Key $context.NothingKey | Should Match '^No source was chosen: nothing was started'
    }
    It 'not an install image (another file, a folder without one): nothing to choose' {
        $other = Join-Path $TestDrive 'notes.txt'
        Set-Content -LiteralPath $other -Value 'x'
        foreach ($path in $other, $TestDrive) {
            $context = @{}
            @(Get-IsoRepairChoices -Context $context -Selected $path).Count | Should Be 0
            $context.NothingKey | Should Be 'fixes.repairFromIso.notImage'
        }
    }
    It 'the ISO''s drive / folder is enough: its sources\install.wim (or .esd) is used' {
        $wim = New-FakeImageFile
        Resolve-IsoRepairSource -Path (Join-Path $TestDrive 'iso') | Should Be $wim
        Resolve-IsoRepairSource -Path $wim | Should Be $wim
        Resolve-IsoRepairSource -Path '' | Should Be $null
    }
    It 'the source does not match this Windows (build, edition or architecture): it stops and says why - no index guessed' {
        $wim = New-FakeImageFile
        Set-FakeImages @(
            (New-FakeImage 1 'Windows 11 Pro' 'Professional' '10.0.22631.2861'),
            (New-FakeImage 2 'Windows 10 Home' 'Core'),
            (New-FakeImage 3 'Windows 10 Pro (32-bit)' 'Professional' -Arch 0))
        $context = @{}
        @(Get-IsoRepairChoices -Context $context -Selected $wim).Count | Should Be 0
        $context.NothingKey | Should Be 'fixes.repairFromIso.noMatch'
        $text = Get-Text -Key $context.NothingKey -Arguments $context.NothingArgs
        $text | Should Match 'has no image of this Windows - Windows 10 Pro \(Professional, build 19045, AMD64\)'
        $text | Should Match '1: Windows 11 Pro \(Professional, 10\.0\.22631\.2861, AMD64\)'
        $text | Should Match 'none is guessed'
        $context.NothingLog | Should Match 'no image of this Windows'
    }
    It 'the images cannot be read: nothing to choose, the error as it is' {
        $wim = New-FakeImageFile
        Mock Get-WindowsImage { throw 'An attempt was made to load a program with an incorrect format.' }
        $context = @{}
        @(Get-IsoRepairChoices -Context $context -Selected $wim).Count | Should Be 0
        $context.NothingKey | Should Be 'fixes.repairFromIso.unreadable'
        $context.NothingArgs.error | Should Match 'incorrect format'
    }
    It 'exactly one image of this Windows: it is ticked' {
        $wim = New-FakeImageFile
        Set-FakeImages @((New-FakeImage 1 'Windows 10 Home' 'Core'), (New-FakeImage 6 'Windows 10 Pro' 'Professional'))
        $context = @{}
        $choices = @(Get-IsoRepairChoices -Context $context -Selected $wim)
        $choices.Count | Should Be 1
        $choices[0].Value | Should Be '6'
        $choices[0].IsChecked | Should Be $true
        $context.IsoSource | Should Be $wim
    }
    It 'several images of this Windows: listed, NONE ticked, and two ticked run nothing' {
        $wim = New-FakeImageFile
        Set-FakeImages @((New-FakeImage 5 'Windows 10 Pro' 'Professional'), (New-FakeImage 6 'Windows 10 Pro N-like copy' 'Professional'))
        $context = @{}
        $choices = @(Get-IsoRepairChoices -Context $context -Selected $wim)
        $choices.Count | Should Be 2
        @($choices | Where-Object { $_.IsChecked }).Count | Should Be 0
        @(Get-IsoRepairSteps -Chosen @('5', '6') -Context $context).Count | Should Be 0
        @(Get-IsoRepairSteps -Chosen @('6') -Context $context).Count | Should Be 1
    }
    It 'the step: exactly DISM /Online /Cleanup-Image /RestoreHealth /Source:<kind>:<file>:<index> /LimitAccess' {
        $step = Get-IsoRepairStep -File 'E:\sources\install.wim' -Index 6
        $step.File | Should Be 'dism.exe'
        ($step.Args -join ' ') | Should BeExactly '/Online /Cleanup-Image /RestoreHealth /Source:wim:E:\sources\install.wim:6 /LimitAccess'
        (Get-IsoRepairStep -File 'E:\sources\install.esd' -Index 2).Args[3] | Should BeExactly '/Source:esd:E:\sources\install.esd:2'
        Get-FixCommandText -Steps @($step) | Should BeExactly 'dism /Online /Cleanup-Image /RestoreHealth /Source:wim:E:\sources\install.wim:6 /LimitAccess'
        { Get-IsoRepairSourceArgument -File 'E:\setup.exe' -Index 1 } | Should Throw
    }
    It 'a path with spaces stays one argument for DISM' {
        $step = Get-IsoRepairStep -File 'D:\My ISO\sources\install.wim' -Index 1
        Get-FixCommandText -Steps @($step) | Should Match '"/Source:wim:D:\\My ISO\\sources\\install\.wim:1"'
    }
    It 'an image matches only on build, edition and architecture together' {
        $images = @((New-FakeImage 1 'a' 'Professional' '10.0.19045.1'), (New-FakeImage 2 'b' 'professional' '10.0.19045.9' 'amd64'),
            (New-FakeImage 3 'c' 'Professional' '10.0.19041.1'), (New-FakeImage 4 'd' '' '10.0.19045.1'), (New-FakeImage 5 'e' 'Professional' ''))
        $read = @($images | ForEach-Object { [pscustomobject]@{ Index = $_.ImageIndex; Name = $_.ImageName; EditionId = $_.EditionId; Version = $_.Version; Architecture = $_.Architecture } })
        (@(Select-MatchingImages -Images $read -System $script:ThisWindows | ForEach-Object Index) -join ',') | Should Be '1,2'
    }
}

Describe 'ISO repair: the flow from the card (dialogs, restore point and DISM mocked)' {
    Mock Test-FixesAllowed { $true }
    Mock Test-IsAdmin { $true }
    Mock Test-SystemRestoreAvailable { $true }
    Mock Get-SystemDriveFreeGB { 50 }
    Mock Get-ChangeState { 'free' }
    Mock Write-ActionLog { [void]$global:IsoLog.Add([string]$Result) }
    Mock Set-ToolsResult { }
    Mock Start-FixRun { }
    Mock Set-FixBusy { }
    Mock Complete-FixFlow { }
    Mock Get-RunningWindowsIdentity { $script:ThisWindows }
    $saved = @{ Handled = $script:RestorePointHandled; Status = $script:RestorePointStatus }
    $reset = {
        $global:IsoDialogs = New-Object Collections.ArrayList; $global:IsoLog = New-Object Collections.ArrayList; $global:IsoContext = $null
        $script:RestorePointHandled = $false; $script:RestorePointStatus = $null; $script:FixInProgress = $false; $script:IsScanning = $false
    }
    Mock Show-ConfirmDialog { [void]$global:IsoDialogs.Add(@{ Message = $Message; Command = $Command; Checks = @($Checks); Notes = @($Notes) }); $true }
    Mock Start-RestorePoint { $global:IsoContext = $Context }
    try {
        It 'source not chosen: no restore point, no DISM, and the person is told' {
            & $reset
            Mock Select-IsoRepairSource { $null }
            Invoke-Fix -FixId 'repairFromIso' -ResultId 'sys-2-deadend'
            Assert-MockCalled Start-RestorePoint -Times 0 -Exactly -Scope It
            Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It
            $global:IsoDialogs[-1].Message | Should Match '^No source was chosen: nothing was started'
            ($global:IsoLog -join "`n") | Should Match 'not run: no source chosen'
        }
        It 'source of another build: no restore point, no DISM, the reason shown' {
            & $reset
            $wim = New-FakeImageFile
            Mock Select-IsoRepairSource { $wim }
            Set-FakeImages @(New-FakeImage 1 'Windows 11 Pro' 'Professional' '10.0.26100.1')
            Invoke-Fix -FixId 'repairFromIso' -ResultId 'sys-2-deadend'
            Assert-MockCalled Start-RestorePoint -Times 0 -Exactly -Scope It
            $global:IsoDialogs[-1].Message | Should Match 'has no image of this Windows'
        }
        It 'success path to the start: the image ticked, the EXACT command shown, then the restore point first' {
            & $reset
            $wim = New-FakeImageFile
            Mock Select-IsoRepairSource { $wim }
            Set-FakeImages @((New-FakeImage 1 'Windows 10 Home' 'Core'), (New-FakeImage 6 'Windows 10 Pro' 'Professional'))
            Invoke-Fix -FixId 'repairFromIso' -ResultId 'sys-2-deadend'
            $confirm = @($global:IsoDialogs | Where-Object { $_.Checks.Count })[0]
            (@($confirm.Checks | ForEach-Object { $_.Value }) -join ',') | Should Be '6'
            ($confirm.Notes -join ' ') | Should Match 'restore point is created first and is required'
            Assert-MockCalled Start-RestorePoint -Times 1 -Exactly -Scope It
            Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It         # the restore point comes first
            $global:IsoContext.Command | Should BeExactly "dism /Online /Cleanup-Image /RestoreHealth /Source:wim:$($wim):6 /LimitAccess"
            $step = @($global:IsoContext.Steps)[0]
            $step.File | Should Be 'dism.exe'
            $step.Args -contains '/LimitAccess' | Should Be $true
        }
        It 'no restore point (Checkpoint-Computer failed): DISM does not run, "nothing was changed"' {
            & $reset
            Complete-RestorePoint -Output ([pscustomobject]@{ Protection = $true; Created = $false; Error = 'Checkpoint-Computer failed' }) `
                -Context @{ Fix = $script:FixRegistry['repairFromIso']; ResultId = 'sys-2-deadend'; Command = 'dism'; Started = (Get-Date) }
            Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It
            $global:IsoDialogs[-1].Message | Should Match 'Nothing was changed'
        }
        It 'a restore point made and verified: DISM may start' {
            & $reset
            Complete-RestorePoint -Output ([pscustomobject]@{ Protection = $true; Created = $true; LatestTime = (Get-Date) }) `
                -Context @{ Fix = $script:FixRegistry['repairFromIso']; ResultId = 'sys-2-deadend'; Command = 'dism'; Started = (Get-Date) }
            Assert-MockCalled Start-FixRun -Times 1 -Exactly -Scope It
        }
    }
    finally {
        $script:RestorePointHandled = $saved.Handled; $script:RestorePointStatus = $saved.Status; $script:FixInProgress = $false
        Remove-Variable -Name IsoDialogs, IsoLog, IsoContext, IsoFakeImages -Scope Global -ErrorAction SilentlyContinue
    }
}

Describe 'ISO repair: the restore point itself is Checkpoint-Computer (mocked)' {
    $saved = $script:ViewOnlyMode
    $script:ViewOnlyMode = $false
    try {
        It 'New-RestorePoint calls Checkpoint-Computer and counts the point only when Windows lists it' {
            Mock Get-SystemProtectionState { $true }
            Mock Checkpoint-Computer { $global:IsoPointMade = $true }
            $global:IsoPointMade = $false
            Mock Get-ComputerRestorePoint { if ($global:IsoPointMade) { [pscustomobject]@{ SequenceNumber = 7; Description = 'PC Scanner - before repairFromIso'; CreationTime = [Management.ManagementDateTimeConverter]::ToDmtfDateTime((Get-Date)) } } }
            $point = New-RestorePoint -Description 'PC Scanner - before repairFromIso'
            Assert-MockCalled Checkpoint-Computer -Times 1 -Exactly -Scope It
            $point.Created | Should Be $true
        }
    }
    finally { $script:ViewOnlyMode = $saved; Remove-Variable -Name IsoPointMade -Scope Global -ErrorAction SilentlyContinue }
}

Describe 'ISO repair: the honest report' {
    It 'success: DISM 0 and the store reads healthy at the re-check' {
        $summary = Get-IsoRepairSummary -Run (New-DismRun -ExitCode 0) -Results @(Get-StoreCard 'Healthy')
        $summary.Key | Should Be 'fixes.repairFromIso.result.done'
        Get-Text -Key $summary.Key -Arguments $summary.Arguments | Should Match 'now reads healthy'
        $summary.Notes -contains 'fixes.repairFromIso.result.rollback' | Should Be $true
    }
    It 'DISM 0 but the store still damaged: said so, not "repaired"' {
        (Get-IsoRepairSummary -Run (New-DismRun) -Results @(Get-StoreCard 'Repairable')).Key | Should Be 'fixes.repairFromIso.result.stillDamaged'
    }
    It 'the store could not be read again: "not checked", never a guess, never Critical' {
        $summary = Get-IsoRepairSummary -Run (New-DismRun) -Results @(Get-StoreCard $null)
        $summary.Key | Should Be 'fixes.repairFromIso.result.notVerified'
        Get-Text -Key $summary.Key -Arguments $summary.Arguments | Should Match 'not checked'
        (Get-StoreCard $null).Severity | Should Be 'Unknown'
    }
    It 'an error code: DISM''s code as it is (0x800F081F), nothing claimed' {
        $summary = Get-IsoRepairSummary -Run (New-DismRun -ExitCode -2146498529) -Results @(Get-StoreCard 'Repairable')
        $summary.Key | Should Be 'fixes.repairFromIso.result.failed'
        $summary.Arguments.code | Should Be '0x800F081F'
        Get-Text -Key $summary.Key -Arguments $summary.Arguments | Should Match 'could not repair the component store from the ISO: 0x800F081F'
        $summary.Log | Should Match '0x800F081F'
    }
    It 'timed out / did not start / an error without a code: said as it is' {
        (Get-IsoRepairSummary -Run (New-DismRun -TimedOut) -Results @()).Arguments.code | Should Be '@fix.timeout'
        (Get-IsoRepairSummary -Run (New-DismRun -Skipped) -Results @()).Arguments.code | Should Be '@fixes.repairFromIso.notStarted'
        (Get-IsoRepairSummary -Run (New-DismRun -Failure 'Access denied') -Results @()).Arguments.code | Should Be 'Access denied'
    }
    It '3010: done, Windows asks for a restart - reported, never done by PC Scanner' {
        $summary = Get-IsoRepairSummary -Run (New-DismRun -ExitCode 3010) -Results @(Get-StoreCard 'Healthy')
        $summary.Notes -contains 'fixes.repairFromIso.result.restart' | Should Be $true
        Get-Text -Key 'fixes.repairFromIso.result.restart' | Should Match 'PC Scanner does not restart the PC'
    }
    It 'Ukrainian' {
        try {
            Set-Language -Code 'uk'
            Get-Text -Key 'fixes.repairFromIso.noSource' | Should Match '^Джерело не вибрано: нічого не запущено'
            Get-Text -Key 'fixes.repairFromIso.title' | Should Be 'Ремонт з ISO Windows'
        }
        finally { Set-Language -Code 'en' }
    }
}
