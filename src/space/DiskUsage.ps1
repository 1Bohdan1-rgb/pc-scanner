<#
    "What's taking up disk space": opened from the "Drive C: is filling up" card, and at any time from the
    "What's using space" button in the header of the Disks tile. Three parts:

      1. Heaviest folders   a walk of the drive (Get-FolderSizeTree, SpaceUsage.Collect.ps1), top 7 of the folders in
                            Program Files, Program Files (x86), Games, Users and the root of the drive. It finds what
                            the registry does not know about (Steam games, portable programs).
                            A folder with its own uninstaller (uninstall.exe / unins000.exe), or that is the install
                            folder of a registered program, gets "Remove"; any other folder only "Open folder".
      2. Heaviest programs  the registry's Uninstall keys (Get-DiskUsageFacts, Disk.Collect.ps1), top 7 by the size
                            they report. "Remove" runs the program's own uninstaller.
      3. Quick cleanup      temp files and the Recycle Bin with a cleanup button (PC Scanner's own, allowlisted
                            Clear-TempFolders / Clear-UserRecycleBin in Fix.Run.ps1); Downloads only "Open folder".

    Rules:
      - Remove / clean / open buttons only for this PC's own results (scan source Local). A remote or agent scan shows
        the sizes it brought along (programs and quick sizes, part of the disk facts), without any button.
      - View only: no Remove and no Clean, here and again in the code that would run them; only "Open folder".
      - Every removal and cleanup is in the action log: a line before it starts (no line = it does not start) and the result.
      - Nothing here deletes a program's folder: removing ALWAYS means starting that program's own uninstaller,
        after the person confirmed it. The uninstaller then asks its own questions.
      - Not a fix: not in the allowlist and never part of "Fix all safe issues".
      - Privacy: program names and paths stay in this window. The log gets what was done, never what it was done to.
#>

$script:DiskUsageTopCount = 7
$script:DiskUsageDialog = $null
$script:FolderUninstallerNames = @('uninstall.exe', 'unins000.exe')
# Folders whose sub-folders are the candidates (any other folder in the root of the drive is a candidate itself).
$script:HeavyFolderContainers = @('Program Files', 'Program Files (x86)', 'Games', 'Users')

# ============================================================================
#  Decisions (no window needed, tested with fake data)
# ============================================================================
# The "Drive C: is filling up" / "almost full" card of the Windows drive, on a real scan (not the demo).
function Test-DiskUsageOffered {
    param([Parameter(Mandatory)]$Result, [string]$SystemDrive = $env:SystemDrive)
    $Result.TextKey -in 'diskSpaceWarning', 'diskSpaceCritical' -and [string]$Result.TextArgs.drive -eq $SystemDrive -and
    $Result.Source -in 'Live', 'Remote', 'Agent'
}

# The "What's using space" button in the header of the Disks tile: always there, before any scan too, for the Windows
# drive. Not in the demo (sample data on screen, the window would read this PC). $null = no button.
function Get-DiskUsageHeaderDrive {
    param([bool]$DemoMode = $script:DemoMode, [string]$SystemDrive = $env:SystemDrive)
    if ($DemoMode -or -not $SystemDrive) { return $null }
    $SystemDrive
}

# Buttons that change something (or open a folder here) only when the results on screen are this PC's own.
function Test-DiskUsageActionsAllowed {
    param($Context = (Get-ActiveScanContext))
    Test-FixesAllowed -Context $Context
}

# The gate for everything in this window that removes or cleans.
function Test-DiskUsageChangesAllowed {
    param($Context = (Get-ActiveScanContext))
    -not $script:ViewOnlyMode -and [bool](Test-DiskUsageActionsAllowed -Context $Context)
}

# $true = refused (and logged): PC Scanner is in view-only mode.
function Stop-DiskUsageInViewOnly {
    param([Parameter(Mandatory)][string]$Id)
    if (-not $script:ViewOnlyMode) { return $false }
    Write-ActionLog -FixId $Id -Result 'not run: PC Scanner runs in view-only mode'
    Show-ViewOnlyBlocked -Title (Get-Text -Key 'diskUsage.title')
    return $true
}

