. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')      # background runner functions (nothing runs on load)

# "Repair Windows system files" blocked by too little space (feedback: 10 GB needed, 3 GB free - stuck):
# "Free up space now" runs the disk cleanup with its own plan and ONE confirmation, then reads the free space again.

$script:Repair = $script:FixRegistry['repairSystem']
function New-UnblockContext {
    param([double]$BeforeGB = 3, [double]$AfterGB = 11, [string]$ResultId = 'sys-1-integrity', [object[]]$Steps = @())
    @{
        Fix      = $script:FixRegistry['freeDiskSpace']; ResultId = $null; Started = (Get-Date); Command = 'Clear-TempFolders'; RunError = $null
        Run      = [pscustomobject]@{ Steps = $Steps; Success = $true; RebootNeeded = $false; FreeBefore = [long]($BeforeGB * 1GB) + 1MB; FreeAfter = [long]($AfterGB * 1GB) }
        FollowUp = @{ Kind = 'spaceUnblock'; BlockedFixId = 'repairSystem'; ResultId = $ResultId; FreeBefore = [long]($BeforeGB * 1GB); MinFreeGB = 10 }
    }
}

Describe 'Free up space for the repair: before / after in numbers' {
    It '3 GB -> 11 GB, 10 GB needed: enough, 8 GB freed' {
        $o = Get-SpaceUnblockOutcome -FreeBefore 3GB -FreeAfter 11GB -MinFreeGB 10
        $o.Enough | Should Be $true
        $o.FreedBytes | Should Be (8GB)
        "$($o.Arguments.before) $($o.Arguments.after) $($o.Arguments.freed) $($o.Arguments.need) $($o.Arguments.missing)" | Should Be '3 11 8 10 0'
    }
    It '3 GB -> 5.2 GB: still too little, 4.8 GB missing' {
        $o = Get-SpaceUnblockOutcome -FreeBefore 3GB -FreeAfter ([long](5.2 * 1GB)) -MinFreeGB 10
        $o.Enough | Should Be $false
        $o.Arguments.freed | Should Be 2.2
        $o.Arguments.missing | Should Be 4.8
    }
    It 'exactly 10 GB after = enough (same boundary as the repair''s own pre-check)' {
        (Get-SpaceUnblockOutcome -FreeBefore 3GB -FreeAfter 10GB -MinFreeGB 10).Enough | Should Be $true
        (Get-SpaceUnblockOutcome -FreeBefore 3GB -FreeAfter ([long](9.99 * 1GB)) -MinFreeGB 10).Enough | Should Be $false
    }
    It 'less free afterwards (something else wrote to the disk): 0 freed, never negative' {
        $o = Get-SpaceUnblockOutcome -FreeBefore 3GB -FreeAfter 2GB -MinFreeGB 10
        $o.FreedBytes | Should Be 0
        $o.Arguments.freed | Should Be 0
        $o.Arguments.missing | Should Be 8
    }
    It 'the after-size not known: counted as unchanged, not as enough' {
        $o = Get-SpaceUnblockOutcome -FreeBefore 3GB -FreeAfter $null -MinFreeGB 10
        $o.Enough | Should Be $false
        $o.FreedBytes | Should Be 0
    }
}

Describe 'Free up space for the repair: offered only when space is what blocks it' {
    It 'the repair names the disk cleanup as its way to free space' { $script:Repair.SpaceFixId | Should Be 'freeDiskSpace' }
    It 'too little space (also together with no internet): offered' {
        Test-SpaceUnblockOffered -Fix $script:Repair -Missing @('fix.precheck.space') | Should Be $true
        Test-SpaceUnblockOffered -Fix $script:Repair -Missing @('fix.precheck.internet', 'fix.precheck.space') | Should Be $true
    }
    It 'space is fine (only no internet): not offered; a fix without a cleanup: not offered' {
        Test-SpaceUnblockOffered -Fix $script:Repair -Missing @('fix.precheck.internet') | Should Be $false
        Test-SpaceUnblockOffered -Fix $script:FixRegistry['cleanWuCache'] -Missing @('fix.precheck.space') | Should Be $false
    }
    It 'view-only mode: not offered (the cleanup could not run)' {
        $saved = $script:ViewOnlyMode
        $script:ViewOnlyMode = $true
        try { Test-SpaceUnblockOffered -Fix $script:Repair -Missing @('fix.precheck.space') | Should Be $false }
        finally { $script:ViewOnlyMode = $saved }
    }
    Context 'the repair is started with 3 GB free' {
        Mock Test-AgentFixContext { $false }
        Mock Test-FixesAllowed { $true }
        Mock Test-IsAdmin { $true }
        Mock Test-InternetQuick { $true }
        Mock Get-SystemDriveFreeGB { 3 }
        Mock Set-ToolsResult { }
        Mock Write-ActionLog { }
        Mock Request-SpaceUnblock { $script:Asked = @{ Fix = $Fix.Id; Missing = $Missing; ResultId = $ResultId } }
        Mock Show-ConfirmDialog { $script:PlainDialog = $true; $true }
        Mock Start-BackgroundJob { throw 'nothing may run' }
        It 'the pre-check offers "Free up space now" instead of only "free it by hand"; nothing runs' {
            $script:Asked = $null; $script:PlainDialog = $false
            Invoke-Fix -FixId 'repairSystem' -ResultId 'sys-1-integrity'
            $script:Asked.Fix | Should Be 'repairSystem'
            $script:Asked.Missing | Should Be 'fix.precheck.space'
            $script:Asked.ResultId | Should Be 'sys-1-integrity'
            $script:PlainDialog | Should Be $false
            Assert-MockCalled Start-BackgroundJob -Exactly 0 -Scope It
        }
    }
}

