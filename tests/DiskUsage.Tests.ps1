. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Disk.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')      # $AllowedActions (nothing runs on load)

# "What's taking up disk space": heaviest folders, heaviest programs and quick cleanup on the "Drive C: is filling up" card.
# Fake folders and registry entries, except for small real folders in $TestDrive.

function New-UsageFolder {
    param([string]$Name, [double]$GB = 0, [object[]]$Children = @(), [string]$Path)
    $bytes = [long]($GB * 1GB)
    if ($Children.Count -and -not $GB) { foreach ($c in $Children) { $bytes += [long]$c.Bytes } }
    [pscustomobject]@{ Name = $Name; Bytes = $bytes; OwnBytes = [long]0; Children = @($Children); FullPath = $(if ($Path) { $Path } else { "C:\$Name" }) }
}

function New-UsageProgram {
    param([string]$Name, [double]$GB = 0, [string]$Location = '', [string]$Uninstall = '', [string]$Quiet = '')
    [pscustomobject]@{ Name = $Name; Publisher = ''; Bytes = [long]($GB * 1GB); InstallLocation = $Location; Uninstall = $Uninstall; QuietUninstall = $Quiet; Hive = 'HKLM'; Key = $Name }
}

# Every button the window or a row offers, with what it does.
function Get-UsageButtons {
    param($Element)
    $found = New-Object System.Collections.Generic.List[object]
    $walk = {
        param($Node)
        if ($Node -is [Windows.Controls.Button] -and $Node.Tag -is [hashtable] -and $Node.Tag.DiskUsageAction) { $found.Add($Node) }
        if ($Node -is [Windows.DependencyObject]) { foreach ($child in [Windows.LogicalTreeHelper]::GetChildren($Node)) { & $walk $child } }
    }
    & $walk $Element
    $found.ToArray()
}

