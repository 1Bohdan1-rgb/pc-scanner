. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# "Undo changes": System Restore back to a restore point (src\fixes\Undo.ps1). Nothing here restores anything:
# the list is fake and every step that would touch the PC is mocked.

function New-Point { param([int]$Seq, [string]$Name, [int]$DaysAgo = 0, [int]$HoursAgo = 0)
    [pscustomobject]@{ Sequence = $Seq; Description = $Name; Time = (Get-Date '2026-11-05 12:00').AddDays(-$DaysAgo).AddHours(-$HoursAgo) } }

Describe 'Undo changes: choosing the restore point' {
    $listing = [pscustomobject]@{ Protection = $true; Error = $null; Points = @(
            (New-Point 10 'Windows Update' -DaysAgo 9)
            (New-Point 14 'PC Scanner - before flushDns' -DaysAgo 2)
            (New-Point 15 'Installed Some App' -DaysAgo 1)
            (New-Point 16 'PC Scanner - before fixAllSafe' -HoursAgo 1)
            (New-Point 12 'Windows Update' -DaysAgo 5)
        )
    }
    $choice = Get-UndoRestoreChoice -Listing $listing

    It 'PC Scanner''s point comes first (the newest of its own), and is the one chosen' {
        $choice.Status | Should Be 'ok'
        $choice.Points[0].Sequence | Should Be 16
        $choice.Points[0].IsPcScanner | Should Be $true
        $choice.Default | Should Be 16
    }
    It 'then PC Scanner''s older points, then the others, newest first' {
        (@($choice.Points | ForEach-Object Sequence) -join ',') | Should Be '16,14,15,12,10'
    }
    It 'with no PC Scanner point, the newest one comes first' {
        $other = Get-UndoRestoreChoice -Listing ([pscustomobject]@{ Protection = $true; Error = $null; Points = @((New-Point 3 'A' -DaysAgo 3), (New-Point 4 'B' -DaysAgo 1)) })
        $other.Default | Should Be 4
        $other.Points[0].IsPcScanner | Should Be $false
    }
    It 'labels: PC Scanner''s point says so, with date and time (UA / EN)' {
        Get-UndoPointLabel -Point $choice.Points[0] | Should Be 'PC Scanner - before fixes, 2026-11-05 11:00'
        Set-Language -Code 'uk'
        try {
            Get-UndoPointLabel -Point $choice.Points[0] | Should Be 'PC Scanner — перед виправленнями, 2026-11-05 11:00'
            Get-UndoPointLabel -Point $choice.Points[2] | Should Be 'Installed Some App, 2026-11-04 12:00'
        }
        finally { Set-Language -Code 'en' }
    }
    It 'only a point from the list shown can be restored' {
        Test-UndoPointValid -Choice $choice -Sequence 14 | Should Be $true
        Test-UndoPointValid -Choice $choice -Sequence '16' | Should Be $true
        Test-UndoPointValid -Choice $choice -Sequence 99 | Should Be $false
        Test-UndoPointValid -Choice $choice -Sequence '16; Remove-Item' | Should Be $false
        Test-UndoPointValid -Choice $choice -Sequence $null | Should Be $false
        Test-UndoPointValid -Choice ([pscustomobject]@{ Status = 'off'; Points = @() }) -Sequence 16 | Should Be $false
    }
}

Describe 'Undo changes: System Restore off, no points, list not readable' {
    It 'System Restore off = "off", a plain message (not an error)' {
        $c = Get-UndoRestoreChoice -Listing ([pscustomobject]@{ Protection = $false; Error = $null; Points = @() })
        $c.Status | Should Be 'off'
        $c.Points.Count | Should Be 0
        Get-Text -Key "undo.status.$($c.Status)" | Should Match 'turned off'
        Set-Language -Code 'uk'
        try { Get-Text -Key "undo.status.$($c.Status)" | Should Match 'вимкнено' } finally { Set-Language -Code 'en' }
    }
    It 'System Restore off while Windows also reports an error = still "off"' {
        (Get-UndoRestoreChoice -Listing ([pscustomobject]@{ Protection = $false; Error = 'The service cannot be started'; Points = @() })).Status | Should Be 'off'
    }
    It 'on, but no point = "none"' {
        (Get-UndoRestoreChoice -Listing ([pscustomobject]@{ Protection = $true; Error = $null; Points = @() })).Status | Should Be 'none'
        (Get-UndoRestoreChoice -Listing ([pscustomobject]@{ Protection = $null; Error = $null; Points = $null })).Status | Should Be 'none'
    }
    It 'not readable = "error", with the reason kept for the log' {
        $c = Get-UndoRestoreChoice -Listing ([pscustomobject]@{ Protection = $null; Error = 'Access denied'; Points = @() })
        $c.Status | Should Be 'error'
        $c.Error | Should Be 'Access denied'
        (Get-UndoRestoreChoice -Listing $null).Status | Should Be 'error'
    }
    It 'every status has its text in both languages' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try { foreach ($s in 'off', 'none', 'error') { $script:Strings.ContainsKey("undo.status.$s") | Should Be $true } }
            finally { Set-Language -Code 'en' }
        }
    }
}

