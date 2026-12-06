<#
    "What's using space" on the disk cards: the biggest folders of a drive, one level at a time.

    It only shows folders and opens them in File Explorer. Nothing here changes or deletes anything.
    Privacy: real folder names and paths appear in this window only. The ticket and the HTML report get generic
    names from Get-SpaceSummary ("Games folder: 64 GB"), and the log gets counts only.
#>

$script:SpaceTopCount = 10
$script:SpaceResults = @{}      # per drive: the last finished scan
$script:SpaceDialog = $null     # the open window and its running scan

# ============================================================================
#  Decisions (no window needed, tested with fake folders)
# ============================================================================
function Test-SpaceOffered {
    param([Parameter(Mandatory)]$Result)
    $Result.TextKey -in 'diskSpaceOK', 'diskSpaceWarning', 'diskSpaceCritical' -and $Result.TextArgs.drive -match '^[A-Za-z]:$'
}

# The biggest sub-folders, biggest first; the same size in name order, so the list does not jump between scans.
function Get-TopFolders {
    param([Parameter(Mandatory)]$Node, [int]$Count = $script:SpaceTopCount)
    @($Node.Children | Sort-Object @{ Expression = { [long]$_.Bytes }; Descending = $true }, @{ Expression = { $_.Name } } | Select-Object -First $Count)
}

# What the list does not show: the other sub-folders, and the files directly in this folder.
function Get-SpaceRest {
    param([Parameter(Mandatory)]$Node, [int]$Count = $script:SpaceTopCount)
    $children = @($Node.Children)
    $shown = [long]0
    foreach ($folder in @(Get-TopFolders -Node $Node -Count $Count)) { $shown += [long]$folder.Bytes }
    $all = [long]0
    foreach ($folder in $children) { $all += [long]$folder.Bytes }
    [pscustomobject]@{ OtherCount = [math]::Max(0, $children.Count - $Count); OtherBytes = $all - $shown; OwnBytes = [long]$Node.OwnBytes }
}

# A folder name -> a generic kind that says nothing about the person. Everything not on the list is 'other'.
function Get-FolderKind {
    param([string]$Name)
    $name = $Name.ToLowerInvariant()
    if ($name -like 'onedrive*') { return 'onedrive' }       # "OneDrive - Company" holds the organisation's name
    switch -Exact ($name) {
        'windows' { return 'windows' }
        { $_ -in 'program files', 'program files (x86)' } { return 'programs' }
        'programdata' { return 'programData' }
        'users' { return 'users' }
        { $_ -in '$recycle.bin', 'recycler' } { return 'recycleBin' }
        { $_ -in 'system volume information', 'recovery', '$windows.~bt', '$windows.~ws', 'windows.old', 'perflogs', 'msocache' } { return 'system' }
        { $_ -in 'games', 'game', 'steam', 'steamlibrary', 'steamapps', 'epic games', 'riot games', 'gog games', 'gog galaxy', 'xboxgames', 'ea games', 'ubisoft', 'battle.net', 'origin games' } { return 'games' }
        { $_ -in 'virtual machines', 'virtual hard disks', 'hyper-v', 'virtualbox vms', 'vmware', 'vms', 'wsl' } { return 'virtualMachines' }
        { $_ -in 'downloads', 'documents', 'desktop', 'pictures', 'videos', 'music', 'appdata', 'temp' } { return $name }
        { $_ -in 'backup', 'backups' } { return 'backups' }
    }
    'other'
}

