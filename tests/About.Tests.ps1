. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Version 1.2 and the "About" window (src\PCScanner.ps1: $script:AppVersion, Get-AppVersionText, Show-AboutDialog).

Describe 'Version: one constant' {
    It 'the version is 1.2.0, shown as 1.2' {
        $script:AppVersion | Should Be '1.2.0'
        Get-AppVersionText | Should Be '1.2'
        Get-AppVersionText -Version '1.0.2' | Should Be '1.0.2'
        Get-AppVersionText -Version '2.1.0' | Should Be '2.1'
    }
    It 'it is written in exactly one place in the source, and nowhere as a text' {
        $files = Get-ChildItem (Join-Path $script:RepoRoot 'src') -Recurse -Include *.ps1, *.xaml, *.json
        $assignments = @($files | Select-String -Pattern '\$script:AppVersion\s*=' | ForEach-Object { "$($_.Filename):$($_.LineNumber)" })
        ($assignments -join ', ') | Should Match '^PCScanner\.ps1:\d+$'      # one assignment, in PCScanner.ps1 (any line)
        @($files | Select-String -Pattern 'PC Scanner 1\.0|Version 1\.0|Версія 1\.0').Count | Should Be 0
    }

    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Version = $script:AppVersion }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    It 'window title and the header next to "PC Scanner" read it' {
        Update-UiStrings
        $script:UI.Root.Title | Should Be 'PC Scanner 1.2'
        $script:UI.VersionLabel.Text | Should Be '1.2'
    }
    It 'change the constant and every place follows' {
        $script:AppVersion = '1.4.0'
        try {
            Update-UiStrings
            $script:UI.Root.Title | Should Be 'PC Scanner 1.4'
            $script:UI.VersionLabel.Text | Should Be '1.4'
            (New-AboutDialog).VersionText.Text | Should Be 'Version 1.4'
        }
        finally { $script:AppVersion = $saved.Version; Update-UiStrings }
    }
    $script:UI = $saved.UI
}

Describe '"About" window' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Update-UiStrings

    It 'the button sits after "Logs" and "Send feedback" in the top bar and opens it' {
        $actions = $script:UI.TopActions.Children
        $actions.IndexOf($script:UI.AboutButton) | Should Be ($actions.IndexOf($script:UI.FeedbackButton) + 1)
        $actions.IndexOf($script:UI.FeedbackButton) | Should Be ($actions.IndexOf($script:UI.OpenLogsButton) + 1)
        (Get-Command Register-UiEvents).Definition | Should Match 'AboutButton\.add_Click\(\{ Invoke-UiAction \{ Show-AboutDialog \} \}\)'
        $script:UI.AboutButton.ToolTip | Should Be 'About'
    }
    It 'it opens (and closes)' {
        $global:AboutSeen = $null
        $timer = New-Object Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromMilliseconds(300)
        $timer.add_Tick({
                $this.Stop()
                if ($script:AboutDialog) { $global:AboutSeen = $script:AboutDialog.Root.IsVisible; $script:AboutDialog.Root.Close() }
            })
        $timer.Start()
        Show-AboutDialog
        $timer.Stop()
        $global:AboutSeen | Should Be $true
        $script:AboutDialog | Should Be $null
    }
    It 'name, version, author, what it is, what it does and does not do, GitHub' {
        $ui = New-AboutDialog
        $ui.Root.Title | Should Be 'About'
        $ui.VersionText.Text | Should Be 'Version 1.2'
        $ui.Root.Resources['about.name'] | Should Be 'PC Scanner'
        $ui.Root.Resources['about.author'] | Should Be 'Author: Bohdan Zvarych'
        $ui.Root.Resources['about.github'] | Should Match 'github\.com/1Bohdan1-rgb'
        $ui.Root.Resources['about.copyright'] | Should Be '© 2026 Bohdan Zvarych. All rights reserved.'
        $ui.DoesPanel.Children.Count | Should Be 4
        $ui.DoesNotPanel.Children.Count | Should Be 3
        ($ui.DoesPanel.Children | ForEach-Object Text) -join ' ' | Should Match 'restore point'
        ($ui.DoesNotPanel.Children | ForEach-Object Text) -join ' ' | Should Match 'personal data'
    }
    It 'in Ukrainian' {
        Set-Language -Code 'uk'
        try {
            Update-UiStrings
            $ui = New-AboutDialog
            $ui.Root.Title | Should Be 'Про програму'
            $ui.VersionText.Text | Should Be 'Версія 1.2'
            $ui.Root.Resources['about.tagline'] | Should Match '^Діагностика та безпечний ремонт Windows'      # the remote module says more (src\remote\lang)
            $ui.Root.Resources['about.copyright'] | Should Be ([string][char]0x00A9 + ' 2026 Bohdan Zvarych. ' + 'Усі права захищено.')
            ($ui.DoesNotPanel.Children | ForEach-Object Text) -join ' ' | Should Match 'Не видаляє файли без підтвердження'
            ($ui.DoesNotPanel.Children | ForEach-Object Text) -join ' ' | Should Match 'Не збирає й не надсилає особисті дані'
            $script:UI.AboutButton.ToolTip | Should Be 'Про програму'
        }
        finally { Set-Language -Code 'en'; Update-UiStrings }
    }
    It 'the icon is assets\pcscanner.ico, with its largest size, and "About" shows it' {
        $icon = Get-AppIcon -Logo $script:UI.AppLogo
        $icon | Should Not Be $null
        $icon.PixelWidth | Should Be 256
        $icon.IsFrozen | Should Be $true
        $script:UI.Root.Icon = $icon
        (New-AboutDialog).LogoImage.Source | Should Be $icon
    }
    It 'every window of the app gets it as it is loaded: the main one and the dialogs' {
        foreach ($name in 'MainXaml', 'AboutXaml', 'ConfirmXaml', 'SpaceXaml', 'DiskUsageXaml') {
            (Import-Xaml -Path $script:Paths[$name]).Root.Icon | Should Be (Get-AppIconImage)
        }
        (Import-Xaml -Path $script:Paths.CardXaml).Root -is [Windows.Window] | Should Be $false      # a card is not a window, and is left alone
    }
    It 'without the file, the logo in the window is drawn instead, as before' {
        $saved = @{ Path = $script:Paths.AppIcon; Image = $script:AppIconImage }
        $script:Paths.AppIcon = Join-Path $TestDrive 'missing.ico'
        $script:AppIconImage = $null
        try {
            Get-AppIconImage | Should Be $null
            $ui = Import-Xaml -Path $script:Paths.MainXaml
            $ui.Root.Icon | Should Be $null
            Get-AppIcon -Logo $ui.AppLogo | Should Be $null          # not drawn yet: no size, no icon
            $ui.AppLogo.Measure([Windows.Size]::new(36, 36)); $ui.AppLogo.Arrange([Windows.Rect]::new(0, 0, 36, 36))
            (Get-AppIcon -Logo $ui.AppLogo).PixelWidth | Should Be 64
        }
        finally { $script:Paths.AppIcon = $saved.Path; $script:AppIconImage = $saved.Image }
    }
    It 'a file that is not an icon is not used, and nothing stops' {
        $bad = Join-Path $TestDrive 'bad.ico'; [IO.File]::WriteAllText($bad, 'not an icon')
        Mock Write-Log { }
        Get-AppIconImage -Path $bad | Should Be $null
    }
    $script:UI = $saved.UI
}