Describe 'Disk usage: reading the Uninstall keys' {
    It 'a normal program: name, size from EstimatedSize (KB), install folder without quotes or a last backslash' {
        $p = ConvertTo-InstalledProgram -KeyName 'Contoso' -Hive 'HKLM' -Entry ([pscustomobject]@{
                DisplayName = ' Contoso Studio '; Publisher = 'Contoso'; EstimatedSize = 2097152; InstallLocation = '"C:\Program Files\Contoso\"'
                UninstallString = '"C:\Program Files\Contoso\uninstall.exe"'; QuietUninstallString = '"C:\Program Files\Contoso\uninstall.exe" /S'
            })
        $p.Name | Should Be 'Contoso Studio'
        $p.Bytes | Should Be ([long]2GB)
        $p.InstallLocation | Should Be 'C:\Program Files\Contoso'
        $p.Uninstall | Should Be '"C:\Program Files\Contoso\uninstall.exe"'
        $p.QuietUninstall | Should Be '"C:\Program Files\Contoso\uninstall.exe" /S'
    }
    It 'no DisplayName: not a program' {
        ConvertTo-InstalledProgram -KeyName '{GUID}' -Entry ([pscustomobject]@{ DisplayName = $null; EstimatedSize = 100 }) | Should BeNullOrEmpty
        ConvertTo-InstalledProgram -KeyName '{GUID}' -Entry ([pscustomobject]@{ DisplayName = '   ' }) | Should BeNullOrEmpty
    }
    It 'Windows updates (KB...) are left out, by key name, by name, by release type or as part of another program' {
        ConvertTo-InstalledProgram -KeyName 'KB5034441' -Entry ([pscustomobject]@{ DisplayName = 'Security update' }) | Should BeNullOrEmpty
        ConvertTo-InstalledProgram -KeyName '{X}' -Entry ([pscustomobject]@{ DisplayName = 'Update for Microsoft Office (KB5002469) 64-Bit Edition' }) | Should BeNullOrEmpty
        ConvertTo-InstalledProgram -KeyName '{X}' -Entry ([pscustomobject]@{ DisplayName = 'Something'; ReleaseType = 'Security Update' }) | Should BeNullOrEmpty
        ConvertTo-InstalledProgram -KeyName '{X}' -Entry ([pscustomobject]@{ DisplayName = 'Something'; ParentKeyName = 'Office16.PROPLUS' }) | Should BeNullOrEmpty
        ConvertTo-InstalledProgram -KeyName '{X}' -Entry ([pscustomobject]@{ DisplayName = 'Runtime part'; SystemComponent = 1 }) | Should BeNullOrEmpty
    }
    It 'a program that does not say its size has size 0; a broken size too' {
        (ConvertTo-InstalledProgram -KeyName 'Steam' -Entry ([pscustomobject]@{ DisplayName = 'Steam' })).Bytes | Should Be 0
        (ConvertTo-InstalledProgram -KeyName 'X' -Entry ([pscustomobject]@{ DisplayName = 'X'; EstimatedSize = 'lots' })).Bytes | Should Be 0
        (ConvertTo-InstalledProgram -KeyName 'X' -Entry ([pscustomobject]@{ DisplayName = 'X'; EstimatedSize = -5 })).Bytes | Should Be 0
    }
    It 'a drive root as install folder keeps its backslash' {
        (ConvertTo-InstalledProgram -KeyName 'X' -Entry ([pscustomobject]@{ DisplayName = 'X'; InstallLocation = 'D:\' })).InstallLocation | Should Be 'D:\'
    }
    It 'the uninstaller Windows itself runs comes first, the quiet one only when there is no other' {
        Get-ProgramUninstallCommand -Program (New-UsageProgram 'A' -Uninstall 'MsiExec.exe /X{1}' -Quiet 'MsiExec.exe /X{1} /qn') | Should Be 'MsiExec.exe /X{1}'
        Get-ProgramUninstallCommand -Program (New-UsageProgram 'B' -Quiet '"C:\B\un.exe" /S') | Should Be '"C:\B\un.exe" /S'
        Get-ProgramUninstallCommand -Program (New-UsageProgram 'C') | Should Be ''
    }
    It 'the real registry: read-only, every entry has a name and no KB update slips through' {
        $programs = @(Get-InstalledPrograms)
        @($programs | Where-Object { -not $_.Name }).Count | Should Be 0
        @($programs | Where-Object { $_.Key -match '^KB\d+' }).Count | Should Be 0
    }
}

Describe 'Disk usage: uninstall command lines' {
    It 'a quoted path with arguments' {
        $c = Split-UninstallCommand '"C:\Program Files (x86)\Steam\uninstall.exe" /S'
        $c.File | Should Be 'C:\Program Files (x86)\Steam\uninstall.exe'
        $c.Arguments | Should Be '/S'
    }
    It 'an unquoted path with spaces: up to ".exe"' {
        $c = Split-UninstallCommand 'C:\Program Files\Contoso App\unins000.exe /SILENT'
        $c.File | Should Be 'C:\Program Files\Contoso App\unins000.exe'
        $c.Arguments | Should Be '/SILENT'
    }
    It 'MsiExec' {
        $c = Split-UninstallCommand 'MsiExec.exe /X{23170F69-40C1-2702-2301-000001000000}'
        $c.File | Should Be 'MsiExec.exe'
        $c.Arguments | Should Be '/X{23170F69-40C1-2702-2301-000001000000}'
    }
    It 'environment variables are expanded; no arguments is fine' {
        $c = Split-UninstallCommand '"%windir%\x.exe"'
        $c.File | Should Be "$env:windir\x.exe"
        $c.Arguments | Should Be ''
    }
    It 'nothing usable: $null' {
        Split-UninstallCommand '' | Should BeNullOrEmpty
        Split-UninstallCommand '"' | Should BeNullOrEmpty
        Split-UninstallCommand '""' | Should BeNullOrEmpty
    }
}

Describe 'Disk usage: heaviest programs and folders' {
    It 'top 7 programs by size; programs without a size are left out' {
        $programs = @(1..10 | ForEach-Object { New-UsageProgram "p$_" $_ }) + @(New-UsageProgram 'Steam' 0)
        $top = @(Get-HeavyPrograms -Programs $programs)
        $top.Count | Should Be 7
        $top[0].Name | Should Be 'p10'
        $top.Name -contains 'Steam' | Should Be $false
    }
    It 'top 7 folders: inside Program Files, Program Files (x86), Games, Users, and the root; never Windows'' own' {
        $root = New-UsageFolder 'C:\' -Children @(
            (New-UsageFolder 'Windows' 40)
            (New-UsageFolder 'System Volume Information' 30)
            (New-UsageFolder '$Recycle.Bin' 25)
            (New-UsageFolder 'Program Files' -Children @((New-UsageFolder 'Office' 5), (New-UsageFolder 'Small' 0.1)))
            (New-UsageFolder 'Program Files (x86)' -Children @((New-UsageFolder 'Steam' 120)))
            (New-UsageFolder 'Games' -Children @((New-UsageFolder 'Big Game' 60)))
            (New-UsageFolder 'Users' -Children @((New-UsageFolder 'bohdan' 35)))
            (New-UsageFolder 'SteamLibrary' 80)
            (New-UsageFolder 'ProgramData' 8)
            (New-UsageFolder 'Tools' 1)
        )
        $names = @(Get-HeavyFolders -Root $root | ForEach-Object Name)
        $names -join ',' | Should Be 'Steam,SteamLibrary,Big Game,bohdan,ProgramData,Office,Tools'
    }
}

Describe 'Disk usage: what a folder''s button does' {
    $plain = Join-Path $TestDrive 'Plain Folder'
    $own = Join-Path $TestDrive 'Own Uninstaller'
    $inno = Join-Path $TestDrive 'Inno Game'
    New-Item -ItemType Directory -Path $plain, $own, $inno | Out-Null
    [IO.File]::WriteAllText((Join-Path $plain 'game.exe'), 'x')
    [IO.File]::WriteAllText((Join-Path $own 'Uninstall.exe'), 'x')
    [IO.File]::WriteAllText((Join-Path $inno 'unins000.exe'), 'x')

    It 'a folder without an uninstaller: "Open folder", never "Remove"' {
        Find-FolderUninstaller -Path $plain | Should BeNullOrEmpty
        $action = Get-HeavyFolderAction -Path $plain -Uninstaller (Find-FolderUninstaller -Path $plain) -Programs @() -ActionsAllowed $true
        $action.Kind | Should Be 'open'
        $action.Path | Should Be $plain
    }
    It 'the row of such a folder has exactly one button, and it opens the folder' {
        Add-Type -AssemblyName PresentationFramework
        $row = New-HeavyFolderRow -Node (New-UsageFolder 'Plain Folder' 12 -Path $plain) -Programs @() -ActionsAllowed $true
        $buttons = @(Get-UsageButtons $row)
        $buttons.Count | Should Be 1
        $buttons[0].Tag.DiskUsageAction | Should Be 'open'
        $buttons[0].Tag.Path | Should Be $plain
        @($buttons | Where-Object { $_.Tag.DiskUsageAction -eq 'uninstall' }).Count | Should Be 0
    }
    It 'a folder with its own uninstall.exe or unins000.exe: "Remove" runs exactly that file' {
        $action = Get-HeavyFolderAction -Path $own -Uninstaller (Find-FolderUninstaller -Path $own) -ActionsAllowed $true
        $action.Kind | Should Be 'uninstall'
        $action.Command | Should Be ('"{0}"' -f (Join-Path $own 'uninstall.exe'))
        (Get-HeavyFolderAction -Path $inno -Uninstaller (Find-FolderUninstaller -Path $inno) -ActionsAllowed $true).Command | Should Match 'unins000\.exe"$'
    }
    It 'the install folder of a registered program: "Remove" runs that program''s own command (case and last backslash do not matter)' {
        $programs = @((New-UsageProgram 'Contoso' 3 -Location ($plain.ToUpper() + '\') -Uninstall 'MsiExec.exe /X{1}'))
        $action = Get-HeavyFolderAction -Path $plain -Programs $programs -ActionsAllowed $true
        $action.Kind | Should Be 'uninstall'
        $action.Name | Should Be 'Contoso'
        $action.Command | Should Be 'MsiExec.exe /X{1}'
    }
    It 'a registered program in a sub-folder, or one without any uninstaller, does not make the folder removable' {
        $programs = @((New-UsageProgram 'Deeper' 3 -Location "$plain\bin" -Uninstall 'x.exe'), (New-UsageProgram 'NoCommand' 3 -Location $plain))
        (Get-HeavyFolderAction -Path $plain -Programs $programs -ActionsAllowed $true).Kind | Should Be 'open'
    }
}

Describe 'Disk usage: buttons only on this PC''s own results' {
    $saved = @{ Last = $script:LastScan; Scanning = $script:IsScanning; Remote = $script:RemoteCheckFacts; UI = $script:UI; Dialog = $script:DiskUsageDialog }
    $script:IsScanning = $false
    $withUninstaller = Join-Path $TestDrive 'Has Uninstaller'
    New-Item -ItemType Directory -Path $withUninstaller | Out-Null
    [IO.File]::WriteAllText((Join-Path $withUninstaller 'unins000.exe'), 'x')
    $size = [pscustomobject]@{ Path = $TestDrive; Exists = $true; Bytes = [long]5GB; Complete = $true }
    $usage = [pscustomobject]@{
        Programs  = @((New-UsageProgram 'Big' 9 -Uninstall 'MsiExec.exe /X{1}'), (New-UsageProgram 'Steam' 0 -Location $withUninstaller -Uninstall '"x.exe"'))
        Temp      = $size; Recycle = $size; Downloads = $size
    }

    foreach ($source in 'Remote', 'Agent') {
        It "${source}: no remove, clean or open action anywhere" {
            $context = New-ScanContext -Source $source -TargetHost 'PC-02' -Elevated $true
            Test-DiskUsageActionsAllowed -Context $context | Should Be $false
            (Get-HeavyFolderAction -Path $withUninstaller -Uninstaller (Find-FolderUninstaller $withUninstaller) -Programs $usage.Programs -ActionsAllowed $false).Kind | Should Be 'none'
            (Get-ProgramAction -Program $usage.Programs[0] -ActionsAllowed $false).Kind | Should Be 'none'
            foreach ($item in 'temp', 'recycle', 'downloads') { (Get-QuickItemAction -Item $item -Size $size -ActionsAllowed $false).Kind | Should Be 'none' }
        }
    }
    It 'Local: programs get "Remove", temp and Recycle Bin "Clean", Downloads only "Open folder"' {
        Test-DiskUsageActionsAllowed -Context (New-ScanContext -Source Local -Elevated $true) | Should Be $true
        (Get-ProgramAction -Program $usage.Programs[0] -ActionsAllowed $true).Kind | Should Be 'uninstall'
        (Get-QuickItemAction -Item temp -Size $size -ActionsAllowed $true).Kind | Should Be 'clean'
        (Get-QuickItemAction -Item recycle -Size $size -ActionsAllowed $true).Kind | Should Be 'clean'
        (Get-QuickItemAction -Item downloads -Size $size -ActionsAllowed $true).Kind | Should Be 'open'
        (Get-QuickItemAction -Item recycle -Size ([pscustomobject]@{ Path = 'x'; Exists = $true; Bytes = [long]0; Complete = $true }) -ActionsAllowed $true).Kind | Should Be 'none'
    }

    Add-Type -AssemblyName PresentationFramework
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $newState = {
        param([bool]$Local)
        $ui = Import-Xaml -Path $script:Paths.DiskUsageXaml
        $walk = [pscustomobject]@{ Skipped = 0; Root = (New-UsageFolder 'C:\' -Children @((New-UsageFolder 'Has Uninstaller' 40 -Path $withUninstaller))) }
        $script:DiskUsageDialog = @{ UI = $ui; Drive = 'C:'; Local = $Local; Usage = $usage; Walk = $(if ($Local) { $walk } else { $null }); WalkJob = $null; WalkError = $false
            UsageJob = $null; CleanJob = $null; Uninstaller = $null; Token = 1 }
        $ui
    }

    It 'the whole window of a remote scan: sizes shown, not one action button' {
        $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Remote -TargetHost 'PC-02' -Elevated $true) }
        $ui = & $newState $false
        Update-DiskUsageDialog
        @(Get-UsageButtons $ui.Root).Count | Should Be 0
        $ui.ProgramsPanel.Children.Count | Should Be 1        # 'Big'; Steam does not say its size
        $ui.QuickPanel.Children.Count | Should Be 3
        $ui.FoldersMessage.Visibility | Should Be 'Visible'  # the walk is for this PC only
        $ui.RefreshButton.Visibility | Should Be 'Collapsed'
    }
    It 'the same window on this PC: the buttons are there' {
        $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Local -Elevated $true) }
        $ui = & $newState $true
        Update-DiskUsageDialog
        $kinds = @(Get-UsageButtons $ui.Root | ForEach-Object { $_.Tag.DiskUsageAction })
        @($kinds | Where-Object { $_ -eq 'uninstall' }).Count | Should Be 2     # the folder (Steam's install folder) and 'Big'
        @($kinds | Where-Object { $_ -eq 'clean' }).Count | Should Be 2
        @($kinds | Where-Object { $_ -eq 'open' }).Count | Should Be 1
    }
    It 'a window opened on this PC turns to sizes only when the results on screen become another PC''s' {
        $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Local -Elevated $true) }
        $ui = & $newState $true
        $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Agent -TargetHost 'PC-02' -Elevated $true) }
        Update-DiskUsageDialog
        @(Get-UsageButtons $ui.Root).Count | Should Be 0
    }
    It 'a click is checked again: nothing runs for another PC''s results' {
        $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Remote -TargetHost 'PC-02' -Elevated $true) }
        $script:DiskUsageDialog = @{ Local = $true }
        Mock Invoke-DiskUsageUninstall { throw 'must not run' }
        Mock Invoke-DiskUsageClean { throw 'must not run' }
        Mock Open-DiskUsageFolder { throw 'must not run' }
        { Invoke-DiskUsageAction -Tag @{ DiskUsageAction = 'uninstall'; Name = 'x'; Command = 'x.exe' } } | Should Not Throw
        { Invoke-DiskUsageAction -Tag @{ DiskUsageAction = 'clean'; Item = 'temp' } } | Should Not Throw
        { Invoke-DiskUsageAction -Tag @{ DiskUsageAction = 'open'; Path = 'C:\' } } | Should Not Throw
    }

    $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
    $find = { param($Card, $Key) @($Card.FindName('FixButtons').Children | Where-Object { $_.Tag -is [hashtable] -and $_.Tag[$Key] }) }
    It 'the card: "Drive C: is filling up" gets the panel; drive D: and a drive with enough space keep the folder list' {
        $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Local -Elevated $true) }
        $drive = $env:SystemDrive
        $warning = New-ResultCard -Result (New-ScanResult -Id 'disk-space-C' -CheckId disk -Severity Warning -TextKey diskSpaceWarning -TextArgs @{ drive = $drive } -Source Live)
        @(& $find $warning 'DiskUsageDrive')[0].Tag.DiskUsageDrive | Should Be $drive
        @(& $find $warning 'SpaceDrive').Count | Should Be 0
        @(& $find (New-ResultCard -Result (New-ScanResult -CheckId disk -Severity Critical -TextKey diskSpaceCritical -TextArgs @{ drive = $drive } -Source Live)) 'DiskUsageDrive').Count | Should Be 1
        @(& $find (New-ResultCard -Result (New-ScanResult -CheckId disk -Severity Warning -TextKey diskSpaceWarning -TextArgs @{ drive = 'Q:' } -Source Live)) 'SpaceDrive').Count | Should Be 1
        @(& $find (New-ResultCard -Result (New-ScanResult -CheckId disk -Severity OK -TextKey diskSpaceOK -TextArgs @{ drive = $drive } -Source Live)) 'DiskUsageDrive').Count | Should Be 0
        @(& $find (New-ResultCard -Result (New-ScanResult -CheckId disk -Severity Warning -TextKey diskSpaceWarning -TextArgs @{ drive = $drive } -Source Mock)) 'DiskUsageDrive').Count | Should Be 0
    }
    It 'the card of a remote or agent scan gets the panel too (it shows sizes only)' {
        foreach ($source in 'Remote', 'Agent') {
            $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source $source -TargetHost 'PC-02' -Elevated $true) }
            $card = New-ResultCard -Result (New-ScanResult -Id 'disk-space-C' -CheckId disk -Severity Warning -TextKey diskSpaceWarning -TextArgs @{ drive = $env:SystemDrive } -Source $source)
            @(& $find $card 'DiskUsageDrive').Count | Should Be 1
        }
    }

    $script:LastScan = $saved.Last; $script:IsScanning = $saved.Scanning; $script:RemoteCheckFacts = $saved.Remote; $script:UI = $saved.UI; $script:DiskUsageDialog = $saved.Dialog
}

