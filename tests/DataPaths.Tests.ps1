. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# Data out of the app folder (1.2, item 3a, src\setup\DataPaths.ps1): a portable copy keeps everything next to itself as
# before; an installed copy (Program Files) writes nothing there - the PC's data to %ProgramData%\PCScanner (only
# Administrators write it; the guardian's own folder in it the guardian may write), each user's to
# %LOCALAPPDATA%\PCScanner. Nothing here touches the real %ProgramData%: folders and ACLs are stand-ins or temp folders.

$script:Pf = @('C:\Program Files', 'C:\Program Files (x86)')
$script:Admins = 'S-1-5-32-544'; $script:System = 'S-1-5-18'; $script:Users = 'S-1-5-32-545'
$script:UserSid = 'S-1-5-21-1111111111-2222222222-3333333333-1001'
function New-View { param([string]$Owner = $script:Admins, [object[]]$Rules = @()) [pscustomobject]@{ Owner = $Owner; Rules = @($Rules) } }
function New-Rule { param([string]$Sid, [int64]$Rights, [bool]$Allow = $true) [pscustomobject]@{ Sid = $Sid; Rights = $Rights; Allow = $Allow } }
$script:Full = [int64][Security.AccessControl.FileSystemRights]::FullControl
$script:Read = [int64][Security.AccessControl.FileSystemRights]::ReadAndExecute
$script:Modify = [int64][Security.AccessControl.FileSystemRights]::Modify

Describe 'Data paths (3a): installed or portable' {
    It 'inside Program Files (either one, any case): installed' {
        Get-AppInstallKind -AppRoot 'C:\Program Files\PC Scanner' -ProgramFiles $script:Pf | Should Be 'installed'
        Get-AppInstallKind -AppRoot 'C:\PROGRAM FILES\PC Scanner\' -ProgramFiles $script:Pf | Should Be 'installed'
        Get-AppInstallKind -AppRoot 'C:\Program Files (x86)\PC Scanner' -ProgramFiles $script:Pf | Should Be 'installed'
    }
    It 'anywhere else: portable - also a look-alike folder name, ".." out of Program Files, or Program Files itself' {
        foreach ($root in 'C:\Projects\PC-Scanner', 'E:\PC Scanner', '\\server\share\PC Scanner', 'C:\Program Files Evil\PC Scanner',
            'C:\Program Files\..\Users\x\PC Scanner', 'C:\Program Files', 'C:\Users\x\Downloads\PC Scanner') {
            Get-AppInstallKind -AppRoot $root -ProgramFiles $script:Pf | Should Be 'portable'
        }
    }
    It 'this test run (a project folder) is portable, so every other test sees the paths of before' {
        Get-AppInstallKind -AppRoot $script:AppRoot | Should Be 'portable'
    }
}

