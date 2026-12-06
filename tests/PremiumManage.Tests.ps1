. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# 1.2, the premium screen, step 3: the management block, where PRO is active (in the Premium key's place and look).
# "PRO ACTIVATED" and what is known of the subscription; the 24/7 watch, which follows PRO - the app starts it itself
# (Invoke-GuardianAutoStart), no button - and its honest state; "Safe drivers - active"; "Manage subscription" /
# "Cancel subscription" - both lead to the person's own Freemius account. Nothing here starts Guardian for real: that is a stand-in.

Add-Type -AssemblyName PresentationFramework
$script:Xaml = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\ui\MainWindow.xaml') -Raw -Encoding UTF8

function Get-ManageTestUi {
    $ui = Import-Xaml -Path $script:Paths.MainXaml
    $script:UI = $ui
    Update-UiStrings
    $ui
}

Describe 'Premium manage: where and how it looks' {
    $block = [regex]::Match($script:Xaml, '(?s)<Border x:Name="PremiumManage".*?</Border>\s*</Grid>\s*<UniformGrid').Value
    It 'one block, in the slot of the Premium key (the health score''s row), hidden until there is a scan of this PC with PRO active' {
        ([regex]::Matches($script:Xaml, 'x:Name="PremiumManage"')).Count | Should Be 1
        $at = $script:Xaml.IndexOf('x:Name="PremiumManage"')
        $at -gt $script:Xaml.IndexOf('x:Name="PremiumKey"') | Should Be $true
        $at -lt $script:Xaml.IndexOf('x:Name="FilterCritical"') | Should Be $true
        $block | Should Match 'Grid\.Column="1"'
        $block | Should Match 'Visibility="Collapsed"'
    }
    It 'in the Premium key''s look: the gradient body, the glow, the glowing frame, the mascot' {
        $block | Should Match '#125C4C'
        $block | Should Match 'DropShadowEffect'
        $block | Should Match '#D03FD7C5'
        $block | Should Match 'x:Name="PremiumManageImage"'
    }
    It 'its parts: the badge, the subscription line, the watch''s state with "Turn on 24/7 protection" (hidden until needed), the drivers line, the two subscription buttons - no switch, no start / stop button' {
        foreach ($name in 'PremiumManageBadge', 'PremiumManageLine', 'PremiumMonitorStatus', 'PremiumScheduleButton', 'PremiumDriversStatus', 'PremiumManageButton', 'PremiumCancelLink') {
            $block | Should Match ('x:Name="{0}"' -f $name)
        }
        $block | Should Match 'x:Name="PremiumScheduleButton"[^>]*Visibility="Collapsed"'
        $block | Should Not Match '<CheckBox'
        $block | Should Not Match 'PremiumMonitorStart|monitorStart|PremiumMonitorStop'
        ([regex]::Matches($block, '<Button ')).Count | Should Be 3
    }
}

