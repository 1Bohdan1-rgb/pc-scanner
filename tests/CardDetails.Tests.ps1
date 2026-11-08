. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Performance.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Hygiene.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\details\CardDetails.Collect.ps1')

# "Show details" on the startup, memory and services cards. Fake data, except for the read of the running programs.

function New-StartupItem {
    param([string]$Name, [bool]$Enabled = $true, [string]$Kind = 'app', [string]$Company = '', [string]$Location = 'HKCU-Run')
    [pscustomobject]@{ Name = $Name; Location = $Location; Enabled = $Enabled; Kind = $Kind; Company = $Company }
}

Describe 'Details: which card gets which button' {
    $cases = @(
        @{ Key = 'perfStartupOK'; Kind = 'startup' }, @{ Key = 'perfStartupMany'; Kind = 'startup' }
        @{ Key = 'perfRamOK'; Kind = 'memory' }, @{ Key = 'perfRamHigh'; Kind = 'memory' }, @{ Key = 'perfRamCritical'; Kind = 'memory' }
        @{ Key = 'hygServicesStopped'; Kind = 'services' }, @{ Key = 'hygServicesOK'; Kind = 'services' }
    )
    foreach ($c in $cases) {
        It "$($c.Key) = $($c.Kind)" { Get-DetailsKind -Result (New-ScanResult -CheckId x -Severity OK -TextKey $c.Key) | Should Be $c.Kind }
    }
    It 'other cards have none' { Get-DetailsKind -Result (New-ScanResult -CheckId x -Severity OK -TextKey 'perfCpuOK') | Should Be $null }
    It 'each list has a collector file that exists, and its command in it' {
        foreach ($kind in 'startup', 'memory', 'services') {
            $text = (Get-DetailsFiles -Kind $kind | ForEach-Object { Test-Path $_ | Should Be $true; Get-Content $_ -Raw }) -join "`n"
            $text | Should Match "function $($script:DetailsKinds[$kind].Command)\b"
        }
    }
    Context 'on the real card' {
        Add-Type -AssemblyName PresentationFramework
        $savedUi = $script:UI
        $script:UI = Import-Xaml -Path $script:Paths.MainXaml
        $script:CardXamlText = Get-Content $script:Paths.CardXaml -Raw -Encoding UTF8
        $find = { param($Card) @($Card.FindName('FixButtons').Children | Where-Object { $_.Tag -is [hashtable] -and $_.Tag.DetailsKind }) }
        It 'a live card has the button, a demo card does not' {
            $live = New-ResultCard -Result (New-ScanResult -Id 'perf-2-ram' -CheckId performance -Severity OK -TextKey perfRamOK -Source Live)
            @(& $find $live)[0].Tag.DetailsKind | Should Be 'memory'
            @(& $find (New-ResultCard -Result (New-ScanResult -Id 'perf-2-ram' -CheckId performance -Severity OK -TextKey perfRamOK -Source Mock))).Count | Should Be 0
        }
        It 'it follows the owner''s permission box, and stays usable while a fix runs' {
            $card = New-ResultCard -Result (New-ScanResult -Id 'perf-2-ram' -CheckId performance -Severity OK -TextKey perfRamOK -Source Live)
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
        It 'the disable-startup and start-service fixes stay on their cards' {
            $script:FixRegistry['disableStartup'].OfferedFor -contains 'perfStartupMany' | Should Be $true
            $script:FixRegistry['startAutoService'].OfferedFor -contains 'hygServicesStopped' | Should Be $true
        }
        $script:UI = $savedUi
    }
}

Describe 'Details: startup list' {
    It 'marks Microsoft and driver items as system' {
        Test-StartupShownAsSystem -Item (New-StartupItem 'OneDrive' -Company 'Microsoft Corporation') | Should Be $true
        Test-StartupShownAsSystem -Item (New-StartupItem 'RtkAudio' -Kind 'system' -Company 'Realtek') | Should Be $true
        Test-StartupShownAsSystem -Item (New-StartupItem 'Spotify' -Company 'Spotify AB') | Should Be $false
        Test-StartupShownAsSystem -Item (New-StartupItem 'NoInfo') | Should Be $false
    }
    It 'the label does not change what the disable fix offers: OneDrive stays offered, a driver item does not' {
        $items = @((New-StartupItem 'OneDrive' -Company 'Microsoft Corporation'), (New-StartupItem 'RtkAudio' -Kind 'system' -Company 'Realtek'))
        @(Get-DisableableStartupItems -Items $items | ForEach-Object Name) -join ',' | Should Be 'OneDrive'
    }
    It 'switched-on first, your own before the system''s, then by name' {
        $items = @(
            (New-StartupItem 'Zed' -Enabled $false)
            (New-StartupItem 'Beta')
            (New-StartupItem 'Alpha' -Company 'Microsoft')
            (New-StartupItem 'Aaa')
        )
        @(Get-SortedStartupDetails -Items $items | ForEach-Object Name) -join ',' | Should Be 'Aaa,Beta,Alpha,Zed'
    }
    It 'every source has a text in both languages' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try { foreach ($id in $script:StartupLocations.Keys) { Get-Text -Key $script:StartupSourceText[$id] | Should Not Match '^details\.' } }
            finally { Set-Language -Code 'en' }
        }
    }
    It 'Task Manager opens with fixed arguments only' {
        $definition = (Get-Command Open-TaskManagerStartup).Definition
        $definition | Should Match "ArgumentList '/0', '/startup'"
        (Get-Command Open-TaskManagerStartup).Parameters.Keys -contains 'Path' | Should Be $false
    }
}

