. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Office.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Search.Collect.ps1')

function New-Browser { param([string]$Kind = 'edge', [long]$Bytes = 300MB, [bool]$Running = $false) [pscustomobject]@{ Kind = $Kind; CacheBytes = $Bytes; Running = $Running } }
function New-SearchFacts {
    param(
        [string]$State = 'Running', [string]$StartMode = 'Auto', [bool]$NoService = $false, [object]$SetupDone = $true, [object]$IndexBytes = 2GB,
        [bool]$NoOutlookPolicy = $false, [int]$ErrorCount = 0,
        [bool]$Outlook = $true, [int]$Profiles = 1, [bool]$Checked = $true, [object]$MailIndexed = $true,
        [object]$Default = 'edge', [object[]]$Browsers = @(New-Browser), [hashtable]$Errors = @{}
    )
    [pscustomobject]@{
        User    = [pscustomobject]@{ Source = 'explorer'; OtherUser = $false }
        Service = $(if ($NoService) { $null } else { [pscustomobject]@{ State = $State; StartMode = $StartMode; Delayed = $true } })
        Index   = [pscustomobject]@{ SetupDone = $SetupDone; Bytes = $IndexBytes; NoOutlook = $NoOutlookPolicy }
        ErrorCount = $ErrorCount; ErrorDays = 7
        Outlook = [pscustomobject]@{ Installed = $Outlook; Profiles = $Profiles; Checked = $Checked; MailIndexed = $MailIndexed }
        Browser = [pscustomobject]@{ Default = $Default; Browsers = $Browsers }
        Errors  = $Errors
    }
}
function Get-Srch { param($Facts, $Id) Get-Card (ConvertTo-SearchResults -Facts $Facts) $Id }
function Get-AllText { param($Card) @('title', 'summary', 'details', 'why', 'steps' | ForEach-Object { Get-ResultText $Card $_ }) -join ' ' }
function Get-OfferedIds { param($Card) $script:LastScan = [pscustomobject]@{ Results = @($Card) }; try { @(Get-OfferedFixes -Result $Card | ForEach-Object { $_.Id }) } finally { $script:LastScan = $null } }

$script:FakeUser = [pscustomobject]@{ Sid = 'S-1-5-21-1-2-3-1001'; Source = 'explorer'; IsProcessUser = $false; Hive = 'HKCU:\Software\PCScanner-tests\hive' }

Describe 'Search: the Windows Search service (WSearch)' {
    $cases = @(
        @{ Name = 'running = OK';                       Facts = (New-SearchFacts);                                       Expected = 'OK';      Key = 'srchServiceOK' }
        @{ Name = 'disabled = Warning';                 Facts = (New-SearchFacts -State 'Stopped' -StartMode 'Disabled'); Expected = 'Warning'; Key = 'srchServiceDisabled' }
        @{ Name = 'stopped = Warning';                  Facts = (New-SearchFacts -State 'Stopped');                       Expected = 'Warning'; Key = 'srchServiceStopped' }
        @{ Name = 'index being built anew = Info';      Facts = (New-SearchFacts -SetupDone $false);                      Expected = 'Info';    Key = 'srchRebuilding' }
        @{ Name = 'errors in the last 7 days = Info';   Facts = (New-SearchFacts -ErrorCount 4);                          Expected = 'Info';    Key = 'srchServiceErrors' }
        @{ Name = 'no such service (Server) = Info';    Facts = (New-SearchFacts -NoService $true);                       Expected = 'Info';    Key = 'srchServiceMissing' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            $card = Get-Srch $c.Facts 'srch-1-service'
            $card.Severity | Should Be $c.Expected
            $card.TextKey | Should Be $c.Key
        }
    }
    It 'names the startup type in plain words' { Get-ResultText (Get-Srch (New-SearchFacts) 'srch-1-service') 'summary' | Should Be 'Service running · start Automatic (Delayed Start)' }
}

