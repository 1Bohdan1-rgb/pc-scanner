. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Office.Collect.ps1')

$script:CurrentChannel = '492350f6-3a01-4f97-b9c0-c7c6ddf67d60'
$script:BetaChannel = '5440fd1f-7ecb-4221-8110-145efaa6372f'

function New-OfficeFacts {
    param(
        [bool]$Office = $true, [string]$ChannelId = $script:CurrentChannel, [string]$PolicyBranch, [bool]$ClickToRun = $true,
        [bool]$Outlook = $true, [bool]$NewOutlook = $false, [int]$Profiles = 1, [object[]]$DataFiles = @([pscustomobject]@{ Kind = 'ost'; Bytes = 2GB }),
        [string[]]$Disabled = @(), [bool]$SafeMode = $false,
        [bool]$NewTeams = $true, [bool]$ClassicTeams = $false, [long]$NewCache = 300MB, [long]$ClassicCache = 0,
        [int]$Credentials = 3, [hashtable]$Errors = @{}
    )
    [pscustomobject]@{
        Office  = $(if ($Office) {
                [pscustomobject]@{ Installed = $true; ClickToRun = $ClickToRun; Version = '16.0.19029.20208'; Platform = 'x64'; Products = @('O365ProPlusRetail')
                    ChannelId = $ChannelId; PolicyBranch = $PolicyBranch; UpdatesEnabled = $true }
            }
            else { [pscustomobject]@{ Installed = $false; ClickToRun = $false } })
        Outlook = [pscustomobject]@{ Installed = $Outlook; NewOutlook = $NewOutlook; ProfileCount = $Profiles; DataFiles = $DataFiles; DisabledAddins = $Disabled; Running = $SafeMode; SafeMode = $SafeMode }
        Teams   = [pscustomobject]@{ New = $NewTeams; NewVersion = $(if ($NewTeams) { '25275.2601.4002.2815' }); Classic = $ClassicTeams; NewCacheBytes = $NewCache; ClassicCacheBytes = $ClassicCache }
        CredentialCount = $Credentials
        Errors  = $Errors
    }
}
function Get-Off { param($Facts, $Id) Get-Card (ConvertTo-OfficeResults -Facts $Facts) $Id }

Describe 'Office: Microsoft 365 / Office' {
    It 'installed = OK with version and channel name' {
        $card = Get-Off (New-OfficeFacts) 'off-1-office'
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'summary' | Should Be 'Version 16.0.19029.20208 · Current Channel'
        Get-ResultText $card 'title' | Should Be 'Microsoft 365 Apps for enterprise is installed'
    }
    It 'not installed = Info, not an error' { (Get-Off (New-OfficeFacts -Office $false) 'off-1-office').Severity | Should Be 'Info' }
    It 'Work PC on the Beta channel = Warning' { (Get-Off (New-OfficeFacts -ChannelId $script:BetaChannel) 'off-1-office').Severity | Should Be 'Warning' }
    It 'Home PC on the Beta channel = OK (profile)' {
        $script:Profile = 'home'
        try { (Get-Off (New-OfficeFacts -ChannelId $script:BetaChannel) 'off-1-office').Severity | Should Be 'OK' }
        finally { $script:Profile = 'work' }
    }
    It 'a company policy decides the channel before the installed setting' {
        Get-OfficeChannel -Office ([pscustomobject]@{ ChannelId = $script:CurrentChannel; PolicyBranch = 'MonthlyEnterprise' }) | Should Be 'monthlyEnterprise'
        (Get-Off (New-OfficeFacts -PolicyBranch 'FirstReleaseCurrent') 'off-1-office').Severity | Should Be 'Warning'
    }
    It 'an unknown channel GUID is named "unknown channel", never shown as a GUID' {
        $card = Get-Off (New-OfficeFacts -ChannelId '11111111-2222-3333-4444-555555555555') 'off-1-office'
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'details' | Should Match 'unknown channel'
        Get-ResultText $card 'details' | Should Not Match '11111111'
    }
    It 'MSI Office = OK, channel "MSI installation"' { Get-ResultText (Get-Off (New-OfficeFacts -ClickToRun $false) 'off-1-office') 'summary' | Should Match 'MSI' }
    It 'the Office check is re-rated on a profile switch' { @($script:CheckRegistry | Where-Object { $_.Id -eq 'office' })[0].ProfileAware | Should Be $true }
}