Describe 'Undo changes: the button' {
    $local = New-ScanContext -Source Local -Elevated $true
    It 'Remote and Agent: no button, whatever else is true' {
        foreach ($source in 'Remote', 'Agent') {
            $context = New-ScanContext -Source $source -TargetHost 'PC-02' -Elevated $true
            (Get-UndoButtonState -Context $context -IsAdmin $true -FixesDone $true -PointsKnown $true).Visible | Should Be $false
        }
    }
    It 'demo: no button' {
        (Get-UndoButtonState -Context $null -DemoMode $true -IsAdmin $true -FixesDone $true -PointsKnown $true).Visible | Should Be $false
    }
    It 'this PC: shown after a fix, or when restore points are known; not before' {
        (Get-UndoButtonState -Context $local -IsAdmin $true).Visible | Should Be $false
        (Get-UndoButtonState -Context $local -IsAdmin $true -FixesDone $true).Visible | Should Be $true
        (Get-UndoButtonState -Context $null -IsAdmin $true -PointsKnown $true).Visible | Should Be $true      # before any scan
    }
    It 'without Administrator rights: shown, greyed out, "needs administrator"' {
        $s = Get-UndoButtonState -Context $local -IsAdmin $false -FixesDone $true
        $s.Visible | Should Be $true
        $s.Enabled | Should Be $false
        $s.TooltipKey | Should Be 'undo.needsAdmin'
        Get-Text -Key $s.TooltipKey | Should Match 'Administrator'
        Set-Language -Code 'uk'
        try { Get-Text -Key $s.TooltipKey | Should Match 'Потрібні права адміністратора' } finally { Set-Language -Code 'en' }
    }
    It 'greyed out during a scan or a fix, and without the owner''s permission' {
        (Get-UndoButtonState -Context $local -IsAdmin $true -FixesDone $true -Busy $true).Enabled | Should Be $false
        (Get-UndoButtonState -Context $local -IsAdmin $true -FixesDone $true -Permission $false).Enabled | Should Be $false
        (Get-UndoButtonState -Context $local -IsAdmin $true -FixesDone $true).Enabled | Should Be $true
    }

    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Last = $script:LastScan; Handled = $script:RestorePointHandled; Known = $script:RestorePointsKnown; Demo = $script:DemoMode; Scanning = $script:IsScanning; Busy = $script:FixInProgress }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Update-UiStrings      # the window's texts, as at start-up
    $script:DemoMode = $false; $script:IsScanning = $false; $script:FixInProgress = $false
    It 'in the window: next to "Fix all safe issues", shown for this PC after a fix, gone for an agent''s results' {
        Mock Test-IsAdmin { $true }
        $script:UI.PermissionCheck.IsChecked = $true
        $script:RestorePointHandled = $true; $script:RestorePointsKnown = $false
        $script:LastScan = [pscustomobject]@{ Context = $local; Results = @() }
        Update-UndoButton
        $script:UI.UndoButton.Visibility | Should Be 'Visible'
        $script:UI.UndoButton.IsEnabled | Should Be $true
        [Windows.Media.VisualTreeHelper]::GetParent($script:UI.UndoButton) | Should Be ([Windows.Media.VisualTreeHelper]::GetParent($script:UI.BatchButton))
        $agent = New-ScanContext -Source Agent -TargetHost 'VM-1' -Elevated $false
        $script:LastScan = [pscustomobject]@{ Context = $agent; Results = @() }
        Update-UndoButton
        $script:UI.UndoButton.Visibility | Should Be 'Collapsed'
    }
    It 'in the window, not Administrator: greyed out with the reason' {
        Mock Test-IsAdmin { $false }
        $script:LastScan = [pscustomobject]@{ Context = $local; Results = @() }
        Update-UndoButton
        $script:UI.UndoButton.Visibility | Should Be 'Visible'
        $script:UI.UndoButton.IsEnabled | Should Be $false
        $script:UI.UndoButton.ToolTip | Should Be (Get-Text -Key 'undo.needsAdmin')
    }
    $script:UI = $saved.UI; $script:LastScan = $saved.Last; $script:RestorePointHandled = $saved.Handled; $script:RestorePointsKnown = $saved.Known
    $script:DemoMode = $saved.Demo; $script:IsScanning = $saved.Scanning; $script:FixInProgress = $saved.Busy
}