Describe 'Search: Outlook mail in the index ("Outlook search finds nothing")' {
    It 'no e-mail at all in the index = Warning, "Rebuild Windows Search index" offered' {
        $card = Get-Srch (New-SearchFacts -MailIndexed $false) 'srch-2-outlook'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'srchOutlookMissing'
        Get-OfferedIds $card | Should Be 'rebuildSearchIndex'
    }
    It 'mail in the index = OK (the rebuild is still offered for "search misses mail")' {
        $card = Get-Srch (New-SearchFacts) 'srch-2-outlook'
        $card.Severity | Should Be 'OK'
        Get-OfferedIds $card | Should Be 'rebuildSearchIndex'
    }
    It 'Outlook kept out of the index by a policy = Info' { (Get-Srch (New-SearchFacts -NoOutlookPolicy $true -MailIndexed $false) 'srch-2-outlook').TextKey | Should Be 'srchOutlookPolicy' }
    It 'PC Scanner runs as another account = Info "not checked" (the index answers per account)' {
        $card = Get-Srch (New-SearchFacts -Checked $false -MailIndexed $null) 'srch-2-outlook'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'srchOutlookNotChecked'
    }
    It 'no card without classic Outlook, without a mail profile, or while the service is stopped' {
        foreach ($facts in @((New-SearchFacts -Outlook $false), (New-SearchFacts -Profiles 0), (New-SearchFacts -State 'Stopped'))) {
            Get-Srch $facts 'srch-2-outlook' | Should BeNullOrEmpty
        }
    }
    It 'collector: the mail test only runs as the user at the screen, and only while the service runs' {
        Mock Get-SignedInUser { $script:FakeUser }
        Mock Get-SearchServiceFacts { [pscustomobject]@{ State = 'Running'; StartMode = 'Auto'; Delayed = $false } }
        Mock Get-SearchErrorCount { 0 }
        Mock Get-SearchIndexFacts { [pscustomobject]@{ SetupDone = $true; Bytes = $null; NoOutlook = $false } }
        Mock Get-OutlookExePath { 'C:\Program Files\Microsoft Office\root\Office16\OUTLOOK.EXE' }
        Mock Get-OutlookProfileCount { 1 }
        Mock Get-BrowserFacts { [pscustomobject]@{ Default = 'edge'; Browsers = @() } }
        Mock Test-MailIndexed { $true }
        $facts = Get-SearchFacts
        $facts.Outlook.Checked | Should Be $false
        Assert-MockCalled Test-MailIndexed -Times 0
    }
}

Describe 'Search: index size' {
    It 'larger than 20 GB = Warning, the rebuild is offered' {
        $card = Get-Srch (New-SearchFacts -IndexBytes 25GB) 'srch-3-index'
        $card.Severity | Should Be 'Warning'
        Get-OfferedIds $card | Should Be 'rebuildSearchIndex'
    }
    It 'normal size = OK with the size' { Get-ResultText (Get-Srch (New-SearchFacts -IndexBytes 2GB) 'srch-3-index') 'title' | Should Be 'Search index size: 2 GB' }
    It 'without Administrator rights = Info "not checked", never a guess' { Mock Test-ScanHadRights { $false }; (Get-Srch (New-SearchFacts -IndexBytes $null) 'srch-3-index').TextKey | Should Be 'srchIndexUnknown' }
    It 'the rebuild is not offered while the service is disabled (it could not be started again)' {
        $card = Get-Srch (New-SearchFacts -State 'Stopped' -StartMode 'Disabled' -IndexBytes 25GB) 'srch-3-index'
        $card.Severity | Should Be 'Warning'
        @(Get-OfferedIds $card).Count | Should Be 0
    }
    It 'the limit comes from thresholds.json (search.indexWarningGB = 20)' { Get-Threshold 'search.indexWarningGB' | Should Be 20 }
}