Describe 'Office: Outlook profiles, data files, add-ins' {
    It 'Outlook not installed = one Info card, no data file / add-in cards' {
        $results = @(ConvertTo-OfficeResults -Facts (New-OfficeFacts -Outlook $false -NewOutlook $true))
        (Get-Card $results 'off-2-outlook').Severity | Should Be 'Info'
        Get-ResultText (Get-Card $results 'off-2-outlook') 'summary' | Should Be 'The new Outlook app is installed.'
        @($results | Where-Object { $_.Id -in 'off-3-datafiles', 'off-4-addins' }).Count | Should Be 0
    }
    It 'no mail profile = Info' { (Get-Off (New-OfficeFacts -Profiles 0) 'off-2-outlook').Severity | Should Be 'Info' }
    It '2 profiles = OK, only the number is shown' {
        $card = Get-Off (New-OfficeFacts -Profiles 2) 'off-2-outlook'
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'title' | Should Be 'Outlook: 2 mail profile(s)'
    }
    $cases = @(
        @{ Name = 'OST 45 GB = Warning (near the 50 GB limit)'; Files = @([pscustomobject]@{ Kind = 'ost'; Bytes = 45GB }); Expected = 'Warning' }
        @{ Name = 'OST 39 GB + PST 2 GB = OK'; Files = @([pscustomobject]@{ Kind = 'ost'; Bytes = 39GB }, [pscustomobject]@{ Kind = 'pst'; Bytes = 2GB }); Expected = 'OK' }
        @{ Name = 'exactly 40 GB = OK (only larger warns)'; Files = @([pscustomobject]@{ Kind = 'pst'; Bytes = 40GB }); Expected = 'OK' }
        @{ Name = 'no data file = Info'; Files = @(); Expected = 'Info' }
    )
    foreach ($c in $cases) {
        It $c.Name { (Get-Off (New-OfficeFacts -DataFiles $c.Files) 'off-3-datafiles').Severity | Should Be $c.Expected }
    }
    It 'the limit comes from thresholds.json (office.dataFileWarningGB = 40)' { Get-Threshold 'office.dataFileWarningGB' | Should Be 40 }
    It 'data files are listed by type and size only, largest first, sizes in the UI language' {
        $card = Get-Off (New-OfficeFacts -DataFiles @([pscustomobject]@{ Kind = 'pst'; Bytes = 80MB }, [pscustomobject]@{ Kind = 'ost'; Bytes = 45.5GB })) 'off-3-datafiles'
        Get-ResultText $card 'summary' | Should Be 'OST 45.5 GB, PST 80 MB'
        Set-Language -Code 'uk'
        try { Get-ResultText $card 'summary' | Should Be 'OST 45,5 ГБ, PST 80 МБ' } finally { Set-Language -Code 'en' }
    }
    It 'add-ins Outlook disabled = Info with their names, and "Start Outlook in safe mode" is offered' {
        $card = Get-Off (New-OfficeFacts -Disabled @('Contoso CRM Add-in', 'PDF Toolbar')) 'off-4-addins'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'summary' | Should Be 'Contoso CRM Add-in, PDF Toolbar'
        @(Get-OfferedFixes -Result $card | ForEach-Object Id) -contains 'outlookSafeMode' | Should Be $true
    }
    It 'Outlook running in safe mode = Info' { (Get-Off (New-OfficeFacts -SafeMode $true) 'off-4-addins').TextKey | Should Be 'offSafeMode' }
    It 'nothing disabled = OK' { (Get-Off (New-OfficeFacts) 'off-4-addins').Severity | Should Be 'OK' }
}