Describe 'Details: Store apps in the startup list' {
    $manifest = {
        param($TaskId = 'Task1', $TaskName = 'My App', $Enabled = 'true', $Publisher = 'Acme Ltd')
        @"
<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10" xmlns:uap5="http://schemas.microsoft.com/appx/manifest/uap/windows10/5">
  <Properties><DisplayName>Package Name</DisplayName><PublisherDisplayName>$Publisher</PublisherDisplayName></Properties>
  <Applications><Application Id="App"><Extensions>
    <uap5:Extension Category="windows.startupTask"><uap5:StartupTask TaskId="$TaskId" Enabled="$Enabled" DisplayName="$TaskName"/></uap5:Extension>
  </Extensions></Application></Applications>
</Package>
"@
    }
    $package = { param($Full, $Text, $Display = 'Registry Name') [pscustomobject]@{ FullName = $Full; Root = 'C:\Program Files\WindowsApps\x'; DisplayName = $Display; Manifest = $Text } }

    It 'the state Windows keeps decides: 2 and 4 on, 0, 1 and 3 off' {
        foreach ($s in 2, 4) { Test-StoreTaskEnabled -State $s -ManifestEnabled $false | Should Be $true }
        foreach ($s in 0, 1, 3) { Test-StoreTaskEnabled -State $s -ManifestEnabled $true | Should Be $false }
    }
    It 'never changed: what the app declares' {
        Test-StoreTaskEnabled -State $null -ManifestEnabled $true | Should Be $true
        Test-StoreTaskEnabled -State $null -ManifestEnabled $false | Should Be $false
    }
    It 'a package name gives its name and family' {
        $parts = Get-StorePackageParts -FullName 'Microsoft.YourPhone_1.26.0_x64__8wekyb3d8bbwe'
        $parts.Name | Should Be 'Microsoft.YourPhone'
        $parts.Family | Should Be 'Microsoft.YourPhone_8wekyb3d8bbwe'
    }
    It 'a manifest gives its task, name, default and publisher; one without a task gives nothing' {
        $task = @(ConvertFrom-StoreManifest -Text (& $manifest))[0]
        $task.TaskId | Should Be 'Task1'
        $task.TaskName | Should Be 'My App'
        $task.Enabled | Should Be $true
        $task.Publisher | Should Be 'Acme Ltd'
        $task.PackageName | Should Be 'Package Name'
        @(ConvertFrom-StoreManifest -Text '<Package><Properties/></Package>').Count | Should Be 0
        @(ConvertFrom-StoreManifest -Text '').Count | Should Be 0
    }
    It 'a resource name becomes what Windows needs; plain text does not' {
        Get-StoreResourceReference -Text 'ms-resource:AppName' -FullName 'F' -PackageName 'P' | Should Be '@{F?ms-resource://P/Resources/AppName}'
        Get-StoreResourceReference -Text 'ms-resource:Resources/Name' -FullName 'F' -PackageName 'P' | Should Be '@{F?ms-resource://P/Resources/Name}'
        Get-StoreResourceReference -Text 'ms-resource:/Strings/Name' -FullName 'F' -PackageName 'P' | Should Be '@{F?ms-resource://P/Strings/Name}'
        Get-StoreResourceReference -Text 'ms-resource://P/Resources/Name' -FullName 'F' -PackageName 'P' | Should Be '@{F?ms-resource://P/Resources/Name}'
        Get-StoreResourceReference -Text 'Telegram Desktop' -FullName 'F' -PackageName 'P' | Should Be $null
        Resolve-StoreText -Text 'Telegram Desktop' -FullName 'F' -PackageName 'P' | Should Be 'Telegram Desktop'
    }
    It 'an item: source Store app, the state from Windows, the publisher; no path in it' {
        $item = @(ConvertTo-StoreStartupItems -Packages @(& $package 'Acme.App_1.0.0.0_x64__abc' (& $manifest)) -States @{ 'Acme.App_abc|Task1' = 0 })[0]
        $item.Name | Should Be 'My App'
        $item.Location | Should Be 'Store-App'
        $item.Enabled | Should Be $false
        $item.Company | Should Be 'Acme Ltd'
        $item.Kind | Should Be 'app'
        @($item.PSObject.Properties.Name | Sort-Object) -join ',' | Should Be 'Company,Enabled,Kind,Location,Name'
    }
    It 'two versions of a package: the task once' {
        $list = @(ConvertTo-StoreStartupItems -Packages @((& $package 'Acme.App_1.0.0.0_x64__abc' (& $manifest)), (& $package 'Acme.App_2.0.0.0_x64__abc' (& $manifest))) -States @{})
        $list.Count | Should Be 1
    }
    It 'one package with several tasks: all of them' {
        $text = (& $manifest) -replace '(<uap5:Extension .*?</uap5:Extension>)', '$1<uap5:Extension Category="windows.startupTask"><uap5:StartupTask TaskId="Task2" Enabled="false" DisplayName="Second"/></uap5:Extension>'
        @(ConvertTo-StoreStartupItems -Packages @(& $package 'Acme.App_1.0.0.0_x64__abc' $text) -States @{} | ForEach-Object Name) -join ',' | Should Be 'My App,Second'
    }
    It 'a state without a readable manifest: listed under the package name, with that state' {
        $item = @(ConvertTo-StoreStartupItems -Packages @(& $package 'Acme.Hub_1.0.0.0_neutral__abc' $null 'Acme Hub') -States @{ 'Acme.Hub_abc|Web' = 2 })[0]
        $item.Name | Should Be 'Acme Hub'
        $item.Enabled | Should Be $true
    }
    It 'no manifest, but Microsoft''s publisher ID in the package name: the publisher is known, and it is shown as system' {
        (Get-StorePackageParts -FullName 'Microsoft.Hub_1.0_neutral__8wekyb3d8bbwe').Publisher | Should Be 'Microsoft Corporation'
        (Get-StorePackageParts -FullName 'Acme.App_1.0_x64__abc').Publisher | Should Be ''
        $item = @(ConvertTo-StoreStartupItems -Packages @(& $package 'Microsoft.Hub_1.0_neutral__8wekyb3d8bbwe' $null 'Copilot') -States @{ 'Microsoft.Hub_8wekyb3d8bbwe|Web' = 2 })[0]
        $item.Company | Should Be 'Microsoft Corporation'
        Test-StartupShownAsSystem -Item $item | Should Be $true
    }
    It 'a state whose package is gone is a leftover, not a program' {
        @(ConvertTo-StoreStartupItems -Packages @() -States @{ 'Gone.App_abc|Task' = 2 }).Count | Should Be 0
    }
    It 'a package name that cannot be looked up never shows "ms-resource"' {
        $text = & $manifest -TaskName 'ms-resource:AppName'
        $none = { param($Text, $FullName, $PackageName) if ($Text -like 'ms-resource:*') { $null } else { $Text } }
        (@(ConvertTo-StoreStartupItems -Packages @(& $package 'Acme.App_1.0.0.0_x64__abc' $text) -States @{} -Resolve $none))[0].Name | Should Be 'Package Name'
        $both = ($text -replace '<DisplayName>Package Name', '<DisplayName>ms-resource:Other')
        (@(ConvertTo-StoreStartupItems -Packages @(& $package 'Acme.App_1.0.0.0_x64__abc' $both) -States @{} -Resolve $none))[0].Name | Should Be 'App'
    }
    It 'Microsoft and driver publishers are shown as system' {
        foreach ($publisher in 'Microsoft Corporation', 'INTEL CORP', 'MICRO-STAR INTERNATIONAL CO., LTD') {
            $item = @(ConvertTo-StoreStartupItems -Packages @(& $package 'Acme.App_1.0.0.0_x64__abc' (& $manifest -Publisher $publisher)) -States @{})[0]
            Test-StartupShownAsSystem -Item $item | Should Be $true
        }
        Test-StartupShownAsSystem -Item @(ConvertTo-StoreStartupItems -Packages @(& $package 'Acme.App_1.0.0.0_x64__abc' (& $manifest)) -States @{})[0] | Should Be $false
    }
    It 'the disable fix never offers a Store app: its switch is elsewhere' {
        $items = @((New-StartupItem 'Steam'), (New-StartupItem 'Telegram Desktop' -Location 'Store-App'))
        @(Get-DisableableStartupItems -Items $items | ForEach-Object Name) -join ',' | Should Be 'Steam'
    }
    It 'the source has a text in both languages, and the note no longer says Store apps are missing' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                Get-Text -Key $script:StartupSourceText['Store-App'] | Should Not Match '^details\.'
                Get-Text -Key 'details.startup.note' | Should Not Match 'not listed|немає:'
            }
            finally { Set-Language -Code 'en' }
        }
        Set-Language -Code 'en'
        Get-Text -Key $script:StartupSourceText['Store-App'] | Should Be 'Store app'
    }
    It 'read-only, and the real read on this PC gives names only' {
        (Get-Command Get-StoreStartupItems).Definition | Should Not Match 'Set-Item|New-Item|Remove-|Set-Content'
        foreach ($item in @(Get-StoreStartupItems)) {
            $item.Name | Should Not Match '[\\/]|^ms-resource'
            [string]$item.Company | Should Not Match '[\\/]|^ms-resource'
            $item.Location | Should Be 'Store-App'
        }
    }
}

