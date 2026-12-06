. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# PRO unlocked on this PC (setup\ProUnlock.ps1): the Guardian block shows "PRO activated", its start with Windows read live
# (on / not on with "Turn on 24/7 protection"), the mascot large; no start / stop button. The driver installs carry
# "PRO ✓". Locked (the build people get): the offer exactly as before. Nothing here starts Guardian or a task.

Add-Type -AssemblyName PresentationFramework

function Get-ActiveTestUi {
    $ui = Import-Xaml -Path $script:Paths.MainXaml
    $script:UI = $ui
    Update-UiStrings
    $ui
}

Describe 'Guardian active: its state is read, never assumed (Get-GuardianLiveState)' {
    It 'its process holds its mutex = on guard; else its tasks = starts with Windows; else ready' {
        Get-GuardianLiveState -Running { $true } -Scheduled { $true } | Should Be 'running'
        Get-GuardianLiveState -Running { $false } -Scheduled { $true } | Should Be 'scheduled'
        Get-GuardianLiveState -Running { $false } -Scheduled { $false } | Should Be 'ready'
        Get-GuardianLiveState -Running { throw 'x' } -Scheduled { throw 'y' } | Should Be 'ready'
    }
    It 'the mutex is the one Guardian''s own process takes (Enter-GuardianInstance)' {
        (Get-Command Get-GuardianLiveState).Definition | Should Match ([regex]::Escape("TryOpenExisting('Local\PCScanner.Guardian'"))
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\guardian\Guardian.Loop.ps1') -Raw) | Should Match ([regex]::Escape("[string]`$Name = 'Local\PCScanner.Guardian'"))
    }
    It 'here (no Guardian running in the test): never "running" by mistake for a mutex name that does not exist' {
        Get-GuardianLiveState -Running { $m = $null; [Threading.Mutex]::TryOpenExisting("Local\PCScanner.Tests.$PID.none", [ref]$m) } -Scheduled { $false } | Should Be 'ready'
    }
}

Describe 'Guardian active: on the real window' {
    $saved = @{ UI = $script:UI; Last = $script:LastScan; Unlock = $script:ProUnlock }
    $script:LastScan = [pscustomobject]@{ Context = [pscustomobject]@{ Source = 'Local' }; Results = @() }
    try {
        It 'locked: the Premium key in the block''s place (one offer, not two), with the mascot - Guardian''s state never asked' {
            $ui = Get-ActiveTestUi
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $false }
            Mock Get-GuardianLiveState { throw 'a locked copy never asks' }
            Update-GuardianOffer
            $ui.PremiumKey.Visibility | Should Be 'Visible'
            $ui.PremiumKeyImage.Source | Should Not BeNullOrEmpty
            $ui.PremiumKeyNote.Text | Should Be (Get-Text -Key 'premium.key.note')
            $ui.PremiumKeyLine.Text | Should Be 'Guardian + safe drivers'
            Assert-MockCalled Get-GuardianLiveState -Times 0 -Exactly -Scope It
        }
        It 'unlocked: the management block in the slot, no Premium key' {
            $ui = Get-ActiveTestUi
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
            Mock Get-GuardianLiveState { 'ready' }
            Update-GuardianOffer
            $ui.PremiumManage.Visibility | Should Be 'Visible'
            $ui.PremiumKey.Visibility | Should Be 'Collapsed'
        }
        It 'no scan of this PC on screen: none of them' {
            $ui = Get-ActiveTestUi
            $savedLast = $script:LastScan
            try {
                $script:LastScan = $null
                foreach ($unlocked in $false, $true) {
                    $script:ProUnlock = [pscustomobject]@{ Unlocked = $unlocked }
                    Update-GuardianOffer
                    $ui.PremiumKey.Visibility | Should Be 'Collapsed'
                    $ui.PremiumManage.Visibility | Should Be 'Collapsed'
                }
            }
            finally { $script:LastScan = $savedLast }
        }
        It 'unlocked, Guardian running now but its start with Windows NOT registered: never "on guard" - "not on" and the button; in Ukrainian too' {
            $ui = Get-ActiveTestUi
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
            $savedKind = $script:InstallKind
            try {
                $script:InstallKind = 'installed'
                Mock Get-GuardianLiveState { 'running' }
                Mock Test-GuardianScheduled { $false }
                Update-GuardianOffer
                $ui.PremiumMonitorStatus.Text | Should Be '24/7 protection is not on'
                $ui.PremiumScheduleButton.Visibility | Should Be 'Visible'
                $ui.PremiumManageImage.Source | Should Not BeNullOrEmpty
                Set-Language -Code 'uk'
                try {
                    Update-LocalizedUi -SkipCards
                    $ui.PremiumMonitorStatus.Text | Should Be 'Захист 24/7 не ввімкнено'
                }
                finally { Set-Language -Code 'en'; Update-UiStrings }
            }
            finally { $script:InstallKind = $savedKind }
        }
        It 'unlocked, registered: "on - starts with Windows", no button and no start / stop button' {
            $ui = Get-ActiveTestUi
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }
            Mock Test-GuardianScheduled { $true }
            Update-GuardianOffer
            $ui.PremiumMonitorStatus.Text | Should Be '24/7 protection on · starts with Windows'
            $ui.PremiumScheduleButton.Visibility | Should Be 'Collapsed'
            $ui.ContainsKey('PremiumMonitorStart') | Should Be $false
        }
    }
    finally { $script:UI = $saved.UI; $script:LastScan = $saved.Last; $script:ProUnlock = $saved.Unlock }
}

