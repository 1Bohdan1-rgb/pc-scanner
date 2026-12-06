<#
    "Show details" on the cards: find -> show the detail -> you decide. Read-only: the lists only show names, and the
    fixes for them stay where they are (Disable startup programs, Start a stopped automatic service).

    Privacy: names and numbers, in this window only. "Copy for ticket" and the HTML report get nothing from here,
    and the log gets counts only.
#>

$script:DetailsDialog = $null     # the open window and its running read

$script:DetailsKinds = @{
    startup  = @{ Keys = @('perfStartupOK', 'perfStartupMany'); Glyph = 0xE8FD; Command = 'Get-StartupDetails' }
    memory   = @{ Keys = @('perfRamOK', 'perfRamHigh', 'perfRamCritical', 'perfRamBusyNow'); Glyph = 0xE950; Command = 'Get-ProcessDetails' }
    services = @{ Keys = @('hygServicesStopped', 'hygServicesOK', 'hygVendorUtility'); Glyph = 0xE912; Command = 'Get-ServiceDetails' }
}
$script:StartupSourceText = @{
    'HKCU-Run' = 'details.startup.source.userRun'; 'HKLM-Run' = 'details.startup.source.allRun'; 'HKLM-Run32' = 'details.startup.source.allRun32'
    'User-Startup' = 'details.startup.source.userFolder'; 'Common-Startup' = 'details.startup.source.allFolder'; 'Store-App' = 'details.startup.source.store'
}

# ============================================================================
#  Decisions (no window needed, tested with fake data)
# ============================================================================
function Get-DetailsKind {
    param([Parameter(Mandatory)]$Result)
    foreach ($kind in $script:DetailsKinds.Keys) { if ($script:DetailsKinds[$kind].Keys -contains $Result.TextKey) { return $kind } }
}

function Get-DetailsFiles {
    param([Parameter(Mandatory)][string]$Kind)
    $base = if ($Kind -eq 'services') { $script:Paths.HygieneCollect } else { $script:Paths.PerformanceCollect }
    @($base, $script:Paths.DetailsCollect)
}

# Names only: a name that holds a path keeps its last part, a shortcut loses ".lnk", and the user name does not show.
function Get-SafeDetailName {
    param([string]$Name, [string]$UserName = $env:USERNAME)
    $text = ($Name -split '[\\/]' | Where-Object { $_ } | Select-Object -Last 1)
    $text = [string]$text -replace '(?i)\.lnk$', ''
    if ($UserName) { $text = [regex]::Replace($text, [regex]::Escape($UserName), '<user>', 'IgnoreCase') }
    $text
}

# What this list shows as "system": Windows, driver vendors, and every Microsoft program. Only a label: what the
# "Disable startup programs" fix offers stays decided by the item's own Kind.
function Test-StartupShownAsSystem {
    param([Parameter(Mandatory)]$Item)
    $Item.Kind -eq 'system' -or [string]$Item.Company -match 'Microsoft'
}

# Switched-on programs first, your own before the system's, then by name.
function Get-SortedStartupDetails {
    param([object[]]$Items)
    @($Items | Where-Object { $_ } | Sort-Object @{ Expression = { -not $_.Enabled } }, @{ Expression = { Test-StartupShownAsSystem -Item $_ } }, @{ Expression = { $_.Name } })
}

# The ones to look at first, then the ones that are normally stopped; by display name.
function Get-SortedServiceDetails {
    param([object[]]$Services)
    @($Services | Where-Object { $_ } | Sort-Object @{ Expression = { [bool]$_.Normal } }, @{ Expression = { $_.DisplayName } })
}