Describe 'Premium manage: what it shows (Get-PremiumManageView)' {
    $lineOf = { param($Sub) $v = Get-PremiumManageView -Subscription $Sub -Scheduled $true; Get-Text -Key $v.LineKey -Arguments $v.LineArgs }
    It 'kind not known (a real licence today - Freemius'' answer has no trial / renewal fields): neutral "Active until <date>", no renewal promised' {
        $sub = @{ ActiveUntil = [datetime]'2026-12-09'; Price = '$2.90'; Licence = $true; Kind = $null }
        (Get-PremiumManageView -Subscription $sub -Scheduled $true).LineKey | Should Be 'premium.manage.activeUntil'
        & $lineOf $sub | Should Be 'Active until 2026-12-09'
        Set-Language -Code 'uk'
        try { & $lineOf $sub | Should Be 'Активно до 2026-12-09' } finally { Set-Language -Code 'en' }
    }
    It 'a trial without renewal: "Trial until <date> - then subscribe" - no word of renewal' {
        $sub = @{ ActiveUntil = [datetime]'2026-12-09'; Price = '$2.90'; Licence = $true; Kind = 'trial' }
        & $lineOf $sub | Should Be 'Trial until 2026-12-09 · then subscribe'
        Set-Language -Code 'uk'
        try { & $lineOf $sub | Should Be 'Пробний до 2026-12-09 · далі оформіть підписку' } finally { Set-Language -Code 'en' }
    }
    It 'a paid subscription that renews: "Active - renews at <price>/month"' {
        $sub = @{ ActiveUntil = [datetime]'2027-01-01'; Price = '$2.90'; Licence = $true; Kind = 'renewing' }
        & $lineOf $sub | Should Be 'Active · renews at $2.90/month'
        Set-Language -Code 'uk'
        try { & $lineOf $sub | Should Be 'Активно · автопродовження $2.90/міс' } finally { Set-Language -Code 'en' }
    }
    It 'active, but cancelled (works to the end of the period): "Active until <date> - subscription cancelled"' {
        $sub = @{ ActiveUntil = [datetime]'2027-01-01'; Price = '$2.90'; Licence = $true; Kind = 'cancelled' }
        & $lineOf $sub | Should Be 'Active until 2027-01-01 · subscription cancelled'
        Set-Language -Code 'uk'
        try { & $lineOf $sub | Should Be 'Активно до 2027-01-01 · підписку скасовано' } finally { Set-Language -Code 'en' }
    }
    It 'only "renewing" ever speaks of renewal - in both languages' {
        foreach ($kind in $null, 'trial', 'cancelled', 'other') {
            $sub = @{ ActiveUntil = [datetime]'2027-01-01'; Licence = $true; Kind = $kind }
            & $lineOf $sub | Should Not Match 'renew'
            Set-Language -Code 'uk'
            try { & $lineOf $sub | Should Not Match 'автопродовж' } finally { Set-Language -Code 'en' }
        }
        & $lineOf @{ ActiveUntil = $null; Licence = $true } | Should Be 'Active on this PC'
    }
    It 'the licence today: Kind is not known (Set-PremiumSubscriptionFromLicence), so the line is neutral' {
        Mock Get-PremiumLicenseUnlock { [pscustomobject]@{ Unlocked = $true; State = 'active'; Activation = [pscustomobject]@{ install_id = '1' }; Expiration = [datetime]'2026-12-09T20:57:37Z' } }
        $saved = $script:PremiumSubscription
        try {
            Set-PremiumSubscriptionFromLicence
            $script:PremiumSubscription.Kind | Should BeNullOrEmpty
            (Get-PremiumManageView -Subscription $script:PremiumSubscription -Scheduled $true).LineKey | Should Be 'premium.manage.activeUntil'
        }
        finally { $script:PremiumSubscription = $saved }
    }
    It 'no subscription known (the owner key has no end date): says so - never a date it does not have' {
        $v = Get-PremiumManageView -Subscription $null
        $v.LineKey | Should Be 'premium.manage.activeOwner'
        Get-Text -Key $v.LineKey -Arguments $v.LineArgs | Should Not Match '\d{4}-\d\d-\d\d|renews'
    }
    It 'the 24/7 watch: "on" only where its start with Windows is registered - turquoise, no button' {
        $v = Get-PremiumManageView -Scheduled $true
        $v.Monitor | Should Be 'on'; $v.MonitorKey | Should Be 'premium.manage.monitorOn'; $v.MonitorDot | Should Be '#3FD7C5'; $v.EnableButton | Should Be $false
        foreach ($state in '', 'registering', 'failed', 'cancelled', 'notLive') {
            (Get-PremiumManageView -Scheduled $true -ScheduleState $state).Monitor | Should Be 'on'      # registered: that counts
        }
        Get-Text -Key 'premium.manage.monitorOn' | Should Be '24/7 protection on · starts with Windows'
    }
    It 'not registered: "not on" with the button; amber with the button where Windows refused; "Turning on..." without it while Windows asks' {
        foreach ($state in '', 'cancelled', 'notLive') {
            $v = Get-PremiumManageView -Scheduled $false -ScheduleState $state
            $v.Monitor | Should Be 'off'; $v.MonitorKey | Should Be 'premium.manage.monitorOff'; $v.EnableButton | Should Be $true; $v.MonitorDot | Should Be '#7F9C98'
        }
        $v = Get-PremiumManageView -Scheduled $false -ScheduleState 'failed'
        $v.Monitor | Should Be 'failed'; $v.MonitorDot | Should Be '#FFB938'; $v.EnableButton | Should Be $true
        $v = Get-PremiumManageView -Scheduled $false -ScheduleState 'registering'
        $v.Monitor | Should Be 'registering'; $v.EnableButton | Should Be $false
    }
    It 'a working copy (not in Program Files) cannot have it: says so, no button' {
        $v = Get-PremiumManageView -Scheduled $false -Installed $false
        $v.Monitor | Should Be 'portable'; $v.MonitorKey | Should Be 'premium.manage.monitorPortable'; $v.EnableButton | Should Be $false
    }
    It 'never "on guard" / "on" without the Task Scheduler start - whatever runs now' {
        foreach ($state in '', 'registering', 'failed', 'cancelled', 'notLive') {
            foreach ($installed in $true, $false) {
                (Get-PremiumManageView -Scheduled $false -Installed $installed -ScheduleState $state).MonitorKey | Should Not Be 'premium.manage.monitorOn'
            }
        }
        (Get-Command Get-PremiumManageView).Parameters.ContainsKey('GuardianState') | Should Be $false      # the running process is not what it shows
        foreach ($code in 'en', 'uk') {
            Get-Content -LiteralPath (Join-Path $script:RepoRoot "src\lang\$code.json") -Raw -Encoding UTF8 | Should Not Match 'on guard"|на варті"'
        }
    }
    It 'safe drivers: active while PRO is' {
        (Get-PremiumManageView -Scheduled $false).DriversActive | Should Be $true
        Get-Text -Key 'premium.manage.drivers' | Should Be 'Safe drivers - active'
    }
}