Describe 'Guardian active: no manual turning on - Guardian follows PRO' {
    It 'no "turn on" of the app any more (Start-GuardianFromApp is gone): its start with Windows only through one UAC, its process only by the app''s own start' {
        Get-Command Start-GuardianFromApp -ErrorAction SilentlyContinue | Should BeNullOrEmpty
    }
    It 'Guardian ends at once where PRO is locked (its own start asks Get-GuardianConfig)' {
        (Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\guardian\Start-Guardian.ps1') -Raw) | Should Match ([regex]::Escape('if (-not (Get-GuardianConfig).enabled) { exit 0 }'))
    }
}

Describe 'Guardian active: the driver installs look working ("PRO ✓")' {
    $saved = @{ UI = $script:UI; Unlock = $script:ProUnlock }
    try {
        foreach ($case in @(@{ Unlocked = $false; Text = 'PRO - Guardian'; Tip = 'fix.guardianTagTip' }, @{ Unlocked = $true; Text = 'PRO ✓'; Tip = 'fix.guardianTagActiveTip' })) {
            It "unlocked = $($case.Unlocked): the tag says ""$($case.Text)""" {
                $ui = Get-ActiveTestUi
                $script:ProUnlock = [pscustomobject]@{ Unlocked = $case.Unlocked }
                foreach ($id in $script:GuardianOfferFixIds) {
                    $button = New-FixButton -Fix $script:FixRegistry[$id] -ResultId 'x'
                    [void]$ui.ToolsList.Children.Add($button)
                    $tag = @($button.Content.Children | Where-Object { $_ -is [Windows.Controls.Border] -and $_.Tag -eq 'GuardianTag' })[0]
                    $tag.Child.Text | Should Be $case.Text
                    [string]$tag.ToolTip | Should Be (Get-Text -Key $case.Tip)
                    [string]$tag.ToolTip | Should Not Match '(?i)lock|preview|замкн|попередн'
                }
            }
        }
    }
    finally { $script:UI = $saved.UI; $script:ProUnlock = $saved.Unlock }
}

Describe 'Guardian active: the words' {
    It 'the driver installs'' tag: both languages, no placeholder left, no fear' {
        foreach ($lang in 'en', 'uk') {
            Set-Language -Code $lang
            try {
                $texts = @((Get-Text -Key 'fix.guardianTagActive'), (Get-Text -Key 'fix.guardianTagActiveTip'))
                foreach ($t in $texts) { $t | Should Not BeNullOrEmpty; $t | Should Not Match '\{\w+\}|^fix\.' }
                ($texts -join ' ') | Should Not Match '(?i)danger|threat|alarm|urgent|небезпец|загроз|тривог|терміново'
            }
            finally { Set-Language -Code 'en' }
        }
    }
}