# ============================================================================
#  Buttons on the cards
# ============================================================================
function New-CardInfoButton {
    param([Parameter(Mandatory)][int]$Glyph, [Parameter(Mandatory)][string]$TextKey, [Parameter(Mandatory)][hashtable]$Tag, [Parameter(Mandatory)][scriptblock]$OnClick)
    $button = New-Object Windows.Controls.Button
    $button.Tag = $Tag
    $button.Margin = [Windows.Thickness]::new(0, 0, 8, 6)
    $button.IsEnabled = [bool]$script:UI.PermissionCheck.IsChecked
    $icon = New-Object Windows.Controls.TextBlock
    $icon.Text = [string][char]$Glyph
    $icon.SetResourceReference([Windows.Controls.TextBlock]::FontFamilyProperty, 'IconFont')
    $icon.VerticalAlignment = 'Center'
    $icon.Margin = [Windows.Thickness]::new(0, 0, 8, 0)
    $title = New-Object Windows.Controls.TextBlock
    $title.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, $TextKey)
    $row = New-Object Windows.Controls.StackPanel
    $row.Orientation = 'Horizontal'
    [void]$row.Children.Add($icon)
    [void]$row.Children.Add($title)
    $button.Content = $row
    $button.add_Click($OnClick)
    $button
}

function New-DetailsButton {
    param([Parameter(Mandatory)][string]$Kind)
    New-CardInfoButton -Glyph $script:DetailsKinds[$Kind].Glyph -TextKey "details.$Kind.button" -Tag @{ DetailsKind = $Kind } -OnClick {
        param($sender, $e)
        Invoke-UiAction { Show-CardDetails -Kind $sender.Tag.DetailsKind }
    }
}

# ============================================================================
#  The window
# ============================================================================
# Not modal, one window: the results stay usable, and another card's button re-uses it.
function Show-CardDetails {
    param([Parameter(Mandatory)][string]$Kind)
    $state = $script:DetailsDialog
    if (-not $state) {
        $ui = Import-Xaml -Path $script:Paths.DetailsXaml
        $ui.Root.Resources.MergedDictionaries.Add($script:UI.Root.Resources)
        $ui.Root.Owner = $script:UI.Root
        $state = @{ UI = $ui; Kind = $null; Token = 0; Job = $null; Data = $null; Failed = $false }
        $script:DetailsDialog = $state
        $ui.AgainButton.add_Click({ Invoke-UiAction { Start-CardDetailsRead } })
        $ui.CloseButton.add_Click({ param($sender, $e) [Windows.Window]::GetWindow($sender).Close() })
        $ui.Root.add_Closed({ Invoke-UiAction { $script:DetailsDialog = $null } })
        if (Initialize-NativeMethods) { Set-DarkTitleBar -Window $ui.Root }
        $ui.Root.Show()
    }
    [void]$state.UI.Root.Activate()
    $state.Kind = $Kind
    $state.Job = $null          # a read for another card still running: its result is ignored (Token)
    Start-CardDetailsRead
}

function Start-CardDetailsRead {
    $state = $script:DetailsDialog
    if (-not $state -or $state.Job) { return }
    $state.Token++
    $state.Data = $null
    $state.Failed = $false
    $state.Job = Start-BackgroundJob -Dedicated -Files (Get-DetailsFiles -Kind $state.Kind) -Command $script:DetailsKinds[$state.Kind].Command
    Start-UiTask -Job $state.Job -OnDone 'Complete-CardDetails' -TimeoutMs 60000 -Context @{ Token = $state.Token; Kind = $state.Kind }
    Update-CardDetails
}

# Called by the task timer when the background read has ended.
function Complete-CardDetails {
    param($Output, [string]$ErrorText, [hashtable]$Context)
    if ($ErrorText -or -not $Output) { Write-Log -Level WARN -Message ('Details {0} could not be read: {1}' -f $Context.Kind, (Hide-SpacePaths -Text $(if ($ErrorText) { $ErrorText } else { 'no result' }))) }
    $state = $script:DetailsDialog
    if (-not $state -or $state.Token -ne $Context.Token) { return }
    $state.Job = $null
    if ($ErrorText -or -not $Output) { $state.Failed = $true }
    else {
        $state.Data = $Output
        $count = switch ($Context.Kind) { 'startup' { @($Output.Items).Count } 'memory' { @($Output.Memory).Count } 'services' { @($Output.Services).Count } }
        Write-Log "Details $($Context.Kind): $count listed."
    }
    Update-CardDetails
    $state.UI.ListScroll.ScrollToTop()
}