Describe 'Data paths (3a): where each file goes' {
    $keys = 'Acknowledged,GuardianRequest,GuardianState,Logs,Reports,Settings,StartupChanges'
    It 'portable: next to the app, exactly as before' {
        $p = Get-DataPaths -AppRoot 'E:\PC Scanner' -Kind portable
        @($p.Keys | Sort-Object) -join ',' | Should Be $keys
        $p.Settings | Should Be 'E:\PC Scanner\settings.json'
        $p.Acknowledged | Should Be 'E:\PC Scanner\acknowledged.json'
        $p.StartupChanges | Should Be 'E:\PC Scanner\startup-changes.json'
        $p.GuardianState | Should Be 'E:\PC Scanner\guardian-state.json'
        $p.GuardianRequest | Should Be 'E:\PC Scanner\guardian-open.json'
        $p.Logs | Should Be 'E:\PC Scanner\logs'
        $p.Reports | Should Be 'E:\PC Scanner\reports'
    }
    It 'installed: the PC''s data in ProgramData, the guardian''s in its folder there, settings / reports / logs per user' {
        $p = Get-DataPaths -AppRoot 'C:\Program Files\PC Scanner' -Kind installed -MachineRoot 'C:\ProgramData\PCScanner' -UserRoot 'C:\Users\x\AppData\Local\PCScanner' -GuardianShared $true
        @($p.Keys | Sort-Object) -join ',' | Should Be $keys
        $p.Acknowledged | Should Be 'C:\ProgramData\PCScanner\acknowledged.json'
        $p.StartupChanges | Should Be 'C:\ProgramData\PCScanner\startup-changes.json'
        $p.GuardianState | Should Be 'C:\ProgramData\PCScanner\guardian\guardian-state.json'
        $p.GuardianRequest | Should Be 'C:\ProgramData\PCScanner\guardian\guardian-open.json'
        $p.Settings | Should Be 'C:\Users\x\AppData\Local\PCScanner\settings.json'
        $p.Reports | Should Be 'C:\Users\x\AppData\Local\PCScanner\reports'
        $p.Logs | Should Be 'C:\Users\x\AppData\Local\PCScanner\logs'
        foreach ($path in $p.Values) { $path.StartsWith('C:\Program Files', [StringComparison]::OrdinalIgnoreCase) | Should Be $false }
    }
    It 'installed, no safe machine folder for the guardian: its state in the user''s own folder' {
        $p = Get-DataPaths -AppRoot 'C:\Program Files\PC Scanner' -Kind installed -MachineRoot 'C:\ProgramData\PCScanner' -UserRoot 'C:\Users\x\AppData\Local\PCScanner' -GuardianShared $false
        $p.GuardianState | Should Be 'C:\Users\x\AppData\Local\PCScanner\guardian\guardian-state.json'
        $p.GuardianRequest | Should Be 'C:\Users\x\AppData\Local\PCScanner\guardian\guardian-open.json'
    }
    It 'the folder names: PCScanner, as the remote audit log''s folder already is' {
        $script:DataFolderName | Should Be 'PCScanner'
        if (-not (Test-DevFile 'src\remote\Remote.ps1')) { return }          # the remote module is not in this edition
        Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\remote\Remote.ps1') -Raw | Should Match ([regex]::Escape("Join-Path `$env:ProgramData 'PCScanner\audit'"))
    }
}

