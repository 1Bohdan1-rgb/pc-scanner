. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\OneDrive.Collect.ps1')

function New-OdAccount { param([string]$Kind = 'business', [bool]$SignedIn = $true, [bool]$Exists = $true) [pscustomobject]@{ Kind = $Kind; SignedIn = $SignedIn; FolderExists = $Exists } }
function New-OneDriveFacts {
    param(
        [bool]$PolicyOff = $false, [bool]$Installed = $true, [bool]$Running = $true, [object[]]$Accounts = @(New-OdAccount),
        [object]$Desktop = 'business', [object]$Documents = 'business', [object]$Pictures = 'business', [bool]$Blocked = $false,
        [int]$Files = 1200, [int]$Conflicts = 0, [int]$LongPaths = 0, [bool]$Complete = $true, [hashtable]$Errors = @{}, [string]$Source = 'explorer'
    )
    [pscustomobject]@{
        User = [pscustomobject]@{ Source = $Source; OtherUser = $false }
        PolicyOff = $PolicyOff; Installed = $Installed; Running = $Running; Accounts = $Accounts
        KnownFolders = [pscustomobject]@{ Desktop = $Desktop; Documents = $Documents; Pictures = $Pictures; Blocked = $Blocked; Policy = $false }
        Sync = [pscustomobject]@{ Files = $Files; Conflicts = $Conflicts; LongPaths = $LongPaths; Complete = $Complete }
        Errors = $Errors
    }
}
function Get-Od { param($Facts, $Id) Get-Card (ConvertTo-OneDriveResults -Facts $Facts) $Id }
function Get-AllText { param($Card) @('title', 'summary', 'details', 'why', 'steps' | ForEach-Object { Get-ResultText $Card $_ }) -join ' ' }
function Use-HomeProfile { param([scriptblock]$Body) $script:Profile = 'home'; try { & $Body } finally { $script:Profile = 'work' } }

# A fake HKU\<SID> hive below HKCU, and a fake profile folder: another user than the one running the tests.
$script:FakeHive = 'HKCU:\Software\PCScanner-tests\hive'
$script:FakeUser = [pscustomobject]@{ Sid = 'S-1-5-21-1-2-3-1001'; Source = 'explorer'; IsProcessUser = $false; Hive = $script:FakeHive }
function Reset-FakeHive {
    if (Test-Path $script:FakeHive) { Remove-Item $script:FakeHive -Recurse -Force }
    New-Item -Path "$script:FakeHive\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders" -Force | Out-Null
}

Describe 'OneDrive: installed, signed in, running' {
    It 'running with a work account = OK, the account kind is named' {
        $card = Get-Od (New-OneDriveFacts) 'od-1-app'
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'summary' | Should Be 'OneDrive for work or school'
    }
    It 'signed in but not running = Info (switching it off is a choice), "Restart OneDrive" still offered' {
        $card = Get-Od (New-OneDriveFacts -Running $false) 'od-1-app'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'odNotRunning'
        $script:LastScan = [pscustomobject]@{ Results = @($card) }
        try { @(Get-OfferedFixes -Result $card | ForEach-Object { $_.Id }) -contains 'restartOneDrive' | Should Be $true }
        finally { $script:LastScan = $null }
    }
    It 'installed, nobody signed in = Info, and no KFM / sync cards' {
        $results = @(ConvertTo-OneDriveResults -Facts (New-OneDriveFacts -Accounts @(New-OdAccount -SignedIn $false)))
        (Get-Card $results 'od-1-app').TextKey | Should Be 'odNotSignedIn'
        (Get-Card $results 'od-1-app').Severity | Should Be 'Info'
        @($results | Where-Object { $_.Id -in 'od-2-kfm', 'od-3-sync' }).Count | Should Be 0
    }
    It 'not installed = Info; switched off by a policy = Info' {
        (Get-Od (New-OneDriveFacts -Installed $false) 'od-1-app').TextKey | Should Be 'odNotInstalled'
        $card = Get-Od (New-OneDriveFacts -PolicyOff $true) 'od-1-app'
        $card.TextKey | Should Be 'odPolicyOff'
        $card.Severity | Should Be 'Info'
    }
    It 'Work PC with only a personal account = Info; Home PC = OK' {
        $facts = New-OneDriveFacts -Accounts @(New-OdAccount 'personal') -Desktop 'personal' -Documents 'personal'
        (Get-Od $facts 'od-1-app').TextKey | Should Be 'odPersonalOnly'
        Use-HomeProfile { (Get-Od $facts 'od-1-app').Severity | Should Be 'OK' }
    }
    It 'the OneDrive check is re-rated on a profile switch' { @($script:CheckRegistry | Where-Object { $_.Id -eq 'onedrive' })[0].ProfileAware | Should Be $true }
}