function ConvertTo-ComparablePath {
    param([string]$Path)
    $text = ([string]$Path).Trim().Trim('"').Trim()
    if ($text.Length -gt 3) { $text = $text.TrimEnd('\') }
    $text
}

# The command that removes a program: the uninstaller Windows' own "Installed apps" runs, else the quiet one.
function Get-ProgramUninstallCommand {
    param([Parameter(Mandatory)]$Program)
    if ($Program.Uninstall) { return [string]$Program.Uninstall }
    [string]$Program.QuietUninstall
}

# An uninstall command line -> the program to start and its arguments. $null when it cannot be read.
#   "C:\Program Files\X\uninst.exe" /S   ->  C:\Program Files\X\uninst.exe | /S
#   C:\Program Files\X\uninst.exe /S     ->  the same (unquoted path with spaces: up to ".exe")
#   MsiExec.exe /X{GUID}                 ->  MsiExec.exe | /X{GUID}
function Split-UninstallCommand {
    param([string]$CommandLine)
    $text = [Environment]::ExpandEnvironmentVariables(([string]$CommandLine).Trim())
    if (-not $text) { return $null }
    if ($text.StartsWith('"')) {
        $end = $text.IndexOf('"', 1)
        if ($end -lt 2) { return $null }
        $file = $text.Substring(1, $end - 1)
        $rest = $text.Substring($end + 1).Trim()
    }
    else {
        $match = [regex]::Match($text, '^(.+?\.exe)(?=\s|$)', 'IgnoreCase')
        if ($match.Success) {
            $file = $match.Groups[1].Value
            $rest = $text.Substring($match.Length).Trim()
        }
        else {
            $parts = $text -split '\s+', 2
            $file = $parts[0]
            $rest = if ($parts.Count -gt 1) { $parts[1] } else { '' }
        }
    }
    if (-not $file.Trim()) { return $null }
    [pscustomobject]@{ File = $file.Trim(); Arguments = $rest }
}

# Top 7 programs by the size they report. Programs that do not say their size are left out (the folder walk finds them).
function Get-HeavyPrograms {
    param([object[]]$Programs = @(), [int]$Count = $script:DiskUsageTopCount)
    @($Programs | Where-Object { $_ -and [long]$_.Bytes -gt 0 } |
        Sort-Object @{ Expression = { [long]$_.Bytes }; Descending = $true }, @{ Expression = { $_.Name } } | Select-Object -First $Count)
}

# Top 7 folders of a walked drive: the sub-folders of Program Files, Program Files (x86), Games and Users, and every
# other folder in the root - but not Windows' own (Windows, Recycle Bin, System Volume Information, recovery).
function Get-HeavyFolders {
    param([Parameter(Mandatory)]$Root, [int]$Count = $script:DiskUsageTopCount)
    $candidates = foreach ($top in @($Root.Children)) {
        if ($script:HeavyFolderContainers -contains $top.Name) { @($top.Children); continue }
        if ((Get-FolderKind -Name $top.Name) -in 'windows', 'system', 'recycleBin') { continue }
        $top
    }
    @($candidates | Where-Object { $_ } |
        Sort-Object @{ Expression = { [long]$_.Bytes }; Descending = $true }, @{ Expression = { $_.Name } } | Select-Object -First $Count)
}

# The registered program installed in exactly this folder (and with an uninstaller), or $null.
function Find-ProgramByLocation {
    param([string]$Path, [object[]]$Programs = @())
    $folder = ConvertTo-ComparablePath $Path
    if (-not $folder) { return $null }
    @($Programs | Where-Object { $_ -and $_.InstallLocation -and (ConvertTo-ComparablePath $_.InstallLocation) -eq $folder -and (Get-ProgramUninstallCommand -Program $_) })[0]
}

# The folder's own uninstaller, directly in it, or $null.
function Find-FolderUninstaller {
    param([string]$Path)
    if (-not $Path) { return $null }
    foreach ($name in $script:FolderUninstallerNames) {
        $file = Join-Path $Path $name
        if ([IO.File]::Exists($file)) { return $file }
    }
    $null
}

<#
    What the button of a heavy folder does:
      none       not this PC's results: sizes only
      uninstall  the registered program installed there (its own command), else the folder's own uninstaller
      open       anything else: File Explorer, nothing is removed
#>
function Get-HeavyFolderAction {
    param([Parameter(Mandatory)][string]$Path, [string]$Uninstaller, [object[]]$Programs = @(), [bool]$ActionsAllowed, [bool]$ViewOnly = $script:ViewOnlyMode)
    if (-not $ActionsAllowed) { return [pscustomobject]@{ Kind = 'none' } }
    if ($ViewOnly) { return [pscustomobject]@{ Kind = 'open'; Path = $Path } }
    $program = Find-ProgramByLocation -Path $Path -Programs $Programs
    if ($program) { return [pscustomobject]@{ Kind = 'uninstall'; Name = $program.Name; Command = Get-ProgramUninstallCommand -Program $program } }
    if ($Uninstaller) { return [pscustomobject]@{ Kind = 'uninstall'; Name = Split-Path -Leaf (ConvertTo-ComparablePath $Path); Command = '"{0}"' -f $Uninstaller } }
    [pscustomobject]@{ Kind = 'open'; Path = $Path }
}

function Get-ProgramAction {
    param([Parameter(Mandatory)]$Program, [bool]$ActionsAllowed, [bool]$ViewOnly = $script:ViewOnlyMode)
    $command = Get-ProgramUninstallCommand -Program $Program
    if (-not $ActionsAllowed -or $ViewOnly -or -not $command) { return [pscustomobject]@{ Kind = 'none' } }
    [pscustomobject]@{ Kind = 'uninstall'; Name = $Program.Name; Command = $command }
}

# Temp files and the Recycle Bin can be cleaned (PC Scanner's own safe cleanup); Downloads only opened.
function Get-QuickItemAction {
    param([Parameter(Mandatory)][ValidateSet('temp', 'recycle', 'downloads')][string]$Item, $Size, [bool]$ActionsAllowed, [bool]$ViewOnly = $script:ViewOnlyMode)
    if (-not $ActionsAllowed -or -not $Size -or -not $Size.Exists) { return [pscustomobject]@{ Kind = 'none' } }
    if ($Item -eq 'downloads') { return [pscustomobject]@{ Kind = 'open'; Path = [string]$Size.Path } }
    if ($ViewOnly -or [long]$Size.Bytes -le 0) { return [pscustomobject]@{ Kind = 'none' } }
    [pscustomobject]@{ Kind = 'clean'; Item = $Item }
}

# Only a folder that is really there, on the Windows drive.
function Test-DiskUsageOpenPath {
    param([string]$Path)
    Test-SpaceOpenPath -Path $Path -Drive $env:SystemDrive
}

# ============================================================================
#  The window
# ============================================================================
function New-DiskUsageButton {
    param([Parameter(Mandatory)][string]$Drive)
    New-CardInfoButton -Glyph 0xEDA2 -TextKey 'space.button' -Tag @{ DiskUsageDrive = $Drive } -OnClick {
        param($sender, $e)
        Invoke-UiAction { Show-DiskUsageDialog -Drive $sender.Tag.DiskUsageDrive }
    }
}

# The header button: the same window as the card's button, for the Windows drive.
function Open-DiskUsageFromHeader {
    $drive = Get-DiskUsageHeaderDrive
    if ($drive) { Show-DiskUsageDialog -Drive $drive }
}

# Not modal, one window. Local: reads programs and quick sizes again and walks the drive (or re-uses the last walk of
# "What's using space"). Remote / agent: shows what the scan brought along.
function Show-DiskUsageDialog {
    param([Parameter(Mandatory)][string]$Drive)
    $state = $script:DiskUsageDialog
    if (-not $state) {
        $ui = Import-Xaml -Path $script:Paths.DiskUsageXaml
        $ui.Root.Resources.MergedDictionaries.Add($script:UI.Root.Resources)
        $ui.Root.Owner = $script:UI.Root
        $state = @{ UI = $ui; Drive = $Drive; Local = $true; Usage = $null; Walk = $null; WalkJob = $null; WalkError = $false
            UsageJob = $null; CleanJob = $null; Uninstaller = $null; Token = [Environment]::TickCount }
        $script:DiskUsageDialog = $state
        $state.Timer = New-Object Windows.Threading.DispatcherTimer
        $state.Timer.Interval = [TimeSpan]::FromMilliseconds(300)
        $state.Timer.add_Tick({ try { Step-DiskUsageDialog } catch { Write-Log -Level WARN -Message 'Disk usage progress could not be shown.' } })
        $ui.RefreshButton.add_Click({ Invoke-UiAction { Start-DiskUsageRead -Again } })
        $ui.AllFoldersButton.add_Click({ Invoke-UiAction { Show-SpaceDialog -Drive $script:DiskUsageDialog.Drive } })
        $ui.CloseButton.add_Click({ param($sender, $e) [Windows.Window]::GetWindow($sender).Close() })
        $ui.Root.add_Closed({ Invoke-UiAction { Close-DiskUsageDialog } })
        if (Initialize-NativeMethods) { Set-DarkTitleBar -Window $ui.Root }
        $ui.Root.Show()
    }
    [void]$state.UI.Root.Activate()
    $state.Drive = $Drive
    $state.Local = [bool](Test-DiskUsageActionsAllowed)
    Start-DiskUsageRead
}

# Local: programs and quick sizes again, and the walk unless there is one. Remote / agent: the disk facts of that scan.
function Start-DiskUsageRead {
    param([switch]$Again)
    $state = $script:DiskUsageDialog
    if (-not $state) { return }
    if (-not $state.Local) {
        $facts = $script:RemoteCheckFacts['disk']
        $state.Usage = if ($facts -and $facts.PSObject.Properties['Usage']) { $facts.Usage } else { $null }
        $state.Walk = $null
        Update-DiskUsageDialog
        return
    }
    Start-DiskUsageFactsRead
    if (-not $state.WalkJob) {
        if (-not $Again -and $script:SpaceResults[$state.Drive]) { $state.Walk = $script:SpaceResults[$state.Drive] }
        else { Start-DiskUsageWalk }
    }
    Update-DiskUsageDialog
}

function Start-DiskUsageFactsRead {
    $state = $script:DiskUsageDialog
    if (-not $state -or $state.UsageJob) { return }
    $state.UsageJob = Start-BackgroundJob -Dedicated -Files @($script:Paths.DiskCollect) -Command 'Get-DiskUsageFacts'
    Start-UiTask -Job $state.UsageJob -OnDone 'Complete-DiskUsageFactsRead' -TimeoutMs 60000 -Context @{ Token = $state.Token }
}

function Complete-DiskUsageFactsRead {
    param($Output, [string]$ErrorText, [hashtable]$Context)
    $state = $script:DiskUsageDialog
    if (-not $state -or $state.Token -ne $Context.Token) { return }
    $state.UsageJob = $null
    if ($ErrorText -or -not $Output) {
        Write-Log -Level WARN -Message ('Disk usage: programs and sizes could not be read: {0}' -f (Hide-SpacePaths -Text $(if ($ErrorText) { $ErrorText } else { 'no result' })))
        $state.UsageFailed = $true
        $state.Usage = $null      # not the sizes of the read before
    }
    else {
        $state.Usage = $Output
        $state.UsageFailed = $false
        Write-Log ('Disk usage: {0} programs listed.' -f @($Output.Programs).Count)
    }
    Update-DiskUsageDialog
}

function Start-DiskUsageWalk {
    $state = $script:DiskUsageDialog
    if (-not $state -or $state.WalkJob) { return }
    $state.Walk = $null
    $state.WalkError = $false
    $state.Progress = [hashtable]::Synchronized(@{ Scanner = $null; CancelRequested = $false })
    $state.UsedBytes = $null
    try { $d = New-Object IO.DriveInfo $state.Drive; $state.UsedBytes = [double]($d.TotalSize - $d.TotalFreeSpace) } catch { }
    $state.WalkJob = Start-BackgroundJob -Dedicated -Files @($script:Paths.SpaceCollect) -Command 'Get-FolderSizeTree' -Parameters @{ Root = "$($state.Drive)\"; State = $state.Progress }
    Start-UiTask -Job $state.WalkJob -OnDone 'Complete-DiskUsageWalk' -TimeoutMs 600000 -Context @{ Token = $state.Token; Drive = $state.Drive; Progress = $state.Progress }
    Write-Log "Disk usage: reading drive $($state.Drive)."
    $state.Timer.Start()
}

function Complete-DiskUsageWalk {
    param($Output, [string]$ErrorText, [hashtable]$Context)
    if ($ErrorText) { Request-SpaceCancel -Progress $Context.Progress }
    $finished = $Output -and -not $ErrorText -and -not $Output.Cancelled -and -not $Output.Error
    if ($finished) {
        $script:SpaceResults[$Context.Drive] = $Output      # "What's using space" shows the same walk
        Write-Log ('Disk usage: drive {0} read in {1:N1} s: {2} files, {3} folders, {4} skipped.' -f $Context.Drive, ($Output.Ms / 1000), $Output.Files, $Output.Folders, $Output.Skipped)
    }
    elseif ($ErrorText -or ($Output -and $Output.Error) -or -not $Output) {
        $script:SpaceResults.Remove($Context.Drive)
        Write-Log -Level WARN -Message ('Disk usage: drive {0} could not be read: {1}' -f $Context.Drive, (Hide-SpacePaths -Text $(if ($ErrorText) { $ErrorText } elseif ($Output) { $Output.Error } else { 'no result' })))
    }
    $state = $script:DiskUsageDialog
    if (-not $state -or $state.Token -ne $Context.Token) { return }
    $state.WalkJob = $null
    if ($finished) { $state.Walk = $Output } else { $state.WalkError = $true }
    Update-DiskUsageDialog
}

# Timer: the walk's progress, and the end of an uninstaller that was started from here.
function Step-DiskUsageDialog {
    $state = $script:DiskUsageDialog
    if (-not $state) { return }
    if ($state.Uninstaller) {
        $process = $state.Uninstaller
        $ended = $true
        try { $ended = $process.HasExited } catch { }
        if ($ended) {
            $state.Uninstaller = $null
            Write-Log 'Disk usage: the uninstaller has ended; reading the programs again.'
            Write-ActionLog -FixId 'diskUsageUninstall' -Result 'the uninstaller ended; removal not verified'
            Start-DiskUsageFactsRead
        }
    }
    if ($state.WalkJob -and $state.Progress -and $state.Progress.Scanner) {
        $ui = $state.UI
        $scanner = $state.Progress.Scanner
        $bytes = [double][Threading.Interlocked]::Read([ref]$scanner.Bytes)
        if ($state.UsedBytes -gt 0) {
            $ui.FoldersProgressBar.IsIndeterminate = $false
            $ui.FoldersProgressBar.Value = [math]::Min(99, 100 * $bytes / $state.UsedBytes)
        }
        $ui.FoldersProgressText.Text = Get-Text -Key 'space.progress' -Arguments @{ files = [double]$scanner.Files; size = Format-SpaceSize -Bytes $bytes }
    }
    if (-not $state.WalkJob -and -not $state.Uninstaller) { $state.Timer.Stop() }
}

function Close-DiskUsageDialog {
    $state = $script:DiskUsageDialog
    if (-not $state) { return }
    if ($state.WalkJob -and $state.Progress) { Request-SpaceCancel -Progress $state.Progress }
    $state.Token++          # results still on their way are not wanted any more
    $state.Timer.Stop()
    $script:DiskUsageDialog = $null
}

# PC Scanner is closing.
function Stop-DiskUsageWork {
    $state = $script:DiskUsageDialog
    if ($state -and $state.WalkJob -and $state.Progress) { Request-SpaceCancel -Progress $state.Progress }
}

# Fills the window from its state; also after a language switch.
function Update-DiskUsageDialog {
    $state = $script:DiskUsageDialog
    if (-not $state) { return }
    $ui = $state.UI
    # a scan of another PC started while the window was open: from now on, sizes only
    $actions = $state.Local -and [bool](Test-DiskUsageActionsAllowed)
    $usage = $state.Usage
    $ui.Root.Title = Get-Text -Key 'diskUsage.title'
    $ui.TitleText.Text = Get-Text -Key 'diskUsage.heading' -Arguments @{ drive = $state.Drive }
    $ui.ModeText.Text = Get-Text -Key $(if (-not $state.Local) { 'diskUsage.modeRemote' } elseif ($script:ViewOnlyMode) { 'diskUsage.modeViewOnly' } else { 'diskUsage.modeLocal' })
    $ui.RefreshButton.Visibility = if ($state.Local) { 'Visible' } else { 'Collapsed' }
    $ui.AllFoldersButton.Visibility = if ($state.Local) { 'Visible' } else { 'Collapsed' }
    $ui.RefreshButton.IsEnabled = -not $state.WalkJob -and -not $state.UsageJob

    # 1. Heaviest folders
    $ui.FoldersHeading.Text = Get-Text -Key 'diskUsage.folders.heading'
    $ui.FoldersHint.Text = Get-Text -Key 'diskUsage.folders.hint'
    $ui.FoldersPanel.Children.Clear()
    $ui.FoldersProgress.Visibility = if ($state.WalkJob) { 'Visible' } else { 'Collapsed' }
    $folderMessage = $null
    if (-not $state.Local) { $folderMessage = 'diskUsage.folders.remote' }
    elseif ($state.WalkJob) {
        if (-not ($state.Progress -and $state.Progress.Scanner)) {
            $ui.FoldersProgressBar.IsIndeterminate = $true
            $ui.FoldersProgressText.Text = Get-Text -Key 'space.starting'
        }
    }
    elseif ($state.WalkError -or -not $state.Walk) { $folderMessage = 'space.failed' }
    else {
        $programs = if ($usage) { @($usage.Programs) } else { @() }
        # after an uninstaller ran, a folder that is gone is not offered any more
        $folders = @(Get-HeavyFolders -Root $state.Walk.Root -Count 50 | Where-Object { [IO.Directory]::Exists($_.FullPath) } | Select-Object -First $script:DiskUsageTopCount)
        foreach ($node in $folders) { [void]$ui.FoldersPanel.Children.Add((New-HeavyFolderRow -Node $node -Programs $programs -ActionsAllowed $actions)) }
        if (-not $folders.Count) { $folderMessage = 'diskUsage.folders.none' }
        elseif ($state.Walk.Skipped) {
            $ui.FoldersHint.Text += "`n" + (Get-Text -Key $(if (Test-IsAdmin) { 'space.skipped' } else { 'space.skippedNotAdmin' }) -Arguments @{ count = [double]$state.Walk.Skipped })
        }
    }
    Set-DiskUsageMessage -Block $ui.FoldersMessage -Key $folderMessage

    # 2. Heaviest programs
    $ui.ProgramsHeading.Text = Get-Text -Key 'diskUsage.programs.heading'
    $ui.ProgramsHint.Text = Get-Text -Key 'diskUsage.programs.hint'
    $ui.ProgramsPanel.Children.Clear()
    $programMessage = $null
    if (-not $usage) { $programMessage = if ($state.UsageJob) { 'diskUsage.reading' } else { 'diskUsage.notRead' } }
    else {
        $top = @(Get-HeavyPrograms -Programs @($usage.Programs))
        foreach ($program in $top) { [void]$ui.ProgramsPanel.Children.Add((New-ProgramRow -Program $program -ActionsAllowed $actions)) }
        if (-not $top.Count) { $programMessage = 'diskUsage.programs.none' }
    }
    Set-DiskUsageMessage -Block $ui.ProgramsMessage -Key $programMessage

    # 3. Quick cleanup
    $ui.QuickHeading.Text = Get-Text -Key 'diskUsage.quick.heading'
    $ui.QuickPanel.Children.Clear()
    $quickMessage = $null
    if (-not $usage) { $quickMessage = if ($state.UsageJob) { 'diskUsage.reading' } else { 'diskUsage.notRead' } }
    else {
        foreach ($item in 'temp', 'recycle', 'downloads') {
            [void]$ui.QuickPanel.Children.Add((New-QuickItemRow -Item $item -Size $usage.$(Get-QuickItemProperty $item) -ActionsAllowed $actions -Busy ([bool]$state.CleanJob)))
        }
    }
    Set-DiskUsageMessage -Block $ui.QuickMessage -Key $quickMessage
}

function Get-QuickItemProperty {
    param([string]$Item)
    @{ temp = 'Temp'; recycle = 'Recycle'; downloads = 'Downloads' }[$Item]
}

function Set-DiskUsageMessage {
    param($Block, [string]$Key)
    if ($Key) { $Block.Text = Get-Text -Key $Key; $Block.Visibility = 'Visible' }
    else { $Block.Visibility = 'Collapsed' }
}

function Format-QuickSize {
    param($Size)
    if (-not $Size -or -not $Size.Exists) { return Get-Text -Key 'diskUsage.quick.missing' }
    $text = Format-SpaceSize -Bytes ([double]$Size.Bytes)
    if (-not $Size.Complete) { return Get-Text -Key 'diskUsage.quick.atLeast' -Arguments @{ size = $text } }
    $text
}

# Name and size on top, a second line under it, the action button (if any) on the right.
# The button's Tag says what it does: @{ DiskUsageAction = 'uninstall' | 'open' | 'clean'; ... }.
function New-DiskUsageRow {
    param([Parameter(Mandatory)][string]$Title, [string]$Size, [string]$Subtitle, $Action, [bool]$Busy)
    $name = New-Object Windows.Controls.TextBlock
    $name.Text = $Title
    $name.FontWeight = [Windows.FontWeights]::SemiBold
    $name.TextTrimming = 'CharacterEllipsis'
    $sizeText = New-Object Windows.Controls.TextBlock
    $sizeText.Text = $Size
    $sizeText.FontWeight = [Windows.FontWeights]::SemiBold
    $sizeText.Margin = [Windows.Thickness]::new(12, 0, 0, 0)
    $line = New-Object Windows.Controls.DockPanel
    [Windows.Controls.DockPanel]::SetDock($sizeText, 'Right')
    [void]$line.Children.Add($sizeText)
    [void]$line.Children.Add($name)
    $info = New-Object Windows.Controls.StackPanel
    $info.Margin = [Windows.Thickness]::new(8, 4, 8, 4)
    [void]$info.Children.Add($line)
    if ($Subtitle) {
        $sub = New-Object Windows.Controls.TextBlock
        $sub.Text = $Subtitle
        $sub.FontSize = 11
        $sub.TextTrimming = 'CharacterEllipsis'
        $sub.ToolTip = $Subtitle
        $sub.Margin = [Windows.Thickness]::new(0, 3, 0, 0)
        $sub.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'TextTertiaryBrush')
        [void]$info.Children.Add($sub)
    }
    $grid = New-Object Windows.Controls.Grid
    foreach ($width in @([Windows.GridLength]::new(1, 'Star'), [Windows.GridLength]::Auto)) {
        $column = New-Object Windows.Controls.ColumnDefinition
        $column.Width = $width
        $grid.ColumnDefinitions.Add($column)
    }
    [void]$grid.Children.Add($info)
    if ($Action -and $Action.Kind -ne 'none') {
        $button = New-Object Windows.Controls.Button
        $button.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'GhostButton')
        $button.SetResourceReference([Windows.Controls.ContentControl]::ContentProperty, "diskUsage.action.$($Action.Kind)")
        $tag = @{ DiskUsageAction = $Action.Kind }
        foreach ($p in $Action.PSObject.Properties) { if ($p.Name -ne 'Kind') { $tag[$p.Name] = $p.Value } }
        $button.Tag = $tag
        $button.VerticalAlignment = 'Center'
        $button.Margin = [Windows.Thickness]::new(8, 0, 0, 0)
        $button.IsEnabled = -not ($Busy -and $Action.Kind -eq 'clean')
        $button.add_Click({
                param($sender, $e)
                Invoke-UiAction { Invoke-DiskUsageAction -Tag $sender.Tag }
            })
        [Windows.Controls.Grid]::SetColumn($button, 1)
        [void]$grid.Children.Add($button)
    }
    $row = New-Object Windows.Controls.Border
    $row.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'Card')
    $row.Padding = [Windows.Thickness]::new(6)
    $row.Margin = [Windows.Thickness]::new(0, 0, 0, 6)
    $row.Child = $grid
    $row
}

