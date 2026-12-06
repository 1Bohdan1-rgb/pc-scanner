. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Office.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Search.Collect.ps1')

# "Clear browser cache" for every browser: Edge, Chrome, Firefox (several profiles, AppData\Local only), Opera and
# Opera GX (each its own folders, Local + Roaming), Brave. Only cache folders go; passwords, cookies, history,
# bookmarks and the profiles stay - for EVERY browser.

$script:FakeUser = [pscustomobject]@{ Sid = 'S-1-5-21-1-2-3-1001'; Source = 'explorer'; IsProcessUser = $false; Hive = 'HKCU:\Software\PCScanner-tests\hive' }
$script:AllKinds = @('edge', 'chrome', 'firefox', 'opera', 'operagx', 'brave')

# A fake AppData\Local + AppData\Roaming with every browser. Returns what must go and what must stay, per browser.
function New-BrowserTree {
    param([string]$Root)
    if (Test-Path $Root) { Remove-Item $Root -Recurse -Force }
    $local = Join-Path $Root 'Local'; $roaming = Join-Path $Root 'Roaming'
    $tree = @{ Local = $local; Roaming = $roaming; Gone = @{}; Kept = @{} }
    $add = {
        param([string]$Kind, [string]$Base, [string[]]$Gone, [string[]]$Kept)
        foreach ($f in @($Gone) + @($Kept)) {
            if (-not $f) { continue }
            $path = Join-Path $Base $f
            New-Item -ItemType Directory -Path (Split-Path $path) -Force | Out-Null
            Set-Content -Path $path -Value 'x'
        }
        $tree.Gone[$Kind] = @($tree.Gone[$Kind]) + @($Gone | Where-Object { $_ } | ForEach-Object { Join-Path $Base $_ }) | Where-Object { $_ }
        $tree.Kept[$Kind] = @($tree.Kept[$Kind]) + @($Kept | Where-Object { $_ } | ForEach-Object { Join-Path $Base $_ }) | Where-Object { $_ }
    }
    $chromiumKept = @('Cookies', 'Login Data', 'History', 'Bookmarks', 'Web Data', 'Preferences', 'Local Storage\leveldb.log', 'Extensions\abc\manifest.json')
    foreach ($b in @(@('edge', 'Microsoft\Edge\User Data'), @('chrome', 'Google\Chrome\User Data'), @('brave', 'BraveSoftware\Brave-Browser\User Data'))) {
        foreach ($profileName in 'Default', 'Profile 1') {
            & $add $b[0] (Join-Path $local "$($b[1])\$profileName") @('Cache\Cache_Data\data_1', 'Code Cache\js\index', 'GPUCache\data_0') $chromiumKept
        }
        & $add $b[0] (Join-Path $local $b[1]) @() @('Local State', 'System Profile\Cache\data_1')        # not a user profile: stays
    }
    # Firefox: two profiles. The cache lives in Local; the Roaming profile holds passwords, cookies, history, bookmarks.
    foreach ($profileName in 'abcd1234.default-release', 'wxyz5678.work') {
        & $add 'firefox' (Join-Path $local "Mozilla\Firefox\Profiles\$profileName") @('cache2\entries\0A1B2C', 'cache2\index', 'startupCache\startupCache.8.little') @('safebrowsing\google4\goog-phish.vlpset')
        & $add 'firefox' (Join-Path $roaming "Mozilla\Firefox\Profiles\$profileName") @() @(
            'logins.json', 'key4.db', 'cookies.sqlite', 'places.sqlite', 'formhistory.sqlite', 'prefs.js', 'bookmarkbackups\bookmarks.jsonlz4',
            'cache2\entries\roaming-must-stay', 'startupCache\roaming-must-stay', 'storage\default\site\ls\data.sqlite')
    }
    & $add 'firefox' (Join-Path $roaming 'Mozilla\Firefox') @() @('profiles.ini')
    # Opera and Opera GX: profile in Roaming, HTTP cache in Local; a side profile each
    foreach ($b in @(@('opera', 'Opera Software\Opera Stable'), @('operagx', 'Opera Software\Opera GX Stable'))) {
        foreach ($profileName in 'Default', '_side_profiles\side1') {
            & $add $b[0] (Join-Path $local "$($b[1])\$profileName") @('Cache\Cache_Data\data_1', 'System Cache\Cache_Data\data_2') @()
            & $add $b[0] (Join-Path $roaming "$($b[1])\$profileName") @('Code Cache\js\index', 'GPUCache\data_0') $chromiumKept
        }
        & $add $b[0] (Join-Path $roaming $b[1]) @() @('Local State', 'GPUPersistentCache\keep')
    }
    $tree
}