Describe 'OneDrive: Known Folder Move (Desktop / Documents in OneDrive)' {
    It 'Desktop and Documents in OneDrive = OK' {
        $card = Get-Od (New-OneDriveFacts) 'od-2-kfm'
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'summary' | Should Be 'Desktop: in OneDrive for work or school · Documents: in OneDrive for work or school'
    }
    It 'KFM off on a Work PC = Warning, on a Home PC = Info' {
        $facts = New-OneDriveFacts -Desktop $null -Documents $null -Pictures $null
        $card = Get-Od $facts 'od-2-kfm'
        $card.Severity | Should Be 'Warning'
        Get-ResultText $card 'summary' | Should Match 'only on this PC'
        Use-HomeProfile { (Get-Od $facts 'od-2-kfm').Severity | Should Be 'Info' }
    }
    It 'only the Desktop moved (Documents not) = still Warning on a Work PC' { (Get-Od (New-OneDriveFacts -Documents $null) 'od-2-kfm').Severity | Should Be 'Warning' }
    It 'blocked by a company policy = Info, not a Warning' {
        $card = Get-Od (New-OneDriveFacts -Desktop $null -Documents $null -Blocked $true) 'od-2-kfm'
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'odKfmBlocked'
    }
    It 'Get-FolderSyncKind: inside / the root itself = its kind; a folder that only starts with the same name = outside' {
        $accounts = @([pscustomobject]@{ Kind = 'business'; Path = 'C:\Users\u\OneDrive - Contoso' }, [pscustomobject]@{ Kind = 'personal'; Path = 'C:\Users\u\OneDrive\' })
        Get-FolderSyncKind -Path 'C:\Users\u\OneDrive - Contoso\Desktop' -Accounts $accounts | Should Be 'business'
        Get-FolderSyncKind -Path 'c:\users\u\onedrive' -Accounts $accounts | Should Be 'personal'
        Get-FolderSyncKind -Path 'C:\Users\u\OneDriveOld\Documents' -Accounts $accounts | Should BeNullOrEmpty
        Get-FolderSyncKind -Path 'C:\Users\u\Desktop' -Accounts $accounts | Should BeNullOrEmpty
        Get-FolderSyncKind -Path '' -Accounts $accounts | Should BeNullOrEmpty
    }
}

Describe 'OneDrive: indirect signs of sync problems' {
    It 'no signs = OK, and the card says the signs are indirect' {
        $card = Get-Od (New-OneDriveFacts) 'od-3-sync'
        $card.Severity | Should Be 'OK'
        Get-ResultText $card 'details' | Should Match 'indirect signs.*no official interface'
    }
    $cases = @(
        @{ Name = 'one path that is too long = Warning'; LongPaths = 1; Conflicts = 0; Expected = 'Warning'; Key = 'odSyncSigns' }
        @{ Name = '10 conflict copies = Warning (onedrive.conflictWarningCount)'; LongPaths = 0; Conflicts = 10; Expected = 'Warning'; Key = 'odSyncSigns' }
        @{ Name = '3 conflict copies = Info'; LongPaths = 0; Conflicts = 3; Expected = 'Info'; Key = 'odSyncConflicts' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            $card = Get-Od (New-OneDriveFacts -LongPaths $c.LongPaths -Conflicts $c.Conflicts) 'od-3-sync'
            $card.Severity | Should Be $c.Expected
            $card.TextKey | Should Be $c.Key
            Get-ResultText $card 'details' | Should Match 'indirect signs'
        }
    }
    It 'a sync folder that is gone = Warning, "Reset OneDrive" offered (problem cards only)' {
        $card = Get-Od (New-OneDriveFacts -Accounts @(New-OdAccount -Exists $false)) 'od-3-sync'
        $card.TextKey | Should Be 'odSyncFolderMissing'
        $script:LastScan = [pscustomobject]@{ Results = @($card) }
        try { @(Get-OfferedFixes -Result $card | ForEach-Object { $_.Id }) -contains 'resetOneDrive' | Should Be $true }
        finally { $script:LastScan = $null }
        $ok = Get-Od (New-OneDriveFacts) 'od-3-sync'
        @(Get-OfferedFixes -Result $ok | Where-Object { $_.Id -eq 'resetOneDrive' }).Count | Should Be 0
    }
    It 'time limit reached: the counts are "at least"' { Get-ResultText (Get-Od (New-OneDriveFacts -Complete $false) 'od-3-sync') 'details' | Should Match 'at least' }
    It 'one part failing gives its own grey card, the others still run' {
        $results = @(ConvertTo-OneDriveResults -Facts (New-OneDriveFacts -Errors @{ sync = 'Access denied' }))
        (Get-Card $results 'od-3-error').Severity | Should Be 'Unknown'
        (Get-Card $results 'od-1-app').Severity | Should Be 'OK'
        (Get-Card $results 'od-2-kfm').Severity | Should Be 'OK'
    }
    It 'limits come from thresholds.json (400 characters, 10 conflict copies)' {
        Get-Threshold 'onedrive.longPathChars' | Should Be 400
        Get-Threshold 'onedrive.conflictWarningCount' | Should Be 10
    }
    It 'conflict copy names: "<name>-<PC name>" and "<name>-<PC name>-2" only' {
        Test-ConflictCopyName -Name 'Budget-PC1.xlsx' -ComputerName 'PC1' | Should Be $true
        Test-ConflictCopyName -Name 'Budget-pc1-2.xlsx' -ComputerName 'PC1' | Should Be $true
        Test-ConflictCopyName -Name 'Budget-PC12.xlsx' -ComputerName 'PC1' | Should Be $false
        Test-ConflictCopyName -Name 'PC1.xlsx' -ComputerName 'PC1' | Should Be $false
    }
    It 'collector: counts files, conflict copies and long paths; never follows a junction' {
        $root = Join-Path $script:TestTemp 'od-root'; $outside = Join-Path $script:TestTemp 'od-outside'
        foreach ($dir in $root, $outside) { if (Test-Path $dir) { cmd /c rmdir /s /q "$dir" }; New-Item -ItemType Directory -Path $dir | Out-Null }
        New-Item -ItemType Directory -Path (Join-Path $root 'Projects\Deep folder name') | Out-Null
        foreach ($f in 'a.docx', 'a-PCX.docx', 'Projects\b-PCX-1.xlsx', 'Projects\Deep folder name\very long file name.txt') { Set-Content -Path (Join-Path $root $f) -Value 'x' }
        Set-Content -Path (Join-Path $outside 'c-PCX.docx') -Value 'x'
        cmd /c mklink /J "$(Join-Path $root 'link')" "$outside" | Out-Null
        try {
            $r = Get-SyncSignFacts -Roots @($root) -LongPathChars 40 -ComputerName 'PCX'
            $r.Files | Should Be 4
            $r.Conflicts | Should Be 2
            $r.LongPaths | Should Be 1
            $r.Complete | Should Be $true
            (Get-SyncSignFacts -Roots @($root) -BudgetMs -1).Complete | Should Be $false
        }
        finally { cmd /c rmdir "$(Join-Path $root 'link')"; cmd /c rmdir /s /q "$root"; cmd /c rmdir /s /q "$outside" }
    }
}

Describe 'OneDrive: read for the user at the screen, not the administrator' {
    It 'shell folders come from THEIR hive, %USERPROFILE% is THEIR profile' {
        Reset-FakeHive
        try {
            Mock Get-UserProfilePath { 'C:\Users\atscreen' }
            $key = "$script:FakeHive\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders"
            New-ItemProperty -Path $key -Name 'Desktop' -PropertyType ExpandString -Value '%USERPROFILE%\OneDrive - Contoso\Desktop' | Out-Null
            New-ItemProperty -Path $key -Name 'Personal' -PropertyType ExpandString -Value '%OTHERVAR%\Documents' | Out-Null
            Get-UserShellFolder -User $script:FakeUser -Name 'Desktop' | Should Be 'C:\Users\atscreen\OneDrive - Contoso\Desktop'
            # another account's variable is never expanded with the administrator's environment: Windows' default place
            Get-UserShellFolder -User $script:FakeUser -Name 'Personal' | Should Be 'C:\Users\atscreen\Documents'
            Get-UserShellFolder -User $script:FakeUser -Name 'Local AppData' | Should Be 'C:\Users\atscreen\AppData\Local'
        }
        finally { Remove-Item 'HKCU:\Software\PCScanner-tests' -Recurse -Force }
    }
    It 'accounts: Personal / BusinessN with a sync folder = signed in; e-mail and names are never read' {
        Reset-FakeHive
        try {
            $accounts = "$script:FakeHive\Software\Microsoft\OneDrive\Accounts"
            New-Item -Path "$accounts\Business1" -Force | Out-Null
            New-ItemProperty -Path "$accounts\Business1" -Name 'UserFolder' -Value 'C:\Users\atscreen\OneDrive - Contoso' | Out-Null
            New-ItemProperty -Path "$accounts\Business1" -Name 'UserEmail' -Value 'someone@contoso.com' | Out-Null
            New-Item -Path "$accounts\Personal" -Force | Out-Null
            New-Item -Path "$accounts\Something" -Force | Out-Null
            $list = @(Get-OneDriveAccounts -User $script:FakeUser)
            $list.Count | Should Be 2
            ($list | Where-Object Kind -eq 'business').SignedIn | Should Be $true
            ($list | Where-Object Kind -eq 'personal').SignedIn | Should Be $false
            ($list | ConvertTo-Json) | Should Not Match 'contoso\.com'
        }
        finally { Remove-Item 'HKCU:\Software\PCScanner-tests' -Recurse -Force }
    }
    It 'the facts never carry a sync folder path, only kinds and flags' {
        Mock Get-SignedInUser { $script:FakeUser }
        Mock Get-RegistryValue { $null }
        Mock Get-OneDriveExePath { 'C:\Program Files\Microsoft OneDrive\OneDrive.exe' }
        Mock Get-OneDriveProcesses { @(1) }
        Mock Get-OneDriveAccounts { @([pscustomobject]@{ Kind = 'business'; SignedIn = $true; Path = 'C:\Users\atscreen\OneDrive - Contoso'; FolderExists = $true }) }
        Mock Get-UserShellFolder { 'C:\Users\atscreen\OneDrive - Contoso\Desktop' }
        Mock Get-SyncSignFacts { [pscustomobject]@{ Files = 5; Conflicts = 0; LongPaths = 0; Complete = $true } }
        $facts = Get-OneDriveFacts
        $facts.KnownFolders.Desktop | Should Be 'business'
        ($facts | ConvertTo-Json -Depth 5) | Should Not Match 'atscreen|Contoso|S-1-5-21'
        $facts.User.OtherUser | Should Be $true
    }
    It 'error messages leave the collector without paths or SIDs' {
        $text = Hide-UserText "Access to the path 'C:\Users\Bob\OneDrive - Contoso\Secret plan.docx' is denied for S-1-5-21-1-2-3-1001 on \\fs01\home\bob"
        $text | Should Not Match 'Bob|Contoso|Secret|S-1-5-21|fs01'
        $text | Should Match '<path>'
    }
    It 'no card text in either language shows a path, an e-mail address or a SID' {
        $all = @(
            New-OneDriveFacts -Running $false -Desktop $null -Documents $null -Conflicts 12 -LongPaths 3
            New-OneDriveFacts -Accounts @(New-OdAccount 'personal' -Exists $false)
        )
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($facts in $all) {
                    foreach ($card in @(ConvertTo-OneDriveResults -Facts $facts)) { Get-AllText $card | Should Not Match '[A-Za-z]:\\Users|@\w+\.\w+|S-1-5-21|\{who\}' }
                }
            }
            finally { Set-Language -Code 'en' }
        }
    }
}