Describe 'Office: reading Outlook''s disabled add-ins (Resiliency\DisabledItems)' {
    function New-DisabledItem { param([string]$Path, [string]$Name)
        $p = [Text.Encoding]::Unicode.GetBytes($Path + [char]0); $n = [Text.Encoding]::Unicode.GetBytes($Name + [char]0)
        [byte[]]([BitConverter]::GetBytes(1) + [BitConverter]::GetBytes($p.Length) + [BitConverter]::GetBytes($n.Length) + $p + $n) }
    It 'returns the friendly name, never the path (it contains the user name)' {
        ConvertFrom-DisabledItem -Bytes (New-DisabledItem 'C:\Users\jane.doe\AppData\Local\Contoso\crm.dll' 'Contoso CRM Add-in') | Should Be 'Contoso CRM Add-in'
    }
    It 'without a friendly name: only the DLL file name' {
        ConvertFrom-DisabledItem -Bytes (New-DisabledItem 'C:\Users\jane.doe\AppData\Local\Contoso\crm.dll' '') | Should Be 'crm.dll'
    }
    It 'a name with an e-mail address is dropped; broken data is ignored' {
        ConvertFrom-DisabledItem -Bytes (New-DisabledItem 'C:\x.dll' 'Sync for jane.doe@contoso.com') | Should Be $null
        ConvertFrom-DisabledItem -Bytes ([byte[]](1, 0, 0, 0, 200, 0, 0, 0)) | Should Be $null
    }
}

Describe 'Office: Teams' {
    It 'new Teams, cache 300 MB = OK' { (Get-Off (New-OfficeFacts) 'off-5-teams').Severity | Should Be 'OK' }
    It 'cache over 2 GB = Warning, and "Clear Teams cache" is offered' {
        $card = Get-Off (New-OfficeFacts -NewCache 2.5GB) 'off-5-teams'
        $card.Severity | Should Be 'Warning'
        Get-ResultText $card 'title' | Should Be 'Teams cache is large: 2.5 GB'
        @(Get-OfferedFixes -Result $card | ForEach-Object Id) -contains 'clearTeamsCache' | Should Be $true
    }
    It 'new + classic cache are added together' { (Get-Off (New-OfficeFacts -ClassicTeams $true -NewCache 1.5GB -ClassicCache 1GB) 'off-5-teams').Severity | Should Be 'Warning' }
    It 'the limit comes from thresholds.json (office.teamsCacheWarningGB = 2)' { Get-Threshold 'office.teamsCacheWarningGB' | Should Be 2 }
    It 'Teams not installed = Info, not an error' { (Get-Off (New-OfficeFacts -NewTeams $false -NewCache 0) 'off-5-teams').Severity | Should Be 'Info' }
    It 'only classic Teams = Info (retired by Microsoft)' { (Get-Off (New-OfficeFacts -NewTeams $false -ClassicTeams $true) 'off-5-teams').TextKey | Should Be 'offTeamsClassic' }
}

Describe 'Office: Credential Manager - a count only' {
    $lines = @(
        'Currently stored credentials:', '',
        '    Target: LegacyGeneric:target=MicrosoftOffice16_Data:SSPI:jane.doe@contoso.com', '    Type: Generic', '    User: jane.doe@contoso.com',
        '    Target: LegacyGeneric:target=MicrosoftAccount:user=jane.doe@outlook.com', '    Type: Generic',
        '    Target: LegacyGeneric:target=msteams_adalsso/adal_context_1', '    Type: Generic',
        '    Target: LegacyGeneric:target=git:https://github.com:user=jane@outlook.com', '    Type: Generic',
        '    Ціль: Domain:target=fileserver01', '    Тип: Пароль домену'
    )
    It 'counts Office / Microsoft entries on any Windows language (an outlook.com address on a git entry does not count)' {
        Get-OfficeCredentialCount -Lines $lines | Should Be 3
    }
    It 'the card is Info and shows the number only' {
        $card = Get-Off (New-OfficeFacts -Credentials 3) 'off-6-credentials'
        $card.Severity | Should Be 'Info'
        @($card.TextArgs.Keys) -join ',' | Should Be 'count'
    }
}

