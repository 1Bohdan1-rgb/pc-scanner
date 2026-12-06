. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Quick tools: people did not find them as a collapsed list at the bottom of the scan panel. Now a slim strip right
# above the results, shown once a scan of this PC has finished (any mode, any profile); never during a scan, never for
# another PC's results, never in demo mode. The tools themselves are unchanged.

Describe 'Quick tools: a strip above the results, after a finished scan' {
    Add-Type -AssemblyName PresentationFramework
    $saved = @{ UI = $script:UI; Last = $script:LastScan; Scanning = $script:IsScanning; Demo = $script:DemoMode; Dictionary = $script:UiTextDictionary }
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:UiTextDictionary = $null
    Set-Language -Code 'en'
    Update-UiStrings
    $finished = {
        param([string]$Mode = 'Quick', [string]$Profile = 'work')
        [pscustomobject]@{ Context = (New-ScanContext -Elevated $true); Mode = $Mode; Started = (Get-Date); Finished = (Get-Date); Results = @(); Profile = $Profile }
    }

    try {
        It 'before any scan: not shown' {
            $script:LastScan = $null; $script:IsScanning = $false; $script:DemoMode = $false
            Initialize-ToolsPanel
            $script:UI.ToolsList.Children.Count | Should BeGreaterThan 0
            $script:UI.ToolsSection.Visibility | Should Be 'Collapsed'
        }
        It 'after a finished scan: shown - quick or full, home or work' {
            foreach ($mode in 'Quick', 'Full') {
                foreach ($profile in 'home', 'work') {
                    $script:LastScan = & $finished $mode $profile; $script:IsScanning = $false
                    Initialize-ToolsPanel
                    $script:UI.ToolsSection.Visibility | Should Be 'Visible'
                }
            }
        }
        It 'during a scan: not shown, and back once it has finished' {
            $script:LastScan = $null; $script:IsScanning = $true
            Update-ToolsSection
            $script:UI.ToolsSection.Visibility | Should Be 'Collapsed'
            $script:LastScan = & $finished; $script:IsScanning = $true
            Update-ToolsSection
            $script:UI.ToolsSection.Visibility | Should Be 'Collapsed'
            $script:IsScanning = $false
            Update-ToolsSection
            $script:UI.ToolsSection.Visibility | Should Be 'Visible'
        }
        It 'demo mode: never shown' {
            $script:LastScan = & $finished; $script:IsScanning = $false; $script:DemoMode = $true
            try { Update-ToolsSection; $script:UI.ToolsSection.Visibility | Should Be 'Collapsed' }
            finally { $script:DemoMode = $false }
        }
        It 'no tool to offer: no empty strip' {
            $script:LastScan = & $finished; $script:IsScanning = $false
            $script:UI.ToolsList.Children.Clear()
            Update-ToolsSection
            $script:UI.ToolsSection.Visibility | Should Be 'Collapsed'
        }
        It 'one line until opened: "Show" opens the tools, "Hide" closes them (both languages)' {
            $script:LastScan = & $finished; $script:IsScanning = $false
            Initialize-ToolsPanel
            $script:UI.ToolsPanel.Visibility | Should Be 'Collapsed'
            $script:UI.ToolsToggleText.Text | Should Be 'Show'
            Switch-ToolsPanel
            $script:UI.ToolsPanel.Visibility | Should Be 'Visible'
            $script:UI.ToolsToggleText.Text | Should Be 'Hide'
            Set-Language -Code 'uk'; Update-UiStrings
            try { $script:UI.ToolsToggleText.Text | Should Be 'Сховати' }
            finally { Set-Language -Code 'en'; Update-UiStrings }
            Switch-ToolsPanel
            $script:UI.ToolsPanel.Visibility | Should Be 'Collapsed'
            $script:UI.ToolsToggleText.Text | Should Be 'Show'
        }
        It 'v1.1: only the free tools, each still a button that asks first (Invoke-Fix)' {
            $script:LastScan = & $finished; $script:IsScanning = $false
            Initialize-ToolsPanel
            $expected = @($script:FixRegistry.Values | Where-Object { $_.Tier -eq 'free' -and (Test-FixAvailable -Fix $_) } | ForEach-Object Id)
            $shown = @($script:UI.ToolsList.Children | ForEach-Object { $_.Tag.FixId })
            $shown.Count | Should BeGreaterThan 0
            $shown -join ',' | Should Be ($expected -join ',')
            foreach ($id in $shown) { $script:FixRegistry[$id].Tier | Should Be 'free' }
        }
        It 'pro tools are kept and come back into the strip when the tier is switched on (v1.2, behind a licence)' {
            $script:LastScan = & $finished; $script:IsScanning = $false
            $tiers = $script:QuickToolsTiers
            try {
                $script:QuickToolsTiers = @('free', 'pro')
                Initialize-ToolsPanel
                @($script:UI.ToolsList.Children | ForEach-Object { $_.Tag.FixId }) -contains 'resetNetworkStack' | Should Be $true      # always available, pro
            }
            finally { $script:QuickToolsTiers = $tiers; Initialize-ToolsPanel }
            @($script:UI.ToolsList.Children | ForEach-Object { $_.Tag.FixId }) -contains 'resetNetworkStack' | Should Be $false
        }
    }
    finally {
        $script:UI = $saved.UI; $script:LastScan = $saved.Last; $script:IsScanning = $saved.Scanning; $script:DemoMode = $saved.Demo
        $script:UiTextDictionary = $saved.Dictionary
        Set-Language -Code 'en'
    }
}