Describe 'Search: rebuild the index' {
    $fix = $script:FixRegistry['rebuildSearchIndex']
    It 'stops the service, marks the index, starts the service again - even when a step failed' {
        Get-FixCommandText -Steps @(Resolve-FixSteps -Fix $fix) | Should Be 'Stop-Service -Force $true -Name WSearch; Reset-SearchIndex; Start-Service -Name WSearch'
        $fix.Steps[1].RequiresPrevious | Should Be $true
        [bool]$fix.Steps[2].RequiresPrevious | Should Be $false
    }
    Context 'service still running' {
        It 'Reset-SearchIndex changes nothing while the service still runs' {
            Mock Get-Service { [pscustomobject]@{ Status = 'Running' } }
            Mock New-ItemProperty { }
            { Reset-SearchIndex } | Should Throw 'did not stop'
            Assert-MockCalled New-ItemProperty -Times 0
        }
    }
    Context 'service stopped' {
        It 'Reset-SearchIndex sets SetupCompletedSuccessfully = 0 once the service stopped' {
            Mock Get-Service { [pscustomobject]@{ Status = 'Stopped' } }
            Mock New-ItemProperty { }
            Reset-SearchIndex | Should Match 'rebuild'
            Assert-MockCalled New-ItemProperty -Times 1 -ParameterFilter { $Name -eq 'SetupCompletedSuccessfully' -and $Value -eq 0 }
        }
    }
    It 'needs your decision: warns that search is incomplete for hours, explains a "still" result' {
        $fix.Risk | Should Be 'medium'
        Get-Text -Key $fix.NoteKey | Should Match 'incomplete'
        Get-Text -Key $fix.StillExplainKey | Should Not BeNullOrEmpty
    }
}