function New-HeavyFolderRow {
    param([Parameter(Mandatory)]$Node, [object[]]$Programs = @(), [bool]$ActionsAllowed)
    $path = [string]$Node.FullPath
    $uninstaller = if ($ActionsAllowed) { Find-FolderUninstaller -Path $path } else { $null }
    $action = Get-HeavyFolderAction -Path $path -Uninstaller $uninstaller -Programs $Programs -ActionsAllowed $ActionsAllowed
    New-DiskUsageRow -Title ([string]$Node.Name) -Size (Format-SpaceSize -Bytes ([double]$Node.Bytes)) -Subtitle $path -Action $action
}

function New-ProgramRow {
    param([Parameter(Mandatory)]$Program, [bool]$ActionsAllowed)
    $subtitle = @($Program.Publisher, $Program.InstallLocation | Where-Object { $_ }) -join ' · '
    New-DiskUsageRow -Title ([string]$Program.Name) -Size (Format-SpaceSize -Bytes ([double]$Program.Bytes)) -Subtitle $subtitle `
        -Action (Get-ProgramAction -Program $Program -ActionsAllowed $ActionsAllowed)
}

function New-QuickItemRow {
    param([Parameter(Mandatory)][string]$Item, $Size, [bool]$ActionsAllowed, [bool]$Busy)
    New-DiskUsageRow -Title (Get-Text -Key "diskUsage.quick.$Item") -Size (Format-QuickSize -Size $Size) -Subtitle (Get-Text -Key "diskUsage.quick.${Item}Note") `
        -Action (Get-QuickItemAction -Item $Item -Size $Size -ActionsAllowed $ActionsAllowed) -Busy $Busy
}