Describe 'Quick tools: every tool has a tier (free / pro / filler)' {
    $free = 'flushDns', 'renewIp', 'defenderSignatures', 'defenderQuickScan', 'defenderRealtime', 'restartWuService', 'batteryReport', 'syncTime',
        'clearPrintQueue', 'startSpooler', 'disableStartup', 'enableStartup', 'restartPc', 'restartAudio', 'freeDiskSpace', 'enableFirewall',
        'enableUac', 'uacDefaultPrompt', 'restartOneDrive', 'clearBrowserCache'
    $pro = 'resetNetworkStack', 'resetWinHttpProxy', 'resetUserProxy', 'reconnectDrives', 'setNetworkPrivate', 'refreshPolicy', 'startAutoService', 'vendorServiceManual',
        'resetOneDrive', 'cleanWuCache', 'clearTeamsCache', 'rebuildSearchIndex', 'scanHardware', 'enableCrashDumps', 'repairSystem', 'turnOffFastStartup',
        'disableSmb1', 'enableRdpNla', 'removeAutoLogon', 'disableBuiltinAdmin', 'disableGuest', 'disableAutoRun', 'installDriverUpdate', 'installAllDriverUpdates', 'repairFromIso', 'installDeviceDriver'
    $filler = 'openDeviceManager', 'openReliability', 'openSoundSettings', 'openCameraPrivacy', 'openMicPrivacy', 'openLockScreenSettings',
        'openProtectionHistory', 'memoryTest', 'outlookSafeMode', 'findDeviceDriver'
    $of = { param($tier) @($script:FixRegistry.Values | Where-Object Tier -eq $tier | ForEach-Object Id | Sort-Object) -join ',' }

    It 'the v1.2 sets: 20 free, 26 pro, 10 filler - and nothing untagged' {
        & $of 'free' | Should Be (@($free | Sort-Object) -join ',')
        & $of 'pro' | Should Be (@($pro | Sort-Object) -join ',')
        & $of 'filler' | Should Be (@($filler | Sort-Object) -join ',')
        $script:FixRegistry.Count | Should Be 56
    }
    It 'getting the basic protection of Windows back is always free: Defender real-time, firewall, UAC, startup programs back on' {
        foreach ($id in 'defenderRealtime', 'enableFirewall', 'enableUac', 'uacDefaultPrompt', 'enableStartup') { $script:FixRegistry[$id].Tier | Should Be 'free' }
    }
    It 'v1.1 shows the free tier only' { $script:QuickToolsTiers -join ',' | Should Be 'free' }
    It 'filler tools are not in the strip, but stay on the cards they belong to' {
        $card = { param($check, $key, $severity = 'Warning', $textArgs = @{}) New-ScanResult -Id 'c' -CheckId $check -Severity $severity -TextKey $key -TextArgs $textArgs -Source Live }
        $saved = $script:LastScan
        $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Elevated $true); Results = @() }
        try {
            @(Get-OfferedFixes -Result (& $card 'drivers' 'drvProblem') | ForEach-Object Id) -contains 'openDeviceManager' | Should Be $true
            @(Get-OfferedFixes -Result (& $card 'stability' 'stabBsod' 'Critical') | ForEach-Object Id) -contains 'openReliability' | Should Be $true
            @(Get-OfferedFixes -Result (& $card 'audio' 'audPrivacyBlocked' 'Warning' @{ microphone = 'x' }) | ForEach-Object Id) -contains 'openMicPrivacy' | Should Be $true
            @(Get-OfferedFixes -Result (& $card 'defender' 'defThreats' 'Critical') | ForEach-Object Id) -contains 'openProtectionHistory' | Should Be $true
            @(Get-OfferedFixes -Result (& $card 'hardware' 'hwMemAdvised' 'Info') | ForEach-Object Id) -contains 'memoryTest' | Should Be $true
        }
        finally { $script:LastScan = $saved }
        foreach ($id in $filler) { @($script:FixRegistry[$id].OfferedFor).Count | Should BeGreaterThan 0 }      # each has a card to live on
    }
}

