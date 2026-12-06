. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# 1.2: dragging the window's edge stays smooth. While Windows says "a drag is going on" (WM_ENTERSIZEMOVE ...
# WM_EXITSIZEMOVE), PCScanner.ResizeFreeze holds the page content's width (the result cards do not wrap their text
# again at every step) and the page layout (Set-PageLayout) waits for the end of the drag.

Add-Type -AssemblyName PresentationFramework
[void](Initialize-NativeMethods)

if (-not ('PcScannerTests.WindowMessage' -as [type])) {
    Add-Type -Namespace PcScannerTests -Name WindowMessage -MemberDefinition '[DllImport("user32.dll")] public static extern System.IntPtr SendMessage(System.IntPtr hwnd, int message, System.IntPtr wParam, System.IntPtr lParam);'
}

# A panel that has been laid out at a width, as the page content is in the window.
function New-LaidOutPanel {
    param([double]$Width = 500)
    $panel = New-Object Windows.Controls.StackPanel
    $text = New-Object Windows.Controls.TextBlock
    $text.TextWrapping = 'Wrap'
    $text.Text = 'A result card with a long text that wraps differently at every width. ' * 5
    [void]$panel.Children.Add($text)
    $panel.Measure([Windows.Size]::new($Width, [double]::PositiveInfinity))
    $panel.Arrange([Windows.Rect]::new(0, 0, $Width, $panel.DesiredSize.Height))
    $panel
}

Describe 'Resize freeze (1.2): PCScanner.ResizeFreeze' {
    It 'is compiled with the other native helpers (one compile)' {
        'PCScanner.ResizeFreeze' -as [type] | Should Not BeNullOrEmpty
        'PCScanner.Native' -as [type] | Should Not BeNullOrEmpty
        [PCScanner.ResizeFreeze]::WM_ENTERSIZEMOVE | Should Be 0x0231
        [PCScanner.ResizeFreeze]::WM_EXITSIZEMOVE | Should Be 0x0232
    }
    It 'a drag starts: the content keeps the width it has; it ends: the width follows the window again, and Ended goes once' {
        $panel = New-LaidOutPanel -Width 500
        $freeze = New-Object PCScanner.ResizeFreeze $panel
        $script:endedCount = 0
        $freeze.add_Ended({ $script:endedCount++ })
        $freeze.Dragging | Should Be $false

        $freeze.Begin()
        $freeze.Dragging | Should Be $true
        $panel.Width | Should Be 500
        # the window gets narrower meanwhile: the content does not follow (no re-wrap)
        $panel.Measure([Windows.Size]::new(300, [double]::PositiveInfinity)); $panel.Arrange([Windows.Rect]::new(0, 0, 300, 200))
        $panel.ActualWidth | Should Be 500
        $script:endedCount | Should Be 0

        $freeze.End()
        $freeze.Dragging | Should Be $false
        [double]::IsNaN($panel.Width) | Should Be $true
        $panel.ReadLocalValue([Windows.FrameworkElement]::WidthProperty) | Should Be ([Windows.DependencyProperty]::UnsetValue)
        $script:endedCount | Should Be 1
    }
    It 'a second WM_ENTERSIZEMOVE or WM_EXITSIZEMOVE changes nothing (one drag, one end)' {
        $panel = New-LaidOutPanel -Width 400
        $freeze = New-Object PCScanner.ResizeFreeze $panel
        $script:endedCount = 0
        $freeze.add_Ended({ $script:endedCount++ })
        $freeze.Begin()
        $panel.Measure([Windows.Size]::new(250, [double]::PositiveInfinity)); $panel.Arrange([Windows.Rect]::new(0, 0, 250, 100))
        $freeze.Begin()
        $panel.Width | Should Be 400
        $freeze.End(); $freeze.End()
        $script:endedCount | Should Be 1
        $freeze.End()
        $script:endedCount | Should Be 1
    }
    It 'only the two messages count; every other message is left alone' {
        $panel = New-LaidOutPanel
        $freeze = New-Object PCScanner.ResizeFreeze $panel
        foreach ($message in 0x0005, 0x0003, 0x0214, 0x0046, 0x0047) { $freeze.OnMessage($message) }      # WM_SIZE, WM_MOVE, WM_SIZING, WM_WINDOWPOS*
        $freeze.Dragging | Should Be $false
        $freeze.OnMessage(0x0231)
        $freeze.Dragging | Should Be $true
        $freeze.OnMessage(0x0232)
        $freeze.Dragging | Should Be $false
    }
    It 'a width someone else set is never touched' {
        $panel = New-LaidOutPanel -Width 500
        $panel.Width = 320
        $freeze = New-Object PCScanner.ResizeFreeze $panel
        $freeze.Begin(); $freeze.End()
        $panel.Width | Should Be 320
    }
    It 'content not laid out yet (no width): nothing is held, the drag is still followed' {
        $panel = New-Object Windows.Controls.StackPanel
        $freeze = New-Object PCScanner.ResizeFreeze $panel
        $freeze.Begin()
        $freeze.Dragging | Should Be $true
        [double]::IsNaN($panel.Width) | Should Be $true
        $freeze.End()
        [double]::IsNaN($panel.Width) | Should Be $true
    }
    It 'without content: refused at once' {
        { New-Object PCScanner.ResizeFreeze ([Windows.FrameworkElement]$null) } | Should Throw
    }
    It 'on a real window: Windows'' WM_ENTERSIZEMOVE / WM_EXITSIZEMOVE reach it through the hook' {
        $window = New-Object Windows.Window
        $window.WindowStartupLocation = 'Manual'; $window.Left = -20000; $window.Top = -20000
        $window.Width = 600; $window.Height = 300; $window.ShowActivated = $false; $window.ShowInTaskbar = $false
        $panel = New-Object Windows.Controls.StackPanel
        $window.Content = $panel
        $freeze = New-Object PCScanner.ResizeFreeze $panel
        $freeze.Attach($window)
        try {
            $window.Show(); $window.UpdateLayout()
            $hwnd = (New-Object Windows.Interop.WindowInteropHelper $window).Handle
            $width = $panel.ActualWidth
            $width | Should BeGreaterThan 0
            [void][PcScannerTests.WindowMessage]::SendMessage($hwnd, 0x0231, [IntPtr]::Zero, [IntPtr]::Zero)
            $freeze.Dragging | Should Be $true
            $window.Width = 450; $window.UpdateLayout()
            $panel.ActualWidth | Should Be $width      # held during the drag
            [void][PcScannerTests.WindowMessage]::SendMessage($hwnd, 0x0232, [IntPtr]::Zero, [IntPtr]::Zero)
            $freeze.Dragging | Should Be $false
            $window.UpdateLayout()
            $panel.ActualWidth | Should BeLessThan $width      # the window's width again
        }
        finally { $window.Close() }
    }
}