# Fills the window from its state; also after a language switch.
function Update-CardDetails {
    $state = $script:DetailsDialog
    if (-not $state) { return }
    $ui = $state.UI
    $kind = $state.Kind
    $ui.Root.Title = Get-Text -Key "details.$kind.title"
    $ui.TitleText.Text = Get-Text -Key "details.$kind.title"
    $reading = [bool]$state.Job
    $ui.ProgressArea.Visibility = if ($reading) { 'Visible' } else { 'Collapsed' }
    $ui.AgainButton.IsEnabled = -not $reading
    $ui.RowsPanel.Children.Clear()
    $ui.NotesText.Text = ''
    $ui.SummaryText.Text = ''
    $ui.MessageText.Visibility = 'Collapsed'
    if ($reading) { $ui.ProgressText.Text = Get-Text -Key "details.$kind.reading"; return }
    if ($state.Failed) {
        $ui.MessageText.Text = Get-Text -Key 'details.failed'
        $ui.MessageText.Visibility = 'Visible'
        return
    }
    if (-not $state.Data) { return }
    switch ($kind) {
        'startup' { Update-StartupDetails -Ui $ui -Data $state.Data }
        'memory' { Update-ProcessDetails -Ui $ui -Data $state.Data }
        'services' { Update-ServiceDetails -Ui $ui -Data $state.Data }
    }
}

function Update-StartupDetails {
    param($Ui, $Data)
    $items = @(Get-SortedStartupDetails -Items $Data.Items)
    foreach ($item in $items) {
        $publisher = if ($item.Company) { [string]$item.Company } else { Get-Text -Key 'details.startup.noPublisher' }
        $badges = @()
        if (Test-StartupShownAsSystem -Item $item) { $badges += @{ Key = 'details.startup.system'; Brush = 'Unknown' } }
        $badges += $(if ($item.Enabled) { @{ Key = 'details.startup.enabled'; Brush = 'OK' } } else { @{ Key = 'details.startup.disabled'; Brush = 'Warning' } })
        $sub = '{0} · {1}' -f (Get-Text -Key $script:StartupSourceText[$item.Location]), $publisher
        [void]$Ui.RowsPanel.Children.Add((New-DetailsRow -Title (Get-SafeDetailName -Name $item.Name) -Sub $sub -Badges $badges -TaskManager))
    }
    $on = @($items | Where-Object { $_.Enabled }).Count
    $Ui.SummaryText.Text = Get-Text -Key 'details.startup.summary' -Arguments @{ total = [double]$items.Count; on = [double]$on; off = [double]($items.Count - $on) }
    $Ui.NotesText.Text = Get-Text -Key 'details.startup.note'
    if (-not $items.Count) { $Ui.MessageText.Text = Get-Text -Key 'details.startup.none'; $Ui.MessageText.Visibility = 'Visible' }
}