Describe 'Free up space for the repair: the offer needs a yes' {
    Mock Write-ActionLog { }
    Mock Invoke-Fix { $script:Started = @{ FixId = $FixId; ResultId = $ResultId; FollowUp = $FollowUp } }
    It 'the dialog says how much is free, how much is needed, what the cleanup touches - and that personal folders are not' {
        $script:Seen = $null
        Mock Show-ConfirmDialog { $script:Seen = @{ Title = $Title; Notes = $Notes; Confirm = $ConfirmText; Cancel = $CancelText }; $false }
        Request-SpaceUnblock -Fix $script:Repair -Missing @('fix.precheck.space') -FreeGB 3.2 -MinFreeGB 10
        $script:Seen.Title | Should Be '"Repair Windows system files" cannot start yet'
        $text = $script:Seen.Notes -join "`n"
        $text | Should Match 'Now 3\.2 GB free on drive C:, the repair needs 10 GB - 6\.8 GB short\.'
        $text | Should Match 'you see what and how much, and confirm it'
        $text | Should Match 'Downloads, Documents and Desktop are never touched'
        $script:Seen.Confirm | Should Be 'Free up space now'
        $script:Seen.Cancel | Should Be 'Close'
    }
    It '"Close": nothing is cleaned, nothing is started' {
        $script:Started = $null
        Mock Show-ConfirmDialog { $false }
        Request-SpaceUnblock -Fix $script:Repair -Missing @('fix.precheck.space') -FreeGB 3 -MinFreeGB 10
        $script:Started | Should BeNullOrEmpty
        Assert-MockCalled Invoke-Fix -Exactly 0 -Scope It
    }
    It '"Free up space now": the disk cleanup is STARTED (it still shows its plan and asks), with the repair to come back to' {
        $script:Started = $null
        Mock Show-ConfirmDialog { $true }
        Request-SpaceUnblock -Fix $script:Repair -Missing @('fix.precheck.space') -ResultId 'sys-1-integrity' -FreeGB 3 -MinFreeGB 10
        $script:Started.FixId | Should Be 'freeDiskSpace'
        $script:Started.FollowUp.Kind | Should Be 'spaceUnblock'
        $script:Started.FollowUp.BlockedFixId | Should Be 'repairSystem'
        $script:Started.FollowUp.ResultId | Should Be 'sys-1-integrity'
        $script:Started.FollowUp.FreeBefore | Should Be (3GB)
    }
}

