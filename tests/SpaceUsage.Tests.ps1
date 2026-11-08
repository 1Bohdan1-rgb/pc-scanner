. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\space\SpaceUsage.Collect.ps1')

# "What's using space": the biggest folders of a drive. Fake folders, except for one small real tree in $TestDrive.

function New-Folder {
    param([string]$Name, [double]$GB = 0, [object[]]$Children = @(), [double]$OwnGB = 0)
    $bytes = [long]($GB * 1GB)
    if ($Children.Count -and -not $GB) { foreach ($c in $Children) { $bytes += [long]$c.Bytes }; $bytes += [long]($OwnGB * 1GB) }
    [pscustomobject]@{ Name = $Name; Bytes = $bytes; OwnBytes = [long]($OwnGB * 1GB); Children = @($Children); Parent = $null }
}

Describe 'Space: the list is sorted by size' {
    It 'biggest first, whatever order they were found in' {
        $root = New-Folder 'C:\' -Children @((New-Folder 'small' 1), (New-Folder 'big' 300), (New-Folder 'middle' 40))
        @(Get-TopFolders -Node $root | ForEach-Object Name) -join ',' | Should Be 'big,middle,small'
    }
    It 'sizes are compared as numbers, not as text' {
        $root = New-Folder 'C:\' -Children @((New-Folder 'nine' 9), (New-Folder 'hundred' 100))
        (Get-TopFolders -Node $root)[0].Name | Should Be 'hundred'
    }
    It 'at most 10' {
        $root = New-Folder 'C:\' -Children @(1..25 | ForEach-Object { New-Folder "f$_" $_ })
        $top = @(Get-TopFolders -Node $root)
        $top.Count | Should Be 10
        $top[0].Name | Should Be 'f25'
        $top[9].Name | Should Be 'f16'
    }
    It 'the same size stays in name order, so the list does not jump' {
        $root = New-Folder 'C:\' -Children @((New-Folder 'b' 5), (New-Folder 'a' 5), (New-Folder 'c' 5))
        @(Get-TopFolders -Node $root | ForEach-Object Name) -join ',' | Should Be 'a,b,c'
    }
    It 'a folder without sub-folders gives an empty list' {
        @(Get-TopFolders -Node (New-Folder 'empty' 1)).Count | Should Be 0
    }
    It 'says what the list leaves out: other folders and the files directly here' {
        $root = New-Folder 'C:\' -OwnGB 2 -Children @(1..12 | ForEach-Object { New-Folder "f$_" $_ })
        $rest = Get-SpaceRest -Node $root
        $rest.OtherCount | Should Be 2
        $rest.OtherBytes | Should Be ([long]3GB)
        $rest.OwnBytes | Should Be ([long]2GB)
    }
}

Describe 'Space: generic names only in the ticket and the report' {
    $tree = New-Folder 'C:\' -OwnGB 16 -Children @(
        (New-Folder 'Windows' 30)
        (New-Folder 'Program Files (x86)' -OwnGB 5 -Children @((New-Folder 'Steam' 64), (New-Folder 'Secret Client App' 1)))
        (New-Folder 'Users' -Children @(
                (New-Folder 'bohdan.zvaric' -OwnGB 1 -Children @(
                        (New-Folder 'Downloads' 20), (New-Folder 'AppData' 12), (New-Folder 'OneDrive - Contoso Ltd' 9), (New-Folder 'Клієнт Іваненко' 7)
                    ))
            ))
        (New-Folder 'Smith Divorce Papers' 3)
        (New-Folder 'Games' 10)
    )
    $savedResults = $script:SpaceResults
    $script:SpaceResults = @{ 'C:' = [pscustomobject]@{ Root = $tree; Skipped = 4 } }

    It 'the example from the request: "Games folder: 64 GB", found inside Program Files and added up' {
        $items = @(Get-SpaceSummaryItems -Root $tree)
        ($items | Where-Object Kind -eq 'games').Bytes | Should Be ([long]74GB)
        ($items | Where-Object Kind -eq 'programs').Bytes | Should Be ([long]6GB)     # without Steam
        @(Get-SpaceTicketLines) -join "`n" | Should Match 'Games folder: 74 GB'
    }
    foreach ($code in 'en', 'uk') {
        It "${code}: no real name reaches the ticket lines" {
            Set-Language -Code $code
            try {
                $text = @(Get-SpaceTicketLines) -join "`n"
                $text | Should Not Match 'bohdan|zvaric|Contoso|Smith|Divorce|Secret|Іваненко|Users\\|C:\\'
                $text | Should Match 'C:'         # the drive letter is fine
            }
            finally { Set-Language -Code 'en' }
        }
        It "${code}: every kind has a generic name" {
            Set-Language -Code $code
            try { foreach ($item in @(Get-SpaceSummaryItems -Root $tree)) { Get-Text -Key "space.kind.$($item.Kind)" | Should Not Match '^space\.' } }
            finally { Set-Language -Code 'en' }
        }
    }
    It 'unknown folders become "other", a personal one in a profile too' {
        Get-FolderKind -Name 'Smith Divorce Papers' | Should Be 'other'
        (@(Get-SpaceSummaryItems -Root $tree) | Where-Object Kind -eq 'other').Bytes | Should Be ([long]3GB)
        (@(Get-SpaceSummaryItems -Root $tree) | Where-Object Kind -eq 'profileOther').Bytes | Should Be ([long]8GB)  # 7 GB folder + 1 GB files in the profile
    }
    It 'OneDrive with the organisation in its name is just OneDrive' {
        Get-FolderKind -Name 'OneDrive - Contoso Ltd' | Should Be 'onedrive'
    }
    It 'nothing is lost: the items add up to the whole drive' {
        $sum = [long]0
        foreach ($item in @(Get-SpaceSummaryItems -Root $tree -Count 50)) { $sum += $item.Bytes }
        $sum | Should Be $tree.Bytes
    }
    It 'the HTML report and the ticket use the summary; a report with the fake names stays clean' {
        (Get-Command New-HtmlReportBody).Definition | Should Match 'Get-SpaceSummary'
        (Get-Command Get-TicketSummary).Definition | Should Match 'Get-SpaceTicketLines'
        $html = New-HtmlReport -Language 'en'
        $html | Should Match 'Games folder'
        $html | Should Not Match 'bohdan|zvaric|Contoso|Smith|Divorce|Secret Client'
    }
    It 'the ticket text as a whole stays clean' {
        $text = Get-TicketSummary
        $text | Should Match 'Games folder'
        $text | Should Not Match 'bohdan|zvaric|Contoso|Smith|Divorce|Secret Client'
    }
    It 'no ticket or report part when no drive was read' {
        $script:SpaceResults = @{}
        @(Get-SpaceTicketLines).Count | Should Be 0
        $script:SpaceResults = @{ 'C:' = [pscustomobject]@{ Root = $tree; Skipped = 4 } }
    }
    It 'the log gets no path: errors lose them' {
        Hide-SpacePaths -Text 'Cannot compile C:\Users\bohdan.zvaric\AppData\Local\Temp\x.cs now' | Should Be 'Cannot compile <path> now'
    }
    $script:SpaceResults = $savedResults
}