Describe 'Browser: default browser and cache' {
    It 'default browser = Info with its name' {
        $card = Get-Srch (New-SearchFacts -Default 'chrome') 'brw-1-default'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'title' | Should Be 'Default browser: Google Chrome'
    }
    It 'no default browser chosen = Info (Windows uses Edge)' { (Get-Srch (New-SearchFacts -Default $null) 'brw-1-default').TextKey | Should Be 'brwDefaultNone' }
    It 'ProgId -> browser, an unknown one is "another browser" (no ProgId shown)' {
        ConvertTo-BrowserKind 'MSEdgeHTM' | Should Be 'edge'
        ConvertTo-BrowserKind 'ChromeHTML' | Should Be 'chrome'
        ConvertTo-BrowserKind 'FirefoxURL-308046B0AF4A39CB' | Should Be 'firefox'
        ConvertTo-BrowserKind 'SomethingHTML' | Should Be 'other'
        ConvertTo-BrowserKind '' | Should BeNullOrEmpty
    }
    It 'cache above 2 GB = Warning naming that browser, below = OK; one card for all browsers this user has used' {
        $results = @(ConvertTo-SearchResults -Facts (New-SearchFacts -Browsers @((New-Browser 'edge' 3GB), (New-Browser 'chrome' 400MB))))
        $card = Get-Card $results 'brw-2-cache'
        $card.Severity | Should Be 'Warning'
        $card.TextKey | Should Be 'brwCacheLarge'
        Get-ResultText $card 'title' | Should Match '^Microsoft Edge cache is large'
        (Get-Card @(ConvertTo-SearchResults -Facts (New-SearchFacts -Browsers @((New-Browser 'chrome' 400MB)))) 'brw-2-cache').Severity | Should Be 'OK'
        @(ConvertTo-SearchResults -Facts (New-SearchFacts -Browsers @()) | Where-Object { $_.Id -like 'brw-2-*' }).Count | Should Be 0
    }
    It '"Clear browser cache" is offered on both, a running browser is named on the card' {
        $facts = New-SearchFacts -Browsers @(New-Browser 'edge' 300MB $true)
        $card = Get-Srch $facts 'brw-2-cache'
        $script:CheckFacts = @{ search = $facts }
        try { Get-OfferedIds $card | Should Be 'clearBrowserCache' } finally { $script:CheckFacts = @{} }
        Get-ResultText $card 'details' | Should Match 'running now'
    }
    It 'the choice: a running browser is not ticked and says "close it first"' {
        $choices = @(Get-BrowserCacheChoices -Browsers @((New-Browser 'edge' 500MB), (New-Browser 'chrome' 600MB)) -RunningKinds @('edge'))
        $choices.Count | Should Be 2
        ($choices | Where-Object { $_.Value -eq 'edge' }).IsChecked | Should Be $false
        ($choices | Where-Object { $_.Value -eq 'edge' }).Text | Should Be 'Microsoft Edge - 500 MB (running now: close it first)'
        ($choices | Where-Object { $_.Value -eq 'chrome' }).IsChecked | Should Be $true
    }
    It 'the summary names a browser that was still running (nothing deleted for it)' {
        $context = @{ Chosen = @('edge', 'chrome'); Run = [pscustomobject]@{ Steps = @(
                    [pscustomobject]@{ Item = 'edge'; Error = 'still running'; Reason = 'browserRunning'; TimedOut = $false; ExitCode = $null }
                    [pscustomobject]@{ Item = 'chrome'; Error = $null; TimedOut = $false; ExitCode = 0 }) } }
        $summary = Get-BrowserCacheSummary -Context $context -After (New-SearchFacts -Browsers @((New-Browser 'edge' 500MB), (New-Browser 'chrome' 10MB)))
        $summary.Key | Should Be 'fixes.clearBrowserCache.result.mixed'
        $summary.Arguments.browsers | Should Be 'Microsoft Edge'
        $summary.Arguments.list | Should Match 'Microsoft Edge: not cleared - the browser is still running'
    }
    Context 'browser running' {
        It 'Clear-BrowserCache deletes nothing while the browser runs' {
            Mock Get-BrowserProcesses { @([pscustomobject]@{ Id = 1 }) }
            Mock Remove-FolderContents { }
            { Clear-BrowserCache -Kind edge } | Should Throw 'still running'
            Assert-MockCalled Remove-FolderContents -Times 0
        }
    }
    It 'Clear-BrowserCache empties ONLY Cache / Code Cache / GPUCache of the user at the screen; cookies and the rest stay' {
        $local = Join-Path $script:TestTemp 'brw-local'
        if (Test-Path $local) { Remove-Item $local -Recurse -Force }
        $profileDir = Join-Path $local 'Google\Chrome\User Data\Default'
        foreach ($dir in 'Cache\Cache_Data', 'Code Cache\js', 'GPUCache', 'Local Storage') { New-Item -ItemType Directory -Path (Join-Path $profileDir $dir) -Force | Out-Null }
        foreach ($f in 'Cache\Cache_Data\data_1', 'Code Cache\js\index', 'GPUCache\data_0', 'Cookies', 'Local Storage\leveldb.log', 'Bookmarks') { Set-Content -Path (Join-Path $profileDir $f) -Value 'x' }
        try {
            Mock Get-SignedInUser { $script:FakeUser }
            Mock Get-UserProfilePath { 'C:\Users\atscreen' }
            Mock Get-UserShellFolder { $local } -ParameterFilter { $Name -eq 'Local AppData' }
            Mock Get-UserShellFolder { 'C:\Users\atscreen\Desktop' } -ParameterFilter { $Name -ne 'Local AppData' }
            Mock Get-BrowserProcesses { @() }
            Clear-BrowserCache -Kind chrome | Should Match 'Deleted 3 files'
            foreach ($gone in 'Cache\Cache_Data\data_1', 'Code Cache\js\index', 'GPUCache\data_0') { Test-Path (Join-Path $profileDir $gone) | Should Be $false }
            foreach ($kept in 'Cookies', 'Local Storage\leveldb.log', 'Bookmarks') { Test-Path (Join-Path $profileDir $kept) | Should Be $true }
            (Measure-BrowserCache -User $script:FakeUser).chrome | Should Be 0
            (Measure-BrowserCache -User $script:FakeUser).edge | Should BeNullOrEmpty
        }
        finally { Remove-Item $local -Recurse -Force }
    }
}