Describe 'Free up space for the repair: the cleanup''s own plan and confirmation' {
    $fix = $script:FixRegistry['freeDiskSpace']
    Mock Write-ActionLog { }
    Mock Set-ToolsResult { }
    Mock Set-FixBusy { }
    Mock Start-FixRun { $script:Ran = $Context }
    Mock Start-RestorePoint { $script:Ran = $Context }
    $context = { @{ Fix = $fix; ResultId = $null; Steps = @(); Command = ''; Sizes = [pscustomobject]@{ temp = 2GB; recycle = 1GB; deliveryOpt = 500MB; wuCleanup = $null }
            FollowUp = @{ Kind = 'spaceUnblock'; BlockedFixId = 'repairSystem'; FreeBefore = 3GB; MinFreeGB = 10 } } }
    It 'the plan shows every item with its size before anything runs' {
        $script:Plan = $null
        Mock Show-ConfirmDialog { $script:Plan = @($Checks | ForEach-Object { "$($_.Value)=$($_.IsChecked):$($_.Text)" }); $false }
        $script:Ran = $null
        Confirm-FixStart -Context (& $context)
        $script:Plan.Count | Should Be 4
        ($script:Plan -join '|') | Should Match 'temp=True:.*2 GB'
        ($script:Plan -join '|') | Should Match 'recycle=False'          # the person's deleted files: only when they tick it
    }
    It 'no confirmation = nothing runs (no cleanup, no restore point)' {
        $script:Ran = $null
        Mock Show-ConfirmDialog { $false }
        Confirm-FixStart -Context (& $context)
        $script:Ran | Should BeNullOrEmpty
        Assert-MockCalled Start-FixRun -Exactly 0 -Scope It
        Assert-MockCalled Start-RestorePoint -Exactly 0 -Scope It
    }
    It 'confirmed: only the ticked items run, and the repair follow-up travels with the run' {
        $script:Ran = $null
        Mock Show-ConfirmDialog { $true }
        Confirm-FixStart -Context (& $context)
        @($script:Ran.Chosen) -join ',' | Should Be 'temp,deliveryOpt'
        $script:Ran.FollowUp.BlockedFixId | Should Be 'repairSystem'
    }
    It 'the cleanup only ever runs its own allowlisted steps: temp folders, Recycle Bin, Delivery Optimization, DISM component cleanup' {
        @($fix.Steps | ForEach-Object { if ($_.Action) { $_.Action } elseif ($_.Cmdlet) { $_.Cmdlet } else { $_.File } }) -join ',' |
            Should Be 'Clear-TempFolders,Clear-UserRecycleBin,Delete-DeliveryOptimizationCache,dism.exe'
        @($fix.Steps | Where-Object { $_.Args } | ForEach-Object { $_.Args }) -contains '/ResetBase' | Should Be $false
    }
    It 'Downloads / Documents / Desktop are never touched, even inside a folder that is cleaned' {
        $root = Join-Path $TestDrive 'Temp'
        foreach ($dir in 'Downloads', 'Documents', 'Desktop', 'junk') { New-Item -ItemType Directory -Path (Join-Path $root $dir) -Force | Out-Null }
        foreach ($f in 'Downloads\photo.jpg', 'Documents\cv.docx', 'Desktop\note.txt', 'junk\a.tmp', 'b.tmp') { Set-Content -Path (Join-Path $root $f) -Value 'x' }
        Mock Get-PersonalFolders { @('Downloads', 'Documents', 'Desktop') | ForEach-Object { Join-Path $root $_ } }
        $r = Remove-FolderContents -Roots @($root) -OlderThanDays 0
        foreach ($kept in 'Downloads\photo.jpg', 'Documents\cv.docx', 'Desktop\note.txt') { Test-Path (Join-Path $root $kept) | Should Be $true }
        foreach ($gone in 'junk\a.tmp', 'b.tmp') { Test-Path (Join-Path $root $gone) | Should Be $false }
        $r.Deleted | Should Be 2
    }
}