Describe 'Details: memory and processor lists' {
    $fake = @(
        [pscustomobject]@{ ProcessName = 'chrome'; WorkingSet64 = 500MB }, [pscustomobject]@{ ProcessName = 'chrome'; WorkingSet64 = 700MB }
        [pscustomobject]@{ ProcessName = 'code'; WorkingSet64 = 900MB }, [pscustomobject]@{ ProcessName = 'idle-ish'; WorkingSet64 = 9MB }
    )
    It 'a program''s processes are added together, biggest first, with how many' {
        $top = @(Select-TopMemoryPrograms -Processes $fake -Count 15)
        $top[0].Name | Should Be 'chrome'
        $top[0].MB | Should Be 1200
        $top[0].Count | Should Be 2
        $top[1].Name | Should Be 'code'
        $top[2].MB | Should Be 9
    }
    It 'sizes are compared as numbers' {
        $list = @([pscustomobject]@{ ProcessName = 'nine'; WorkingSet64 = 9MB }, [pscustomobject]@{ ProcessName = 'hundred'; WorkingSet64 = 100MB })
        (Select-TopMemoryPrograms -Processes $list -Count 2)[0].Name | Should Be 'hundred'
    }
    It 'at most the top 15' {
        $many = @(1..40 | ForEach-Object { [pscustomobject]@{ ProcessName = "p$_"; WorkingSet64 = $_ * 1MB } })
        $top = @(Select-TopMemoryPrograms -Processes $many -Count 15)
        $top.Count | Should Be 15
        $top[0].Name | Should Be 'p40'
    }
    $before = @{ 1 = @{ Name = 'busy'; Cpu = 10.0 }; 2 = @{ Name = 'busy'; Cpu = 1.0 }; 3 = @{ Name = 'calm'; Cpu = 5.0 }; 4 = @{ Name = 'still'; Cpu = 7.0 }; 5 = @{ Name = 'Idle'; Cpu = 1.0 } }
    $after = @{ 1 = @{ Name = 'busy'; Cpu = 12.0 }; 2 = @{ Name = 'busy'; Cpu = 2.0 }; 3 = @{ Name = 'calm'; Cpu = 5.5 }; 4 = @{ Name = 'still'; Cpu = 7.0 }; 5 = @{ Name = 'Idle'; Cpu = 50.0 }; 6 = @{ Name = 'new'; Cpu = 99.0 } }
    It 'CPU is the share of the whole processor over the measured time, biggest first' {
        $top = @(Select-TopCpuPrograms -Before $before -After $after -Seconds 5 -Cores 2 -Count 10)
        $top[0].Name | Should Be 'busy'
        $top[0].Percent | Should Be 30       # 3 s of 10 core-seconds
        $top[1].Name | Should Be 'calm'
        $top[1].Percent | Should Be 5
    }
    It 'leaves out Idle, what used nothing, and what started after the first reading' {
        $names = @(Select-TopCpuPrograms -Before $before -After $after -Seconds 5 -Cores 2 -Count 10 | ForEach-Object Name)
        $names -contains 'Idle' | Should Be $false
        $names -contains 'still' | Should Be $false
        $names -contains 'new' | Should Be $false
    }
    It 'the real read returns names and numbers only: 15 and 10 at most, and nothing that looks like a path' {
        $data = Get-ProcessDetails -Seconds 1
        @($data.Memory).Count | Should BeGreaterThan 0
        @($data.Memory).Count -le 15 | Should Be $true
        @($data.Cpu).Count -le 10 | Should Be $true
        foreach ($row in @($data.Memory)) { @($row.PSObject.Properties.Name | Sort-Object) -join ',' | Should Be 'Count,MB,Name' }
        foreach ($row in @($data.Cpu)) { @($row.PSObject.Properties.Name | Sort-Object) -join ',' | Should Be 'Name,Percent' }
        foreach ($row in @($data.Memory) + @($data.Cpu)) { $row.Name | Should Not Match '[\\/]' }
    }
    It 'the card''s own top 5 still works from the same functions' {
        (Get-Command Get-PerformanceFacts).Definition | Should Match 'Select-TopMemoryPrograms'
        (Get-Command Get-PerformanceFacts).Definition | Should Match 'Select-TopCpuPrograms'
    }
}