Describe 'Undo changes: the flow' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Last = $script:LastScan; Demo = $script:DemoMode; Scanning = $script:IsScanning; Busy = $script:FixInProgress; Banner = $script:FixBannerState; Timer = $script:TaskTimer }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:TaskTimer = New-Object Windows.Threading.DispatcherTimer
    $script:DemoMode = $false; $script:IsScanning = $false; $script:FixInProgress = $false
    Mock Write-ActionLog { }
    Mock Start-BackgroundJob { 'job' }
    Mock Start-UiTask { }
    $listing = [pscustomobject]@{ Protection = $true; Error = $null; Points = @((New-Point 10 'Windows Update' -DaysAgo 9), (New-Point 16 'PC Scanner - before flushDns' -HoursAgo 1)) }

    It 'Remote / Agent results: refused before anything is read' {
        Mock Test-IsAdmin { $true }
        $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Remote -TargetHost 'PC-02' -Elevated $true); Results = @() }
        Invoke-UndoChanges
        Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
        Assert-MockCalled Write-ActionLog -Times 1 -Exactly -Scope It -ParameterFilter { $FixId -eq 'undoChanges' -and $Result -match 'rejected' }
    }
    It 'this PC, not Administrator: explained and logged, nothing read' {
        Mock Test-IsAdmin { $false }
        Mock Show-ConfirmDialog { $true }
        $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Local -Elevated $false); Results = @() }
        Invoke-UndoChanges
        Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
        Assert-MockCalled Write-ActionLog -Times 1 -Exactly -Scope It -ParameterFilter { $Result -match 'not running as Administrator' }
    }
    It 'this PC, Administrator: the list is read in the background, with the runner''s read-only function' {
        Mock Test-IsAdmin { $true }
        $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Local -Elevated $true); Results = @() }
        Invoke-UndoChanges
        Assert-MockCalled Start-BackgroundJob -Times 1 -Exactly -Scope It -ParameterFilter { $Command -eq 'Get-RestorePointList' }
        Stop-UndoFlow
    }
    It 'System Restore off: a plain message, logged, no restore' {
        Mock Show-ConfirmDialog { $true }
        Complete-UndoList -Output ([pscustomobject]@{ Protection = $false; Error = $null; Points = @() }) -ErrorText $null -Context @{}
        Assert-MockCalled Show-ConfirmDialog -Times 1 -Exactly -Scope It -ParameterFilter { $Message -eq (Get-Text -Key 'undo.status.off') -and -not $CancelText }
        Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
        Assert-MockCalled Write-ActionLog -Times 1 -Exactly -Scope It -ParameterFilter { $Result -eq 'not run: off' }
    }
    It 'the list offers PC Scanner''s point first and chosen; the confirmation says what happens; "Cancel" restores nothing' {
        $global:UndoDialogs = New-Object Collections.ArrayList
        Mock Show-ConfirmDialog { [void]$global:UndoDialogs.Add(@{ Message = $Message; Choice = $Choice; Confirm = $ConfirmText; Cancel = $CancelText; Command = $Command }); $global:UndoDialogs.Count -eq 1 }
        Complete-UndoList -Output $listing -ErrorText $null -Context @{}
        $global:UndoDialogs.Count | Should Be 2
        $pick = $global:UndoDialogs[0].Choice
        @($pick.Options.Keys)[0] | Should Be '16'
        $pick.Options['16'] | Should Match '^PC Scanner - before fixes'
        $pick.Selected | Should Be '16'
        $confirm = $global:UndoDialogs[1]
        $confirm.Message | Should Be (Get-Text -Key 'undo.confirmText' -Arguments @{ time = '2026-11-05 11:00' })
        $confirm.Message | Should Match 'PERSONAL FILES will not change\. The PC WILL RESTART'
        $confirm.Confirm | Should Be 'Yes, roll back'
        $confirm.Cancel | Should Be (Get-Text -Key 'dialog.cancel')
        $confirm.Command | Should Be 'Restore-Computer -RestorePoint 16'
        Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
        Assert-MockCalled Write-ActionLog -Scope It -ParameterFilter { $Result -match '^cancelled by user \(restore point 16' }
    }
    It 'the confirmation in Ukrainian' {
        Set-Language -Code 'uk'
        try {
            Get-Text -Key 'undo.confirmText' -Arguments @{ time = '2026-11-05 11:00' } |
                Should Be 'Відкат поверне системні налаштування, драйвери та встановлені програми до стану на 2026-11-05 11:00. ОСОБИСТІ ФАЙЛИ не зміняться. ПК ПЕРЕЗАВАНТАЖИТЬСЯ. Продовжити?'
            Get-Text -Key 'undo.confirmYes' | Should Be 'Так, відкотити'
            Get-Text -Key 'undo.button' | Should Be 'Скасувати зміни'
        }
        finally { Set-Language -Code 'en' }
    }
    It '"Yes, roll back": logged first, then Start-SystemRestore for exactly that point' {
        Mock Show-ConfirmDialog { $true }
        Complete-UndoList -Output $listing -ErrorText $null -Context @{}
        Assert-MockCalled Write-ActionLog -Scope It -ParameterFilter { $Result -match '^confirmed by user: System Restore to restore point 16' }
        Assert-MockCalled Start-BackgroundJob -Times 1 -Exactly -Scope It -ParameterFilter { $Command -eq 'Invoke-ContainedSystemRestore' -and $Parameters.Sequence -eq 16 }
        Stop-UndoFlow
    }
    It 'Windows refused: said plainly and logged as failed' {
        Mock Show-ConfirmDialog { $true }
        Complete-UndoRestore -Output $null -ErrorText 'Restore-Computer: access denied' -Context @{ Command = 'Restore-Computer -RestorePoint 16' }
        Assert-MockCalled Show-ConfirmDialog -Times 1 -Exactly -Scope It -ParameterFilter { $Message -eq (Get-Text -Key 'undo.failed') }
        Assert-MockCalled Write-ActionLog -Times 1 -Exactly -Scope It -ParameterFilter { $Result -match '^failed' }
    }
    $script:UI = $saved.UI; $script:LastScan = $saved.Last; $script:DemoMode = $saved.Demo; $script:IsScanning = $saved.Scanning
    $script:FixInProgress = $saved.Busy; $script:FixBannerState = $saved.Banner; $script:TaskTimer = $saved.Timer
}