Describe 'Free up space for the repair: after the cleanup' {
    Mock Write-ActionLog { }
    Mock Show-SpaceDialog { $script:SpaceShown = $Drive }
    Mock Invoke-Fix { $script:Started = @{ FixId = $FixId; ResultId = $ResultId } }
    It 'little -> cleanup -> enough: before / after is said, and the repair can be started (its own pre-check and confirmation follow)' {
        $script:Seen = $null; $script:Started = $null
        Mock Show-ConfirmDialog { $script:Seen = @{ Title = $Title; Message = $Message; Confirm = $ConfirmText; Cancel = $CancelText }; $true }
        Complete-SpaceUnblock -Context (New-UnblockContext -BeforeGB 3 -AfterGB 11) | Should Be 'enough'
        $script:Seen.Title | Should Be 'Enough space now'
        $script:Seen.Message | Should Be 'Freed 8 GB: 3 GB free before, 11 GB now (10 GB needed). "Repair Windows system files" can start now.'
        $script:Seen.Confirm | Should Be 'Start "Repair Windows system files"'
        $script:Seen.Cancel | Should Be 'Later'
        $script:Started.FixId | Should Be 'repairSystem'
        $script:Started.ResultId | Should Be 'sys-1-integrity'
    }
    It 'enough, but "Later": the repair is not started' {
        $script:Started = $null
        Mock Show-ConfirmDialog { $false }
        Complete-SpaceUnblock -Context (New-UnblockContext -BeforeGB 3 -AfterGB 11) | Should Be 'enough'
        $script:Started | Should BeNullOrEmpty
    }
    It 'little -> cleanup -> still little: honest advice to free the rest by hand, and "What''s using space" - no repair' {
        $script:Seen = $null; $script:Started = $null; $script:SpaceShown = $null
        Mock Show-ConfirmDialog { $script:Seen = @{ Title = $Title; Message = $Message; Notes = $Notes; Confirm = $ConfirmText }; $true }
        Complete-SpaceUnblock -Context (New-UnblockContext -BeforeGB 3 -AfterGB 4.5) | Should Be 'stillLow'
        $script:Seen.Title | Should Be 'Still too little space'
        $script:Seen.Message | Should Be 'Freed 1.5 GB: 3 GB free before, 4.5 GB now - the repair needs 10 GB, 5.5 GB more. The rest has to be freed by hand:'
        $tips = $script:Seen.Notes -join "`n"
        $tips | Should Match 'photos and videos'
        $tips | Should Match 'Downloads'
        $script:Seen.Confirm | Should Be 'Show what''s using space'
        $script:SpaceShown | Should Be $env:SystemDrive
        $script:Started | Should BeNullOrEmpty
    }
    It 'still little and "Close": nothing else opens' {
        $script:SpaceShown = $null
        Mock Show-ConfirmDialog { $false }
        Complete-SpaceUnblock -Context (New-UnblockContext -BeforeGB 3 -AfterGB 4) | Should Be 'stillLow'
        $script:SpaceShown | Should BeNullOrEmpty
    }
    It 'a cleanup step that failed is said next to before / after' {
        Mock Show-ConfirmDialog { $script:Seen = @{ Notes = $Notes }; $false }
        $failed = [pscustomobject]@{ Item = 'deliveryOpt'; Error = 'Access denied'; TimedOut = $false; ExitCode = 1 }
        Complete-SpaceUnblock -Context (New-UnblockContext -BeforeGB 3 -AfterGB 11 -Steps @($failed)) | Out-Null
        ($script:Seen.Notes -join ' ') | Should Match ([regex]::Escape((Get-Text -Key 'fixes.freeDiskSpace.result.someFailed' -Arguments @{ items = 'Delivery Optimization files' })))
    }
    It 'in Ukrainian' {
        Set-Language -Code 'uk'
        try {
            Mock Show-ConfirmDialog { $script:Seen = @{ Title = $Title; Message = $Message; Confirm = $ConfirmText }; $false }
            Complete-SpaceUnblock -Context (New-UnblockContext -BeforeGB 3 -AfterGB 4.5) | Out-Null
            $script:Seen.Title | Should Be 'Місця все ще замало'
            $script:Seen.Message | Should Match '^Звільнено 1,5 ГБ: було вільно 3 ГБ, тепер 4,5 ГБ, а для ремонту потрібно 10 ГБ — бракує ще 5,5 ГБ\.'
            $script:Seen.Confirm | Should Be 'Показати, що займає місце'
            Get-Text -Key 'fix.precheck.freeSpaceNow' | Should Be 'Звільнити місце зараз'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Free up space for the repair: wired into the end of the cleanup run' {
    Mock Save-FixOutput { $null }
    Mock Write-ActionLog { }
    Mock Set-ToolsResult { }
    Mock Set-SystemHeader { }
    Mock Get-SystemInfo { [pscustomobject]@{} }
    Mock Update-CategoryResults { }
    Mock Set-FixCompare { }
    Mock Complete-FixFlow { }
    Mock Show-FixFailure { }
    Mock Complete-SpaceUnblock { $script:Unblocked = $Context }
    $saved = $script:FixHistory.Count
    try {
        It 'with the follow-up: one dialog with before / after (not the usual "Freed X GB" box as well)' {
            $script:Unblocked = $null
            Mock Show-ConfirmDialog { $script:Plain = $true; $true }
            $script:Plain = $false
            Complete-FixRecheck -Output $null -ErrorText 'no facts in a test' -Context (New-UnblockContext)
            $script:Unblocked.FollowUp.BlockedFixId | Should Be 'repairSystem'
            $script:Plain | Should Be $false
        }
        It 'without it (the cleanup from its own card): as before, the usual summary, no repair offered' {
            $script:Unblocked = $null
            Mock Show-ConfirmDialog { $script:Plain = $Message; $true }
            $context = New-UnblockContext
            $context.FollowUp = $null
            Complete-FixRecheck -Output $null -ErrorText 'no facts in a test' -Context $context
            $script:Unblocked | Should BeNullOrEmpty
            $script:Plain | Should Match '^Freed '
        }
    }
    finally { while ($script:FixHistory.Count -gt $saved) { $script:FixHistory.RemoveAt($script:FixHistory.Count - 1) } }
}