Describe 'Office: a part that cannot be read is a grey card, the rest still works' {
    It 'Teams error = Unknown card, Office card still OK' {
        $results = @(ConvertTo-OfficeResults -Facts (New-OfficeFacts -Errors @{ teams = 'Access denied' }))
        (Get-Card $results 'off-5-error').Severity | Should Be 'Unknown'
        (Get-Card $results 'off-1-office').Severity | Should Be 'OK'
    }
}

Describe 'Office fixes' {
    It 'none of them is in "Fix all safe issues"' {
        foreach ($id in 'clearTeamsCache', 'outlookSafeMode', 'openMailProfiles') { Test-FixBatchSafe -Fix $script:FixRegistry[$id] | Should Be $false }
    }
    It '"Clear Teams cache": close Teams, then clear only the ticked caches, only if Teams was closed' {
        $fix = $script:FixRegistry['clearTeamsCache']
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $fix)) | Should Be "Stop-TeamsProcesses; Clear-TeamsCache -Kind 'newTeams'; Clear-TeamsCache -Kind 'classicTeams'"
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $fix -Items @('newTeams'))) | Should Be "Stop-TeamsProcesses; Clear-TeamsCache -Kind 'newTeams'"
        @(Resolve-FixSteps -Fix $fix | Where-Object { $_.Action -eq 'Clear-TeamsCache' -and -not $_.RequiresPrevious }).Count | Should Be 0
        $fix.Kind | Should Be 'Fix'
    }
    It 'asks before closing a running Teams; asks nothing when Teams is not running' {
        (Get-TeamsCloseQuestion -Running $true).Key | Should Be 'fixes.clearTeamsCache.ask'
        Get-TeamsCloseQuestion -Running $false | Should Be $null
        foreach ($part in 'title', 'text', 'yes') { Get-Text -Key "fixes.clearTeamsCache.ask.$part" | Should Not Match '^fixes\.' }
    }
    It 'the cache folders are only Microsoft''s Teams cache folders below %LOCALAPPDATA% / %APPDATA%' {
        $local = [Environment]::GetFolderPath('LocalApplicationData'); $roaming = [Environment]::GetFolderPath('ApplicationData')
        foreach ($root in @(Get-TeamsCacheRoots -Kind newTeams)) { $root | Should Be (Join-Path $local 'Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams') }
        foreach ($root in @(Get-TeamsCacheRoots -Kind classicTeams)) { $TeamsClassicCacheFolders -contains (Split-Path $root -Leaf) | Should Be $true; $root.StartsWith((Join-Path $roaming 'Microsoft\Teams\')) | Should Be $true }
        { Clear-TeamsCache -Kind 'Documents' } | Should Throw
    }
    It 'Teams processes: the UI check and the runner use the same names' {
        $TeamsProcessNames -join ',' | Should Be 'ms-teams,Teams'
        (Get-Command Test-TeamsRunning).Definition | Should Match "'ms-teams', 'Teams'"
    }
    It 'the summary logs the size freed (measured before - left after), no path' {
        $context = @{ Chosen = @('newTeams'); Sizes = [pscustomobject]@{ newTeams = 600MB; classicTeams = 0 }
            Run = [pscustomobject]@{ Steps = @([pscustomobject]@{ Command = 'Stop-TeamsProcesses'; ExitCode = 0; Error = $null; TimedOut = $false }) } }
        $after = [pscustomobject]@{ Teams = [pscustomobject]@{ NewCacheBytes = 10MB; ClassicCacheBytes = 0 } }
        $summary = Get-TeamsCacheSummary -Context $context -After $after
        $summary.Log | Should Be 'freed 590 MB (newTeams); 10 MB left in use'
        Get-Text -Key $summary.Key -Arguments $summary.Arguments | Should Be 'Teams cache cleared: 590 MB freed. Still in the cache (files in use): 10 MB.'
    }
    It 'Teams could not be closed: nothing deleted, said so' {
        $context = @{ Chosen = @('newTeams'); Sizes = [pscustomobject]@{ newTeams = 600MB }
            Run = [pscustomobject]@{ Steps = @([pscustomobject]@{ Command = 'Stop-TeamsProcesses'; ExitCode = 1; Error = 'still running'; TimedOut = $false }) } }
        (Get-TeamsCacheSummary -Context $context -After $null).Key | Should Be 'fixes.clearTeamsCache.result.notClosed'
    }
    It '"Start Outlook in safe mode" is a tool (no restore point), refused while Outlook runs' {
        $fix = $script:FixRegistry['outlookSafeMode']
        $fix.Kind | Should Be 'Open'
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $fix)) | Should Be 'Start-OutlookSafeMode'
        Get-OutlookSafeModeProblems -Running $true | Should Be 'fixes.outlookSafeMode.precheck.running'
        Get-OutlookSafeModeProblems -Running $false | Should Be $null
    }
    It '"Open Mail profiles" runs exactly control mlcfg32.cpl' {
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $script:FixRegistry['openMailProfiles'])) | Should Be 'control mlcfg32.cpl'
        $script:FixRegistry['openMailProfiles'].OfferedFor.Count | Should Be 0       # Quick tools only
    }
    It 'the runner allowlist knows the new actions and only them' {
        foreach ($a in 'Stop-TeamsProcesses', 'Clear-TeamsCache', 'Start-OutlookSafeMode') { $AllowedActions -contains $a | Should Be $true }
        { Invoke-AllowedAction -Name 'Remove-Item' } | Should Throw 'Not in the allowlist'
    }
}