Describe 'Details: services list' {
    $raw = @(
        [pscustomobject]@{ Name = 'VpnAgent'; DisplayName = 'VPN Agent'; Delayed = $false; Trigger = $false; ExitCode = 1067 }
        [pscustomobject]@{ Name = 'edgeupdate'; DisplayName = 'Edge Update'; Delayed = $true; Trigger = $false; ExitCode = 0 }
        [pscustomobject]@{ Name = 'TrkWks'; DisplayName = 'Tracking'; Delayed = $false; Trigger = $true; ExitCode = 0 }
        [pscustomobject]@{ Name = 'GoogleUpdaterService1'; DisplayName = 'Google Updater'; Delayed = $false; Trigger = $false; ExitCode = 0 }
    )
    It 'every service with its start type; the same ones count as on the card' {
        $rows = @(ConvertTo-ServiceDetails -Services $raw)
        $rows.Count | Should Be 4
        ($rows | Where-Object Name -eq 'VpnAgent').StartType | Should Be 'auto'
        ($rows | Where-Object Name -eq 'edgeupdate').StartType | Should Be 'delayed'
        ($rows | Where-Object Name -eq 'TrkWks').StartType | Should Be 'trigger'
        @($rows | Where-Object { -not $_.Normal } | ForEach-Object Name) -join ',' | Should Be 'VpnAgent'
        @((Select-StoppedServices -Services $raw).Stopped | ForEach-Object Name) -join ',' | Should Be 'VpnAgent'
    }
    It 'only names, the start type and the state leave the collector' {
        foreach ($row in @(ConvertTo-ServiceDetails -Services $raw)) {
            @($row.PSObject.Properties.Name | Sort-Object) -join ',' | Should Be 'DisplayName,Name,Normal,StartType'
        }
        (Get-Command Get-StoppedAutoServices).Definition | Should Not Match 'PathName|StartName'
    }
    It 'the ones to look at come first, then by display name' {
        @(Get-SortedServiceDetails -Services @(ConvertTo-ServiceDetails -Services $raw) | ForEach-Object Name) -join ',' | Should Be 'VpnAgent,edgeupdate,GoogleUpdaterService1,TrkWks'
    }
    It 'every start type has a text in both languages' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try { foreach ($type in 'auto', 'delayed', 'trigger') { Get-Text -Key "details.services.start.$type" | Should Not Match '^details\.' } }
            finally { Set-Language -Code 'en' }
        }
    }
}