Describe 'Undo changes: never a fix, never in "Fix all safe issues"' {
    . (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')      # the runner's functions (nothing runs on load)
    It 'not in the allowlist of fixes, so no card, Quick tool or batch can run it' {
        $script:FixRegistry.Contains('undoChanges') | Should Be $false
        @($script:FixRegistry.Values | Where-Object { ($_.Steps | Where-Object { $_.Cmdlet -eq 'Restore-Computer' -or $_.Action -eq 'Start-SystemRestore' }) }).Count | Should Be 0
        $AllowedCmdlets -contains 'Restore-Computer' | Should Be $false
        $AllowedActions -contains 'Start-SystemRestore' | Should Be $false
        (Get-Content (Join-Path $script:RepoRoot 'src\fixes\Batch.ps1') -Raw) | Should Not Match 'Undo|Restore-Computer|SystemRestore'
    }
    It 'the runner restores only a point that exists right now' {
        Mock Get-ComputerRestorePoint { @([pscustomobject]@{ SequenceNumber = 16 }) }
        Mock Restore-Computer { }
        { Start-SystemRestore -Sequence 99 } | Should Throw 'does not exist'
        Assert-MockCalled Restore-Computer -Times 0 -Exactly -Scope It
        Start-SystemRestore -Sequence 16 | Should Match 'restore point 16'
        Assert-MockCalled Restore-Computer -Times 1 -Exactly -Scope It -ParameterFilter { $RestorePoint -eq 16 }
    }
    It 'the list read is read-only and gives dates' {
        Mock Get-SystemProtectionState { $true }
        Mock Get-ComputerRestorePoint { @([pscustomobject]@{ SequenceNumber = 16; Description = 'PC Scanner - before flushDns'; CreationTime = '20261105110000.000000-000' }) }
        $list = Get-RestorePointList
        $list.Protection | Should Be $true
        $list.Points[0].Sequence | Should Be 16
        $list.Points[0].Time | Should BeOfType [datetime]
        (Get-UndoRestoreChoice -Listing $list).Points[0].IsPcScanner | Should Be $true
    }
}
