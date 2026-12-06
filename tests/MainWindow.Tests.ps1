. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The main window at start: a normal window in the middle of the screen, about 1100 x 720, never maximized - also on a
# small screen, where it only shrinks to fit (src\ui\MainWindow.xaml, Set-StartupWindowPlacement in src\PCScanner.ps1).

Describe 'Main window at start' {
    It 'MainWindow.xaml: 1100 x 720, normal, centered' {
        [xml]$xaml = [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'src\ui\MainWindow.xaml'))
        $window = $xaml.DocumentElement
        $window.Width | Should Be '1100'
        $window.Height | Should Be '720'
        $window.WindowState | Should Be 'Normal'
        $window.WindowStartupLocation | Should Be 'CenterScreen'
    }
    It 'placed on this screen: normal, never maximized, centered in the working area, and inside it' {
        Add-Type -AssemblyName PresentationFramework, System.Windows.Forms
        $window = New-Object Windows.Window
        $window.Width = 1100; $window.Height = 720; $window.MinWidth = 600; $window.MinHeight = 480
        $window.WindowState = 'Maximized'      # whatever it was: it starts normal
        Mock Write-Log { }
        try {
            Set-StartupWindowPlacement -Window $window
            $window.WindowState | Should Be 'Normal'
            $window.Width | Should Not BeGreaterThan 1100
            $window.Height | Should Not BeGreaterThan 720
            $screen = [Windows.Forms.Screen]::FromPoint([Windows.Forms.Cursor]::Position)
            $hwnd = (New-Object Windows.Interop.WindowInteropHelper $window).EnsureHandle()
            $toDip = [Windows.Interop.HwndSource]::FromHwnd($hwnd).CompositionTarget.TransformFromDevice
            $wa = $screen.WorkingArea
            $work = [Windows.Rect]::Transform([Windows.Rect]::new($wa.X, $wa.Y, $wa.Width, $wa.Height), $toDip)
            $window.Left | Should Not BeLessThan ($work.Left - 1)
            $window.Top | Should Not BeLessThan ($work.Top - 1)
            ($window.Left + $window.Width) | Should Not BeGreaterThan ($work.Right + 1)
            ($window.Top + $window.Height) | Should Not BeGreaterThan ($work.Bottom + 1)
            [math]::Abs(($window.Left - $work.Left) - ($work.Right - $window.Left - $window.Width)) | Should BeLessThan 2
            Assert-MockCalled Write-Log -Scope It -ParameterFilter { $Message -like 'Window placement:*centered' }
        }
        finally { $window.Close() }
    }
    It 'no rule that maximizes it any more' {
        $source = [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'src\PCScanner.ps1'))
        $source | Should Not Match "WindowState = 'Maximized'"
        $source | Should Not Match 'SmallScreenHeight'
    }
}