Describe 'Premium manage: on the real window' {
    $saved = @{ UI = $script:UI; Last = $script:LastScan; Unlock = $script:ProUnlock; Sub = $script:PremiumSubscription; Kind = $script:InstallKind; State = $script:GuardianScheduleState }
    $script:LastScan = [pscustomobject]@{ Context = [pscustomobject]@{ Source = 'Local' }; Results = @() }
    $script:InstallKind = 'installed'
    try {
        It 'PRO active, its start with Windows registered: the block with its lines filled, "on", no button, the drivers line, the mascot' {
            $ui = Get-ManageTestUi
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
            $script:PremiumSubscription = @{ ActiveUntil = [datetime]'2027-01-01'; Price = '$2.90'; Licence = $true }
            $script:GuardianScheduleState = $null
            Mock Test-GuardianScheduled { $true }
            Update-GuardianOffer
            $ui.PremiumManage.Visibility | Should Be 'Visible'
            $ui.PremiumManageBadge.Text | Should Be (Get-Text -Key 'premium.manage.badge')
            ($ui.PremiumManageBadge.Text -replace '\s', '') | Should Be 'PROACTIVATED'
            $ui.PremiumManageLine.Text | Should Be 'Active until 2027-01-01'
            $ui.PremiumMonitorStatus.Text | Should Be '24/7 protection on · starts with Windows'
            $ui.PremiumMonitorDot.Fill.Color.ToString() | Should Be '#FF3FD7C5'
            $ui.PremiumScheduleButton.Visibility | Should Be 'Collapsed'
            $ui.PremiumDriversStatus.Visibility | Should Be 'Visible'
            $ui.PremiumManageImage.Source | Should Not BeNullOrEmpty
            $ui.ContainsKey('PremiumMonitorStart') | Should Be $false
        }
        It 'PRO active, not registered (whatever runs now): "not on" and "Turn on 24/7 protection" - never "on guard"' {
            $ui = Get-ManageTestUi
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
            $script:GuardianScheduleState = 'cancelled'
            Mock Test-GuardianScheduled { $false }
            Mock Get-GuardianLiveState { 'running' }
            Update-GuardianOffer
            $ui.PremiumMonitorStatus.Text | Should Be '24/7 protection is not on'
            $ui.PremiumScheduleButton.Visibility | Should Be 'Visible'
            $ui.PremiumScheduleButton.Content.Children[1].Text | Should Be 'Turn on 24/7 protection'
        }
        It 'Windows refused: amber, with the button' {
            $ui = Get-ManageTestUi
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
            $script:GuardianScheduleState = 'failed'
            Mock Test-GuardianScheduled { $false }
            Update-GuardianOffer
            $ui.PremiumMonitorStatus.Text | Should Be '24/7 protection is not on - Windows refused (details in the log)'
            $ui.PremiumMonitorDot.Fill.Color.ToString() | Should Be '#FFFFB938'
            $ui.PremiumScheduleButton.Visibility | Should Be 'Visible'
        }
        It 'a working copy: says it needs the installed version, no button' {
            $ui = Get-ManageTestUi
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
            $script:GuardianScheduleState = $null
            $script:InstallKind = 'portable'
            try {
                Mock Test-GuardianScheduled { $false }
                Update-GuardianOffer
                $ui.PremiumMonitorStatus.Text | Should Be (Get-Text -Key 'premium.manage.monitorPortable')
                $ui.PremiumScheduleButton.Visibility | Should Be 'Collapsed'
            }
            finally { $script:InstallKind = 'installed' }
        }
        It 'the button makes the same registration as the automatic one' {
            (Get-Command Register-UiEvents).Definition | Should Match ([regex]::Escape('$ui.PremiumScheduleButton.add_Click({ Invoke-UiAction { [void](Invoke-GuardianScheduleRegister -Trigger button) } })'))
        }
        It 'no mascot switch and no guardianPet setting left anywhere (taken out; the watch is never switched off from here)' {
            foreach ($file in Get-ChildItem -LiteralPath (Join-Path $script:RepoRoot 'src') -Recurse -File -Include *.ps1, *.xaml, *.json) {
                Get-Content -LiteralPath $file.FullName -Raw | Should Not MatchExactly 'guardianPet|GuardianPetToggle|premium\.manage\.pet|Set-GuardianPetShown|Test-GuardianPetWanted'
            }
        }
        It 'PRO not active: the Premium key instead, the block hidden' {
            $ui = Get-ManageTestUi
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $false }
            Update-GuardianOffer
            $ui.PremiumManage.Visibility | Should Be 'Collapsed'
            $ui.PremiumKey.Visibility | Should Be 'Visible'
        }
        It 'the row: next to the score from 1150 wide, under it below that - as the key' {
            $ui = Get-ManageTestUi
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
            Mock Get-GuardianLiveState { 'ready' }
            $savedLayout = $script:PageLayout
            try {
                $script:PageLayout = $null
                Update-GuardianOffer
                Set-PageLayout -Width 1300
                [Windows.Controls.Grid]::GetColumn($ui.PremiumManage) | Should Be 1
                $ui.PremiumColumn.Width.Value | Should Be 1.5
                Set-PageLayout -Width 1000
                [Windows.Controls.Grid]::GetRow($ui.PremiumManage) | Should Be 1
                [Windows.Controls.Grid]::GetColumnSpan($ui.PremiumManage) | Should Be 2
            }
            finally { $script:PageLayout = $savedLayout }
        }
    }
    finally {
        $script:UI = $saved.UI; $script:LastScan = $saved.Last; $script:ProUnlock = $saved.Unlock
        $script:PremiumSubscription = $saved.Sub; $script:InstallKind = $saved.Kind; $script:GuardianScheduleState = $saved.State
    }
}