Describe 'OneDrive: fixes need your decision' {
    foreach ($id in 'restartOneDrive', 'resetOneDrive') {
        It "$id is never in ""Fix all safe issues"", even if it were flagged safe" {
            $fix = $script:FixRegistry[$id]
            $fix | Should Not BeNullOrEmpty
            $fix.BatchSafe | Should Be $false
            $copy = $fix.PSObject.Copy(); $copy.BatchSafe = $true; $copy.Risk = 'low'
            Test-FixBatchSafe -Fix $copy | Should Be $false
            Get-Text -Key "fixes.$id.note" | Should Not BeNullOrEmpty
        }
    }
    It 'the plan for problem OneDrive cards has no safe fix' {
        $script:LastScan = [pscustomobject]@{ Results = @(ConvertTo-OneDriveResults -Facts (New-OneDriveFacts -Accounts @(New-OdAccount -Exists $false))) }
        try {
            $plan = Get-FixPlan -Results $script:LastScan.Results
            $plan.Safe.Count | Should Be 0
            @($plan.Decide | ForEach-Object { $_.Fix.Id }) -contains 'resetOneDrive' | Should Be $true
        }
        finally { $script:LastScan = $null }
    }
    It 'reset is the bigger decision: medium risk, warns about the full re-sync' {
        $script:FixRegistry['resetOneDrive'].Risk | Should Be 'medium'
        Get-Text -Key 'fixes.resetOneDrive.note' | Should Match 're-sync'
        $script:FixRegistry['restartOneDrive'].Risk | Should Be 'low'
    }
    It 'Quick tools: only when the last scan offers them' {
        $script:LastScan = $null
        foreach ($id in 'restartOneDrive', 'resetOneDrive') { Test-FixAvailable -Fix $script:FixRegistry[$id] | Should Be $false }
    }
    It 'the actions are allowlisted' { foreach ($a in 'Restart-OneDrive', 'Reset-OneDrive') { $AllowedActions -contains $a | Should Be $true } }
    It 'restart: /shutdown, waits until it closed, then /background - both as the signed-in user' {
        $script:odRunning = $true; $script:odCalls = @()
        Mock Get-SignedInUser { $script:FakeUser }
        Mock Get-OneDriveExePath { 'C:\Program Files\Microsoft OneDrive\OneDrive.exe' }
        Mock Get-OneDriveProcesses { if ($script:odRunning) { @(1) } else { @() } }
        Mock Start-Sleep { }
        Mock Start-AsSignedInUser {
            $script:odCalls += $Arguments
            if ($Arguments -eq '/shutdown') { $script:odRunning = $false } elseif ($Arguments -eq '/background') { $script:odRunning = $true }
        }
        Restart-OneDrive | Should Match 'restarted'
        $script:odCalls -join ' ' | Should Be '/shutdown /background'
    }
    It 'restart: OneDrive that does not close is not started a second time' {
        $script:odCalls = @()
        Mock Get-SignedInUser { $script:FakeUser }
        Mock Get-OneDriveExePath { 'C:\Program Files\Microsoft OneDrive\OneDrive.exe' }
        Mock Get-OneDriveProcesses { @(1) }
        Mock Wait-OneDriveState { $false }
        Mock Start-AsSignedInUser { $script:odCalls += $Arguments }
        { Restart-OneDrive } | Should Throw 'did not close'
        $script:odCalls -join ' ' | Should Be '/shutdown'
    }
    It 'reset: OneDrive.exe /reset as the signed-in user; started again when it does not start by itself' {
        $script:odCalls = @()
        Mock Get-SignedInUser { $script:FakeUser }
        Mock Get-OneDriveExePath { 'C:\Program Files\Microsoft OneDrive\OneDrive.exe' }
        Mock Wait-OneDriveState { -not $Running -or $script:odCalls.Count -gt 1 }
        Mock Start-AsSignedInUser { $script:odCalls += "[$Arguments]" }
        Reset-OneDrive | Should Match 'reset'
        $script:odCalls -join ' ' | Should Be '[/reset] []'
    }
    It 'Start-AsSignedInUser goes through the desktop (Explorer) when PC Scanner is elevated' {
        $source = Get-Content (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1') -Raw
        $source | Should Match 'function Start-AsSignedInUser \{[^}]*if \(\$elevated\) \{ Start-Unelevated'
    }
}

# Switched off is the person's choice, not a fault: calibrated like the other false positives (severity + "my setting").
Describe 'OneDrive off: Info, no health points, can be "my setting"' {
    $states = @(
        @{ Name = 'not running'; Key = 'odNotRunning'; Facts = { New-OneDriveFacts -Running $false } }
        @{ Name = 'not running, Desktop / Documents not in it'; Key = 'odNotRunning'; Facts = { New-OneDriveFacts -Running $false -Desktop $null -Documents $null } }
        @{ Name = 'not running, its folder is gone'; Key = 'odNotRunning'; Facts = { New-OneDriveFacts -Running $false -Accounts @(New-OdAccount -Exists $false) } }
        @{ Name = 'not running, long paths and conflict copies left'; Key = 'odNotRunning'; Facts = { New-OneDriveFacts -Running $false -LongPaths 3 -Conflicts 25 } }
        @{ Name = 'not running, a personal account only'; Key = 'odNotRunning'; Facts = { New-OneDriveFacts -Running $false -Accounts @(New-OdAccount 'personal') } }
        @{ Name = 'off by a policy'; Key = 'odPolicyOff'; Facts = { New-OneDriveFacts -PolicyOff $true -Running $false } }
        @{ Name = 'unlinked (nobody signed in)'; Key = 'odNotSignedIn'; Facts = { New-OneDriveFacts -Running $false -Accounts @() } }
        @{ Name = 'uninstalled'; Key = 'odNotInstalled'; Facts = { New-OneDriveFacts -Installed $false -Running $false } }
    )
    $savedFile = $script:Paths.Acknowledged
    try {
        foreach ($pcProfile in 'work', 'home') {
            foreach ($state in $states) {
                It "$pcProfile PC, $($state.Name): one Info card, 0 points, and it can be accepted as a setting" {
                    $script:Profile = $pcProfile
                    $script:Paths.Acknowledged = Join-Path $TestDrive ('ack-{0}.json' -f [guid]::NewGuid().ToString('N'))
                    try {
                        $results = @(ConvertTo-OneDriveResults -Facts (& $state.Facts))
                        $results.Count | Should Be 1
                        $results[0].TextKey | Should Be $state.Key
                        $results[0].Severity | Should Be 'Info'
                        Get-HealthScore -Results $results | Should Be 100
                        # next to a real problem it takes nothing either
                        $other = New-ScanResult -Id 'prn-1' -CheckId 'printers' -Severity Warning -TextKey 'prnSpoolerDisabled'
                        Get-HealthScore -Results (@($results) + $other) | Should Be (Get-HealthScore -Results @($other))

                        Test-CanAcknowledge -Result $results[0] | Should Be $true
                        Test-AcknowledgeNeedsWarning -Result $results[0] | Should Be $false
                        Set-Acknowledgement -Result $results[0] -On $true
                        $next = @(Apply-Acknowledgements -Results @(ConvertTo-OneDriveResults -Facts (& $state.Facts)))      # the next scan
                        $next[0].Acknowledged | Should Be $true
                        $next[0].Severity | Should Be 'Info'
                        Get-HealthScore -Results $next | Should Be 100
                        @(Get-OfferedFixes -Result $next[0]).Count | Should Be 0

                        Set-Acknowledgement -Result $next[0] -On $false
                        $back = @(Apply-Acknowledgements -Results $next)
                        [bool]$back[0].Acknowledged | Should Be $false
                        $back[0].Severity | Should Be 'Info'          # taking it back does not make it a problem
                    }
                    finally { $script:Profile = 'work' }
                }
            }
        }
        It 'accepted earlier, when it still was a Warning: still "my setting"' {
            $card = Get-Od (New-OneDriveFacts -Running $false) 'od-1-app'
            $record = [pscustomobject]@{ id = 'od-1-app'; key = 'odNotRunning'; sev = 'Warning' }
            @(Apply-Acknowledgements -Results @($card) -Records @($record))[0].Acknowledged | Should Be $true
        }
        It 'running again: the setting no longer covers anything, and real sync problems count as before' {
            $record = [pscustomobject]@{ id = 'od-1-app'; key = 'odNotRunning'; sev = 'Info' }
            $results = @(Apply-Acknowledgements -Results @(ConvertTo-OneDriveResults -Facts (New-OneDriveFacts -LongPaths 1)) -Records @($record))
            (Get-Card $results 'od-1-app').Severity | Should Be 'OK'
            (Get-Card $results 'od-3-sync').Severity | Should Be 'Warning'
            Get-HealthScore -Results $results | Should Be 96
        }
        It 'could not be read is not "off": Unknown' {
            (Get-Od (New-OneDriveFacts -Running $false -Errors @{ app = 'CIM failed' }) 'od-1-error').Severity | Should Be 'Unknown'
        }
        It 'the words: off, in both languages, and what is not saved meanwhile' {
            $card = Get-Od (New-OneDriveFacts -Running $false) 'od-1-app'
            Get-ResultText $card 'title' | Should Be 'OneDrive is switched off on this PC'
            Get-ResultText $card 'details' | Should Match 'not backed up'
            Set-Language -Code 'uk'
            try {
                Get-ResultText $card 'title' | Should Be 'OneDrive вимкнено на цьому ПК'
                Get-ResultText $card 'details' | Should Match 'не мають копії'
            }
            finally { Set-Language -Code 'en' }
        }
    }
    finally { $script:Paths.Acknowledged = $savedFile }
}

# Info counts as "fixed" after a fix - but a restart / reset after which OneDrive is off has fixed nothing.
Describe 'OneDrive off after restart / reset is never "fixed"' {
    $saved = @{ Facts = $script:CheckFacts; Last = $script:LastScan; History = $script:FixHistory; Outcomes = $script:FixOutcomes }
    Mock Set-SystemHeader { }
    Mock Get-SystemInfo { [pscustomobject]@{} }
    Mock Update-CategoryResults { }
    Mock Set-ToolsResult { }
    Mock Show-FixFailure { }
    Mock Show-ConfirmDialog { $global:OdExplained = $true; $true }
    Mock Save-FixOutput { }
    Mock Get-ResultCards { }
    Mock Write-ActionLog { }
    Mock Set-FixCompare { $global:OdCompared = @($Before | Where-Object { $_ -and $_.Severity -in 'Critical', 'Warning' }).Count }
    Mock Complete-FixFlow { $global:OdOutcome = $OutcomeKey }
    try {
        $cases = @(
            @{ Fix = 'restartOneDrive'; Card = 'od-1-app';  Running = $false; Outcome = 'still' }
            @{ Fix = 'restartOneDrive'; Card = 'od-3-sync'; Running = $false; Outcome = 'still' }
            @{ Fix = 'restartOneDrive'; Card = '';          Running = $false; Outcome = 'still' }
            @{ Fix = 'resetOneDrive';   Card = 'od-3-sync'; Running = $false; Outcome = 'still' }
            @{ Fix = 'restartOneDrive'; Card = 'od-1-app';  Running = $true;  Outcome = 'fixed' }
            @{ Fix = 'resetOneDrive';   Card = 'od-3-sync'; Running = $true;  Outcome = 'fixed' }
        )
        foreach ($case in $cases) {
            It "$($case.Fix) from card '$($case.Card)', running after it=$($case.Running): $($case.Outcome)" {
                $script:FixHistory = New-Object System.Collections.Generic.List[object]
                $script:FixOutcomes = @{}; $script:CheckFacts = @{}
                $global:OdOutcome = ''; $global:OdCompared = 0; $global:OdExplained = $false
                $script:LastScan = [pscustomobject]@{ Results = @(ConvertTo-OneDriveResults -Facts (New-OneDriveFacts -LongPaths 1)) }
                $run = [pscustomobject]@{ Success = $true; Steps = @([pscustomobject]@{ Command = 'x'; ExitCode = 0; Error = $null; TimedOut = $false; Output = 'ok'; Skipped = $false }) }
                Complete-FixRecheck -Output (New-OneDriveFacts -Running $case.Running) -Context @{ Fix = $script:FixRegistry[$case.Fix]; ResultId = $case.Card; Run = $run; Started = (Get-Date); Command = 'x' }
                $global:OdOutcome | Should Be $case.Outcome
                $script:FixHistory[0].Outcome | Should Be $case.Outcome
                if (-not $case.Running) {
                    $global:OdCompared | Should Be 0          # the sync card that left is not "1 problem fixed"
                    $global:OdExplained | Should Be $false    # "the signs may stay while it syncs" is not why
                }
            }
        }
    }
    finally {
        $script:CheckFacts = $saved.Facts; $script:LastScan = $saved.Last; $script:FixHistory = $saved.History; $script:FixOutcomes = $saved.Outcomes
        Remove-Variable -Name OdOutcome, OdCompared, OdExplained -Scope Global -ErrorAction SilentlyContinue
    }
}