Describe 'Fix framework: steps without an item always run when items are ticked' {
    It '"Clean Windows Update download cache" still stops and starts both services (regression: they were dropped)' {
        (Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $script:FixRegistry['cleanWuCache'] -Items @('wuDownload'))) |
            Should Be 'Stop-Service -Force $true -Name wuauserv; Stop-Service -Force $true -Name bits; Clear-WuDownloadCache; Start-Service -Name wuauserv; Start-Service -Name bits'
    }
    It 'a step without an item carries no item' {
        @(Resolve-FixSteps -Fix $script:FixRegistry['cleanWuCache'] -Items @('wuDownload'))[0].Item | Should Be $null
    }
}

Describe 'Office: privacy in the card texts, "Copy for ticket" and the HTML report' {
    $facts = New-OfficeFacts -DataFiles @([pscustomobject]@{ Kind = 'ost'; Bytes = 45GB }) -Disabled @('Contoso CRM Add-in') -NewCache 3GB -Credentials 4
    $results = @(ConvertTo-OfficeResults -Facts $facts)
    foreach ($r in $results) { $r | Add-Member -NotePropertyName ProducedBy -NotePropertyValue 'office' -Force }
    It 'no card argument holds an address, a user folder or a data file name' {
        foreach ($lang in 'en', 'uk') {
            Set-Language -Code $lang
            try {
                foreach ($r in $results) {
                    foreach ($field in 'title', 'summary', 'details') { Get-ResultText $r $field | Should Not Match '@|\\Users\\|\.ost|\.pst' }
                }
            }
            finally { Set-Language -Code 'en' }
        }
    }
    $script:LastScan = [pscustomobject]@{ Mode = 'Quick'; Started = $script:FixedNow; Finished = $script:FixedNow; Results = $results; Profile = 'work' }
    $script:SystemInfo = [pscustomobject]@{ Computer = $null; Windows = $null; Network = $null; Battery = $null; disks = @() }
    It '"Copy for ticket" lists the Office problems' {
        $ticket = Get-TicketSummary
        $ticket | Should Match '\[Office apps: Outlook and Teams\] Outlook data file close to the 50 GB limit'
        $ticket | Should Match '\[Office apps: Outlook and Teams\] Teams cache is large: 3 GB'
        $ticket | Should Match 'Saved Office / Microsoft sign-ins: 4'
    }
    It 'the HTML report has the Office cards and no user path' {
        $html = New-HtmlReport -Language 'en'
        $html | Should Match 'Teams cache is large'
        $html | Should Not Match 'C:\\Users\\'          # (the card commands name *.ost / *.pst as a filter, never a file)
    }
    $script:LastScan = $null; $script:SystemInfo = $null
}