function Use-FakeAppData {
    param($Tree)
    Mock Get-SignedInUser { $script:FakeUser }
    Mock Get-UserProfilePath { 'C:\Users\atscreen' }
    $script:FakeLocal = $Tree.Local; $script:FakeRoaming = $Tree.Roaming
    Mock Get-UserShellFolder { $script:FakeLocal } -ParameterFilter { $Name -eq 'Local AppData' }
    Mock Get-UserShellFolder { $script:FakeRoaming } -ParameterFilter { $Name -eq 'AppData' }
    Mock Get-UserShellFolder { 'C:\Users\atscreen\Desktop' } -ParameterFilter { $Name -notin 'Local AppData', 'AppData' }
}

Describe 'Browser cache: every browser kind' {
    It 'one list of browsers: the scan, the fix and the allowlist name the same six' {
        @($BrowserInfo.Keys) -join ',' | Should Be ($script:AllKinds -join ',')
        $set = (Get-Command Clear-BrowserCache).Parameters['Kind'].Attributes | Where-Object { $_ -is [Management.Automation.ValidateSetAttribute] }
        @($set.ValidValues) -join ',' | Should Be ($script:AllKinds -join ',')
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try { foreach ($k in $script:AllKinds) { $script:Strings.ContainsKey("srch.browser.$k") | Should Be $true } }
            finally { Set-Language -Code 'en' }
        }
        Get-Text -Key 'srch.browser.operagx' | Should Be 'Opera GX'
    }
    It 'Opera and Opera GX have their OWN folders; Firefox never lists Roaming' {
        $BrowserInfo.opera.Home[1] | Should Be 'Opera Software\Opera Stable'
        $BrowserInfo.operagx.Home[1] | Should Be 'Opera Software\Opera GX Stable'
        foreach ($p in $BrowserInfo.operagx.Places) { $p.Path | Should Be 'Opera Software\Opera GX Stable' }
        foreach ($p in $BrowserInfo.opera.Places) { $p.Path | Should Be 'Opera Software\Opera Stable' }
        @($BrowserInfo.firefox.Places | ForEach-Object { $_.Base }) -join ',' | Should Be 'Local'
    }

    Context 'all six browsers installed' {
        $tree = New-BrowserTree -Root (Join-Path $script:TestTemp 'brw-all')
        Use-FakeAppData -Tree $tree
        Mock Get-BrowserProcesses { @() }
        try {
            It 'the cache of each browser is measured (Firefox: both profiles; Opera: Local + Roaming)' {
                $sizes = Measure-BrowserCache -User $script:FakeUser
                foreach ($k in $script:AllKinds) {
                    $expected = [long](@($tree.Gone[$k] | ForEach-Object { (Get-Item $_).Length } | Measure-Object -Sum).Sum)
                    $expected | Should BeGreaterThan 0
                    $sizes.$k | Should Be $expected
                }
                @(Get-BrowserCacheRoots -Kind firefox -User $script:FakeUser | Where-Object { $_ -like "$($tree.Roaming)*" }).Count | Should Be 0
                @(Get-BrowserCacheRoots -Kind firefox -User $script:FakeUser | Where-Object { $_ -match '\\cache2$' }).Count | Should Be 2
            }
            It 'the scan makes ONE cache card naming every browser (Edge ... Brave)' {
                Mock Get-UserRegValue { 'FirefoxURL-308046B0AF4A39CB' }
                $facts = Get-BrowserFacts -User $script:FakeUser
                @($facts.Browsers | ForEach-Object { $_.Kind }) -join ',' | Should Be ($script:AllKinds -join ',')
                $results = @(ConvertTo-SearchResults -Facts ([pscustomobject]@{
                            User = [pscustomobject]@{ Source = 'explorer'; OtherUser = $false }; Service = $null
                            Index = [pscustomobject]@{ SetupDone = $true; Bytes = 1GB; NoOutlook = $false }; ErrorCount = 0; ErrorDays = 7
                            Outlook = [pscustomobject]@{ Installed = $false; Profiles = 0; Checked = $true; MailIndexed = $null }
                            Browser = $facts; Errors = @{} }))
                @($results | Where-Object { $_.Id -like 'brw-*' -and $_.Id -ne 'brw-1-default' }).Count | Should Be 1
                Get-ResultText (Get-Card $results 'brw-2-cache') 'details' | Should Match 'Edge.*Chrome.*Firefox.*Opera.*Opera GX.*Brave'
            }
            It 'Opera is cleaned without touching Opera GX (and the other way round)' {
                Clear-BrowserCache -Kind opera | Should Match 'Deleted 8 files .* Opera cache'
                foreach ($f in $tree.Gone['opera']) { Test-Path $f | Should Be $false }
                foreach ($f in $tree.Gone['operagx']) { Test-Path $f | Should Be $true }
                Clear-BrowserCache -Kind operagx | Should Match 'Deleted 8 files .* Opera GX cache'
                foreach ($f in $tree.Gone['operagx']) { Test-Path $f | Should Be $false }
            }
            It 'Firefox: the cache of BOTH profiles goes, only from AppData\Local' {
                Clear-BrowserCache -Kind firefox | Should Match 'Deleted 6 files'
                foreach ($f in $tree.Gone['firefox']) { Test-Path $f | Should Be $false }
            }
            It 'Edge, Chrome, Brave: Cache / Code Cache / GPUCache of every profile' {
                foreach ($k in 'edge', 'chrome', 'brave') {
                    Clear-BrowserCache -Kind $k | Should Match 'Deleted 6 files'
                    foreach ($f in $tree.Gone[$k]) { Test-Path $f | Should Be $false }
                }
            }
            It 'PROTECTION, every browser: passwords, cookies, history, bookmarks and the profiles stay' {
                foreach ($k in $script:AllKinds) {
                    @($tree.Kept[$k]).Count | Should BeGreaterThan 0
                    foreach ($f in $tree.Kept[$k]) { if (-not (Test-Path $f)) { throw "$k lost $f" } }
                }
                # the Firefox Roaming profile is complete, even its folders named like the cache
                foreach ($name in 'logins.json', 'key4.db', 'cookies.sqlite', 'places.sqlite', 'cache2\entries\roaming-must-stay') {
                    Test-Path (Join-Path $tree.Roaming "Mozilla\Firefox\Profiles\abcd1234.default-release\$name") | Should Be $true
                }
                foreach ($b in 'Opera Stable', 'Opera GX Stable') {
                    foreach ($name in 'Login Data', 'Cookies', 'History', 'Bookmarks') { Test-Path (Join-Path $tree.Roaming "Opera Software\$b\Default\$name") | Should Be $true }
                }
                $sizes = Measure-BrowserCache -User $script:FakeUser
                foreach ($k in $script:AllKinds) { $sizes.$k | Should Be 0 }
            }
        }
        finally { Remove-Item (Join-Path $script:TestTemp 'brw-all') -Recurse -Force }
    }

    Context 'no browser installed' {
        $tree = New-BrowserTree -Root (Join-Path $script:TestTemp 'brw-none')
        Remove-Item $tree.Local, $tree.Roaming -Recurse -Force
        New-Item -ItemType Directory -Path $tree.Local, $tree.Roaming -Force | Out-Null
        Use-FakeAppData -Tree $tree
        Mock Get-BrowserProcesses { @() }
        try {
            It 'skipped without an error: not measured, not on the scan, the action says "no cache"' {
                $sizes = Measure-BrowserCache -User $script:FakeUser
                foreach ($k in $script:AllKinds) { $sizes.$k | Should BeNullOrEmpty }
                Mock Get-UserRegValue { $null }
                @((Get-BrowserFacts -User $script:FakeUser).Browsers).Count | Should Be 0
                foreach ($k in $script:AllKinds) { Clear-BrowserCache -Kind $k | Should Match '^No .* cache for the signed-in user\.$' }
            }
            It 'only Opera GX installed: Opera (the other folder) is skipped, GX is measured' {
                New-Item -ItemType Directory -Path (Join-Path $tree.Roaming 'Opera Software\Opera GX Stable\Default\GPUCache') -Force | Out-Null
                Set-Content -Path (Join-Path $tree.Roaming 'Opera Software\Opera GX Stable\Default\GPUCache\data_0') -Value 'x'
                $sizes = Measure-BrowserCache -User $script:FakeUser
                $sizes.opera | Should BeNullOrEmpty
                $sizes.operagx | Should BeGreaterThan 0
            }
        }
        finally { Remove-Item (Join-Path $script:TestTemp 'brw-none') -Recurse -Force }
    }

    Context 'browser running: the action' {
        It 'Clear-BrowserCache deletes nothing for any browser that is still running' {
            Mock Get-BrowserProcesses { @([pscustomobject]@{ Id = 1 }) }
            Mock Remove-FolderContents { }
            foreach ($k in 'firefox', 'opera', 'operagx', 'brave') { { Clear-BrowserCache -Kind $k } | Should Throw 'still running' }
            Assert-MockCalled Remove-FolderContents -Times 0 -Scope It
        }
    }
    Context 'browser running: the checks' {
        It 'the running check knows the new processes; an opera.exe without a known folder = Opera and Opera GX both wait' {
            $session = (Get-Process -Id $PID).SessionId
            $script:Open = @('opera', 'firefox')
            Mock Get-Process { @([pscustomobject]@{ SessionId = $session }) } -ParameterFilter { $Name -and $script:Open -contains $Name }
            Mock Get-Process { @() } -ParameterFilter { $Name -and $script:Open -notcontains $Name }
            @(Get-RunningBrowserKinds) -join ',' | Should Be 'firefox,opera,operagx'
            $script:Open = @('brave')
            @(Get-RunningBrowserKinds) -join ',' | Should Be 'brave'
        }
        It 'before the run (-BeforeRun): a ticked open Firefox / Brave is named, nothing runs on cancel' {
            $script:Seen = $null
            Mock Show-ConfirmDialog { $script:Seen = $Message; $false }
            Confirm-BrowsersClosed -Chosen @('firefox', 'brave', 'operagx') -GetRunning { @('firefox', 'brave') } | Should BeNullOrEmpty
            $script:Seen | Should Match '^Open right now: Mozilla Firefox, Brave\.'
        }
        It '"continue without": only the closed browser runs' {
            Mock Show-ConfirmDialog { $Choice.Selected = 'without'; $true }
            @(Confirm-BrowsersClosed -Chosen @('firefox', 'operagx') -GetRunning { @('firefox') }) -join ',' | Should Be 'operagx'
        }
    }

    It 'the fix makes one step per ticked browser, new ones included; unknown kinds are dropped' {
        $steps = @(& $script:FixRegistry['clearBrowserCache'].StepsForItems @('firefox', 'opera', 'operagx', 'brave', 'netscape'))
        @($steps | ForEach-Object { $_.Arguments.Kind }) -join ',' | Should Be 'firefox,opera,operagx,brave'
        foreach ($s in $steps) { $s.Action | Should Be 'Clear-BrowserCache' }
    }
    It 'the choice lists the new browsers by name' {
        $choices = @(Get-BrowserCacheChoices -Browsers @([pscustomobject]@{ Kind = 'operagx'; CacheBytes = 500MB }, [pscustomobject]@{ Kind = 'firefox'; CacheBytes = 200MB }) -RunningKinds @('firefox'))
        $choices[0].Text | Should Be 'Opera GX - 500 MB'
        $choices[1].Text | Should Be 'Mozilla Firefox - 200 MB (running now: close it first)'
        $choices[1].IsChecked | Should Be $false
    }
    It 'the default browser: Opera GX is told apart from Opera' {
        ConvertTo-BrowserKind 'Opera GXStable' | Should Be 'operagx'
        ConvertTo-BrowserKind 'OperaStable' | Should Be 'opera'
        ConvertTo-BrowserKind 'BraveHTML' | Should Be 'brave'
    }
}