Describe 'Premium manage: the watch follows PRO - the app starts Guardian itself (Invoke-GuardianAutoStart)' {
    It 'what to do (pure): start only where PRO is active, not in demo mode, it does not run, and not tried yet in this session' {
        Get-GuardianAutoStartAction -Unlocked $true -Demo $false -LiveState 'ready' -Attempt $null | Should Be 'start'
        Get-GuardianAutoStartAction -Unlocked $true -Demo $false -LiveState 'scheduled' -Attempt $null | Should Be 'start'
        Get-GuardianAutoStartAction -Unlocked $true -Demo $false -LiveState 'running' -Attempt $null | Should Be 'none'
        Get-GuardianAutoStartAction -Unlocked $false -Demo $false -LiveState 'ready' -Attempt $null | Should Be 'none'
        Get-GuardianAutoStartAction -Unlocked $true -Demo $true -LiveState 'ready' -Attempt $null | Should Be 'none'
        Get-GuardianAutoStartAction -Unlocked $true -Demo $false -LiveState 'ready' -Attempt @{ State = 'failed' } | Should Be 'none'
    }
    $saved = @{ Unlock = $script:ProUnlock; Auto = $script:GuardianAutoStart; Demo = $script:DemoMode }
    try {
        Context 'PRO active, Guardian not running' {
            Mock Start-GuardianProcess { }
            Mock Register-GuardianSchedule { throw 'the auto-start never registers a task' }
            Mock Update-GuardianOffer { }
            Mock Write-Log { }
            It 'starts its process once, shows "starting", registers nothing; a second call in the session does nothing' {
                $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }; $script:DemoMode = $false; $script:GuardianAutoStart = $null
                Mock Get-GuardianLiveState { 'ready' }
                Invoke-GuardianAutoStart -CheckAfterMs 600000 | Should Be $true
                $script:GuardianAutoStart.State | Should Be 'starting'
                Invoke-GuardianAutoStart -CheckAfterMs 600000 | Should Be $false
                Assert-MockCalled Start-GuardianProcess -Times 1 -Exactly -Scope It
                Assert-MockCalled Register-GuardianSchedule -Times 0 -Exactly -Scope It
            }
            It 'then: running = ok; still not running = failed - shown honestly' {
                $script:GuardianAutoStart = @{ State = 'starting'; At = (Get-Date) }
                Complete-GuardianAutoStart -LiveState 'running'
                $script:GuardianAutoStart.State | Should Be 'ok'
                $script:GuardianAutoStart = @{ State = 'starting'; At = (Get-Date) }
                Complete-GuardianAutoStart -LiveState 'ready'
                $script:GuardianAutoStart.State | Should Be 'failed'
            }
        }
        Context 'Windows does not start it' {
            Mock Start-GuardianProcess { throw 'refused' }
            Mock Update-GuardianOffer { }
            Mock Write-Log { }
            It 'failed at once, with the reason in the log - not "on guard"' {
                $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }; $script:DemoMode = $false; $script:GuardianAutoStart = $null
                Mock Get-GuardianLiveState { 'ready' }
                Invoke-GuardianAutoStart -CheckAfterMs 600000 | Should Be $true
                $script:GuardianAutoStart.State | Should Be 'failed'
                $script:GuardianAutoStart.Reason | Should Be 'refused'
                Assert-MockCalled Write-Log -ParameterFilter { $Level -eq 'WARN' -and $Message -match 'could not be started: refused' } -Times 1 -Exactly -Scope It
            }
        }
        Context 'nothing to do' {
            Mock Start-GuardianProcess { }
            Mock Update-GuardianOffer { }
            Mock Write-Log { }
            It 'already running, PRO not active, or demo mode: nothing is started' {
                $script:DemoMode = $false; $script:GuardianAutoStart = $null
                $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
                Mock Get-GuardianLiveState { 'running' }
                Invoke-GuardianAutoStart | Should Be $false
                $script:ProUnlock = [pscustomobject]@{ Unlocked = $false }
                Mock Get-GuardianLiveState { 'ready' }
                Invoke-GuardianAutoStart | Should Be $false
                $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }; $script:DemoMode = $true
                Invoke-GuardianAutoStart | Should Be $false
                Assert-MockCalled Start-GuardianProcess -Times 0 -Exactly -Scope It
                $script:GuardianAutoStart | Should BeNullOrEmpty
            }
        }
    }
    finally { $script:ProUnlock = $saved.Unlock; $script:GuardianAutoStart = $saved.Auto; $script:DemoMode = $saved.Demo }

    It 'called when PC Scanner starts (not in demo mode); no button for it anywhere' {
        $app = (Get-Command Initialize-App).Definition
        $demo = $app.IndexOf('if ($script:DemoMode) {'); $else = $app.IndexOf('else {', $demo); $call = $app.IndexOf('[void](Invoke-GuardianAutoStart)')
        $demo | Should BeGreaterThan 0
        $call | Should BeGreaterThan $else
        (Get-Command Register-UiEvents).Definition | Should Not Match 'Start-GuardianWatch|PremiumMonitorStart'
        Get-Command Start-GuardianWatch -ErrorAction SilentlyContinue | Should BeNullOrEmpty
    }
    It 'its process the same way as the owner''s button: hidden, STA, its own Start-Guardian.ps1' {
        Mock Start-Process { $script:GuardianStart = @{ File = $FilePath; Args = $ArgumentList; Style = $WindowStyle } }
        Start-GuardianProcess -Script 'C:\x\src\guardian\Start-Guardian.ps1'
        $script:GuardianStart.File | Should Be (Join-Path $PSHOME 'powershell.exe')
        [string]$script:GuardianStart.Style | Should Be 'Hidden'
        $script:GuardianStart.Args | Should Match ([regex]::Escape('-STA -File "C:\x\src\guardian\Start-Guardian.ps1"'))
    }
}