Describe 'Disk usage: always available from the Disks tile' {
    $saved = @{ Last = $script:LastScan; Scanning = $script:IsScanning; UI = $script:UI; Demo = $script:DemoMode }
    $script:IsScanning = $false

    It 'the Windows drive, before any scan too; no button in the demo' {
        Get-DiskUsageHeaderDrive -DemoMode $false -SystemDrive 'C:' | Should Be 'C:'
        Get-DiskUsageHeaderDrive -DemoMode $true -SystemDrive 'C:' | Should Be $null
        Get-DiskUsageHeaderDrive -DemoMode $false -SystemDrive '' | Should Be $null
    }
    It 'a click opens the same window as the card, for the Windows drive' {
        $script:DemoMode = $false
        Mock Show-DiskUsageDialog { }
        Open-DiskUsageFromHeader
        Assert-MockCalled Show-DiskUsageDialog -Times 1 -Exactly -Scope It -ParameterFilter { $Drive -eq $env:SystemDrive }
    }
    It 'no window from the demo' {
        $script:DemoMode = $true
        Mock Show-DiskUsageDialog { }
        Open-DiskUsageFromHeader
        Assert-MockCalled Show-DiskUsageDialog -Times 0 -Exactly -Scope It
    }
    It 'the button is wired to it' {
        (Get-Command Register-UiEvents).Definition | Should Match 'DiskUsageHeaderButton\.add_Click\(\{ Invoke-UiAction \{ Open-DiskUsageFromHeader \} \}\)'
    }

    Add-Type -AssemblyName PresentationFramework
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    It 'in the window: shown with no scan, after a local scan and with another PC''s scan on screen; hidden in the demo' {
        $script:DemoMode = $false
        $script:LastScan = $null
        Update-RemoteView
        $script:UI.DiskUsageHeaderButton.Visibility | Should Be 'Visible'
        $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Local -Elevated $true) }
        Update-RemoteView
        $script:UI.DiskUsageHeaderButton.Visibility | Should Be 'Visible'
        $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Remote -TargetHost 'PC-02' -Elevated $true) }
        Update-RemoteView
        $script:UI.DiskUsageHeaderButton.Visibility | Should Be 'Visible'      # the window then shows sizes only
        $script:DemoMode = $true
        $script:LastScan = $null
        Update-RemoteView
        $script:UI.DiskUsageHeaderButton.Visibility | Should Be 'Collapsed'
    }
    It 'the button sits in the header of the Disks tile and says what it does in both languages' {
        $tile = $script:UI.TileDisks
        $parent = $script:UI.DiskUsageHeaderButton
        while ($parent -and $parent -ne $tile) { $parent = [Windows.Media.VisualTreeHelper]::GetParent($parent) }
        $parent | Should Be $tile
        Set-Language -Code 'uk'
        try { Get-Text -Key 'header.diskUsage' | Should Be 'Що займає місце' } finally { Set-Language -Code 'en' }
        Get-Text -Key 'header.diskUsage' | Should Be "What's using space"
    }

    $script:LastScan = $saved.Last; $script:IsScanning = $saved.Scanning; $script:UI = $saved.UI; $script:DemoMode = $saved.Demo
}

