. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The scan panel stays next to the one scrolling page, its scan button always visible; a narrow window has one column.

$script:XamlPrefix = 'http://schemas.microsoft.com/winfx/2006/xaml'

Describe 'Page layout: the window' {
    $mainXaml = Get-Content -LiteralPath $script:Paths.MainXaml -Raw -Encoding UTF8
    [xml]$xml = $mainXaml
    $named = { param($Name) $xml.SelectSingleNode("//*[@*[local-name()='Name']='$Name']") }
    $viewers = @($xml.SelectNodes('//*[local-name()="ScrollViewer"]'))

    It 'two scroll areas: the page, and the middle of the scan panel' {
        @($viewers | ForEach-Object { $_.GetAttribute('Name', $script:XamlPrefix) } | Sort-Object) -join ',' | Should Be 'PageScroll,ScanScroll'
    }
    It 'there is never a horizontal scrollbar' {
        foreach ($viewer in $viewers) { $viewer.GetAttribute('HorizontalScrollBarVisibility') | Should Be 'Disabled' }
    }
    It 'the overview, the counters, the banners and the results are in the page' {
        foreach ($name in 'ComputerNameText', 'FilterCritical', 'FixBanner', 'ResultsPanel') {
            @((& $named $name).SelectNodes('ancestor::*[@*[local-name()="Name"]="PageScroll"]')).Count | Should Be 1
        }
    }
    It 'the scan panel is outside the page, and stretches: no empty gap under it' {
        @((& $named 'ScanPanel').SelectNodes('ancestor::*[@*[local-name()="Name"]="PageScroll"]')).Count | Should Be 0
        (& $named 'ScanPanel').GetAttribute('VerticalAlignment') | Should Be ''
    }
    It 'the scan button and the progress are pinned: outside the panel scroll area, in its bottom row' {
        foreach ($name in 'ScanButton', 'ProgressArea', 'PermissionHint') {
            @((& $named $name).SelectNodes('ancestor::*[local-name()="ScrollViewer"]')).Count | Should Be 0
            @((& $named $name).SelectNodes('ancestor::*[@*[local-name()="Name"]="ScanPanel"]')).Count | Should Be 1
        }
        (& $named 'ScanButton').ParentNode.GetAttribute('Grid.Row') | Should Be '1'
    }
    It 'what may not fit is in the panel scroll area' {
        foreach ($name in 'PermissionCheck', 'ScanHint', 'ProfileWork') {
            @((& $named $name).SelectNodes('ancestor::*[@*[local-name()="Name"]="ScanScroll"]')).Count | Should Be 1
        }
    }
    It 'Quick tools are a strip in the results area (page scroll), not in the scan panel' {
        @((& $named 'ToolsSection').SelectNodes('ancestor::*[@*[local-name()="Name"]="ScanPanel"]')).Count | Should Be 0
        @((& $named 'ToolsSection').SelectNodes('ancestor::*[@*[local-name()="Name"]="PageScroll"]')).Count | Should Be 1
        (& $named 'ToolsSection').GetAttribute('Visibility') | Should Be 'Collapsed'      # until a scan has finished
    }
    It 'the window can be small enough for one column and a small laptop' {
        [int]$xml.DocumentElement.MinWidth | Should BeLessThan $script:SingleColumnBelow
        [int]$xml.DocumentElement.MinHeight | Should BeLessThan 700
    }
    It 'a fix started far down the page shows its progress' {
        (Get-Command Update-FixBanner).Definition | Should Match 'FixBanner\.BringIntoView'
    }
}