# ============================================================================
#  The actions (this PC only, each one asked first)
# ============================================================================
function Invoke-DiskUsageAction {
    param([Parameter(Mandatory)][hashtable]$Tag)
    # checked again at the click: the results on screen may be another PC's by now
    if (-not (Test-DiskUsageActionsAllowed) -or -not $script:DiskUsageDialog -or -not $script:DiskUsageDialog.Local) { return }
    switch ($Tag.DiskUsageAction) {
        'open' { Open-DiskUsageFolder -Path $Tag.Path }
        'uninstall' { Invoke-DiskUsageUninstall -Name $Tag.Name -Command $Tag.Command }
        'clean' { Invoke-DiskUsageClean -Item $Tag.Item }
    }
}

function Show-DiskUsageNotice {
    param([string]$Key, [hashtable]$Arguments = @{})
    [void](Show-ConfirmDialog -Title (Get-Text -Key 'diskUsage.title') -Message (Get-Text -Key $Key -Arguments $Arguments) -ConfirmText (Get-Text -Key 'dialog.ok'))
}

function Open-DiskUsageFolder {
    param([string]$Path)
    if (-not (Test-DiskUsageOpenPath -Path $Path)) { Show-DiskUsageNotice -Key 'space.openFailed'; return }
    Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $Path)
}