Describe 'Disk usage: removing means the program''s own uninstaller, nothing else' {
    It 'no code path deletes, moves or writes a file or folder itself' {
        $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepoRoot 'src\space\DiskUsage.ps1'), [ref]$null, [ref]$null)
        $calls = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() })
        @($calls | Where-Object { $_ -match '^(Remove-|Move-|Rename-|Clear-|Set-Content|Out-File|New-Item|Copy-Item)' }) -join ', ' | Should Be ''
        (Get-Content (Join-Path $script:RepoRoot 'src\space\DiskUsage.ps1') -Raw) | Should Not Match 'DeleteFile|RemoveDirectory|\.Delete\(|\.MoveTo\(|rmdir|rd /s'
    }
    It 'cleaning runs only PC Scanner''s own allowlisted cleanup actions' {
        $text = (Get-Command Invoke-DiskUsageClean).Definition
        $text | Should Match "'Clear-TempFolders'"
        $text | Should Match "'Clear-UserRecycleBin'"
        foreach ($action in 'Clear-TempFolders', 'Clear-UserRecycleBin') { $AllowedActions -contains $action | Should Be $true }
    }
    It 'every action asks first' {
        (Get-Command Invoke-DiskUsageUninstall).Definition | Should Match 'Show-ConfirmDialog[\s\S]*if \(-not \$confirmed\) \{ return \}[\s\S]*Start-Process'
        (Get-Command Invoke-DiskUsageClean).Definition | Should Match 'Show-ConfirmDialog[\s\S]*if \(-not \$confirmed\) \{ return \}[\s\S]*Start-BackgroundJob'
    }
    It 'not a fix: not in the allowlist, not in "Fix all safe issues"' {
        @($script:FixRegistry.Keys | Where-Object { $_ -match 'diskUsage|uninstall' }).Count | Should Be 0
        (Get-Content (Join-Path $script:RepoRoot 'src\fixes\Batch.ps1') -Raw) | Should Not Match 'DiskUsage|Uninstall'
    }
    It 'the log never gets a program name or path' {
        foreach ($name in 'Invoke-DiskUsageUninstall', 'Complete-DiskUsageFactsRead', 'Complete-DiskUsageClean') {
            (Get-Command $name).Definition | Should Not Match 'Write-Log[^\r\n]*\$(Name|Command|parts)'
        }
    }
}