Describe 'Browser cache: Opera and Opera GX told apart by the folder opera.exe runs from' {
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    # opera.exe processes of this session at these paths ('' = Windows does not say)
    $script:OperaPaths = @()
    $script:CimPath = $null
    Mock Get-Process {
        $i = 100
        foreach ($p in $script:OperaPaths) { $i++; [pscustomobject]@{ Id = $i; SessionId = $session; Path = $p } }
    } -ParameterFilter { $Name -eq 'opera' }
    Mock Get-Process { @() } -ParameterFilter { $Name -and $Name -ne 'opera' }
    Mock Get-CimInstance { if ($script:CimPath) { [pscustomobject]@{ ExecutablePath = $script:CimPath } } else { throw 'Access denied' } } -ParameterFilter { $ClassName -eq 'Win32_Process' }
    Mock Get-OperaInstallFolders { @{ 'D:\Apps\GamingBrowser' = 'operagx'; 'C:\Users\atscreen\AppData\Local\Programs\Opera' = 'opera' } }
    $opera = 'C:\Users\atscreen\AppData\Local\Programs\Opera\opera.exe'
    $operaVersion = 'C:\Users\atscreen\AppData\Local\Programs\Opera\139.0.6053.38\opera.exe'
    $gx = 'C:\Users\atscreen\AppData\Local\Programs\Opera GX\opera.exe'

    It 'the folder says which one: Uninstall InstallLocation first, else the default folder names' {
        $folders = @{ 'D:\Apps\GamingBrowser' = 'operagx' }
        Get-OperaKindFromPath -Path $opera -InstallFolders $folders | Should Be 'opera'
        Get-OperaKindFromPath -Path $operaVersion -InstallFolders $folders | Should Be 'opera'
        Get-OperaKindFromPath -Path $gx -InstallFolders $folders | Should Be 'operagx'
        Get-OperaKindFromPath -Path 'C:\Users\atscreen\AppData\Local\Programs\Opera GX\120.0.5543.204\opera.exe' | Should Be 'operagx'
        Get-OperaKindFromPath -Path 'D:\Apps\GamingBrowser\opera.exe' -InstallFolders $folders | Should Be 'operagx'      # own folder, known from Uninstall
        Get-OperaKindFromPath -Path 'd:\apps\gamingbrowser\opera.exe' -InstallFolders $folders | Should Be 'operagx'      # case does not matter
        Get-OperaKindFromPath -Path 'D:\Apps\Browser\opera.exe' -InstallFolders $folders | Should BeNullOrEmpty            # unknown folder
        Get-OperaKindFromPath -Path 'D:\Opera\Apps\opera.exe' | Should BeNullOrEmpty                                    # only the exe folder counts
        Get-OperaKindFromPath -Path '' | Should BeNullOrEmpty
    }
    It 'the Uninstall entries: "Opera Stable ..." = Opera, "Opera GX Stable ..." = Opera GX' {
        $script:UninstallKeys = @(
            @{ DisplayName = 'Opera Stable 139.0.6053.38'; InstallLocation = 'C:\Users\atscreen\AppData\Local\Programs\Opera' }
            @{ DisplayName = 'Opera GX Stable 120.0.5543.204'; InstallLocation = 'D:\Apps\GamingBrowser\' }
            @{ DisplayName = 'Operations Tool'; InstallLocation = 'C:\Tools' }
            @{ DisplayName = 'Opera GX Stable 119'; InstallLocation = '' }
        )
        Mock Get-ChildItem {
            if ($Path -notlike 'HKCU:*') { return }
            foreach ($k in $script:UninstallKeys) { [pscustomobject]$k | Add-Member -MemberType ScriptMethod -Name GetValue -Value { param($n) $this.$n } -PassThru }
        }
        $folders = & (Get-Command Get-OperaInstallFolders -CommandType Function).ScriptBlock
        $folders.Count | Should Be 2
        $folders['D:\Apps\GamingBrowser'] | Should Be 'operagx'
        $folders['C:\Users\atscreen\AppData\Local\Programs\Opera'] | Should Be 'opera'
    }
    It 'only Opera open: Opera is open, Opera GX is not' {
        $script:OperaPaths = @($opera, $operaVersion)
        @(Get-RunningBrowserKinds) -join ',' | Should Be 'opera'
        @(Get-BrowserProcesses -Kind opera).Count | Should Be 2
        @(Get-BrowserProcesses -Kind operagx).Count | Should Be 0
    }
    It 'only Opera GX open (also from its own install folder): Opera GX is open, Opera is not' {
        $script:OperaPaths = @($gx, 'D:\Apps\GamingBrowser\opera.exe')
        @(Get-RunningBrowserKinds) -join ',' | Should Be 'operagx'
    }
    It 'both open: both' {
        $script:OperaPaths = @($opera, $gx)
        @(Get-RunningBrowserKinds) -join ',' | Should Be 'opera,operagx'
    }
    It 'the path cannot be read (no rights): both count as open - the old careful rule' {
        $script:OperaPaths = @(''); $script:CimPath = $null
        @(Get-RunningBrowserKinds) -join ',' | Should Be 'opera,operagx'
        $script:OperaPaths = @($gx, '')                     # one unknown process is enough
        @(Get-RunningBrowserKinds) -join ',' | Should Be 'opera,operagx'
    }
    It 'an unknown folder: both count as open' {
        $script:OperaPaths = @('D:\Apps\Browser\opera.exe')
        @(Get-RunningBrowserKinds) -join ',' | Should Be 'opera,operagx'
    }
    It 'Process.Path empty but Windows gives the path through Win32_Process: that one is used' {
        $script:OperaPaths = @(''); $script:CimPath = $gx
        try { @(Get-RunningBrowserKinds) -join ',' | Should Be 'operagx' } finally { $script:CimPath = $null }
    }
    It 'nothing open: neither' {
        $script:OperaPaths = @()
        @(Get-RunningBrowserKinds).Count | Should Be 0
    }

    Context 'the action itself' {
        $root = Join-Path $script:TestTemp 'brw-opera'
        Use-FakeAppData -Tree (New-BrowserTree -Root $root)
        try {
            It 'only Opera open: Opera GX is cleaned, Opera is not touched' {
                $tree = New-BrowserTree -Root $root
                $script:OperaPaths = @($opera)
                { Clear-BrowserCache -Kind opera } | Should Throw 'still running'
                Clear-BrowserCache -Kind operagx | Should Match 'Deleted 8 files .* Opera GX cache'
                foreach ($f in $tree.Gone['opera']) { Test-Path $f | Should Be $true }
                foreach ($f in $tree.Gone['operagx']) { Test-Path $f | Should Be $false }
            }
            It 'only Opera GX open: Opera is cleaned, Opera GX is not' {
                $tree = New-BrowserTree -Root $root
                $script:OperaPaths = @($gx)
                { Clear-BrowserCache -Kind operagx } | Should Throw 'still running'
                Clear-BrowserCache -Kind opera | Should Match 'Deleted 8 files .* Opera cache'
                foreach ($f in $tree.Gone['operagx']) { Test-Path $f | Should Be $true }
                foreach ($f in $tree.Gone['opera']) { Test-Path $f | Should Be $false }
            }
            It 'path not read: neither is cleaned' {
                $tree = New-BrowserTree -Root $root
                $script:OperaPaths = @('')
                foreach ($k in 'opera', 'operagx') { { Clear-BrowserCache -Kind $k } | Should Throw 'still running' }
                foreach ($f in @($tree.Gone['opera']) + @($tree.Gone['operagx'])) { Test-Path $f | Should Be $true }
            }
            It 'the other browsers still go by the process name only' {
                $script:OperaPaths = @()
                Mock Get-Process { @([pscustomobject]@{ SessionId = $session }) } -ParameterFilter { $Name -eq 'firefox' }
                @(Get-RunningBrowserKinds) -join ',' | Should Be 'firefox'
                Assert-MockCalled Get-OperaInstallFolders -Times 0 -Scope It
            }
        }
        finally { Remove-Item $root -Recurse -Force }
    }
}
