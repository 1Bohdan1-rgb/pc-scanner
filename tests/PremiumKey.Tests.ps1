. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# 1.2, the premium screen, step 1: the Premium key in the results. "Premium" small, the key plain to see, the guardian
# mascot and one line (Guardian + safe drivers). Visual only: its click opens a placeholder; nothing is bought or paid.

$script:Xaml = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\ui\MainWindow.xaml') -Raw -Encoding UTF8

Describe 'Premium key: where and how it looks' {
    $key = [regex]::Match($script:Xaml, '(?s)<Button x:Name="PremiumKey".*?</Button>').Value
    It 'one key, compact, in the row of the health score (right of it), before the counters; hidden until there is a scan' {
        ([regex]::Matches($script:Xaml, 'x:Name="PremiumKey"')).Count | Should Be 1
        $at = $script:Xaml.IndexOf('x:Name="PremiumKey"')
        $at -gt $script:Xaml.IndexOf('x:Name="HealthRow"') | Should Be $true
        $at -gt $script:Xaml.IndexOf('x:Name="HealthPanel"') | Should Be $true
        $at -lt $script:Xaml.IndexOf('x:Name="FilterCritical"') | Should Be $true
        $at -lt $script:Xaml.IndexOf('x:Name="ResultsPanel"') | Should Be $true
        $key | Should Match 'Grid\.Column="1"'
        $key | Should Match 'Visibility="Collapsed"'
        $key | Should Not Match 'MinHeight'
    }
    It 'next to the score (1 : 1.5) from 1150 wide, under it below that; without it the score has the whole row' {
        $wide = Get-HealthRowLayout -PremiumShown $true -Compact $false
        $wide.PremiumStar | Should Be 1.5; $wide.Row | Should Be 0; $wide.Column | Should Be 1; $wide.Span | Should Be 1
        $narrow = Get-HealthRowLayout -PremiumShown $true -Compact $true
        $narrow.PremiumStar | Should Be 0; $narrow.Row | Should Be 1; $narrow.Column | Should Be 0; $narrow.Span | Should Be 2
        $none = Get-HealthRowLayout -PremiumShown $false -Compact $false
        $none.PremiumStar | Should Be 0
        (Get-HealthRowLayout -PremiumShown $false -Compact $true).PremiumStar | Should Be 0
    }
    It 'on the real window: the row follows the width and the block''s visibility' {
        $saved = @{ UI = $script:UI; Layout = $script:PageLayout }
        try {
            $script:UI = Import-Xaml -Path $script:Paths.MainXaml
            $script:PageLayout = $null
            $ui = $script:UI
            $ui.PremiumKey.Visibility = 'Visible'
            Set-PageLayout -Width 1300
            $ui.PremiumColumn.Width.Value | Should Be 1.5
            [Windows.Controls.Grid]::GetRow($ui.PremiumKey) | Should Be 0
            [Windows.Controls.Grid]::GetColumn($ui.PremiumKey) | Should Be 1
            Set-PageLayout -Width 1000
            $ui.PremiumColumn.Width.Value | Should Be 0
            [Windows.Controls.Grid]::GetRow($ui.PremiumKey) | Should Be 1
            [Windows.Controls.Grid]::GetColumnSpan($ui.PremiumKey) | Should Be 2
            $ui.PremiumKey.Visibility = 'Collapsed'
            Set-PageLayout -Width 1300
            $ui.PremiumColumn.Width.Value | Should Be 0
        }
        finally { $script:UI = $saved.UI; $script:PageLayout = $saved.Layout }
    }
    It 'turquoise, its own colour - never a severity''s' {
        $script:Xaml | Should Match 'x:Key="PremiumBrush"\s+Color="#3FD7C5"'
        $key | Should Match 'PremiumBrush'
        $key | Should Not Match 'Critical|Warning|OKBrush'
    }
    It '"PREMIUM" small, the line large, a quiet note under it, "Learn more"; the mascot the largest thing in it' {
        $label = [regex]::Match($key, '<TextBlock x:Name="PremiumKeyBadge"[^>]*>').Value
        $line = [regex]::Match($key, '<TextBlock x:Name="PremiumKeyLine"[^>]*>').Value
        [int]([regex]::Match($label, 'FontSize="(\d+)"').Groups[1].Value) | Should BeLessThan ([int]([regex]::Match($line, 'FontSize="(\d+)"').Groups[1].Value))
        $label | Should Match 'premium\.key\.badge'
        $line | Should Match 'premium\.key\.line'
        $key | Should Match 'x:Name="PremiumKeyImage" Height="92"'
        $key | Should Match 'premium\.key\.note'
        $key | Should Match 'premium\.key\.more'
    }
    It 'its own look: a gradient body, a glow under it, a gradient frame - not a Card' {
        $key | Should Match 'LinearGradientBrush'
        $key | Should Match 'DropShadowEffect'
        $key | Should Match 'RadialGradientBrush'
        $key | Should Not Match 'StaticResource Card'
    }
}