function Update-ProcessDetails {
    param($Ui, $Data)
    $Ui.SummaryText.Text = Get-Text -Key 'details.memory.summary' -Arguments @{ memory = [double]@($Data.Memory).Count; cpu = [double]@($Data.Cpu).Count }
    Add-DetailsCaption -Ui $Ui -Key 'details.memory.memoryCaption'
    $max = [double](@($Data.Memory | ForEach-Object { [double]$_.MB }) | Measure-Object -Maximum).Maximum
    foreach ($program in @($Data.Memory)) {
        $sub = if ([int]$program.Count -gt 1) { Get-Text -Key 'details.memory.processes' -Arguments @{ count = [double]$program.Count } } else { '' }
        [void]$Ui.RowsPanel.Children.Add((New-DetailsRow -Title (Get-SafeDetailName -Name $program.Name) -Sub $sub -Value (Get-Text -Key 'details.memory.mb' -Arguments @{ n = [double]$program.MB }) -BarPercent $(if ($max -gt 0) { 100 * [double]$program.MB / $max } else { 0 })))
    }
    Add-DetailsCaption -Ui $Ui -Key 'details.memory.cpuCaption'
    foreach ($program in @($Data.Cpu)) {
        [void]$Ui.RowsPanel.Children.Add((New-DetailsRow -Title (Get-SafeDetailName -Name $program.Name) -Value (Get-Text -Key 'details.memory.percent' -Arguments @{ n = [double]$program.Percent }) -BarPercent ([math]::Min(100, [double]$program.Percent))))
    }
    if (-not @($Data.Cpu).Count) { Add-DetailsCaption -Ui $Ui -Key 'details.memory.cpuNone' }
    $notes = @(Get-Text -Key 'details.memory.note' -Arguments @{ seconds = [double]$Data.Seconds })
    if ($Data.Unreadable) { $notes += Get-Text -Key (Get-RightsTextKey -Key 'details.memory.unreadable' -HadRights (Test-IsAdmin)) -Arguments @{ count = [double]$Data.Unreadable } }
    $Ui.NotesText.Text = $notes -join "`n"
}