Describe 'Data paths (3a): when the machine folder may be trusted' {
    It 'owned by Administrators / SYSTEM, only they may write, Users read: trusted' {
        Test-DataFolderTrusted -View (New-View -Rules @((New-Rule $script:Admins $script:Full), (New-Rule $script:System $script:Full), (New-Rule $script:Users $script:Read))) | Should Be $true
        Test-DataFolderTrusted -View (New-View -Owner $script:System -Rules @(New-Rule $script:System $script:Full)) | Should Be $true
    }
    It 'owned by a user (made first by someone without rights): not trusted' {
        Test-DataFolderTrusted -View (New-View -Owner $script:UserSid -Rules @(New-Rule $script:Admins $script:Full)) | Should Be $false
    }
    It 'anyone else may write, append, create, delete, change permissions or take it: not trusted' {
        $rights = @([Security.AccessControl.FileSystemRights]::Write, [Security.AccessControl.FileSystemRights]::Modify, [Security.AccessControl.FileSystemRights]::FullControl,
            [Security.AccessControl.FileSystemRights]::CreateFiles, [Security.AccessControl.FileSystemRights]::AppendData, [Security.AccessControl.FileSystemRights]::Delete,
            [Security.AccessControl.FileSystemRights]::ChangePermissions, [Security.AccessControl.FileSystemRights]::TakeOwnership, [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles)
        foreach ($sid in $script:Users, 'S-1-5-11', 'S-1-1-0', 'S-1-5-4', $script:UserSid, 'S-1-3-0') {
            foreach ($right in $rights) {
                Test-DataFolderTrusted -View (New-View -Rules @((New-Rule $script:Admins $script:Full), (New-Rule $sid ([int64]$right)))) | Should Be $false
            }
        }
        Test-DataFolderTrusted -View (New-View -Rules @(New-Rule $script:Users 0x40000000)) | Should Be $false          # GENERIC_WRITE
    }
    It 'a Deny rule never makes it untrusted; Users reading never does' {
        Test-DataFolderTrusted -View (New-View -Rules @((New-Rule $script:Users $script:Full -Allow $false), (New-Rule $script:Users $script:Read))) | Should Be $true
    }
    It 'the guardian''s folder: Users may write it on purpose - but its owner must still be an administrator' {
        Test-DataFolderTrusted -View (New-View -Rules @(New-Rule $script:Users $script:Modify)) -AllowUsersWrite | Should Be $true
        Test-DataFolderTrusted -View (New-View -Owner $script:UserSid -Rules @(New-Rule $script:Users $script:Modify)) -AllowUsersWrite | Should Be $false
    }
    It 'nothing read (no owner): not trusted' {
        Test-DataFolderTrusted -View $null | Should Be $false
        Test-DataFolderTrusted -View (New-View -Owner '') | Should Be $false
    }
    It 'a folder of this test run (owned by the user running it) is read for real - and not trusted' {
        $dir = Join-Path $script:TestTemp ('acl-' + [guid]::NewGuid().ToString('N'))
        [void](New-Item -ItemType Directory -Path $dir)
        try {
            $view = Get-DataAclView -Path $dir
            $view.Owner | Should Match '^S-1-'
            @($view.Rules).Count -gt 0 | Should Be $true
            if (-not (Test-IsAdmin)) { Test-DataFolderTrusted -View $view | Should Be $false }
        }
        finally { Remove-Item -LiteralPath $dir -Recurse -Force }
    }
}

Describe 'Data paths (3a): the machine folder''s security' {
    $rules = { param($Security) @($Security.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | ForEach-Object { '{0}={1}' -f $_.IdentityReference.Value, $_.FileSystemRights }) | Sort-Object }
    It 'owner Administrators, nothing inherited from ProgramData, SYSTEM / Administrators full control, Users read' {
        $s = New-DataFolderSecurity
        $s.GetOwner([Security.Principal.SecurityIdentifier]).Value | Should Be $script:Admins
        $s.AreAccessRulesProtected | Should Be $true
        (& $rules $s) -join ',' | Should Be ((@("$script:Users=ReadAndExecute, Synchronize", "$script:System=FullControl", "$script:Admins=FullControl") | Sort-Object) -join ',')
        Test-DataFolderTrusted -View ([pscustomobject]@{ Owner = $script:Admins; Rules = @($s.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | ForEach-Object { New-Rule $_.IdentityReference.Value ([int64]$_.FileSystemRights) }) }) | Should Be $true
    }
    It 'the guardian''s folder: the same, and Users may modify' {
        $s = New-DataFolderSecurity -Guardian
        (& $rules $s) -join ',' | Should Match "$([regex]::Escape($script:Users))=Modify"
        $s.AreAccessRulesProtected | Should Be $true
    }
    It 'made in ONE step with its security (no moment another user could take it)' {
        (Get-Command New-DataFolder).Definition | Should Match 'CreateDirectory\(\$Path, \(New-DataFolderSecurity'
    }
}

Describe 'Data paths (3a): PC Scanner with rights makes, keeps or repairs the machine folder (stand-ins)' {
    Mock Write-Log { $global:DataLog.Add("[$Level] $Message") }
    $root = 'C:\ProgramData\PCScanner-test'
    $global:DataRoot = $root          # the stand-ins below see only script variables
    $setUp = {
        param([bool]$Exists = $true, $RootView, [hashtable]$Files = @{}, [bool]$GuardianExists = $true, [bool]$RepairWorks = $true)
        $global:DataLog = New-Object Collections.Generic.List[string]
        $global:DataT = @{ Exists = $Exists; RootView = $RootView; Files = $Files; GuardianExists = $GuardianExists; RepairWorks = $RepairWorks; Made = @(); Secured = @(); Aside = @() }
        Mock Test-Path { if ($LiteralPath -eq $global:DataRoot) { return $global:DataT.Exists }; if ($LiteralPath -eq "$($global:DataRoot)\guardian") { return $global:DataT.GuardianExists }; [bool]$global:DataT.Files.ContainsKey([string]@($LiteralPath)[0]) }
        Mock New-DataFolder { $global:DataT.Made += "$Path|$([bool]$Guardian)" }
        Mock Set-DataFolderSecurity { $global:DataT.Secured += "$Path|$([bool]$Guardian)"; if ($Path -eq $global:DataRoot -and $global:DataT.RepairWorks) { $global:DataT.RootView = New-View -Rules @(New-Rule $script:Admins $script:Full) } }
        Mock Get-DataAclView { if ($Path -eq $global:DataRoot) { $global:DataT.RootView } else { $global:DataT.Files[$Path] } }
        Mock Move-DataFileAside { $global:DataT.Aside += $Path; "$Path.untrusted-x" }
    }
    $trusted = New-View -Rules @((New-Rule $script:Admins $script:Full), (New-Rule $script:Users $script:Read))
    It 'missing: made with its security, with the guardian''s folder' {
        & $setUp -Exists $false
        Initialize-MachineDataFolder -Root $root | Should Be 'created'
        $global:DataT.Made -join ',' | Should Be "$root|False,$root\guardian|True"
    }
    It 'there and trusted: left as it is (the guardian''s folder made when missing)' {
        & $setUp -RootView $trusted -GuardianExists $false -Files @{ "$root\acknowledged.json" = $trusted }
        Initialize-MachineDataFolder -Root $root | Should Be 'trusted'
        $global:DataT.Secured.Count | Should Be 0
        $global:DataT.Aside.Count | Should Be 0
        $global:DataT.Made -join ',' | Should Be "$root\guardian|True"
    }
    It 'made first by a user: repaired, and the data file that user planted is moved aside, never read' {
        $planted = New-View -Owner $script:UserSid -Rules @(New-Rule $script:UserSid $script:Full)
        & $setUp -RootView (New-View -Owner $script:UserSid -Rules @(New-Rule $script:UserSid $script:Full)) -Files @{ "$root\acknowledged.json" = $planted; "$root\startup-changes.json" = $trusted }
        Initialize-MachineDataFolder -Root $root | Should Be 'repaired'
        $global:DataT.Secured -join ',' | Should Be "$root|False,$root\guardian|True"
        $global:DataT.Aside -join ',' | Should Be "$root\acknowledged.json"
        ($global:DataLog -join ' ') | Should Match 'not safe'
        ($global:DataLog -join ' ') | Should Match 'moved aside'
    }
    It 'a trusted folder with one file a user may write: that file moved aside' {
        & $setUp -RootView $trusted -Files @{ "$root\startup-changes.json" = (New-View -Rules @(New-Rule $script:Users $script:Modify)) }
        Initialize-MachineDataFolder -Root $root | Should Be 'repaired'
        $global:DataT.Aside -join ',' | Should Be "$root\startup-changes.json"
    }
    It 'cannot be repaired: untrusted, said in the log, nothing moved' {
        & $setUp -RootView (New-View -Owner $script:UserSid) -RepairWorks $false -Files @{ "$root\acknowledged.json" = $trusted }
        Initialize-MachineDataFolder -Root $root | Should Be 'untrusted'
        ($global:DataLog -join ' ') | Should Match 'cannot be used safely'
    }
}

Describe 'Data paths (3a): without rights, and what an untrusted folder means' {
    $saved = @{ Kind = $script:InstallKind; Trusted = $script:MachineDataTrusted; Ack = $script:Paths.Acknowledged; Startup = $script:Paths.StartupChanges }
    Mock Write-Log { }
    try {
        It 'only PC Scanner of an installed copy, with rights, not the demo, makes or repairs anything' {
            Mock Initialize-MachineDataFolder { 'created' }
            Mock Move-AppFolderData { @() }
            Mock Resolve-DataPaths { @{} }
            $script:InstallKind = 'installed'; $script:DemoMode = $false
            Initialize-DataFolders -IsAdmin $false
            Assert-MockCalled Initialize-MachineDataFolder -Times 0 -Exactly -Scope It
            $script:InstallKind = 'portable'
            Initialize-DataFolders -IsAdmin $true
            Assert-MockCalled Initialize-MachineDataFolder -Times 0 -Exactly -Scope It
            $script:InstallKind = 'installed'; $script:DemoMode = $true
            Initialize-DataFolders -IsAdmin $true
            Assert-MockCalled Initialize-MachineDataFolder -Times 0 -Exactly -Scope It
            $script:DemoMode = $false
            Initialize-DataFolders -IsAdmin $true
            Assert-MockCalled Initialize-MachineDataFolder -Times 1 -Exactly -Scope It
            Assert-MockCalled Move-AppFolderData -Times 1 -Exactly -Scope It
        }
        It 'a folder it could not make safe: no data moved into it, nothing of it used' {
            Mock Initialize-MachineDataFolder { 'untrusted' }
            Mock Move-AppFolderData { @() }
            Mock Resolve-DataPaths { @{} }
            $script:InstallKind = 'installed'; $script:DemoMode = $false
            Initialize-DataFolders -IsAdmin $true
            Assert-MockCalled Move-AppFolderData -Times 0 -Exactly -Scope It
            $script:MachineDataTrusted | Should Be $false
        }
        It 'without rights, a folder that is not trusted: an accepted finding is not accepted, nothing is saved - nothing hidden' {
            $script:InstallKind = 'installed'; $script:MachineDataTrusted = $false
            $ack = Join-Path $script:TestTemp 'ack-untrusted.json'
            $startup = Join-Path $script:TestTemp 'startup-untrusted.json'
            [IO.File]::WriteAllText($ack, '{"x":[{"id":"perf-1","key":"perfX","sev":"Warning","at":"2026-11-28","pc":"PC"}]}')
            [IO.File]::WriteAllText($startup, '[{"Pc":"PC","Name":"x"}]')
            $script:Paths.Acknowledged = $ack; $script:Paths.StartupChanges = $startup
            (Read-Acknowledgements).Count | Should Be 0
            @(Get-StartupChanges).Count | Should Be 0
            Save-Acknowledgements -All @{ y = @([pscustomobject]@{ id = 'a'; key = 'b'; sev = 'Warning'; at = ''; pc = '' }) }
            Save-StartupChanges -Changes @([pscustomobject]@{ Pc = 'PC'; Name = 'y' })
            [IO.File]::ReadAllText($ack) | Should Match '"x"'          # untouched
            [IO.File]::ReadAllText($startup) | Should Match '"x"'
            # trusted again (or portable): read as before
            $script:MachineDataTrusted = $true
            (Read-Acknowledgements).Count | Should Be 1
            $script:InstallKind = 'portable'; $script:MachineDataTrusted = $false
            (Read-Acknowledgements).Count | Should Be 1
            Remove-Item -LiteralPath $ack, $startup -Force
        }
        It 'without rights the folder is only read when trusted, and a missing one counts as empty' {
            Mock Test-Path { $false } -ParameterFilter { $LiteralPath -eq 'C:\ProgramData\PCScanner-x' }
            Test-MachineDataReadable -Root 'C:\ProgramData\PCScanner-x' | Should Be $true
            Mock Test-Path { $true } -ParameterFilter { $LiteralPath -eq 'C:\ProgramData\PCScanner-y' }
            Mock Get-DataAclView { New-View -Owner $script:UserSid }
            Test-MachineDataReadable -Root 'C:\ProgramData\PCScanner-y' | Should Be $false
        }
        It 'the guardian never makes or repairs the machine folder' {
            foreach ($file in 'Guardian.ps1', 'Guardian.Run.ps1', 'Guardian.Tray.ps1', 'Guardian.Loop.ps1', 'Start-Guardian.ps1') {
                Get-Content -LiteralPath (Join-Path $script:RepoRoot "src\guardian\$file") -Raw | Should Not Match 'Initialize-DataFolders|Initialize-MachineDataFolder|New-DataFolder|Set-DataFolderSecurity'
            }
        }
    }
    finally {
        $script:InstallKind = $saved.Kind; $script:MachineDataTrusted = $saved.Trusted; $script:Paths.Acknowledged = $saved.Ack; $script:Paths.StartupChanges = $saved.Startup; $script:DemoMode = $false
    }
}

Describe 'Data paths (3a): data found next to an installed copy is moved once' {
    Mock Write-Log { $script:MoveLog.Add($Message) }
    $make = {
        $base = Join-Path $script:TestTemp ('move-' + [guid]::NewGuid().ToString('N'))
        $app = Join-Path $base 'app'; $machine = Join-Path $base 'machine'; $user = Join-Path $base 'user'
        foreach ($d in $app, (Join-Path $app 'logs'), (Join-Path $app 'reports')) { [void](New-Item -ItemType Directory -Path $d -Force) }
        foreach ($f in 'settings.json', 'acknowledged.json', 'startup-changes.json', 'guardian-state.json', 'logs\pcscanner-2026-11-28.log', 'reports\report-1.html') {
            [IO.File]::WriteAllText((Join-Path $app $f), "old $f")
        }
        @{ Base = $base; App = $app; Paths = (Get-DataPaths -AppRoot $app -Kind installed -MachineRoot $machine -UserRoot $user -GuardianShared $true) }
    }
    It 'each file to its new place; logs and reports file by file' {
        $script:MoveLog = New-Object Collections.Generic.List[string]
        $t = & $make
        try {
            $moved = @(Move-AppFolderData -AppRoot $t.App -Paths $t.Paths)
            $moved.Count | Should Be 6
            [IO.File]::ReadAllText($t.Paths.Settings) | Should Be 'old settings.json'
            [IO.File]::ReadAllText($t.Paths.Acknowledged) | Should Be 'old acknowledged.json'
            [IO.File]::ReadAllText($t.Paths.GuardianState) | Should Be 'old guardian-state.json'
            Test-Path -LiteralPath (Join-Path $t.Paths.Logs 'pcscanner-2026-11-28.log') | Should Be $true
            Test-Path -LiteralPath (Join-Path $t.Paths.Reports 'report-1.html') | Should Be $true
            Test-Path -LiteralPath (Join-Path $t.App 'settings.json') | Should Be $false
            # a second start: nothing left to move
            @(Move-AppFolderData -AppRoot $t.App -Paths $t.Paths).Count | Should Be 0
        }
        finally { Remove-Item -LiteralPath $t.Base -Recurse -Force }
    }
    It 'what is at the new place already is never overwritten: both kept, the log says so' {
        $script:MoveLog = New-Object Collections.Generic.List[string]
        $t = & $make
        try {
            [void](New-Item -ItemType Directory -Path (Split-Path -Parent $t.Paths.Settings) -Force)
            [IO.File]::WriteAllText($t.Paths.Settings, 'new')
            $moved = @(Move-AppFolderData -AppRoot $t.App -Paths $t.Paths)
            $moved -contains 'settings.json' | Should Be $false
            [IO.File]::ReadAllText($t.Paths.Settings) | Should Be 'new'
            Test-Path -LiteralPath (Join-Path $t.App 'settings.json') | Should Be $true
            ($script:MoveLog -join ' ') | Should Match 'both kept'
        }
        finally { Remove-Item -LiteralPath $t.Base -Recurse -Force }
    }
}

Describe 'Data paths (3a): the app as it is loaded' {
    It 'every data path of this (portable) test run points into the test temp folder, the update log follows the logs' {
        $script:InstallKind | Should Be 'portable'
        Test-MachineDataUsable | Should Be $true
        (Get-Command Start-Updater).Definition | Should Match 'Join-Path \$script:Paths\.Logs ''update\.log'''
    }
    It 'Resolve-DataPaths of a portable copy: the paths of before, nothing made' {
        $p = Resolve-DataPaths -AppRoot 'E:\PC Scanner' -Kind portable
        $p.Settings | Should Be 'E:\PC Scanner\settings.json'
    }
}