# Starts the program's own uninstaller after the person agreed. Nothing is deleted by PC Scanner itself.
function Invoke-DiskUsageUninstall {
    param([string]$Name, [string]$Command)
    if (Stop-DiskUsageInViewOnly -Id 'diskUsageUninstall') { return }
    $state = $script:DiskUsageDialog
    if (Stop-DiskUsageChange -Id 'diskUsageUninstall') { return }
    if ($state.Uninstaller) { Show-DiskUsageNotice -Key 'diskUsage.uninstallRunning'; return }
    $parts = Split-UninstallCommand -CommandLine $Command
    if (-not $parts) { Show-DiskUsageNotice -Key 'diskUsage.uninstallFailed'; return }
    $confirmed = Show-ConfirmDialog -Title (Get-Text -Key 'diskUsage.uninstallTitle' -Arguments @{ name = $Name }) `
        -Message (Get-Text -Key 'diskUsage.uninstallText' -Arguments @{ name = $Name }) `
        -Notes @((Get-Text -Key 'diskUsage.uninstallNote')) -Command $Command `
        -ConfirmText (Get-Text -Key 'diskUsage.action.uninstall') -CancelText (Get-Text -Key 'dialog.cancel')
    if (-not $confirmed) { return }
    if (-not (Test-DiskUsageChangesAllowed)) { return }      # the dialog was open: asked again
    if (-not (Write-DeletionStart -FixId 'diskUsageUninstall')) { Show-NotLogged; return }
    try {
        $start = @{ FilePath = $parts.File; PassThru = $true; ErrorAction = 'Stop' }
        if ($parts.Arguments) { $start.ArgumentList = $parts.Arguments }
        $state.Uninstaller = Start-Process @start
    }
    catch {
        Write-Log -Level WARN -Message ('Disk usage: an uninstaller could not be started: {0}' -f (Hide-SpacePaths -Text $_.Exception.Message))
        Write-ActionLog -FixId 'diskUsageUninstall' -Result 'failed: the uninstaller could not be started'
        Show-DiskUsageNotice -Key 'diskUsage.uninstallFailed'
        return
    }
    Write-Log 'Disk usage: a program''s own uninstaller was started.'
    Write-ActionLog -FixId 'diskUsageUninstall' -Result 'the program''s own uninstaller was started; whether it removed anything is not known'
    $state.Timer.Start()
}

# A change still runs, or a stop was not confirmed: this window starts no other one.
function Stop-DiskUsageChange {
    param([Parameter(Mandatory)][string]$Id)
    $change = Get-ChangeState
    if ($change -eq 'free') { return $false }
    Write-ActionLog -FixId $Id -Result $script:RunEndLog[$change]
    Show-ChangeRefused -State $change -Title (Get-Text -Key 'diskUsage.title')
    return $true
}

# Temp files / Recycle Bin: the same safe cleanup as "Free up disk space" (only files older than a day and not in use
# from the temp folders; the Recycle Bin of this account on the Windows drive).
function Invoke-DiskUsageClean {
    param([Parameter(Mandatory)][ValidateSet('temp', 'recycle')][string]$Item)
    if (Stop-DiskUsageInViewOnly -Id "diskUsageClean.$Item") { return }
    $state = $script:DiskUsageDialog
    if ($state.CleanJob) { return }
    if ($script:FixInProgress) { Show-DiskUsageNotice -Key 'diskUsage.fixRunning'; return }
    if (Stop-DiskUsageChange -Id "diskUsageClean.$Item") { return }
    $notes = @((Get-Text -Key "diskUsage.clean.${Item}Note"))
    $confirmed = Show-ConfirmDialog -Title (Get-Text -Key "diskUsage.clean.${Item}Title") -Message (Get-Text -Key "diskUsage.clean.${Item}Text") -Notes $notes `
        -ConfirmText (Get-Text -Key 'diskUsage.action.clean') -CancelText (Get-Text -Key 'dialog.cancel')
    if (-not $confirmed) { return }
    if (-not (Test-DiskUsageChangesAllowed)) { return }      # the dialog was open: asked again
    if (Stop-DiskUsageChange -Id "diskUsageClean.$Item") { return }
    $command = if ($Item -eq 'temp') { 'Clear-TempFolders' } else { 'Clear-UserRecycleBin' }
    if (-not (Write-DeletionStart -FixId "diskUsageClean.$Item" -Command $command)) { Show-NotLogged; return }
    $control = [hashtable]::Synchronized(@{ Cancel = $false })
    $state.CleanJob = Start-BackgroundJob -Dedicated -Files @($script:Paths.FixRunner) -Command 'Invoke-ContainedClean' -Parameters @{ Name = $command; Progress = $control }
    # the runner allows 10 min and confirms the stop; this is only the backstop behind it
    Start-UiTask -Job $state.CleanJob -OnDone 'Complete-DiskUsageClean' -TimeoutMs 900000 -Context @{ Token = $state.Token; Item = $Item } -Control $control
    Write-Log "Disk usage: cleaning $Item."
    Update-DiskUsageDialog
}