Describe 'Page layout: the width decides' {
    It 'wide = next to each other; below 900 = one column' {
        (Get-PageLayout -Width 1280).SingleColumn | Should Be $false
        (Get-PageLayout -Width 900).SingleColumn | Should Be $false
        (Get-PageLayout -Width 899).SingleColumn | Should Be $true
    }
    It 'the overview tiles take more rows below 1150' {
        (Get-PageLayout -Width 1150).CompactHeader | Should Be $false
        (Get-PageLayout -Width 1149).CompactHeader | Should Be $true
    }
    Context 'on the real window' {
        Add-Type -AssemblyName PresentationFramework
        $savedUi = $script:UI; $savedLayout = $script:PageLayout
        $script:UI = Import-Xaml -Path $script:Paths.MainXaml
        $script:PageLayout = $null
        It 'the panel moves into the page, the buttons under the title - and everything back' {
            $ui = $script:UI
            Set-PageLayout -Width 1200
            $ui.NarrowScanHost.Child | Should Be $null
            $ui.ScanPanel.Parent | Should Be $ui.MainArea
            $ui.ScanColumn.Width.Value | Should Be 310

            Set-PageLayout -Width 700
            $ui.NarrowScanHost.Child | Should Be $ui.ScanPanel
            $ui.NarrowScanHost.Visibility | Should Be 'Visible'
            $ui.ScanColumn.Width.Value | Should Be 0
            $ui.GapColumn.Width.Value | Should Be 0
            [Windows.Controls.Grid]::GetRow($ui.TopActions) | Should Be 1

            Set-PageLayout -Width 1200
            $ui.NarrowScanHost.Child | Should Be $null
            $ui.NarrowScanHost.Visibility | Should Be 'Collapsed'
            $ui.ScanPanel.Parent | Should Be $ui.MainArea
            $ui.ScanColumn.Width.Value | Should Be 310
            [Windows.Controls.Grid]::GetColumn($ui.TopActions) | Should Be 2
        }
        It 'the disks get their own row in the compact overview' {
            $ui = $script:UI
            Set-PageLayout -Width 1000
            [Windows.Controls.Grid]::GetRow($ui.TileDisks) | Should Be 2
            [Windows.Controls.Grid]::GetColumnSpan($ui.TileDisks) | Should Be 2
            Set-PageLayout -Width 1300
            [Windows.Controls.Grid]::GetRow($ui.TileDisks) | Should Be 0
            [Windows.Controls.Grid]::GetColumn($ui.TileDisks) | Should Be 4
        }
        It 'the same width twice changes nothing' {
            Set-PageLayout -Width 700
            { Set-PageLayout -Width 700 } | Should Not Throw
            $script:UI.NarrowScanHost.Child | Should Be $script:UI.ScanPanel
        }
        $script:UI = $savedUi; $script:PageLayout = $savedLayout
    }
}