Describe 'Search and browser: decisions, privacy' {
    foreach ($id in 'rebuildSearchIndex', 'clearBrowserCache') {
        It "$id is never in ""Fix all safe issues"", even if it were flagged safe" {
            $fix = $script:FixRegistry[$id]
            $fix.BatchSafe | Should Be $false
            $copy = $fix.PSObject.Copy(); $copy.BatchSafe = $true; $copy.Risk = 'low'
            Test-FixBatchSafe -Fix $copy | Should Be $false
            Get-Text -Key "fixes.$id.note" | Should Not BeNullOrEmpty
        }
    }
    It 'both categories of Package 4 are on the batch never-list' { foreach ($c in 'onedrive', 'search') { $script:BatchNeverCategories -contains $c | Should Be $true } }
    It 'the actions are allowlisted' { foreach ($a in 'Reset-SearchIndex', 'Clear-BrowserCache') { $AllowedActions -contains $a | Should Be $true } }
    It 'Quick tools: only when the last scan offers them' {
        $script:LastScan = $null; $script:CheckFacts = @{}
        foreach ($id in 'rebuildSearchIndex', 'clearBrowserCache') { Test-FixAvailable -Fix $script:FixRegistry[$id] | Should Be $false }
    }
    It 'no card text in either language shows a path, an e-mail address, a URL or a SID' {
        $all = @(
            New-SearchFacts -MailIndexed $false -IndexBytes 30GB -ErrorCount 3 -Browsers @((New-Browser 'edge' 3GB $true), (New-Browser 'chrome' 100MB))
            New-SearchFacts -State 'Stopped' -StartMode 'Disabled' -Default 'other'
        )
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($facts in $all) {
                    foreach ($card in @(ConvertTo-SearchResults -Facts $facts)) { Get-AllText $card | Should Not Match '[A-Za-z]:\\Users|@\w+\.\w+|https?://|S-1-5-21|\{\w+\}' }
                }
            }
            finally { Set-Language -Code 'en' }
        }
    }
}

Describe 'Office: read for the user at the screen (Package 4)' {
    It 'Outlook profiles are counted in THEIR hive' {
        $key = "$($script:FakeUser.Hive)\Software\Microsoft\Office\16.0\Outlook\Profiles"
        New-Item -Path "$key\Outlook" -Force | Out-Null
        New-Item -Path "$key\someone@contoso.com" -Force | Out-Null
        try { Get-OutlookProfileCount -User $script:FakeUser | Should Be 2 }
        finally { Remove-Item 'HKCU:\Software\PCScanner-tests' -Recurse -Force }
    }
    Context 'Teams cache' {
        It 'the Teams cache folders are THEIR Local AppData folders' {
            $local = Join-Path $script:TestTemp 'teams-local'
            $cache = Join-Path $local 'Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams'
            New-Item -ItemType Directory -Path $cache -Force | Out-Null
            try {
                Mock Get-UserShellFolder { $local }
                @(Get-TeamsCacheRoots -Kind newTeams -User $script:FakeUser) | Should Be $cache
            }
            finally { Remove-Item $local -Recurse -Force }
        }
    }
    It 'saved sign-ins are not counted for another account (cmdkey sees its own vault only)' {
        $facts = [pscustomobject]@{
            User = [pscustomobject]@{ Source = 'explorer'; OtherUser = $true }
            Office = [pscustomobject]@{ Installed = $false; ClickToRun = $false }
            Outlook = [pscustomobject]@{ Installed = $false; NewOutlook = $false }
            Teams = [pscustomobject]@{ New = $false; NewVersion = $null; Classic = $false; NewCacheBytes = 0; ClassicCacheBytes = 0 }
            CredentialCount = $null; Errors = @{}
        }
        (Get-Card (ConvertTo-OfficeResults -Facts $facts) 'off-6-credentials').TextKey | Should Be 'offCredentialsOther'
    }
    It 'personal folders of the user at the screen are protected from every delete' {
        Mock Get-SignedInUser { $script:FakeUser }
        Mock Get-UserProfilePath { 'C:\Users\atscreen' }
        Mock Get-OneDriveAccounts { @([pscustomobject]@{ Kind = 'business'; SignedIn = $true; Path = 'C:\Users\atscreen\OneDrive - Contoso'; FolderExists = $true }) }
        $personal = @(Get-PersonalFolders)
        $personal -contains 'C:\Users\atscreen\Desktop' | Should Be $true
        $personal -contains 'C:\Users\atscreen\OneDrive - Contoso' | Should Be $true
    }
}