function Complete-DiskUsageClean {
    param($Output, [string]$ErrorText, [hashtable]$Context)
    if (-not $ErrorText -and -not $Output) { $ErrorText = 'no result' }
    $id = "diskUsageClean.$($Context.Item)"
    $unconfirmed = (Get-RunEnd -Run $Output -ErrorText $ErrorText) -eq 'stopUnconfirmed'
    if ($unconfirmed) {
        if (-not $ErrorText) { $ErrorText = 'stop not confirmed' }
        Write-ActionLog -FixId $id -Result $script:RunEndLog.stopUnconfirmed
        Update-FixButtonsEnabled
    }
    if ($ErrorText) {
        $text = Hide-SpacePaths -Text $ErrorText
        Write-Log -Level WARN -Message ('Disk usage: cleaning {0} failed: {1}' -f $Context.Item, $text)
        Write-ActionLog -FixId $id -Result 'failed or not verified: part may have been deleted' -Output $text
    }
    else {
        $text = Hide-SpacePaths -Text ([string]$Output)
        Write-Log ('Disk usage: {0}' -f $text)
        Write-ActionLog -FixId $id -Result 'finished' -Output $text
    }
    if ($script:CloseWhenStopped -and -not $unconfirmed) { Close-WhenStopped; return }
    if ($unconfirmed) {
        $script:CloseWhenStopped = $false
        Show-RestartRequired -TitleKey 'fix.block.unconfirmedTitle' -MessageKey 'fix.block.unconfirmedText'
    }
    $state = $script:DiskUsageDialog
    if (-not $state -or $state.Token -ne $Context.Token) { return }
    $state.CleanJob = $null
    if ($ErrorText -and -not $unconfirmed) { Show-DiskUsageNotice -Key 'diskUsage.clean.failed' }
    Start-DiskUsageFactsRead
    Update-DiskUsageDialog
}