Describe 'Quick tools: the strip''s texts' {
    It 'title and subtitle in both languages; not "network" any more (the tools are not only network fixes)' {
        try {
            Set-Language -Code 'en'
            Get-Text -Key 'tools.title' | Should BeExactly 'Quick tools'
            Get-Text -Key 'tools.strip' | Should BeExactly 'One-click actions'
            Get-Text -Key 'tools.hint' | Should Not Match 'network'
            Set-Language -Code 'uk'
            Get-Text -Key 'tools.title' | Should BeExactly 'Швидкі інструменти'
            Get-Text -Key 'tools.strip' | Should BeExactly 'Дії в один клік'
            Get-Text -Key 'tools.hint' | Should Not Match 'мереж'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Quick tools: where the strip sits' {
    $xml = [xml](Get-Content -LiteralPath $script:Paths.MainXaml -Raw -Encoding UTF8)
    $names = @($xml.SelectNodes('//*[@*[local-name()="Name"]]') | ForEach-Object { $_.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml') })
    It 'in the results area: after the decisions and the batch summary, right before the tool result and the results list' {
        $at = { param($n) [array]::IndexOf($names, $n) }
        (& $at 'ToolsSection') | Should BeGreaterThan (& $at 'DecidePanel')
        (& $at 'ToolsSection') | Should BeGreaterThan (& $at 'BatchResult')
        (& $at 'ToolsSection') | Should BeLessThan (& $at 'ToolsResult')
        (& $at 'ToolsSection') | Should BeLessThan (& $at 'ResultsPanel')
        (& $at 'ToolsSection') | Should BeGreaterThan (& $at 'HealthPanel')      # not among the overview tiles and the score
    }
}

Describe 'Quick tools: the tiles follow the width (3 / 2 / 1 columns), and stay readable' {
    Add-Type -AssemblyName PresentationFramework
    It 'columns by width: wide 3, middle 2, narrow 1 (at least 280 each)' {
        Get-ToolsColumns -Width 1200 | Should Be 3
        Get-ToolsColumns -Width 879 | Should Be 3      # the list in a 1400-wide window
        Get-ToolsColumns -Width 840 | Should Be 3
        Get-ToolsColumns -Width 839 | Should Be 2
        Get-ToolsColumns -Width 681 | Should Be 2      # a 1100-wide window
        Get-ToolsColumns -Width 560 | Should Be 2
        Get-ToolsColumns -Width 559 | Should Be 1
        Get-ToolsColumns -Width 300 | Should Be 1
        Get-ToolsColumns -Width 0 | Should Be 1
    }
    It 'the tiles share the whole width: no empty space on the right' {
        $saved = $script:UI
        $panel = New-Object Windows.Controls.WrapPanel
        $script:UI = @{ ToolsList = $panel }
        try {
            foreach ($case in @(@(900, 3), @(650, 2), @(450, 1))) {
                $panel.Measure((New-Object Windows.Size $case[0], 1000)); $panel.Arrange((New-Object Windows.Rect 0, 0, $case[0], 1000))
                Update-ToolsGrid
                $panel.ItemWidth | Should Be ([math]::Floor($case[0] / $case[1]))
            }
        }
        finally { $script:UI = $saved }
    }
    It 'the list follows the window: its size change sets the columns' {
        (Get-Command Register-UiEvents).Definition | Should Match ([regex]::Escape('ToolsList.add_SizeChanged({ Invoke-UiAction { Update-ToolsGrid } })'))
    }
    It 'a tile''s title and text wrap: the longest Ukrainian title is not cut off in the narrowest tile' {
        Set-Language -Code 'uk'
        try {
            $longest = @($script:FixRegistry.Values | Sort-Object { (Get-Text -Key "fixes.$($_.Id).title").Length } -Descending)[0]
            $button = New-FixButton -Fix $longest -Wide
            $window = New-Object Windows.Window
            $window.Resources.MergedDictionaries.Add((New-Object Windows.ResourceDictionary))
            foreach ($key in "fixes.$($longest.Id).title", "fixes.$($longest.Id).short") { $window.Resources[$key] = Get-Text -Key $key }
            $window.Content = $button
            $button.Measure((New-Object Windows.Size $script:ToolsTileMinWidth, 1000)); $button.Arrange((New-Object Windows.Rect 0, 0, $script:ToolsTileMinWidth, 1000))
            $title = $button.Content.Children[1].Children[0]
            $title.TextWrapping | Should Be 'Wrap'
            $button.Content.Children[1].Children[1].TextWrapping | Should Be 'Wrap'
            $title.Text | Should Be (Get-Text -Key "fixes.$($longest.Id).title")
            $title.ActualHeight | Should BeGreaterThan 20      # on two lines, not cut off at the edge
            $title.ActualWidth | Should Not BeGreaterThan $script:ToolsTileMinWidth
            $window.Close()
        }
        finally { Set-Language -Code 'en' }
    }
}