Describe 'Page scrolling: the wheel' {
    It 'one notch with Windows default of 3 lines = 96 px, down and up' {
        Get-WheelScrollTarget -From 500 -Delta -120 -Max 5000 -Viewport 700 -Lines 3 | Should Be 596
        Get-WheelScrollTarget -From 500 -Delta 120 -Max 5000 -Viewport 700 -Lines 3 | Should Be 404
    }
    It 'stops at the top and at the bottom' {
        Get-WheelScrollTarget -From 10 -Delta 120 -Max 5000 -Viewport 700 -Lines 3 | Should Be 0
        Get-WheelScrollTarget -From 4990 -Delta -120 -Max 5000 -Viewport 700 -Lines 3 | Should Be 5000
    }
    It 'follows the Windows setting, also "one screen at a time" (-1)' {
        Get-WheelScrollTarget -From 0 -Delta -120 -Max 5000 -Viewport 700 -Lines 6 | Should Be 192
        Get-WheelScrollTarget -From 0 -Delta -120 -Max 5000 -Viewport 700 -Lines -1 | Should Be 700
    }
    It 'a precise wheel or touchpad sends small steps' {
        Get-WheelScrollTarget -From 100 -Delta -30 -Max 5000 -Viewport 700 -Lines 3 | Should Be 124
    }
    It 'a page that fits does not move' {
        Get-WheelScrollTarget -From 0 -Delta -120 -Max 0 -Viewport 700 -Lines 3 | Should Be 0
    }
    It 'the animation reaches the target exactly, in a few steps, in both directions' {
        foreach ($pair in @(@(0, 96), @(596, 500))) {
            $now = [double]$pair[0]
            $steps = 0
            while ($now -ne $pair[1] -and $steps -lt 50) { $now = Get-NextScrollOffset -Current $now -Target $pair[1]; $steps++ }
            $now | Should Be $pair[1]
            $steps | Should BeLessThan 15
        }
    }
    Context 'the animation on a page' {
        # A stand-in for the ScrollViewer. It rounds its offset to whole pixels: harder than the real one, which keeps fractions.
        function New-FakePage {
            param([double]$Offset = 0, [double]$Max = 5000)
            $page = [pscustomobject]@{ VerticalOffset = $Offset; ScrollableHeight = $Max; ViewportHeight = 700 }
            $page | Add-Member -MemberType ScriptMethod -Name ScrollToVerticalOffset -Value { param($to) $this.VerticalOffset = [math]::Round([math]::Min($to, $this.ScrollableHeight)) }
            $page
        }
        function Invoke-Animation { $steps = 0; while ($script:PageScrollTimer.IsEnabled -and $steps -lt 100) { Step-PageScroll; $steps++ }; $steps }
        Add-Type -AssemblyName WindowsBase
        $savedUi = $script:UI

        It 'it ends exactly on the target and stops, also when the page rounds its offset' {
            $script:PageScrollTimer = New-Object Windows.Threading.DispatcherTimer
            $script:UI = @{ PageScroll = New-FakePage -Offset 95 }
            Invoke-PageWheel -Delta -120
            Invoke-PageWheel -Delta -120
            $steps = Invoke-Animation
            $script:PageScrollTimer.IsEnabled | Should Be $false
            $steps | Should BeLessThan 30
            $script:UI.PageScroll.VerticalOffset | Should Be ($(95 + 2 * 3 * $script:WheelLinePixels))
        }
        It 'the scrollbar or a jump to the top during the animation wins' {
            $script:PageScrollTimer = New-Object Windows.Threading.DispatcherTimer
            $script:UI = @{ PageScroll = New-FakePage -Offset 800 }
            Invoke-PageWheel -Delta -600
            Step-PageScroll
            $script:UI.PageScroll.VerticalOffset = 0
            Step-PageScroll
            $script:PageScrollTimer.IsEnabled | Should Be $false
            $script:UI.PageScroll.VerticalOffset | Should Be 0
        }
        It 'over a scan panel that does not fit, the wheel moves the panel; over one that fits, the page' {
            $page = New-FakePage; $scan = New-FakePage -Max 200
            $scan | Add-Member -NotePropertyName IsMouseOver -NotePropertyValue $true
            $script:UI = @{ PageScroll = $page; ScanScroll = $scan }
            $script:PageScrollTimer = New-Object Windows.Threading.DispatcherTimer
            Invoke-PageWheel -Delta -120
            Invoke-Animation | Out-Null
            $scan.VerticalOffset | Should Be (3 * $script:WheelLinePixels)
            $page.VerticalOffset | Should Be 0

            $scan.ScrollableHeight = 0
            $script:PageScrollTimer = New-Object Windows.Threading.DispatcherTimer
            Invoke-PageWheel -Delta -120
            Invoke-Animation | Out-Null
            $page.VerticalOffset | Should Be (3 * $script:WheelLinePixels)
        }
        It 'over the results the wheel moves the page, even when the panel could scroll' {
            $page = New-FakePage; $scan = New-FakePage -Max 200
            $scan | Add-Member -NotePropertyName IsMouseOver -NotePropertyValue $false
            $script:UI = @{ PageScroll = $page; ScanScroll = $scan }
            $script:PageScrollTimer = New-Object Windows.Threading.DispatcherTimer
            Invoke-PageWheel -Delta -120
            Invoke-Animation | Out-Null
            $page.VerticalOffset | Should Be (3 * $script:WheelLinePixels)
            $scan.VerticalOffset | Should Be 0
        }
        It 'a page that became shorter stops the animation at its new end' {
            $script:PageScrollTimer = New-Object Windows.Threading.DispatcherTimer
            $script:UI = @{ PageScroll = New-FakePage -Offset 400 -Max 1000 }
            Invoke-PageWheel -Delta -1200
            Step-PageScroll
            $script:UI.PageScroll.ScrollableHeight = 500
            Invoke-Animation | Out-Null
            $script:PageScrollTimer.IsEnabled | Should Be $false
            $script:UI.PageScroll.VerticalOffset | Should Be 500
        }
        $script:UI = $savedUi
    }
    It 'a wheel over a child is taken on the way down, before a command box can keep it' {
        $definition = (Get-Command Register-UiEvents).Definition
        $definition | Should Match 'add_PreviewMouseWheel'
        $definition | Should Match '\$e\.Handled = \$true'
    }
}