Describe 'Resize freeze (1.2): the page layout waits for the end of the drag' {
    $savedFreeze = $script:ResizeFreeze
    $savedUi = $script:UI
    try {
        Context 'no drag' {
            It 'no drag (or no helper): the page layout of every new width, as before' {
                Mock Set-PageLayout { }
                $script:ResizeFreeze = $null
                Update-PageLayoutOnResize -Width 880
                Assert-MockCalled Set-PageLayout -Times 1 -Exactly -ParameterFilter { $Width -eq 880 }
                $script:ResizeFreeze = New-Object PCScanner.ResizeFreeze (New-LaidOutPanel)
                Update-PageLayoutOnResize -Width 1200
                Assert-MockCalled Set-PageLayout -Times 1 -Exactly -ParameterFilter { $Width -eq 1200 }
            }
        }
        Context 'during a drag' {
            It 'during a drag: no page layout at the steps' {
                Mock Set-PageLayout { }
                $script:ResizeFreeze = New-Object PCScanner.ResizeFreeze (New-LaidOutPanel)
                $script:ResizeFreeze.Begin()
                foreach ($width in 1200, 1100, 950, 880, 860) { Update-PageLayoutOnResize -Width $width }
                Assert-MockCalled Set-PageLayout -Times 0 -Exactly
            }
        }
        Context 'at the end of a drag' {
            It 'at its end: the page layout of the width the window has then, once' {
                Mock Set-PageLayout { }
                $script:UI = @{ Root = [pscustomobject]@{ ActualWidth = 860.0; Width = 1000.0 } }
                Complete-PageResize
                Assert-MockCalled Set-PageLayout -Times 1 -Exactly -ParameterFilter { $Width -eq 860 }
                $script:UI = @{ Root = [pscustomobject]@{ ActualWidth = 0.0; Width = 990.0 } }      # not drawn yet: its set width
                Complete-PageResize
                Assert-MockCalled Set-PageLayout -Times 1 -Exactly -ParameterFilter { $Width -eq 990 }
            }
        }
        Context 'Initialize-ResizeFreeze' {
            It 'Initialize-ResizeFreeze: a helper for the page content, its end goes to the page layout, attached when the window gets its handle' {
                Mock Set-PageLayout { }
                $window = New-Object Windows.Window
                $window.Width = 777
                $panel = New-LaidOutPanel
                $ok = Initialize-ResizeFreeze -UI @{ Root = $window; PageContent = $panel }
                $ok | Should Be $true
                $script:ResizeFreeze | Should Not BeNullOrEmpty
                $script:ResizeFreeze.GetType().FullName | Should Be 'PCScanner.ResizeFreeze'
                $script:UI = @{ Root = $window; PageContent = $panel }
                $script:ResizeFreeze.Begin()
                $panel.Width | Should Be 500
                $script:ResizeFreeze.End()      # -> Ended -> Complete-PageResize -> the page layout of the window's width
                [double]::IsNaN($panel.Width) | Should Be $true
                Assert-MockCalled Set-PageLayout -Times 1 -Exactly -ParameterFilter { $Width -eq 777 }
                $window.Close()
            }
        }
    }
    finally { $script:ResizeFreeze = $savedFreeze; $script:UI = $savedUi }

    It 'the window is wired: its SizeChanged goes through Update-PageLayoutOnResize, Initialize-App makes the helper' {
        $source = [IO.File]::ReadAllText((Join-Path $script:RepoRoot 'src\PCScanner.ps1'))
        $source | Should Match ([regex]::Escape('Invoke-UiAction { Update-PageLayoutOnResize -Width $e.NewSize.Width }'))
        $source | Should Not Match ([regex]::Escape('Invoke-UiAction { Set-PageLayout -Width $e.NewSize.Width }'))
        (Get-Command Initialize-App).ScriptBlock.ToString() | Should Match ([regex]::Escape('Initialize-ResizeFreeze -UI $script:UI'))
        (Get-Command Initialize-ResizeFreeze).ScriptBlock.ToString() | Should Match ([regex]::Escape('add_Ended({ Invoke-UiAction { Complete-PageResize } })'))
        (Get-Command Initialize-ResizeFreeze).ScriptBlock.ToString() | Should Match 'add_SourceInitialized'
    }
    It 'the hook is C#, not a script block (it sees every message of the window)' {
        $script:NativeSource | Should Match 'source\.AddHook\(Hook\)'
        (Get-Command Initialize-ResizeFreeze).ScriptBlock.ToString() | Should Not Match 'AddHook'
    }
}
