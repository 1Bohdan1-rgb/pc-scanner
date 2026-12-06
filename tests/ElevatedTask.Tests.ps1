. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# The elevated tasks of an installed PC Scanner (1.2, item 3c, src\setup\ElevatedTask.ps1): "Start without prompt" of one
# account and the SYSTEM disk reader. Nothing is registered, removed or started here: the Task Scheduler is a stand-in,
# the folders are descriptions or temp folders of this test run.

$script:Admins = 'S-1-5-32-544'; $script:System = 'S-1-5-18'; $script:Ti = 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
$script:UsersSid = 'S-1-5-32-545'; $script:AuthUsers = 'S-1-5-11'; $script:Everyone = 'S-1-1-0'; $script:Interactive = 'S-1-5-4'; $script:CreatorOwner = 'S-1-3-0'
$script:Me = 'S-1-5-21-1111111111-2222222222-3333333333-1001'
$script:Full = [int64][Security.AccessControl.FileSystemRights]::FullControl
$script:ReadX = [int64][Security.AccessControl.FileSystemRights]::ReadAndExecute
$script:Pf = @('C:\Program Files', 'C:\Program Files (x86)')
$script:Root = 'C:\Program Files\PC Scanner'
$script:Tools = @{ Cmd = 'C:\Windows\System32\cmd.exe'; PowerShell = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'; Schtasks = 'C:\Windows\System32\schtasks.exe'
    Modules = 'C:\Windows\System32\WindowsPowerShell\v1.0\Modules' }
function New-AclRule { param([string]$Sid, [int64]$Rights, [bool]$InheritOnly = $false, [bool]$Allow = $true) [pscustomobject]@{ Sid = $Sid; Rights = $Rights; Allow = $Allow; InheritOnly = $InheritOnly } }
# What Program Files gives an installed folder and its files: Administrators / SYSTEM / TrustedInstaller full, Users read,
# CREATOR OWNER full for children only.
function Get-GoodRules { @((New-AclRule $script:Admins $script:Full), (New-AclRule $script:System $script:Full), (New-AclRule $script:Ti $script:Full), (New-AclRule $script:UsersSid $script:ReadX), (New-AclRule $script:CreatorOwner $script:Full -InheritOnly $true)) }
function New-Entry { param([string]$Path, [bool]$IsFolder = $false, [bool]$IsLink = $false, [string]$Owner = $script:Admins, [object[]]$Rules = (Get-GoodRules), [bool]$OnTheWay = $false)
    [pscustomobject]@{ Path = $Path; IsFolder = $IsFolder; IsLink = $IsLink; View = [pscustomobject]@{ Owner = $Owner; Rules = @($Rules) }; OnTheWay = $OnTheWay } }
function Get-GoodTree {
    @((New-Entry 'C:\Program Files' -IsFolder $true -OnTheWay $true -Owner $script:Ti -Rules @(New-AclRule $script:UsersSid $script:Full -InheritOnly $true)),
        (New-Entry $script:Root -IsFolder $true), (New-Entry "$script:Root\PC Scanner.exe"), (New-Entry "$script:Root\src" -IsFolder $true),
        (New-Entry "$script:Root\src\PCScanner.ps1"), (New-Entry "$script:Root\src\setup\ElevatedTask.ps1" -Owner $script:Ti))
}
function Get-Problems { param([object[]]$Entries, [string]$Root = $script:Root) @(Get-AppTreeProblems -Root $Root -Entries $Entries -ProgramFiles $script:Pf) }

