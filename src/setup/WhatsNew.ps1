<#
    "What's new" - a card shown ONCE after an update to a newer version (1.2).
      Remembered  settings.json "lastSeenVersion": the version whose card was seen (or, at a clean install, the first).
      Shown       when this feature version (1.2) is newer than lastSeenVersion's (a fix, 1.2.1, only remembered); or
                  when settings.json was there already but without lastSeenVersion (an older version wrote it: every
                  version since 1.1 writes settings.json at its first start). Closed = lastSeenVersion is this version:
                  not again until the next update.
      Not shown   a clean install (no settings.json yet): only remembered; the same or an older version; demo mode.
    The texts: whatsNew.* in src\lang\*.json - whatsNew.items is the list of this version.
#>
$script:WhatsNewKey = 'lastSeenVersion'
$script:WhatsNewOpen = $false      # the card is on screen: the Guardian consent box waits for it

<#
    Show the card or not (pure): 'show' / 'remember' (clean install, or an older version: only remembered) / 'none'.
      -LastSeen       lastSeenVersion from settings.json ('' = none)
      -SettingsExisted  settings.json was there when this start read it
#>
function Get-WhatsNewAction {
    param([Parameter(Mandatory)][string]$Current, [string]$LastSeen, [bool]$SettingsExisted, [bool]$Demo)
    if ($Demo) { return 'none' }
    if (-not $LastSeen -or -not (ConvertTo-AppVersion $LastSeen)) {
        if ($SettingsExisted) { return 'show' }      # an update from a version that did not remember it yet (1.1)
        return 'remember'                            # a clean install: nothing new to tell
    }
    $order = Compare-AppVersion -Left $Current -Right $LastSeen
    if ($null -eq $order -or $order -eq 0) { return 'none' }
    if ($order -lt 0) { return 'remember' }          # an older version started: the newer one's card is not shown again
    # the card tells a feature version (1.2): a fix of it (1.2.1) has nothing new for it - only remembered
    $feature = { param($v) $n = (ConvertTo-AppVersion $v).Numbers; '{0}.{1}' -f $n[0], $n[1] }
    if ((& $feature $Current) -eq (& $feature $LastSeen)) { return 'remember' }
    'show'
}

function Save-WhatsNewSeen {
    param([string]$Version = $script:AppVersion)
    if (-not $script:SettingsExtra) { $script:SettingsExtra = [ordered]@{} }
    $script:SettingsExtra[$script:WhatsNewKey] = $Version
    Save-Settings
}

# The card, filled but not shown (so it can be checked without a click).
function New-WhatsNewDialog {
    $ui = Import-Xaml -Path $script:Paths.WhatsNewXaml
    $ui.Root.Resources.MergedDictionaries.Add($script:UI.Root.Resources)      # styles + texts of the main window
    $ui.Root.Title = Get-Text -Key 'whatsNew.windowTitle'
    $ui.WhatsNewTitle.Text = Get-Text -Key 'whatsNew.title' -Arguments @{ version = (Get-AppVersionText) }
    foreach ($line in @(Get-Text -Key 'whatsNew.items')) {
        $row = New-Object Windows.Controls.Grid
        $row.Margin = [Windows.Thickness]::new(0, 5, 0, 5)
        foreach ($width in @([Windows.GridLength]::Auto, [Windows.GridLength]::new(1, 'Star'))) {
            $column = New-Object Windows.Controls.ColumnDefinition
            $column.Width = $width
            [void]$row.ColumnDefinitions.Add($column)
        }
        $dot = New-Object Windows.Shapes.Ellipse
        $dot.Width = 7; $dot.Height = 7
        $dot.Margin = [Windows.Thickness]::new(2, 7, 12, 0)
        $dot.VerticalAlignment = 'Top'
        $dot.Fill = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromRgb(0x3F, 0xD7, 0xC5))
        $text = New-Object Windows.Controls.TextBlock
        $text.Text = $line
        $text.TextWrapping = 'Wrap'
        $text.FontSize = 13.5
        $text.LineHeight = 20
        $text.Foreground = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromRgb(0xE4, 0xEC, 0xEA))
        [Windows.Controls.Grid]::SetColumn($text, 1)
        [void]$row.Children.Add($dot)
        [void]$row.Children.Add($text)
        [void]$ui.WhatsNewList.Children.Add($row)
    }
    if ($script:UI.Root.Icon) { $ui.Root.Icon = $script:UI.Root.Icon }
    $ui.WhatsNewClose.add_Click({ param($sender, $e) [Windows.Window]::GetWindow($sender).Close() })
    $ui
}

function Show-WhatsNewDialog {
    $ui = New-WhatsNewDialog
    if ($script:UI.Root.IsVisible) { $ui.Root.Owner = $script:UI.Root } else { $ui.Root.WindowStartupLocation = 'CenterScreen' }
    if (Initialize-NativeMethods) { Set-DarkTitleBar -Window $ui.Root }
    [void]$ui.Root.ShowDialog()
}

<#
    At the start (Initialize-App, right after Get-Settings): decided once. 'remember' is saved at once; 'show' is shown a
    moment after the window is on screen and remembered when it is closed (a start that ends before = shown next time).
    -Show is a stand-in for tests. Returns the action.
#>
function Initialize-WhatsNew {
    param([bool]$SettingsExisted, [scriptblock]$Show = { Show-WhatsNewDialog })
    $lastSeen = if ($script:SettingsExtra) { [string]$script:SettingsExtra[$script:WhatsNewKey] } else { '' }
    $action = Get-WhatsNewAction -Current $script:AppVersion -LastSeen $lastSeen -SettingsExisted $SettingsExisted -Demo ([bool]$script:DemoMode)
    if ($action -eq 'remember') { Save-WhatsNewSeen }
    elseif ($action -eq 'show') {
        Write-Log "What's new: shown once for $($script:AppVersion) (last seen: $(if ($lastSeen) { $lastSeen } else { 'none' }))."
        $script:WhatsNewOpen = $true      # set now: the consent box (2.5 s) must not open before it
        $script:WhatsNewShow = $Show
    }
    $action
}

# The window is on screen (ContentRendered): the card a moment later, once the window is painted.
function Start-WhatsNewCard {
    param([int]$DelayMs = 600)
    if (-not $script:WhatsNewShow) { return }
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds($DelayMs)
    $timer.add_Tick({ param($sender, $e) $sender.Stop(); Invoke-UiAction { [void](Invoke-WhatsNew) } })
    $timer.Start()
}

# The card itself; closed = remembered.
function Invoke-WhatsNew {
    if (-not $script:WhatsNewShow) { return $false }
    $show = $script:WhatsNewShow
    $script:WhatsNewShow = $null
    try { & $show }
    catch { Write-Log -Level WARN -Message "What's new could not be shown: $($_.Exception.Message)" }
    finally {
        $script:WhatsNewOpen = $false
        Save-WhatsNewSeen
    }
    $true
}
