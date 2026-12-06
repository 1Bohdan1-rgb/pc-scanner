. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The fix framework (Fixes.ps1), 1.2: -DynamicChoice - ONE value of this PC chosen with radio buttons (which driver for a
# device), and -AlsoRecheck - other checks read again after a fix, before its own re-check. Nothing runs on this PC:
# the dialog, the restore point, the run and the background jobs are stand-ins.

Describe 'A fix with ONE choice (-DynamicChoice): exactly one value runs, or nothing' {
    Mock Write-ActionLog { $script:Logged.Add([string]$Result) }
    Mock Set-ToolsResult { }
    Mock Set-FixBusy { }
    Mock Start-FixRun { $script:Ran = $Context }
    Mock Start-RestorePoint { $script:Ran = $Context }
    $saved = @{ Handled = $script:RestorePointHandled; Banner = $script:FixBannerState }
    # a fix of this test only: the choice comes from $script:TestChoice, the steps say what they got
    New-FixDefinition -Id 'testOneChoice' -Tier 'pro' -CheckId 'drivers' -Risk medium -NeedsAdmin -RequiresRestorePoint -BatchSafe -Steps @() `
        -DynamicChoice { param($Context) $script:ChoiceContext = $Context; $script:TestChoice } `
        -StepsForItems { param($Chosen, $Context) $script:StepsGot = @($Chosen); foreach ($c in $Chosen) { @{ Item = $c; Action = 'Test-Nothing'; Arguments = @{ Value = $c } } } }
    $fix = $script:FixRegistry['testOneChoice']
    $newChoice = {
        param([string]$Selected = 'b', [string]$Acknowledge, [string]$Message, [string[]]$Notes = @())
        $choice = @{ Caption = 'Which one'; Options = [ordered]@{ a = 'Option A'; b = 'Option B (newest)'; c = 'Option C' }; Selected = $(if ($Selected) { $Selected } else { $null }) }
        if ($Acknowledge) { $choice.Acknowledge = $Acknowledge }
        if ($Message) { $choice.Message = $Message }
        if ($Notes.Count) { $choice.Notes = $Notes }
        $choice
    }
    # $Answer: confirm / cancel; $Pick: what the person leaves selected ('' = keeps the preselection); $Tick: the box
    $start = {
        param($Choice, [string]$Answer = 'confirm', [string]$Pick = '', [bool]$Tick = $false)
        $script:Ran = $null; $script:StepsGot = $null; $script:Dialog = $null; $script:Logged = New-Object Collections.Generic.List[string]
        $script:TestChoice = $Choice
        $script:Answer = @{ Answer = $Answer; Pick = $Pick; Tick = $Tick }
        Mock Show-ConfirmDialog {
            $script:Dialog = @{ Message = $Message; Notes = @($Notes); Choice = $Choice; Checks = $Checks; Option = $(if ($Option) { $Option.Clone() } else { $null }); Confirm = $ConfirmText }
            if (-not $CancelText) { return $true }      # the "nothing to choose" box
            if ($Choice -and $script:Answer.Pick) { $Choice.Selected = $script:Answer.Pick }
            if ($Option) { $Option.IsChecked = $script:Answer.Tick }
            $script:Answer.Answer -eq 'confirm'
        }
        $script:RestorePointHandled = $false
        Confirm-FixStart -Context @{ Fix = $fix; ResultId = 'drv-0123456789'; Command = '' }
    }
    try {
        It 'the dialog shows radio buttons (never ticks), the preselected one runs, after a restore point' {
            & $start (& $newChoice)
            $script:Dialog.Choice.Caption | Should Be 'Which one'
            @($script:Dialog.Choice.Options.Keys) -join ',' | Should Be 'a,b,c'
            $script:Dialog.Checks | Should BeNullOrEmpty
            @($script:Ran.Chosen) -join ',' | Should Be 'b'
            @($script:StepsGot) -join ',' | Should Be 'b'
            @($script:Ran.Steps).Count | Should Be 1
            @($script:Ran.Steps)[0].Arguments.Value | Should Be 'b'
            Assert-MockCalled Start-RestorePoint -Exactly 1 -Scope It
            $script:ChoiceContext.ResultId | Should Be 'drv-0123456789'          # the choice knows the card it was pressed on
            ($script:Logged -join '|') | Should Match 'items chosen: b \(one of 3\)'
        }
        It 'the person picks another one: only that one runs' {
            & $start (& $newChoice) -Pick 'c'
            @($script:Ran.Chosen) -join ',' | Should Be 'c'
            @($script:StepsGot) -join ',' | Should Be 'c'
        }
        It 'nothing preselected and nothing picked: nothing runs, no restore point, logged why' {
            & $start (& $newChoice -Selected '')
            $script:Ran | Should Be $null
            Assert-MockCalled Start-RestorePoint -Exactly 0 -Scope It
            ($script:Logged -join '|') | Should Match 'nothing chosen'
        }
        It 'a value that was not offered (whatever the dialog hands over): nothing runs' {
            & $start (& $newChoice) -Pick 'zzz'
            $script:Ran | Should Be $null
            & $start (& $newChoice -Selected 'zzz')
            $script:Ran | Should Be $null
        }
        It 'cancelled: nothing runs' {
            & $start (& $newChoice) -Answer 'cancel'
            $script:Ran | Should Be $null
            ($script:Logged -join '|') | Should Match 'cancelled by user'
        }
        It 'a box that must be ticked: shown unticked; left unticked = nothing runs, ticked = runs' {
            & $start (& $newChoice -Acknowledge 'I have read how to undo it')
            $script:Dialog.Option.Text | Should Be 'I have read how to undo it'
            $script:Dialog.Option.IsChecked | Should Be $false
            $script:Ran | Should Be $null
            ($script:Logged -join '|') | Should Match 'left unticked'
            & $start (& $newChoice -Acknowledge 'I have read how to undo it') -Tick $true
            @($script:Ran.Chosen) -join ',' | Should Be 'b'
        }
        It 'no box asked for: none shown' {
            & $start (& $newChoice)
            $script:Dialog.Option | Should Be $null
        }
        It 'its own message, and its own warnings before the usual notes' {
            & $start (& $newChoice -Message 'Install a driver for Realtek Card Reader' -Notes @('FIRST WARNING', 'HOW TO GET BACK'))
            $script:Dialog.Message | Should Be 'Install a driver for Realtek Card Reader'
            $script:Dialog.Notes[0] | Should Be 'FIRST WARNING'
            $script:Dialog.Notes[1] | Should Be 'HOW TO GET BACK'
            @($script:Dialog.Notes).Count -gt 2 | Should Be $true                 # the restore point / re-check notes still follow
            ($script:Dialog.Notes -join '|') | Should Match ([regex]::Escape((Get-Text -Key 'fix.note.restorePointRequired')))
        }
        It 'nothing to choose ($null, not a hashtable, no options): says so, nothing runs' {
            foreach ($nothing in @($null, 'text', @{ Caption = 'x'; Options = [ordered]@{}; Selected = $null })) {
                & $start $nothing
                $script:Ran | Should Be $null
                $script:Dialog.Confirm | Should Be (Get-Text -Key 'dialog.ok')
                ($script:Logged -join '|') | Should Match 'nothing to choose'
            }
        }
        It 'never in "Fix all safe issues", whatever its flags say' {
            Test-FixBatchSafe -Fix ([pscustomobject]@{ Id = 'x'; BatchSafe = $true; Kind = 'Fix'; Risk = 'low'; NeedsReboot = $false; MayDropNetwork = $false; Items = @(); CheckId = 'disk'; DynamicChoice = { } }) | Should Be $false
            Test-FixBatchSafe -Fix ([pscustomobject]@{ Id = 'x'; BatchSafe = $true; Kind = 'Fix'; Risk = 'low'; NeedsReboot = $false; MayDropNetwork = $false; Items = @(); CheckId = 'disk'; DynamicChoice = $null }) | Should Be $true
        }
        It 'only the device driver uses them: the other fixes have no choice and read nothing else again' {
            @($script:FixRegistry.Values | Where-Object { $_.Id -notin 'testOneChoice', 'installDeviceDriver' -and $_.DynamicChoice }).Count | Should Be 0
            @($script:FixRegistry.Values | Where-Object { $_.Id -ne 'installDeviceDriver' -and @($_.AlsoRecheck).Count }).Count | Should Be 0
        }
    }
    finally {
        $script:FixRegistry.Remove('testOneChoice')
        $script:RestorePointHandled = $saved.Handled; $script:FixBannerState = $saved.Banner
    }
}

Describe 'A fix that reads other checks again (-AlsoRecheck): first those, then its own' {
    Mock Write-ActionLog { $script:Logged.Add([string]$Result) }
    Mock Set-FixStage { $script:Stages.Add([string]$Arguments.category) }
    Mock Get-BackgroundParameters { @{} }
    Mock Get-SystemInfo { [pscustomobject]@{} }
    Mock Start-BackgroundJob { [pscustomobject]@{ Files = $Files } }
    Mock Start-UiTask { $script:Tasks.Add(@{ OnDone = $OnDone; Context = $Context }) }
    Mock Update-CategoryResults { $script:Updated.Add(@{ CheckId = $CheckId; Results = @($Results) }) }
    New-FixDefinition -Id 'testAlsoRecheck' -Tier 'pro' -CheckId 'drivers' -Steps @() -AlsoRecheck @('driverupdates', 'drivers', 'noSuchCheck')
    $fix = $script:FixRegistry['testAlsoRecheck']
    $reset = {
        $script:Logged = New-Object Collections.Generic.List[string]
        $script:Stages = New-Object Collections.Generic.List[string]
        $script:Tasks = New-Object Collections.Generic.List[object]
        $script:Updated = New-Object Collections.Generic.List[object]
    }
    $savedFacts = $script:CheckFacts
    try {
        It 'the other check is read first (its own check is not read twice, an unknown one is skipped), then its own' {
            & $reset
            $script:CheckFacts = @{}
            $context = @{ Fix = $fix; ResultId = 'drv-0123456789'; Started = (Get-Date) }
            Start-FixRecheck -Context $context
            $script:Tasks.Count | Should Be 1
            $script:Tasks[0].OnDone | Should Be 'Complete-FixAlsoRecheck'
            $script:Stages[0] | Should Be '@category.driverupdates'
            # it answers: its facts and cards are replaced, then the fix's own check starts
            $facts = [pscustomobject]@{ Online = $true; Error = $null; ResultCode = 2; InstalledError = $null; DevicesError = $null; Updates = @() }
            Complete-FixAlsoRecheck -Output $facts -Context $context
            $script:CheckFacts['driverupdates'] | Should Be $facts
            $script:Updated.Count | Should Be 1
            $script:Updated[0].CheckId | Should Be 'driverupdates'
            $script:Updated[0].Results[0].Id | Should Be 'drvupd-none'
            $script:Updated[0].Results[0].ProducedBy | Should Be 'driverupdates'
            $script:Tasks.Count | Should Be 2
            $script:Tasks[1].OnDone | Should Be 'Complete-FixRecheck'
            $script:Stages[1] | Should Be '@category.drivers'
            ($script:Logged -join '|') | Should Match 'also re-checked: driverupdates'
        }
        It 'the other check cannot be read: its facts are dropped and its card says so - never left as before the fix' {
            & $reset
            $script:CheckFacts = @{ driverupdates = [pscustomobject]@{ Error = $null; Updates = @([pscustomobject]@{ Id = 'old' }) } }
            $context = @{ Fix = $fix; ResultId = 'drv-0123456789'; Started = (Get-Date) }
            Start-FixRecheck -Context $context
            Complete-FixAlsoRecheck -Output $null -ErrorText 'Windows Update did not answer' -Context $context
            $script:CheckFacts.ContainsKey('driverupdates') | Should Be $false
            $script:Updated[0].Results[0].Severity | Should Be 'Unknown'
            ($script:Logged -join '|') | Should Match 'could not be read'
            $script:Tasks[-1].OnDone | Should Be 'Complete-FixRecheck'          # the fix's own re-check still runs
        }
        It 'a fix on another PC: only its own check (the other checks are this PC''s)' {
            & $reset
            Start-FixRecheck -Context @{ Fix = $fix; ResultId = 'drv-0123456789'; Started = (Get-Date); Agent = [pscustomobject]@{} }
            $script:Tasks.Count | Should Be 1
            $script:Tasks[0].OnDone | Should Be 'Complete-FixRecheck'
        }
        It 'a fix without it: straight to its own check, as before' {
            & $reset
            Start-FixRecheck -Context @{ Fix = $script:FixRegistry['scanHardware']; ResultId = 'drv-0123456789'; Started = (Get-Date) }
            $script:Tasks.Count | Should Be 1
            $script:Tasks[0].OnDone | Should Be 'Complete-FixRecheck'
        }
    }
    finally {
        $script:FixRegistry.Remove('testAlsoRecheck')
        $script:CheckFacts = $savedFacts
    }
}