Describe 'Elevated task (3c): may an elevated task run this copy?' {
    It 'installed, owned by administrators, nobody else may change anything: nothing stops it (CREATOR OWNER of Program Files is no problem)' {
        @(Get-Problems (Get-GoodTree)).Count | Should Be 0
    }
    It 'a portable copy: never' {
        @(Get-Problems (Get-GoodTree) -Root 'E:\PC Scanner') -join '' | Should Match 'not installed in Program Files'
        @(Get-Problems (Get-GoodTree) -Root 'C:\Program Files Evil\PC Scanner') -join '' | Should Match 'not installed'
    }
    It 'Users, Authenticated Users, Everyone, INTERACTIVE or the user may change the folder - or one file in it: never' {
        foreach ($sid in $script:UsersSid, $script:AuthUsers, $script:Everyone, $script:Interactive, $script:Me) {
            foreach ($right in 'Write', 'Modify', 'FullControl', 'CreateFiles', 'AppendData', 'Delete', 'ChangePermissions', 'TakeOwnership', 'WriteData') {
                $bad = New-AclRule $sid ([int64][Security.AccessControl.FileSystemRights]$right)
                $tree = Get-GoodTree; $tree[1].View.Rules = @($tree[1].View.Rules) + $bad
                @(Get-Problems $tree) -join '' | Should Match ([regex]::Escape("$($script:Root): $sid may change it"))
                $tree = Get-GoodTree; $tree[4].View.Rules = @($tree[4].View.Rules) + $bad
                @(Get-Problems $tree) -join '' | Should Match ([regex]::Escape("PCScanner.ps1: $sid may change it"))
            }
        }
    }
    It 'a right to change it given to anyone but administrators counts too - even for children only, inside the app folder? no: those children are checked themselves' {
        $tree = Get-GoodTree; $tree[1].View.Rules = @($tree[1].View.Rules) + (New-AclRule $script:UsersSid $script:Full -InheritOnly $true)
        @(Get-Problems $tree).Count | Should Be 0
        $tree = Get-GoodTree; $tree[4].View.Rules = @($tree[4].View.Rules) + (New-AclRule $script:UsersSid $script:Full)
        @(Get-Problems $tree).Count | Should Be 1
    }
    It 'owned by a user, or permissions not readable: never' {
        $tree = Get-GoodTree; $tree[4].View.Owner = $script:Me
        @(Get-Problems $tree) -join '' | Should Match "owned by $([regex]::Escape($script:Me))"
        $tree = Get-GoodTree; $tree[3].View = $null
        @(Get-Problems $tree) -join '' | Should Match 'could not be read'
    }
    It 'a junction or symbolic link in it, or on the way to it: never (Program Files'' own rights do not count)' {
        $tree = Get-GoodTree; $tree[3].IsLink = $true
        @(Get-Problems $tree) -join '' | Should Match 'junction or symbolic link'
        $tree = Get-GoodTree; $tree[0].IsLink = $true
        @(Get-Problems $tree) -join '' | Should Match 'C:\\Program Files: a junction'
    }
    It 'a % in the folder name (the Task Scheduler would expand it): never; at most -Max problems are named' {
        @(Get-Problems (Get-GoodTree) -Root 'C:\Program Files\PC %USERNAME%') -join '' | Should Match 'a % in it'
        $tree = @(1..9 | ForEach-Object { New-Entry "$script:Root\f$_" -Owner $script:Me })
        @(Get-AppTreeProblems -Root $script:Root -Entries $tree -ProgramFiles $script:Pf -Max 5).Count | Should Be 5
    }
    It 'a real folder of this test run is read with .NET: every file, links listed but not followed, a user''s own folder refused' {
        $base = Join-Path $script:TestTemp ('tree-' + [guid]::NewGuid().ToString('N'))
        $app = Join-Path $base 'PC Scanner'
        $outside = Join-Path $base 'outside'
        foreach ($d in (Join-Path $app 'src\setup'), $outside) { [void](New-Item -ItemType Directory -Path $d -Force) }
        [IO.File]::WriteAllText((Join-Path $app 'src\setup\a.ps1'), 'x')
        [IO.File]::WriteAllText((Join-Path $outside 'secret.ps1'), 'x')
        cmd /c mklink /J "$(Join-Path $app 'src\link')" "$outside" | Out-Null
        try {
            $entries = @(Get-AppTreeEntries -Root $app)
            @($entries | Where-Object { $_.Path -like '*a.ps1' }).Count | Should Be 1
            @($entries | Where-Object { $_.Path -like '*secret.ps1' }).Count | Should Be 0          # never followed
            @($entries | Where-Object { $_.Path -like '*\link' -and $_.IsLink }).Count | Should Be 1
            @($entries | Where-Object { $_.OnTheWay -and $_.Path -eq $base }).Count | Should Be 1
            $problems = @(Get-AppTreeProblems -Root $app -ProgramFiles @($base))
            ($problems -join ' ') | Should Match 'junction or symbolic link|owned by|may change it'
        }
        finally { cmd /c rmdir "$(Join-Path $app 'src\link')" 2>$null | Out-Null; Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'Windows'' own programs are Microsoft''s: cmd.exe of this PC is, a file of the test run is not' {
        Test-MicrosoftSigned -Path (Get-SystemToolPaths).Cmd | Should Be $true
        $fake = Join-Path $script:TestTemp 'cmd.exe'
        [IO.File]::WriteAllText($fake, 'MZ')
        try { Test-MicrosoftSigned -Path $fake | Should Be $false } finally { Remove-Item -LiteralPath $fake -Force }
    }
    It 'Windows'' own programs: from Windows itself (System32), never from the environment' {
        $tools = Get-SystemToolPaths
        $system = [Environment]::GetFolderPath('System')
        $tools.Cmd | Should Be (Join-Path $system 'cmd.exe')
        $tools.PowerShell | Should Be (Join-Path $system 'WindowsPowerShell\v1.0\powershell.exe')
        (Get-Command Get-SystemToolPaths).Definition | Should Not Match '\$env:'
    }
}

Describe 'Elevated task (3c): the environment of the elevated PowerShell' {
    It 'variables that load code into .NET or change PowerShell are named; ordinary ones are not' {
        $env = @{ COR_ENABLE_PROFILING = '1'; COR_PROFILER = '{x}'; COMPlus_ETWEnabled = '0'; complus_InstallRoot = 'C:\x'; DOTNET_x = '1'; CORECLR_PROFILER = 'y'
            APPDOMAIN_MANAGER_ASM = 'a'; __COMPAT_LAYER = 'RunAsInvoker'; PSExecutionPolicyPreference = 'Bypass'; __PSLockdownPolicy = '8'
            PATH = 'C:\x'; PSModulePath = 'C:\y'; COMPUTERNAME = 'PC'; CORNER = 'z' }
        $expected = @('APPDOMAIN_MANAGER_ASM', 'COMPlus_ETWEnabled', 'complus_InstallRoot', 'COR_ENABLE_PROFILING', 'COR_PROFILER', 'CORECLR_PROFILER', 'DOTNET_x', 'PSExecutionPolicyPreference', '__COMPAT_LAYER', '__PSLockdownPolicy') | Sort-Object
        @(Get-ForbiddenVariables -Environment $env) -join ',' | Should Be ($expected -join ',')
        @(Get-ForbiddenVariables -Environment @{ PATH = 'x' }).Count | Should Be 0
    }
    It 'every variable cmd clears is one the elevated process would refuse anyway (the two lists agree)' {
        foreach ($name in $script:ElevatedClearedVariables) { $name | Should Match $script:ElevatedForbiddenVariable }
    }
    It 'the command: cmd.exe /D (no AutoRun) /S /C, every listed variable cleared, PSModulePath = Windows'' own, then powershell.exe by its full path' {
        $c = Get-ElevatedStartCommand -AppRoot $script:Root -Tools $script:Tools
        $c.Execute | Should Be 'C:\Windows\System32\cmd.exe'
        $c.Arguments | Should Match '^/D /S /C "'
        foreach ($name in $script:ElevatedClearedVariables) { $c.Arguments | Should Match ([regex]::Escape("set `"$name=`" & ")) }
        $c.Arguments | Should Match ([regex]::Escape('set "PSModulePath=C:\Windows\System32\WindowsPowerShell\v1.0\Modules" & "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" '))
        $c.Arguments | Should Match ([regex]::Escape('-NoProfile -NonInteractive -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "C:\Program Files\PC Scanner\src\PCScanner.ps1" -HideConsole -FromTask"') + '$')
        $c.WorkingDirectory | Should Be $script:Root
    }
    It 'no % anywhere (the Task Scheduler expands it from the user''s environment); a path with % or a quote is refused' {
        $c = Get-ElevatedStartCommand -AppRoot $script:Root -Tools $script:Tools
        ($c.Execute + $c.Arguments + $c.WorkingDirectory).Contains('%') | Should Be $false
        { Get-ElevatedStartCommand -AppRoot 'C:\Program Files\PC %X%' -Tools $script:Tools } | Should Throw 'a % or a quote'
        { Get-ElevatedStartCommand -AppRoot 'C:\Program Files\PC"x' -Tools $script:Tools } | Should Throw 'a % or a quote'
    }
}

Describe 'Elevated task (3c): the two tasks as the Task Scheduler gets them' {
    It '"Start without prompt": this account, interactive, highest rights, no trigger, only it / SYSTEM / Administrators may see or run it' {
        $c = Get-ElevatedStartCommand -AppRoot $script:Root -Tools $script:Tools
        $text = Get-ElevatedStartTaskXml -Sid $script:Me -Command $c
        $text.Contains('%') | Should Be $false
        [xml]$x = $text
        $x.Task.Principals.Principal.UserId | Should Be $script:Me
        $x.Task.Principals.Principal.LogonType | Should Be 'InteractiveToken'
        $x.Task.Principals.Principal.RunLevel | Should Be 'HighestAvailable'
        $x.Task.Triggers | Should Be $null
        $x.Task.RegistrationInfo.SecurityDescriptor | Should Be "D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;GRGX;;;$script:Me)"
        $x.Task.Actions.Exec.Command | Should Be $c.Execute
        $x.Task.Actions.Exec.Arguments | Should Be $c.Arguments          # the quotes survive the XML
        $x.Task.Actions.Exec.WorkingDirectory | Should Be $script:Root
        Get-ElevatedTaskName -Sid $script:Me | Should Be "Start without prompt - $script:Me"
        $script:ElevatedTaskFolder | Should Be '\PC Scanner\'
    }
    It 'only for an account (S-1-5-21-...): never SYSTEM, a group or anything else' {
        $c = Get-ElevatedStartCommand -AppRoot $script:Root -Tools $script:Tools
        foreach ($sid in 'S-1-5-18', 'S-1-5-32-544', 'x', "$script:Me)(A;;FA;;;WD") { { Get-ElevatedStartTaskXml -Sid $sid -Command $c } | Should Throw 'Not the SID of an account' }
    }
    It 'the disk reader: SYSTEM, at start-up and daily, "PC Scanner.exe" /disk-reader of the app folder (no window at all), at most 10 minutes' {
        $text = Get-DiskReaderTaskXml -AppRoot $script:Root -Tools $script:Tools -Launcher "$script:Root\PC Scanner.exe"
        $text.Contains('%') | Should Be $false
        [xml]$x = $text
        $x.Task.Principals.Principal.UserId | Should Be 'S-1-5-18'
        $x.Task.Principals.Principal.RunLevel | Should Be 'HighestAvailable'
        @($x.Task.Triggers.BootTrigger).Count | Should Be 1
        $x.Task.Triggers.CalendarTrigger.ScheduleByDay.DaysInterval | Should Be '1'
        $x.Task.Actions.Exec.Command | Should Be 'C:\Program Files\PC Scanner\PC Scanner.exe'
        $x.Task.Actions.Exec.Arguments | Should Be '/disk-reader'
        $x.Task.Settings.ExecutionTimeLimit | Should Be 'PT10M'
    }
    It 'the disk reader without the .exe (never built): powershell.exe by its full path, DiskCounters.ps1 of the app folder, as before' {
        [xml]$x = Get-DiskReaderTaskXml -AppRoot $script:Root -Tools $script:Tools -Launcher ''
        $x.Task.Actions.Exec.Command | Should Be $script:Tools.PowerShell
        $x.Task.Actions.Exec.Arguments | Should Be '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\Program Files\PC Scanner\src\guardian\DiskCounters.ps1"'
        $missing = Join-Path $TestDrive 'no-exe-here'
        [xml]$y = Get-DiskReaderTaskXml -AppRoot $missing -Tools $script:Tools
        $y.Task.Actions.Exec.Command | Should Be $script:Tools.PowerShell
        { Get-DiskReaderTaskXml -AppRoot $script:Root -Tools $script:Tools -Launcher 'C:\%x%\PC Scanner.exe' } | Should Throw 'Not usable in a task'
    }
}

Describe 'Elevated task (3c): "Start without prompt" on and off' {
    Mock Write-Log { }
    Mock Write-ActionLog { }
    Mock Register-ScheduledTask { }
    It 'offered only for an installed copy, with this account''s own Administrator rights, not view-only, not the demo' {
        Test-ElevatedStartOffered -Kind installed -IsAdmin $true -ViewOnly $false -Demo $false -SameUser $true | Should Be $true
        Test-ElevatedStartOffered -Kind portable -IsAdmin $true -ViewOnly $false -Demo $false -SameUser $true | Should Be $false
        Test-ElevatedStartOffered -Kind installed -IsAdmin $false -ViewOnly $false -Demo $false -SameUser $true | Should Be $false
        Test-ElevatedStartOffered -Kind installed -IsAdmin $true -ViewOnly $true -Demo $false -SameUser $true | Should Be $false
        Test-ElevatedStartOffered -Kind installed -IsAdmin $true -ViewOnly $false -Demo $true -SameUser $true | Should Be $false
        Test-ElevatedStartOffered -Kind installed -IsAdmin $true -ViewOnly $false -Demo $false -SameUser $false | Should Be $false
        Test-ElevatedStartOffered -Kind portable -IsAdmin $true -ViewOnly $false -Demo $false -SameUser $true | Should Be $false
    }
    It 'not offered (a portable copy ...): nothing registered' {
        Mock Test-ElevatedStartOffered { $false }
        (Enable-ElevatedStart -AppRoot $script:Root -Sid $script:Me -Tools $script:Tools).On | Should Be $false
        Assert-MockCalled Register-ScheduledTask -Times 0 -Exactly -Scope It
    }
    It 'everything right: ONE task, in \PC Scanner\, named for this account, its XML as above' {
        Mock Test-ElevatedStartOffered { $true }
        Mock Get-AppTreeProblems { @() }
        Mock Test-MicrosoftSigned { $true }
        $r = Enable-ElevatedStart -AppRoot $script:Root -Sid $script:Me -Tools $script:Tools
        $r.On | Should Be $true
        Assert-MockCalled Register-ScheduledTask -Times 1 -Exactly -Scope It -ParameterFilter {
            $TaskPath -eq '\PC Scanner\' -and $TaskName -eq "Start without prompt - $script:Me" -and $Xml -match 'HighestAvailable' -and $Xml -match ([regex]::Escape('-FromTask'))
        }
        Assert-MockCalled Write-ActionLog -Times 1 -Exactly -Scope It
    }
    It 'the Task Scheduler refuses: not on, and said' {
        Mock Test-ElevatedStartOffered { $true }
        Mock Get-AppTreeProblems { @() }
        Mock Test-MicrosoftSigned { $true }
        Mock Register-ScheduledTask { throw 'Access is denied' }
        $r = Enable-ElevatedStart -AppRoot $script:Root -Sid $script:Me -Tools $script:Tools
        $r.On | Should Be $false
        ($r.Problems -join ' ') | Should Match 'refused'
    }
    It 'its folder can be changed by a user, or a tool is not Microsoft''s: nothing registered, and why' {
        Mock Test-ElevatedStartOffered { $true }
        Mock Get-AppTreeProblems { @('C:\Program Files\PC Scanner\src: S-1-5-32-545 may change it') }
        Mock Test-MicrosoftSigned { $true }
        $r = Enable-ElevatedStart -AppRoot $script:Root -Sid $script:Me -Tools $script:Tools
        $r.On | Should Be $false
        ($r.Problems -join ' ') | Should Match 'may change it'
        Mock Get-AppTreeProblems { @() }
        Mock Test-MicrosoftSigned { $false } -ParameterFilter { $Path -eq 'C:\Windows\System32\cmd.exe' }
        ((Enable-ElevatedStart -AppRoot $script:Root -Sid $script:Me -Tools $script:Tools).Problems -join ' ') | Should Match 'cmd\.exe is not Windows'
        Assert-MockCalled Register-ScheduledTask -Times 0 -Exactly -Scope It
    }
    It 'off: its task removed' {
        Mock Get-ElevatedStartTask { [pscustomobject]@{ TaskName = 'x' } }
        Mock Unregister-ScheduledTask { }
        Disable-ElevatedStart -Sid $script:Me | Should Be $true
        Assert-MockCalled Unregister-ScheduledTask -Times 1 -Exactly -Scope It -ParameterFilter { $TaskPath -eq '\PC Scanner\' -and $TaskName -eq "Start without prompt - $script:Me" }
    }
    It 'the checkbox: refused = unticked again with the reasons; on / off = said' {
        $check = [pscustomobject]@{ IsChecked = $true }
        $note = [pscustomobject]@{ Text = ''; Visibility = 'Collapsed' }
        Mock Enable-ElevatedStart { @{ On = $false; Problems = @('PC Scanner is not installed in Program Files') } }
        Switch-ElevatedStart -Check $check -Note $note
        $check.IsChecked | Should Be $false
        $note.Text | Should Match 'not installed in Program Files'
        $check.IsChecked = $true
        Mock Enable-ElevatedStart { @{ On = $true; Problems = @() } }
        Switch-ElevatedStart -Check $check -Note $note
        $check.IsChecked | Should Be $true
        $note.Text | Should Be (Get-Text -Key 'about.noPrompt.on')
        $check.IsChecked = $false
        Mock Disable-ElevatedStart { $true }
        Switch-ElevatedStart -Check $check -Note $note
        $note.Text | Should Be (Get-Text -Key 'about.noPrompt.off')
    }
    It 'its texts in both languages, the checkbox off by default (no setting of its own: the task is the state)' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try { foreach ($k in 'label', 'note', 'on', 'off', 'offFailed', 'refused') { Get-Text -Key "about.noPrompt.$k" -Arguments @{ reasons = 'r' } | Should Not Match '\{\w+\}|about\.' } }
            finally { Set-Language -Code 'en' }
        }
        $xaml = Get-Content -LiteralPath $script:Paths.AboutXaml -Raw
        $xaml | Should Match '<CheckBox x:Name="NoPromptCheck" Visibility="Collapsed"'
        $xaml | Should Not Match 'NoPromptCheck"[^>]*IsChecked="True"'
    }
}

Describe 'Elevated task (3c): every start from the task checks again first (-FromTask)' {
    $calls = @{}
    It 'all right: it goes on, nothing removed' {
        $script:Removed = 0; $script:Said = $null
        Confirm-ElevatedStart -AppRoot $script:Root -Environment @{ PATH = 'x' } -Problems { @() } -Remove { $script:Removed++ } -Say { param($t) $script:Said = $t } | Should Be $true
        $script:Removed | Should Be 0
        $script:Said | Should Be $null
    }
    It 'its folder changed since: its task removed (fail-safe), said, it does not start' {
        $script:Removed = 0; $script:Said = $null
        Confirm-ElevatedStart -AppRoot $script:Root -Environment @{ PATH = 'x' } -Problems { @('C:\Program Files\PC Scanner\src: S-1-5-11 may change it') } -Remove { $script:Removed++ } -Say { param($t) $script:Said = $t } | Should Be $false
        $script:Removed | Should Be 1
        $script:Said | Should Match 'may change it'
    }
    It 'a variable that could load code into it is still there: the same' {
        $script:Removed = 0; $script:Said = $null
        Confirm-ElevatedStart -AppRoot $script:Root -Environment @{ COMPlus_Version = 'v2' } -Problems { @() } -Remove { $script:Removed++ } -Say { param($t) $script:Said = $t } | Should Be $false
        $script:Removed | Should Be 1
        $script:Said | Should Match 'COMPlus_Version'
    }
    It 'the task cannot be removed: still refused, and that is said too' {
        $script:Said = $null
        Confirm-ElevatedStart -AppRoot $script:Root -Environment @{ COR_PROFILER = 'x' } -Problems { @() } -Remove { throw 'denied' } -Say { param($t) $script:Said = $t } | Should Be $false
        $script:Said | Should Match 'could not be removed: denied'
    }
    It 'the message says what happens next, in English and Ukrainian' {
        $script:ElevatedRefusedText | Should Match 'asks for Administrator rights as before'
        $script:ElevatedRefusedText | Should Match 'попросить права адміністратора'
    }
    It 'PCScanner.ps1: the check is the very first thing, before any other file, with .NET only, PSModulePath set first' {
        $source = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\PCScanner.ps1') -Raw
        $block = $source.IndexOf('if ($FromTask) {')
        $block | Should BeGreaterThan 0
        $block -lt $source.IndexOf(". (Join-Path `$PSScriptRoot 'setup\Requirements.ps1')") | Should Be $true
        $text = $source.Substring($block, $source.IndexOf("`n}", $block) - $block)
        $lines = @($text -split "`n" | Select-Object -Skip 1)
        $lines[0] | Should Match '^\s*\$env:PSModulePath = \[IO\.Path\]::Combine\(\[Environment\]::GetFolderPath\(''System''\)'
        $text | Should Not Match 'Join-Path|Split-Path|Get-Item|Test-Path'
        $text | Should Match 'Confirm-ElevatedStart -AppRoot'
        $text | Should Match 'exit 4'
    }
    It 'PCScanner.ps1: Program Files of PSModulePath from Windows, never from the environment' {
        $source = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\PCScanner.ps1') -Raw
        $source | Should Match ([regex]::Escape("(Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'WindowsPowerShell\Modules')"))
        $source | Should Not Match ([regex]::Escape('$env:ProgramFiles'))
    }
}

Describe 'Elevated task (3c): the SYSTEM disk reader and what the guardian takes from it' {
    It 'one disk''s record: its number and counters only - no serial number, no name' {
        $disk = [pscustomobject]@{ DeviceId = '0'; FriendlyName = 'Samsung SSD 980'; SerialNumber = 'S64DNX0R123' }
        $r = ConvertTo-DiskCounterRecord -Disk $disk -Counter ([pscustomobject]@{ Wear = 3; Temperature = 41; TemperatureMax = 82 })
        @($r.Keys) -join ',' | Should Be 'Id,Wear,Temperature,TemperatureMax,Read'
        $r.Read | Should Be $true
        ($r | ConvertTo-Json) | Should Not Match 'S64DNX|Samsung'
        (ConvertTo-DiskCounterRecord -Disk $disk -Counter $null).Read | Should Be $false
    }
    $saved = @{ Kind = $script:InstallKind; Trusted = $script:MachineDataTrusted }
    $file = Join-Path $script:TestTemp 'disk-counters-test.json'
    $write = { param([datetime]$At) [IO.File]::WriteAllText($file, (@{ ReadAt = $At.ToUniversalTime().ToString('o'); Disks = @(@{ Id = '0'; Wear = 7; Temperature = 44; TemperatureMax = 80; Read = $true }, @{ Id = '1'; Read = $false }) } | ConvertTo-Json -Depth 4)) }
    try {
        It 'fresh and trusted: read (disks the reader could not read left out)' {
            $script:InstallKind = 'installed'; $script:MachineDataTrusted = $true
            & $write (Get-Date).AddHours(-3)
            $r = @(Read-DiskCounterFile -Path $file)
            $r.Count | Should Be 1
            $r[0].Wear | Should Be 7
        }
        It 'older than a day and two hours, from the future, or from a folder that is not trusted: not used' {
            $script:InstallKind = 'installed'; $script:MachineDataTrusted = $true
            & $write (Get-Date).AddHours(-30)
            Read-DiskCounterFile -Path $file | Should Be $null
            & $write (Get-Date).AddHours(3)
            Read-DiskCounterFile -Path $file | Should Be $null
            & $write (Get-Date).AddHours(-1)
            $script:MachineDataTrusted = $false
            Read-DiskCounterFile -Path $file | Should Be $null
            Read-DiskCounterFile -Path (Join-Path $script:TestTemp 'nothing.json') | Should Be $null
        }
        It 'a portable copy has no reader file' {
            Get-DiskCountersPath -Kind portable | Should Be $null
            Get-DiskCountersPath -Kind installed | Should Be (Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'PCScanner\disk-counters.json')
        }
    }
    finally { $script:InstallKind = $saved.Kind; $script:MachineDataTrusted = $saved.Trusted; Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
    It 'the guardian fills only the disks it could not read itself, by disk number' {
        $facts = [pscustomobject]@{ Disks = @([pscustomobject]@{ Id = '0'; Wear = $null; Temperature = $null; TemperatureMax = $null; Counters = $false },
                [pscustomobject]@{ Id = '1'; Wear = 2; Temperature = 30; TemperatureMax = 70; Counters = $true },
                [pscustomobject]@{ Id = '2'; Wear = $null; Temperature = $null; TemperatureMax = $null; Counters = $false }) }
        $readings = @([pscustomobject]@{ Id = '0'; Wear = 9; Temperature = 50; TemperatureMax = 80; Read = $true }, [pscustomobject]@{ Id = '1'; Wear = 99; Temperature = 99; TemperatureMax = 99; Read = $true })
        $out = Add-DiskCounterReadings -Facts $facts -Readings $readings
        $out.Disks[0].Wear | Should Be 9
        $out.Disks[0].Counters | Should Be $true
        $out.Disks[1].Wear | Should Be 2          # read by the guardian itself: kept
        $out.Disks[2].Counters | Should Be $false   # nothing for it: still "not checked"
        (Add-DiskCounterReadings -Facts $facts -Readings @()) | Should Be $facts
    }
    It 'the guardian''s tick takes them in (Guardian.Run.ps1)' {
        (Get-Command Step-GuardianTick).Definition | Should Match ([regex]::Escape('Add-DiskCounterReadings -Facts $emergency -Readings @(Read-DiskCounterFile -Now $Now)'))
    }
    It 'DiskCounters.ps1 reads only and writes one file - after checking its folder and the data folder' {
        $text = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\guardian\DiskCounters.ps1') -Raw
        $text | Should Not Match 'Set-|Remove-|New-Item|Register-|Start-Process|Invoke-Expression|Clear-|Reset-|Repair-|Optimize-'
        $text | Should Match 'Get-StorageReliabilityCounter'
        $text | Should Match ([regex]::Escape("if (@(Get-AppTreeProblems -Root `$AppRoot).Count) { return 4 }"))
        $text | Should Match 'Test-DataFolderTrusted'
        $text | Should Match ([regex]::Escape('[IO.Path]::Combine($folder, $script:DiskCountersFile)'))
        $text.IndexOf('Get-AppTreeProblems') -lt $text.IndexOf('Get-DiskCounterRecords)') | Should Be $true
    }
}

Describe 'Elevated task (3c): the disk reader comes and goes with the guardian''s schedule' {
    Mock Write-Log { }
    Mock Register-ScheduledTask { }
    $saved = $script:InstallKind
    try {
        It 'a portable copy, no rights, or a folder a user may change: no SYSTEM task' {
            $script:InstallKind = 'portable'
            (Register-DiskReaderTask -AppRoot $script:Root -IsAdmin $true).Why | Should Match 'not installed'
            $script:InstallKind = 'installed'
            (Register-DiskReaderTask -AppRoot $script:Root -IsAdmin $false).Why | Should Match 'Administrator rights'
            Mock Get-AppTreeProblems { @('x: S-1-5-32-545 may change it') }
            (Register-DiskReaderTask -AppRoot $script:Root -IsAdmin $true).Why | Should Match 'not safe for a SYSTEM task'
            Assert-MockCalled Register-ScheduledTask -Times 0 -Exactly -Scope It
        }
        It 'installed, with rights, a safe folder: registered in \PC Scanner\ as SYSTEM' {
            $script:InstallKind = 'installed'
            Mock Get-AppTreeProblems { @() }
            (Register-DiskReaderTask -AppRoot $script:Root -IsAdmin $true).Registered | Should Be $true
            Assert-MockCalled Register-ScheduledTask -Times 1 -Exactly -Scope It -ParameterFilter { $TaskPath -eq '\PC Scanner\' -and $TaskName -eq 'Disk health reader' -and $Xml -match '<UserId>S-1-5-18</UserId>' }
        }
        It 'the guardian''s schedule off: the disk reader goes too' {
            (Get-Command Register-GuardianSchedule).Definition | Should Match ([regex]::Escape('if (Unregister-DiskReaderTask) {'))
            (Get-Command Register-GuardianSchedule).Definition | Should Match ([regex]::Escape('$reader = Register-DiskReaderTask'))
        }
    }
    finally { $script:InstallKind = $saved }
}