Describe 'Space: read-only' {
    It 'no code path can delete, move or write anything' {
        foreach ($name in 'SpaceUsage.ps1', 'SpaceUsage.Collect.ps1') {
            $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepoRoot "src\space\$name"), [ref]$null, [ref]$null)
            $calls = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() }
            @($calls | Where-Object { $_ -match '^(Remove|Move|Rename|Clear|Set-Content|Out-File|New-Item|Copy-Item)' }) -join ', ' | Should Be ''
        }
        $text = (Get-Content (Join-Path $script:RepoRoot 'src\space\SpaceUsage.Collect.ps1') -Raw) + (Get-Content (Join-Path $script:RepoRoot 'src\space\SpaceUsage.ps1') -Raw)
        $text | Should Not Match 'DeleteFile|RemoveDirectory|MoveFile|\.Delete\(|\.MoveTo\('
    }
    It 'the window has no delete button' {
        (Get-Content $script:Paths.SpaceXaml -Raw) -replace '(?s)<!--.*?-->', '' | Should Not Match 'Delete|Clean'
    }
    It 'it is not a fix: not in the allowlist, not in "Fix all safe issues"' {
        $script:FixRegistry.Keys -contains 'spaceUsage' | Should Be $false
    }
    It 'opens only a folder that exists, on the scanned drive' {
        Test-SpaceOpenPath -Path $env:windir -Drive $env:SystemDrive | Should Be $true
        Test-SpaceOpenPath -Path "$env:windir\no-such-folder-here" -Drive $env:SystemDrive | Should Be $false
        Test-SpaceOpenPath -Path $env:windir -Drive 'Q:' | Should Be $false
        Test-SpaceOpenPath -Path "$env:windir`" /select,`"x" -Drive $env:SystemDrive | Should Be $false
        Test-SpaceOpenPath -Path '' -Drive $env:SystemDrive | Should Be $false
    }
    It 'offered on the free-space cards of real data drives only' {
        Test-SpaceOffered -Result (New-ScanResult -CheckId disk -Severity OK -TextKey diskSpaceOK -TextArgs @{ drive = 'C:' }) | Should Be $true
        Test-SpaceOffered -Result (New-ScanResult -CheckId disk -Severity Critical -TextKey diskSpaceCritical -TextArgs @{ drive = 'D:' }) | Should Be $true
        Test-SpaceOffered -Result (New-ScanResult -CheckId disk -Severity Info -TextKey diskSpaceOther -TextArgs @{ drive = 'G:' }) | Should Be $false
        Test-SpaceOffered -Result (New-ScanResult -CheckId disk -Severity OK -TextKey diskHealthOK -TextArgs @{ drive = 'C:' }) | Should Be $false
    }
}

Describe 'Space: the real walk, on a small folder tree' {
    $root = Join-Path $TestDrive 'tree'
    New-Item -ItemType Directory -Path "$root\big\deep\deeper", "$root\small", "$root\empty", "$TestDrive\outside" | Out-Null
    [IO.File]::WriteAllBytes("$root\big\deep\deeper\a.bin", (New-Object byte[] 3000))
    [IO.File]::WriteAllBytes("$root\big\b.bin", (New-Object byte[] 2000))
    [IO.File]::WriteAllBytes("$root\small\c.bin", (New-Object byte[] 100))
    [IO.File]::WriteAllBytes("$root\own.bin", (New-Object byte[] 50))
    [IO.File]::WriteAllBytes("$TestDrive\outside\never.bin", (New-Object byte[] 999999))
    cmd.exe /c mklink /J "$root\link" "$TestDrive\outside" | Out-Null
    $progress = [hashtable]::Synchronized(@{ Scanner = $null; CancelRequested = $false })
    $scan = Get-FolderSizeTree -Root $root -State $progress

    It 'adds every level up to the top' {
        $scan.Root.Bytes | Should Be 5150
        $scan.Root.OwnBytes | Should Be 50
        $big = @($scan.Root.Children | Where-Object Name -eq 'big')[0]
        $big.Bytes | Should Be 5000
        $big.OwnBytes | Should Be 2000
    }
    It 'never follows a junction' {
        @($scan.Root.Children | ForEach-Object Name) -notcontains 'link' | Should Be $true
        $scan.Links | Should Be 1
        $scan.Root.Bytes | Should BeLessThan 999999
    }
    It 'counts files and folders; sorts them, drills down and knows full paths' {
        $scan.Files | Should Be 4
        $scan.Folders | Should Be 6
        $scan.Skipped | Should Be 0
        $top = @(Get-TopFolders -Node $scan.Root)
        $top[0].Name | Should Be 'big'
        $top[1].Name | Should Be 'small'
        $top[2].Name | Should Be 'empty'
        @(Get-TopFolders -Node $top[0])[0].FullPath | Should Be "$root\big\deep"
    }
    It 'a folder that cannot be read is counted as skipped, and the walk goes on' {
        $missing = Get-FolderSizeTree -Root "$root\no-access\<bad>" -State ([hashtable]::Synchronized(@{ Scanner = $null; CancelRequested = $false }))
        $missing.Skipped | Should Be 1
        $missing.Root.Skipped | Should Be $true
    }
    It 'cancelling ends the walk and marks the result' {
        $cancel = [hashtable]::Synchronized(@{ Scanner = $null; CancelRequested = $true })
        (Get-FolderSizeTree -Root $root -State $cancel).Cancelled | Should Be $true
    }
    cmd.exe /c rmdir "$root\link" | Out-Null
}

Describe 'Space: sizes in plain words' {
    It 'GB, MB and KB, in the language of the window' {
        Format-SpaceSize -Bytes 64.2GB | Should Be '64.2 GB'
        Format-SpaceSize -Bytes 512MB | Should Be '512 MB'
        Format-SpaceSize -Bytes 2048 | Should Be '2 KB'
        Set-Language -Code 'uk'
        try { Format-SpaceSize -Bytes 64.2GB | Should Be '64,2 ГБ' } finally { Set-Language -Code 'en' }
    }
}

Describe 'Space: the card button' {
    Add-Type -AssemblyName PresentationFramework
    $savedUi = $script:UI
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
    $find = { param($Card) @($Card.FindName('FixButtons').Children | Where-Object { $_.Tag -is [hashtable] -and $_.Tag.SpaceDrive }) }

    It 'a live disk card has it, with its drive; other cards and demo cards do not' {
        $card = New-ResultCard -Result (New-ScanResult -Id 'disk-space-C' -CheckId disk -Severity OK -TextKey diskSpaceOK -TextArgs @{ drive = 'C:' } -Source Live)
        @(& $find $card)[0].Tag.SpaceDrive | Should Be 'C:'
        $card.FindName('FixRow').Visibility | Should Not Be 'Collapsed'
        @(& $find (New-ResultCard -Result (New-ScanResult -CheckId disk -Severity OK -TextKey diskHealthOK -TextArgs @{ drive = 'C:' } -Source Live))).Count | Should Be 0
        @(& $find (New-ResultCard -Result (New-ScanResult -CheckId disk -Severity OK -TextKey diskSpaceOK -TextArgs @{ drive = 'C:' } -Source Mock))).Count | Should Be 0
    }
    It 'follows the owner''s permission box, like the other buttons, but stays usable while a fix runs' {
        $card = New-ResultCard -Result (New-ScanResult -Id 'disk-space-C' -CheckId disk -Severity OK -TextKey diskSpaceOK -TextArgs @{ drive = 'C:' } -Source Live)
        [void]$script:UI.ResultsPanel.Children.Add($card)
        $button = @(& $find $card)[0]
        $script:UI.PermissionCheck.IsChecked = $false
        Update-FixButtonsEnabled
        $button.IsEnabled | Should Be $false
        $script:UI.PermissionCheck.IsChecked = $true
        $script:FixInProgress = $true
        Update-FixButtonsEnabled
        $button.IsEnabled | Should Be $true
        $script:FixInProgress = $false
        $script:UI.ResultsPanel.Children.Clear()
    }
    $script:UI = $savedUi
}