# The biggest places on a drive under generic names only. User profiles are opened up (their own folders say more
# than one "Users" line, and a profile folder has the person's name). Games and virtual machines are found inside
# other folders too, and taken out of them.
function Get-SpaceSummaryItems {
    param([Parameter(Mandatory)]$Root, [int]$Count = $script:SpaceTopCount)
    $totals = @{}
    $add = { param($Kind, $Bytes) $totals[$Kind] = [long]$totals[$Kind] + [long]$Bytes }
    # Adds the games / virtual machines inside a folder (a few levels down) and returns their size.
    $takeOut = {
        param($Node, $Levels)
        $taken = [long]0
        foreach ($child in @($Node.Children)) {
            $kind = Get-FolderKind -Name $child.Name
            if ($kind -in 'games', 'virtualMachines') { & $add $kind $child.Bytes; $taken += [long]$child.Bytes }
            elseif ($Levels -gt 1) { $taken += [long](& $takeOut $child ($Levels - 1)) }
        }
        $taken
    }
    & $add 'rootFiles' $Root.OwnBytes
    foreach ($top in @($Root.Children)) {
        $kind = Get-FolderKind -Name $top.Name
        if ($kind -eq 'users') {
            & $add 'profileOther' $top.OwnBytes
            foreach ($profile in @($top.Children)) {
                & $add 'profileOther' $profile.OwnBytes
                foreach ($folder in @($profile.Children)) {
                    $inner = Get-FolderKind -Name $folder.Name
                    if ($inner -eq 'other') { $inner = 'profileOther' }
                    if ($inner -in 'games', 'virtualMachines') { & $add $inner $folder.Bytes; continue }
                    $taken = [long](& $takeOut $folder 3)
                    & $add $inner ([long]$folder.Bytes - $taken)
                }
            }
            continue
        }
        if ($kind -in 'games', 'virtualMachines') { & $add $kind $top.Bytes; continue }
        $taken = [long](& $takeOut $top 3)
        & $add $kind ([long]$top.Bytes - $taken)
    }
    @($totals.Keys | Where-Object { $totals[$_] -gt 0 } | ForEach-Object { [pscustomobject]@{ Kind = $_; Bytes = [long]$totals[$_] } } |
        Sort-Object @{ Expression = { $_.Bytes }; Descending = $true }, Kind | Select-Object -First $Count)
}

function Format-SpaceSize {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return Get-Text -Key 'space.sizeGB' -Arguments @{ n = [double][math]::Round($Bytes / 1GB, 1) } }
    if ($Bytes -ge 1MB) { return Get-Text -Key 'space.sizeMB' -Arguments @{ n = [double][math]::Round($Bytes / 1MB) } }
    Get-Text -Key 'space.sizeKB' -Arguments @{ n = [double][math]::Ceiling($Bytes / 1KB) }
}

# For the ticket and the report: drives, generic names and sizes. Never a real folder name or path.
function Get-SpaceSummary {
    foreach ($drive in @($script:SpaceResults.Keys | Sort-Object)) {
        $scan = $script:SpaceResults[$drive]
        [pscustomobject]@{
            Drive   = $drive
            Skipped = $scan.Skipped
            Items   = @(Get-SpaceSummaryItems -Root $scan.Root | ForEach-Object {
                    [pscustomobject]@{ Name = Get-Text -Key "space.kind.$($_.Kind)"; Size = Format-SpaceSize -Bytes $_.Bytes }
                })
        }
    }
}

function Get-SpaceTicketLines {
    $summary = @(Get-SpaceSummary)
    if (-not $summary.Count) { return }
    Get-Text -Key 'ticket.space'
    foreach ($drive in $summary) {
        Get-Text -Key 'ticket.spaceDrive' -Arguments @{ drive = $drive.Drive; skipped = $drive.Skipped }
        foreach ($item in $drive.Items) { Get-Text -Key 'ticket.spaceItem' -Arguments @{ name = $item.Name; size = $item.Size } }
    }
}