Describe 'Premium key: the words (English and Ukrainian)' {
    It 'both languages, short' {
        Get-Text -Key 'premium.key.badge' | Should Be ('P R E M I U M'.Replace(' ', [string][char]0x2009))
        Get-Text -Key 'premium.key.line' | Should Be 'Guardian + safe drivers'
        Set-Language -Code 'uk'
        try {
            Get-Text -Key 'premium.key.badge' | Should Be ('П Р Е М І У М'.Replace(' ', [string][char]0x2009))
            Get-Text -Key 'premium.key.line' | Should Be 'Вартовий + безпечні драйвери'
            Get-Text -Key 'premium.key.more' | Should Match '^Детальніше'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Premium panel (step 2): the key opens the full description' {
    It 'the key opens the panel, and nothing else' {
        (Get-Command Register-UiEvents).Definition | Should Match ([regex]::Escape('$ui.PremiumKey.add_Click({ Invoke-UiAction { Show-PremiumPanel } })'))
        Get-Command Show-PremiumPlaceholder -ErrorAction SilentlyContinue | Should BeNullOrEmpty
    }
}

Describe 'Premium panel (step 2): what it shows' {
    $saved = $script:UI
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Update-UiStrings
    try {
        $panel = New-PremiumDialog
        $panelXaml = Get-Content -LiteralPath $script:Paths.PremiumXaml -Raw -Encoding UTF8
        It 'the head: the guardian (the mascot), the badge, the title; the window''s title' {
            $panel.Root.Title | Should Be 'Premium'
            $panel.PremiumPanelImage.Source | Should Not BeNullOrEmpty
            $panel.PremiumPanelTitle.Text | Should Be 'Guardian + safe drivers'
            $panelXaml | Should Match 'premium\.key\.badge'
        }
        It 'what it holds: three ticked lines - Guardian, the safe driver installation with its roll-back, the mascot' {
            $panel.PremiumPanelIncludes.Children.Count | Should Be 3
            foreach ($key in 'guardian', 'guardianNote', 'drivers', 'driversNote', 'mascot', 'mascotNote') { $panelXaml | Should Match ([regex]::Escape("premium.panel.includes.$key")) }
            ([regex]::Matches($panelXaml, '&#xE73E;')).Count | Should Be 3
            Get-Text -Key 'premium.panel.includes.driversNote' | Should Match 'roll-back'
        }
        It 'the third line is the LIVING guardian (the animated desktop companion) - only what it does' {
            Get-Text -Key 'premium.panel.includes.mascot' | Should Be 'A living guardian on your desktop'
            Get-Text -Key 'premium.panel.includes.mascotNote' | Should Match 'walks out from the corner of the screen'
            Get-Text -Key 'premium.panel.includes.mascotNote' | Should Match 'state of the PC'
            Get-Text -Key 'premium.panel.includes.mascotNote' | Should Not Match 'still mascot'
            Get-Text -Key 'premium.panel.includes.mascotNote' | Should Not Match 'as part of Premium'
            Set-Language -Code 'uk'
            try {
                Get-Text -Key 'premium.panel.includes.mascot' | Should Be 'Живий вартовий на робочому столі'
                Get-Text -Key 'premium.panel.includes.mascotNote' | Should Match 'виходить із кутка екрана'
                Get-Text -Key 'premium.panel.includes.mascotNote' | Should Match 'стан ПК'
                Get-Text -Key 'premium.panel.includes.mascotNote' | Should Not Match 'Статичний маскот'
            }
            finally { Set-Language -Code 'en' }
        }
        It '"How it is turned on" set apart in a turquoise frame, its four steps in order' {
            $steps = [regex]::Match($panelXaml, '(?s)<Border x:Name="PremiumPanelSteps".*?</Border>\s*\r?\n\s*<!-- ===== The trial').Value
            $steps | Should Match '#D03FD7C5'
            $at = foreach ($key in 'trial', 'code', 'enter', 'after') { $steps.IndexOf("premium.panel.steps.$key") }
            ($at | Where-Object { $_ -lt 0 }).Count | Should Be 0
            (@($at) -join ',') | Should Be (@($at | Sort-Object) -join ',')
            Get-Text -Key 'premium.panel.steps.after' | Should Match ([regex]::Escape('$2.90/month'))
        }
        It 'the trial button and its small line; "Close" also on Esc' {
            $panelXaml | Should Match 'x:Name="PremiumTrialButton"'
            Get-Text -Key 'premium.panel.trial' | Should Be 'Try 7 days free'
            Get-Text -Key 'premium.panel.trialNote' | Should Be 'Then $2.90/month, cancel any time.'
            $panelXaml | Should Match 'x:Name="PremiumCloseButton"[^>]*IsCancel="True"'
            $panel.PremiumTrialNotice.Visibility | Should Be 'Collapsed'
        }
        It 'in Ukrainian too' {
            Set-Language -Code 'uk'
            try {
                Get-Text -Key 'premium.panel.trial' | Should Be 'Спробувати 7 днів безкоштовно'
                Get-Text -Key 'premium.panel.trialNote' | Should Be 'Далі $2.90/міс, скасувати будь-коли.'
                Get-Text -Key 'premium.panel.stepsCaption' | Should Be 'ЯК АКТИВУЄТЬСЯ'
                Get-Text -Key 'premium.panel.includes.guardianNote' | Should Match 'цілодобовий нагляд'
            }
            finally { Set-Language -Code 'en' }
        }
        $panel.Root.Close()
    }
    finally { $script:UI = $saved }
}

Describe 'Premium panel (step 2): open, the trial placeholder, close' {
    $saved = $script:UI
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Update-UiStrings
    try {
        It 'the trial button: Freemius'' free-trial page opened in the browser, the panel says the code comes by e-mail, stays open' {
            Mock Write-Log { }
            Mock Start-Process { $script:TrialOpened = $FilePath }
            $panel = New-PremiumDialog
            $panel.Root.WindowStartupLocation = 'Manual'; $panel.Root.Left = -20000; $panel.Root.Top = -20000; $panel.Root.ShowActivated = $false
            $panel.Root.Show()
            try {
                $panel.PremiumTrialButton.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
                $panel.PremiumTrialNotice.Visibility | Should Be 'Visible'
                $panel.PremiumTrialNotice.Text | Should Be (Get-Text -Key 'premium.panel.opened')
                $panel.Root.IsVisible | Should Be $true
                $script:TrialOpened | Should Be 'https://checkout.freemius.com/app/46355/plan/82857/?trial=free'
                Assert-MockCalled Start-Process -Times 1 -Exactly -Scope It
            }
            finally { $panel.Root.Close() }
        }
        It '"Close" closes it' {
            $panel = New-PremiumDialog
            $panel.Root.WindowStartupLocation = 'Manual'; $panel.Root.Left = -20000; $panel.Root.Top = -20000; $panel.Root.ShowActivated = $false
            $script:panelClosed = $false
            $panel.Root.add_Closed({ $script:panelClosed = $true })
            $panel.Root.Show()
            $panel.PremiumCloseButton.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
            $script:panelClosed | Should Be $true
            $panel.Root.IsVisible | Should Be $false
        }
        It 'Show-PremiumPanel shows it (modal) and comes back once it is closed' {
            Mock Write-Log { }
            $script:panelSeen = $false
            $timer = New-Object Windows.Threading.DispatcherTimer
            $timer.Interval = [TimeSpan]::FromMilliseconds(300)
            $timer.add_Tick({
                    param($sender, $e)
                    if (-not $script:PremiumPanel) { return }
                    $sender.Stop()
                    $script:panelSeen = [bool]$script:PremiumPanel.Root.IsVisible
                    $script:PremiumPanel.PremiumCloseButton.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
                })
            $timer.Start()
            Show-PremiumPanel
            $timer.Stop()
            $script:panelSeen | Should Be $true
            $script:PremiumPanel | Should BeNullOrEmpty
        }
    }
    finally { $script:UI = $saved }
}