Describe 'Premium manage: the subscription buttons (the person''s own Freemius account - nothing is changed from here)' {
    It 'both are wired, each its own' {
        $events = (Get-Command Register-UiEvents).Definition
        $events | Should Match ([regex]::Escape("`$ui.PremiumManageButton.add_Click({ Invoke-UiAction { Show-PremiumManageNotice -Kind 'manage' } })"))
        $events | Should Match ([regex]::Escape("`$ui.PremiumCancelLink.add_Click({ Invoke-UiAction { Show-PremiumManageNotice -Kind 'cancel' } })"))
    }
    It 'the account page: Freemius'' own login over https, nothing of this PC or the licence in it' {
        Get-FreemiusPortalUrl | Should Be 'https://users.freemius.com/login'
    }
    It 'each says where it is done - the Freemius account, the link in Freemius'' e-mail - with "Open" and "Close"; "Close" opens nothing' {
        Mock Write-Log { }
        foreach ($kind in 'manage', 'cancel') {
            Mock Show-ConfirmDialog { $script:ManageDialog = @{ Title = $Title; Message = $Message; Confirm = $ConfirmText; Cancel = $CancelText }; $false }
            $script:Opened = $null
            Show-PremiumManageNotice -Kind $kind -Open { param($Url) $script:Opened = $Url } | Should BeNullOrEmpty
            $script:ManageDialog.Title | Should Be (Get-Text -Key "premium.manage.${kind}Title")
            $script:ManageDialog.Message | Should Match 'Freemius account'
            $script:ManageDialog.Message | Should Match 'e-mail from Freemius'
            $script:ManageDialog.Message | Should Not Match 'not wired'
            $script:ManageDialog.Confirm | Should Be (Get-Text -Key 'premium.manage.openPortal')
            $script:ManageDialog.Cancel | Should Be (Get-Text -Key 'premium.close')
            $script:Opened | Should BeNullOrEmpty
        }
        Get-Text -Key 'premium.manage.cancelText' | Should Match 'trial without a card needs no cancelling'
    }
    It '"Open": the account page in the browser - only that' {
        Mock Write-Log { }
        Mock Show-ConfirmDialog { $true }
        $script:Opened = $null
        Show-PremiumManageNotice -Kind 'cancel' -Open { param($Url) $script:Opened = $Url } | Should Be 'https://users.freemius.com/login'
        $script:Opened | Should Be 'https://users.freemius.com/login'
    }
    It 'the browser cannot be opened: says so, with the link to copy' {
        Mock Write-Log { }
        $script:Boxes = @()
        Mock Show-ConfirmDialog { $script:Boxes += $Message; $true }
        Show-PremiumManageNotice -Kind 'manage' -Open { param($Url) throw 'no browser' } | Out-Null
        $script:Boxes.Count | Should Be 2
        $script:Boxes[1] | Should Match ([regex]::Escape('https://users.freemius.com/login'))
        Assert-MockCalled Write-Log -ParameterFilter { $Level -eq 'WARN' } -Times 1 -Exactly -Scope It
    }
    It 'the words: both languages; "Cancel subscription" quiet (a muted link, not a button)' {
        Get-Text -Key 'premium.manage.manageButton' | Should Be 'Manage subscription'
        Get-Text -Key 'premium.manage.cancelLink' | Should Be 'Cancel subscription'
        Set-Language -Code 'uk'
        try {
            Get-Text -Key 'premium.manage.manageButton' | Should Be 'Керувати підпискою'
            Get-Text -Key 'premium.manage.cancelLink' | Should Be 'Припинити підписку'
            Get-Text -Key 'premium.manage.monitorOn' | Should Be 'Захист 24/7 увімкнено · запускається з Windows'
            Get-Text -Key 'premium.manage.monitorOff' | Should Be 'Захист 24/7 не ввімкнено'
            Get-Text -Key 'premium.manage.enableButton' | Should Be 'Увімкнути захист 24/7'
            Get-Text -Key 'premium.manage.drivers' | Should Be 'Безпечні драйвери — активно'
            Get-Text -Key 'premium.manage.manageText' | Should Match 'кабінеті Freemius'
            Get-Text -Key 'premium.manage.cancelText' | Should Match 'без картки скасовувати не треба'
            Get-Text -Key 'premium.manage.openPortal' | Should Be 'Відкрити кабінет Freemius'
        }
        finally { Set-Language -Code 'en' }
        $cancel = [regex]::Match($script:Xaml, '(?s)<Button x:Name="PremiumCancelLink".*?</Button>').Value
        $cancel | Should Match '#7F9C98'
    }
}