Describe 'Details: privacy' {
    It 'a name that holds a path keeps only its last part; a shortcut loses .lnk' {
        Get-SafeDetailName -Name 'C:\Users\someone\AppData\tool.exe' -UserName 'someone' | Should Be 'tool.exe'
        Get-SafeDetailName -Name 'My Tool.lnk' -UserName 'someone' | Should Be 'My Tool'
        Get-SafeDetailName -Name 'Spotify' -UserName 'someone' | Should Be 'Spotify'
    }
    It 'the user name does not show, whatever its case; a name with special characters is safe' {
        Get-SafeDetailName -Name 'Backup of SOMEONE' -UserName 'someone' | Should Be 'Backup of <user>'
        Get-SafeDetailName -Name 'Tool (x)' -UserName 'a.b+c' | Should Be 'Tool (x)'
        Get-SafeDetailName -Name 'a.b+c tool' -UserName 'a.b+c' | Should Be '<user> tool'
    }
    It 'no code reads a command line or a path to show it' {
        foreach ($name in 'CardDetails.ps1', 'CardDetails.Collect.ps1') {
            $text = (Get-Content (Join-Path $script:RepoRoot "src\details\$name") -Raw) -replace '(?m)^\s*#.*$', '' -replace '(?s)<#.*?#>', ''
            $text | Should Not Match 'CommandLine|\.Path\b|MainModule|ExecutablePath|Win32_Process'
        }
    }
    It 'read-only: no code path changes anything' {
        foreach ($name in 'CardDetails.ps1', 'CardDetails.Collect.ps1') {
            $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $script:RepoRoot "src\details\$name"), [ref]$null, [ref]$null)
            $calls = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() }
            @($calls | Where-Object { $_ -match '^(Stop-|Start-Service|Restart-|Set-(Service|Item|Content|StartupItemState|MpPreference)|Remove-|Disable-|Enable-|Clear-|Move-|Rename-|New-Item|Out-File)' }) -join ', ' | Should Be ''
        }
    }
    It 'nothing goes to the ticket or the HTML report' {
        (Get-Command Get-TicketSummary).Definition | Should Not Match 'DetailsDialog|Details\b|CardDetails'
        (Get-Command New-HtmlReportBody).Definition | Should Not Match 'DetailsDialog|CardDetails'
    }
    It 'the log gets the kind and a count, nothing from the list' {
        (Get-Command Complete-CardDetails).Definition | Should Match 'Details \$\(\$Context\.Kind\): \$count listed'
        (Get-Command Complete-CardDetails).Definition | Should Not Match 'Write-Log[^\r\n]*\.Name'
    }
}

Describe 'Details: both languages' {
    It 'captions and notes exist in both' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($kind in 'startup', 'memory', 'services') {
                    foreach ($key in "details.$kind.button", "details.$kind.title", "details.$kind.reading", "details.$kind.summary") { Get-Text -Key $key | Should Not Be $key }
                }
            }
            finally { Set-Language -Code 'en' }
        }
    }
}