Describe 'Disk usage: the facts travel with the disk check' {
    It 'quick sizes: a real small folder, and a missing one' {
        $folder = Join-Path $TestDrive 'quick'
        New-Item -ItemType Directory -Path "$folder\sub" | Out-Null
        [IO.File]::WriteAllBytes("$folder\a.bin", (New-Object byte[] 1000))
        [IO.File]::WriteAllBytes("$folder\sub\b.bin", (New-Object byte[] 500))
        $size = Measure-FolderQuick -Path $folder
        $size.Bytes | Should Be 1500
        $size.Complete | Should Be $true
        (Measure-FolderQuick -Path "$folder\missing").Exists | Should Be $false
    }
    It 'Get-DiskFacts carries them as Usage (remote and agent scans run the same collector: tests\remote\Agent.Tests.ps1)' {
        (Get-Command Get-DiskFacts).Definition | Should Match '\$facts\.Usage = Get-DiskUsageFacts'
    }
    It 'a size that ran out of time reads "over ..."' {
        Format-QuickSize -Size ([pscustomobject]@{ Exists = $true; Bytes = [long]2GB; Complete = $false }) | Should Be 'over 2 GB'
        Format-QuickSize -Size ([pscustomobject]@{ Exists = $false; Bytes = [long]0; Complete = $false }) | Should Be 'none'
    }
}