# Only a folder that is really there, inside the scanned drive.
function Test-SpaceOpenPath {
    param([string]$Path, [string]$Drive)
    if (-not $Path -or -not $Drive -or $Path -match '["*?<>|]') { return $false }
    if (-not $Path.StartsWith("$Drive\", [StringComparison]::OrdinalIgnoreCase)) { return $false }
    [IO.Directory]::Exists($Path)
}

# Error texts can hold paths with the user name: the log gets them without.
function Hide-SpacePaths {
    param([string]$Text)
    ($Text -replace '[A-Za-z]:\\[^\s"'']*', '<path>')
}

# ============================================================================
#  The window
# ============================================================================
function New-SpaceButton {
    param([Parameter(Mandatory)][string]$Drive)
    New-CardInfoButton -Glyph 0xEDA2 -TextKey 'space.button' -Tag @{ SpaceDrive = $Drive } -OnClick {
        param($sender, $e)
        Invoke-UiAction { Show-SpaceDialog -Drive $sender.Tag.SpaceDrive }
    }
}

# Not modal: the results stay usable while a drive is being read. One window; another drive's button re-uses it.
function Show-SpaceDialog {
    param([Parameter(Mandatory)][string]$Drive)
    $state = $script:SpaceDialog
    if (-not $state) {
        $ui = Import-Xaml -Path $script:Paths.SpaceXaml
        $ui.Root.Resources.MergedDictionaries.Add($script:UI.Root.Resources)
        $ui.Root.Owner = $script:UI.Root
        $state = @{ UI = $ui; Drive = $null; Node = $null; Job = $null; Token = 0 }
        $script:SpaceDialog = $state
        $state.Timer = New-Object Windows.Threading.DispatcherTimer
        $state.Timer.Interval = [TimeSpan]::FromMilliseconds(200)
        $state.Timer.add_Tick({ try { Update-SpaceProgress } catch { Write-Log -Level WARN -Message 'Space progress could not be shown.' } })
        $ui.UpButton.add_Click({ Invoke-UiAction { Set-SpaceNode -Node $script:SpaceDialog.Node.Parent } })
        $ui.AgainButton.add_Click({ Invoke-UiAction { Start-SpaceScan } })
        $ui.CancelButton.add_Click({ Invoke-UiAction { Stop-SpaceScan } })
        $ui.CloseButton.add_Click({ param($sender, $e) [Windows.Window]::GetWindow($sender).Close() })
        $ui.Root.add_Closed({ Invoke-UiAction { Close-SpaceDialog } })
        if (Initialize-NativeMethods) { Set-DarkTitleBar -Window $ui.Root }
        $ui.Root.Show()
    }
    [void]$state.UI.Root.Activate()
    if ($state.Drive -eq $Drive -and ($state.Job -or $state.Node)) { return }
    Stop-SpaceScan
    $state.Drive = $Drive
    $state.Node = $null
    if ($script:SpaceResults[$Drive]) { Update-SpaceDialog; Set-SpaceNode -Node $script:SpaceResults[$Drive].Root }
    else { Start-SpaceScan }
}

function Start-SpaceScan {
    $state = $script:SpaceDialog
    if (-not $state -or $state.Job) { return }
    $state.Token++
    $state.Progress = [hashtable]::Synchronized(@{ Scanner = $null; CancelRequested = $false })
    $state.UsedBytes = $null
    try { $d = New-Object IO.DriveInfo $state.Drive; $state.UsedBytes = [double]($d.TotalSize - $d.TotalFreeSpace) } catch { }
    $state.Error = $null
    $state.Node = $null
    $script:SpaceResults.Remove($state.Drive)      # reading again: the walk before is not the result of this one
    $state.Started = Get-Date
    $state.Job = Start-BackgroundJob -Dedicated -Files @($script:Paths.SpaceCollect) -Command 'Get-FolderSizeTree' -Parameters @{ Root = "$($state.Drive)\"; State = $state.Progress }
    Start-UiTask -Job $state.Job -OnDone 'Complete-SpaceScan' -TimeoutMs 600000 -Context @{ Token = $state.Token; Drive = $state.Drive; Progress = $state.Progress }
    Write-Log "Space: reading drive $($state.Drive)."
    $state.Timer.Start()
    Update-SpaceDialog
}

function Stop-SpaceScan {
    $state = $script:SpaceDialog
    if (-not $state -or -not $state.Job) { return }
    Request-SpaceCancel -Progress $state.Progress
    $state.Job = $null
    $state.Token++          # its result is not wanted any more
    $state.Timer.Stop()
    Update-SpaceDialog
}

function Request-SpaceCancel {
    param($Progress)
    $Progress.CancelRequested = $true
    if ($Progress.Scanner) { $Progress.Scanner.Cancel() }
}

function Close-SpaceDialog {
    $state = $script:SpaceDialog
    if (-not $state) { return }
    Stop-SpaceScan
    $state.Timer.Stop()
    $script:SpaceDialog = $null
}

# PC Scanner is closing.
function Stop-SpaceWork {
    if ($script:SpaceDialog -and $script:SpaceDialog.Progress) { Request-SpaceCancel -Progress $script:SpaceDialog.Progress }
}

# Called by the task timer when the background job has ended.
function Complete-SpaceScan {
    param($Output, [string]$ErrorText, [hashtable]$Context)
    if ($ErrorText) { Request-SpaceCancel -Progress $Context.Progress }
    $finished = $Output -and -not $ErrorText -and -not $Output.Cancelled -and -not $Output.Error
    if ($finished) {
        $script:SpaceResults[$Context.Drive] = $Output
        Write-Log ('Space: drive {0} read in {1:N1} s: {2} files, {3} folders, {4} skipped.' -f $Context.Drive, ($Output.Ms / 1000), $Output.Files, $Output.Folders, $Output.Skipped)
    }
    elseif ($ErrorText -or ($Output -and $Output.Error) -or -not $Output) {
        Write-Log -Level WARN -Message ('Space: drive {0} could not be read: {1}' -f $Context.Drive, (Hide-SpacePaths -Text $(if ($ErrorText) { $ErrorText } elseif ($Output) { $Output.Error } else { 'no result' })))
    }
    $state = $script:SpaceDialog
    if (-not $state -or $state.Token -ne $Context.Token) { return }
    $state.Job = $null
    $state.Timer.Stop()
    if ($finished) { Set-SpaceNode -Node $Output.Root }
    else { $state.Error = $true; Update-SpaceDialog }
}

function Update-SpaceProgress {
    $state = $script:SpaceDialog
    if (-not $state -or -not $state.Job) { return }
    $ui = $state.UI
    $scanner = $state.Progress.Scanner
    if (-not $scanner) { return }
    $bytes = [double][Threading.Interlocked]::Read([ref]$scanner.Bytes)
    if ($state.UsedBytes -gt 0) {
        $ui.ScanProgress.IsIndeterminate = $false
        $ui.ScanProgress.Value = [math]::Min(99, 100 * $bytes / $state.UsedBytes)
    }
    $ui.ProgressText.Text = Get-Text -Key 'space.progress' -Arguments @{ files = [double]$scanner.Files; size = Format-SpaceSize -Bytes $bytes }
}

function Set-SpaceNode {
    param($Node)
    $state = $script:SpaceDialog
    if (-not $state -or -not $Node) { return }
    $state.Node = $Node
    Update-SpaceDialog
    $state.UI.ListScroll.ScrollToTop()
}

# Fills the window from its state; also after a language switch.
function Update-SpaceDialog {
    $state = $script:SpaceDialog
    if (-not $state) { return }
    $ui = $state.UI
    $ui.Root.Title = Get-Text -Key 'space.title'
    $ui.TitleText.Text = Get-Text -Key 'space.heading' -Arguments @{ drive = $state.Drive }
    $scanning = [bool]$state.Job
    $ui.ProgressArea.Visibility = if ($scanning) { 'Visible' } else { 'Collapsed' }
    $ui.CancelButton.Visibility = if ($scanning) { 'Visible' } else { 'Collapsed' }
    $ui.AgainButton.Visibility = if ($scanning) { 'Collapsed' } else { 'Visible' }
    $ui.RowsPanel.Children.Clear()
    $ui.PathArea.Visibility = 'Collapsed'
    $ui.NotesText.Text = ''
    $ui.MessageText.Visibility = 'Collapsed'
    if ($scanning) {
        $ui.ScanProgress.IsIndeterminate = $true
        $ui.ProgressText.Text = Get-Text -Key 'space.starting'
        return
    }
    $scan = $script:SpaceResults[$state.Drive]
    if (-not $scan -or -not $state.Node) {
        $ui.MessageText.Text = Get-Text -Key $(if ($state.Error) { 'space.failed' } else { 'space.cancelled' })
        $ui.MessageText.Visibility = 'Visible'
        return
    }
    $node = $state.Node
    $ui.PathArea.Visibility = 'Visible'
    $ui.PathText.Text = $node.FullPath
    $ui.PathText.ToolTip = $node.FullPath
    $ui.TotalText.Text = Format-SpaceSize -Bytes $node.Bytes
    $ui.UpButton.IsEnabled = [bool]$node.Parent
    $top = @(Get-TopFolders -Node $node)
    foreach ($folder in $top) { [void]$ui.RowsPanel.Children.Add((New-SpaceRow -Node $folder -Total $node.Bytes)) }
    if (-not $top.Count) {
        $ui.MessageText.Text = Get-Text -Key 'space.noFolders'
        $ui.MessageText.Visibility = 'Visible'
    }
    $rest = Get-SpaceRest -Node $node
    $notes = @(
        if ($rest.OtherCount) { Get-Text -Key 'space.others' -Arguments @{ count = [double]$rest.OtherCount; size = Format-SpaceSize -Bytes $rest.OtherBytes } }
        if ($rest.OwnBytes) { Get-Text -Key 'space.ownFiles' -Arguments @{ size = Format-SpaceSize -Bytes $rest.OwnBytes } }
        if ($node.Skipped) { Get-Text -Key 'space.thisSkipped' }
        Get-Text -Key 'space.summary' -Arguments @{ files = [double]$scan.Files; seconds = [double][math]::Round($scan.Ms / 1000, 1) }
        if ($scan.Skipped) { Get-Text -Key $(if (Test-IsAdmin) { 'space.skipped' } else { 'space.skippedNotAdmin' }) -Arguments @{ count = [double]$scan.Skipped } }
        Get-Text -Key 'space.approx'
    )
    $ui.NotesText.Text = $notes -join "`n"
}

# Name, size, bar and path; the row opens the folder's sub-folders, the button opens it in File Explorer.
function New-SpaceRow {
    param([Parameter(Mandatory)]$Node, [double]$Total)
    $hasChildren = @($Node.Children).Count -gt 0

    $name = New-Object Windows.Controls.TextBlock
    $name.Text = $Node.Name
    $name.FontWeight = [Windows.FontWeights]::SemiBold
    $name.TextTrimming = 'CharacterEllipsis'
    $size = New-Object Windows.Controls.TextBlock
    $size.Text = Format-SpaceSize -Bytes $Node.Bytes
    $size.FontWeight = [Windows.FontWeights]::SemiBold
    $size.Margin = [Windows.Thickness]::new(12, 0, 0, 0)
    $line = New-Object Windows.Controls.DockPanel
    [Windows.Controls.DockPanel]::SetDock($size, 'Right')
    [void]$line.Children.Add($size)
    [void]$line.Children.Add($name)
    $bar = New-Object Windows.Controls.ProgressBar
    $bar.Maximum = 100
    $bar.Value = if ($Total -gt 0) { 100 * [double]$Node.Bytes / $Total } else { 0 }
    $bar.Height = 5
    $bar.Margin = [Windows.Thickness]::new(0, 5, 0, 4)
    $path = New-Object Windows.Controls.TextBlock
    $path.Text = $Node.FullPath
    $path.FontSize = 11
    $path.TextTrimming = 'CharacterEllipsis'
    $path.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextTertiaryBrush')
    $info = New-Object Windows.Controls.StackPanel
    [void]$info.Children.Add($line)
    [void]$info.Children.Add($bar)
    [void]$info.Children.Add($path)

    $open = New-Object Windows.Controls.Button
    $open.SetResourceReference([Windows.Controls.TextBlock]::StyleProperty, 'GhostButton')
    $open.SetResourceReference([Windows.Controls.ContentControl]::ContentProperty, 'space.open')
    $open.Tag = $Node.FullPath
    $open.VerticalAlignment = 'Center'
    $open.Margin = [Windows.Thickness]::new(8, 0, 0, 0)
    $open.add_Click({
        param($sender, $e)
        Invoke-UiAction { Open-SpaceFolder -Path $sender.Tag }
    })

    $grid = New-Object Windows.Controls.Grid
    foreach ($width in @([Windows.GridLength]::new(1, 'Star'), [Windows.GridLength]::Auto)) {
        $column = New-Object Windows.Controls.ColumnDefinition
        $column.Width = $width
        $grid.ColumnDefinitions.Add($column)
    }
    if ($hasChildren) {
        $drill = New-Object Windows.Controls.Button
        $drill.SetResourceReference([Windows.Controls.TextBlock]::StyleProperty, 'GhostButton')
        $drill.Content = $info
        $drill.Tag = $Node
        $drill.HorizontalContentAlignment = 'Stretch'
        $drill.SetResourceReference([Windows.FrameworkElement]::ToolTipProperty, 'space.drillTip')
        $drill.add_Click({
            param($sender, $e)
            Invoke-UiAction { Set-SpaceNode -Node $sender.Tag }
        })
        [void]$grid.Children.Add($drill)
    }
    else {
        $info.Margin = [Windows.Thickness]::new(8, 4, 8, 4)
        [void]$grid.Children.Add($info)
    }
    [Windows.Controls.Grid]::SetColumn($open, 1)
    [void]$grid.Children.Add($open)

    $row = New-Object Windows.Controls.Border
    $row.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'Card')
    $row.Padding = [Windows.Thickness]::new(6)
    $row.Margin = [Windows.Thickness]::new(0, 0, 0, 6)
    $row.Child = $grid
    $row
}

function Open-SpaceFolder {
    param([string]$Path)
    if (-not (Test-SpaceOpenPath -Path $Path -Drive $script:SpaceDialog.Drive)) {
        [void](Show-ConfirmDialog -Title (Get-Text -Key 'space.title') -Message (Get-Text -Key 'space.openFailed') -ConfirmText (Get-Text -Key 'dialog.ok'))
        return
    }
    Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $Path)
}