function Update-ServiceDetails {
    param($Ui, $Data)
    $services = @(Get-SortedServiceDetails -Services $Data.Services)
    $vendor = 0
    foreach ($service in $services) {
        $badge = if ($service.Normal) { @{ Key = 'details.services.normal'; Brush = 'Unknown' } }
        elseif (Get-VendorUtilityName -Name $service.Name) { $vendor++; @{ Key = 'details.services.vendor'; Brush = 'Info' } }
        else { @{ Key = 'details.services.stopped'; Brush = 'Warning' } }
        $sub = '{0} · {1}' -f (Get-SafeDetailName -Name $service.Name), (Get-Text -Key "details.services.start.$($service.StartType)")
        [void]$Ui.RowsPanel.Children.Add((New-DetailsRow -Title (Get-SafeDetailName -Name $service.DisplayName) -Sub $sub -Badges @($badge)))
    }
    $notNormal = @($services | Where-Object { -not $_.Normal }).Count
    $look = $notNormal - $vendor
    $Ui.SummaryText.Text = Get-Text -Key $(if ($vendor) { 'details.services.summaryVendor' } else { 'details.services.summary' }) `
        -Arguments @{ look = [double]$look; normal = [double]($services.Count - $notNormal); vendor = [double]$vendor }
    $Ui.NotesText.Text = Get-Text -Key $(if ($vendor -and -not $look) { 'details.services.noteVendor' } else { 'details.services.note' })
    if (-not $services.Count) { $Ui.MessageText.Text = Get-Text -Key 'details.services.none'; $Ui.MessageText.Visibility = 'Visible' }
}

function Add-DetailsCaption {
    param($Ui, [string]$Key)
    $caption = New-Object Windows.Controls.TextBlock
    $caption.Text = Get-Text -Key $Key
    $caption.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'CaptionText')
    $caption.Margin = [Windows.Thickness]::new(0, $(if ($Ui.RowsPanel.Children.Count) { 12 } else { 0 }), 0, 6)
    [void]$Ui.RowsPanel.Children.Add($caption)
}

# One line of a list: a name, a smaller line under it, labels or a value on the right, a bar, a button.
function New-DetailsRow {
    param([string]$Title, [string]$Sub, [object[]]$Badges = @(), [string]$Value, [object]$BarPercent, [switch]$TaskManager)
    $name = New-Object Windows.Controls.TextBlock
    $name.Text = $Title
    $name.FontWeight = [Windows.FontWeights]::SemiBold
    $name.TextTrimming = 'CharacterEllipsis'
    $name.ToolTip = $Title
    $line = New-Object Windows.Controls.DockPanel
    if ($Value) {
        $size = New-Object Windows.Controls.TextBlock
        $size.Text = $Value
        $size.FontWeight = [Windows.FontWeights]::SemiBold
        $size.Margin = [Windows.Thickness]::new(12, 0, 0, 0)
        [Windows.Controls.DockPanel]::SetDock($size, 'Right')
        [void]$line.Children.Add($size)
    }
    [void]$line.Children.Add($name)
    $info = New-Object Windows.Controls.StackPanel
    $info.VerticalAlignment = 'Center'
    [void]$info.Children.Add($line)
    if ($null -ne $BarPercent) {
        $bar = New-Object Windows.Controls.ProgressBar
        $bar.Maximum = 100
        $bar.Value = [double]$BarPercent
        $bar.Height = 5
        $bar.Margin = [Windows.Thickness]::new(0, 5, 0, 0)
        [void]$info.Children.Add($bar)
    }
    if ($Sub) {
        $small = New-Object Windows.Controls.TextBlock
        $small.Text = $Sub
        $small.FontSize = 11.5
        $small.Margin = [Windows.Thickness]::new(0, 3, 0, 0)
        $small.TextWrapping = 'Wrap'
        $small.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextSecondaryBrush')
        [void]$info.Children.Add($small)
    }
    $right = New-Object Windows.Controls.StackPanel
    $right.Orientation = 'Horizontal'
    $right.VerticalAlignment = 'Center'
    foreach ($badge in $Badges) {
        $text = New-Object Windows.Controls.TextBlock
        $text.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, $badge.Key)
        $text.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, "$($badge.Brush)Brush")
        $text.FontSize = 11
        $text.FontWeight = [Windows.FontWeights]::SemiBold
        $pill = New-Object Windows.Controls.Border
        $pill.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, "$($badge.Brush)SoftBrush")
        $pill.CornerRadius = [Windows.CornerRadius]::new(10)
        $pill.Padding = [Windows.Thickness]::new(9, 2, 9, 2)
        $pill.Margin = [Windows.Thickness]::new(8, 0, 0, 0)
        $pill.VerticalAlignment = 'Center'
        $pill.Child = $text
        [void]$right.Children.Add($pill)
    }
    if ($TaskManager) {
        $open = New-Object Windows.Controls.Button
        $open.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'GhostButton')
        $open.SetResourceReference([Windows.Controls.ContentControl]::ContentProperty, 'details.startup.open')
        $open.Margin = [Windows.Thickness]::new(8, 0, 0, 0)
        $open.add_Click({ Invoke-UiAction { Open-TaskManagerStartup } })
        [void]$right.Children.Add($open)
    }
    $grid = New-Object Windows.Controls.Grid
    foreach ($width in @([Windows.GridLength]::new(1, 'Star'), [Windows.GridLength]::Auto)) {
        $column = New-Object Windows.Controls.ColumnDefinition
        $column.Width = $width
        $grid.ColumnDefinitions.Add($column)
    }
    [Windows.Controls.Grid]::SetColumn($right, 1)
    [void]$grid.Children.Add($info)
    [void]$grid.Children.Add($right)
    $row = New-Object Windows.Controls.Border
    $row.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'Card')
    $row.Padding = [Windows.Thickness]::new(12, 8, 8, 8)
    $row.Margin = [Windows.Thickness]::new(0, 0, 0, 6)
    $row.Child = $grid
    $row
}

# Windows' own place for switching startup programs. Fixed program and arguments: nothing from a list reaches them.
function Open-TaskManagerStartup {
    try { Start-Process -FilePath (Join-Path $env:windir 'System32\Taskmgr.exe') -ArgumentList '/0', '/startup' }
    catch {
        Write-Log -Level WARN -Message 'Task Manager could not be opened.'
        [void](Show-ConfirmDialog -Title (Get-Text -Key 'details.startup.title') -Message (Get-Text -Key 'details.startup.openFailed') -ConfirmText (Get-Text -Key 'dialog.ok'))
    }
}
