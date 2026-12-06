. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# "PC Scanner.exe", the launcher people double-click (src\launcher\Launcher.cs, built by tools\Build-Launcher.ps1).
# Its logic runs here against a stand-in for Windows: no UAC prompt, no PowerShell window, nothing started.

$script:LauncherSource = Join-Path $script:RepoRoot 'src\launcher\Launcher.cs'
$script:BuildLauncher = Join-Path $script:RepoRoot 'tools\Build-Launcher.ps1'

if (-not ('PcScanner.FakeLauncherHost' -as [type])) {
    $fake = @'
namespace PcScanner {
    public class FakeLauncherHost : ILauncherHost {
        public int Major = 10; public bool Elevated; public bool ScriptThere = true; public bool DeclineUac; public bool FailAll;
        public bool Installed; public int TaskExit = 1; public string Sid = "S-1-5-21-1-2-3-1001";
        public System.Collections.Generic.List<string> Calls = new System.Collections.Generic.List<string>(); public string Error;
        // the sign of life: what the wait gives (Ready = PC Scanner's window came), and what the launcher asked for
        public ReadyWait Wait = ReadyWait.Ready; public int WaitExitCode; public bool Prepared; public int Started;
        public System.Collections.Generic.List<string> Waits = new System.Collections.Generic.List<string>();
        public int WindowsMajor() { return Major; }
        public bool IsElevated() { return Elevated; }
        public string PowerShellPath() { return @"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"; }
        public string SchtasksPath() { return @"C:\Windows\System32\schtasks.exe"; }
        public string UserSid() { return Sid; }
        public string LocalAppData() { return @"C:\Users\someone\AppData\Local"; }
        public bool InProgramFiles(string root) { return Installed; }
        public bool FileExists(string path) { return ScriptThere; }
        public object Start(string file, string arguments, bool elevate, bool hidden) {
            Calls.Add((elevate ? "runas" : "open") + "|" + (hidden ? "hidden" : "shown") + "|" + file + "|" + arguments);
            if (FailAll || (elevate && DeclineUac)) throw new System.ComponentModel.Win32Exception(1223, "The operation was canceled by the user");
            Started++;
            return "process " + Started;
        }
        public int RunAndWait(string file, string arguments) { Calls.Add("wait|" + file + "|" + arguments); return file.EndsWith("schtasks.exe") ? TaskExit : 3; }
        public void PrepareReadySignal() { if (Calls.Count > 0) throw new System.InvalidOperationException("the sign of life must exist before anything is started"); Prepared = true; }
        public ReadyWait WaitUntilReady(object process, int timeoutMs, out int exitCode) {
            if (!Prepared) throw new System.InvalidOperationException("waited without a sign of life");
            Waits.Add((process == null ? "no process" : (string)process) + "|" + timeoutMs);
            exitCode = WaitExitCode; return Wait;
        }
        public void ShowError(string text) { Error = text; }
        // the "downloaded" mark: when it was taken off (how many calls came before it), for which folder
        public int UnblockCalls; public int CallsBeforeUnblock = -1; public string UnblockRoot; public bool UnblockThrows;
        public int UnblockOwnFiles(string root) {
            UnblockCalls++; CallsBeforeUnblock = Calls.Count; UnblockRoot = root;
            if (UnblockThrows) throw new System.UnauthorizedAccessException("no rights");
            return 2;
        }
    }
}
'@
    Add-Type -TypeDefinition ([IO.File]::ReadAllText($script:LauncherSource) + "`r`n" + $fake) -ReferencedAssemblies System.Windows.Forms
}

Describe 'Launcher: what it starts' {
    $root = 'C:\Program Files\PC Scanner [x]'
    $ps = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
    $app = "-NonInteractive -NoProfile -ExecutionPolicy Bypass -STA -File `"$root\src\PCScanner.ps1`" -HideConsole"
    $run = { param($host_, [string[]]$arguments = @()) [PcScanner.Launcher]::Run($arguments, $root, $host_) }

    It 'not Administrator yet: asks for the rights (UAC) and starts the app hidden, with the same PowerShell arguments as the .bat - exit 0' {
        $h = New-Object PcScanner.FakeLauncherHost
        & $run $h | Should Be 0
        @($h.Calls) | Should Be "runas|hidden|$ps|$app"
    }
    It 'already Administrator: no UAC prompt - exit 0' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Elevated = $true
        & $run $h | Should Be 0
        @($h.Calls) | Should Be "open|hidden|$ps|$app"
    }
    It 'the UAC prompt declined: starts again without the rights, in view-only mode - exit 2' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.DeclineUac = $true
        & $run $h | Should Be 2
        $h.Calls.Count | Should Be 2
        $h.Calls[1] | Should Be "open|hidden|$ps|$app -ViewOnly"
        $h.Error | Should BeNullOrEmpty
    }
    It 'nothing could be started: says why, in English and Ukrainian - exit 1' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.FailAll = $true
        & $run $h | Should Be 1
        $h.Error | Should Match 'could not be started'
        $h.Error | Should Match 'Не вдалося запустити'
    }
    It 'Windows 7 / 8 / 8.1: Requirements.ps1 -Check shows the message, the app is not started - exit 3' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Major = 6
        & $run $h | Should Be 3
        @($h.Calls) | Should Be "wait|$ps|-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$root\src\setup\Requirements.ps1`" -Check"
    }
    It 'a version that cannot be read is left to PCScanner.ps1 (no false stop)' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Major = -1
        & $run $h | Should Be 0
    }
    It '/demo and /debug are passed on: -Demo; a visible PowerShell window that stays open' {
        $h = New-Object PcScanner.FakeLauncherHost
        & $run $h @('/demo') | Should Be 0
        $h.Calls[0] | Should Be "runas|hidden|$ps|$app -Demo"
        $h = New-Object PcScanner.FakeLauncherHost
        & $run $h @('/DEBUG') | Should Be 0
        $h.Calls[0] | Should Be "runas|shown|$ps|-NoExit -NoProfile -ExecutionPolicy Bypass -STA -File `"$root\src\PCScanner.ps1`""
    }
    It 'without src\PCScanner.ps1 next to it (only the .exe was copied): says so - exit 1' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.ScriptThere = $false
        & $run $h | Should Be 1
        $h.Calls.Count | Should Be 0
        $h.Error | Should Match 'whole PC Scanner folder'
    }
}

Describe 'Launcher (1.2): the guardian''s tasks - PowerShell with no window at all' {
    $root = 'C:\Program Files\PC Scanner'
    $ps = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
    $run = { param($host_, [string[]]$arguments) [PcScanner.Launcher]::Run($arguments, $root, $host_) }
    It '/guardian: Start-Guardian.ps1 of its own folder, with no console (RunAndWait), its exit code returned; nothing else' {
        $h = New-Object PcScanner.FakeLauncherHost
        & $run $h @('/guardian') | Should Be 3                     # the fake PowerShell's exit code
        @($h.Calls) | Should Be "wait|$ps|-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$root\src\guardian\Start-Guardian.ps1`""
        $h.UnblockCalls | Should Be 0
        $h.Prepared | Should Be $false
        $h.Error | Should BeNullOrEmpty
    }
    It '/disk-reader: DiskCounters.ps1 of its own folder, the same way' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Elevated = $true; $h.Installed = $true
        & $run $h @('/DISK-READER') | Should Be 3
        @($h.Calls) | Should Be "wait|$ps|-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$root\src\guardian\DiskCounters.ps1`""
    }
    It 'the script is not there: exit 1, nothing started, no message (nobody to read it)' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.ScriptThere = $false
        & $run $h @('/guardian') | Should Be 1
        $h.Calls.Count | Should Be 0
        $h.Error | Should BeNullOrEmpty
    }
    It 'only alone: with anything more it is the normal start (no way to run another script)' {
        $h = New-Object PcScanner.FakeLauncherHost
        & $run $h @('/guardian', '/demo') | Should Be 0
        $h.Calls[0] | Should Match '^runas\|hidden\|.*PCScanner\.ps1'
        [PcScanner.Launcher]::TaskArguments($root, 'C:\evil.ps1') | Should BeNullOrEmpty
    }
    It 'on this PC: RunAndWait starts PowerShell with no window (CreateNoWindow, not through the shell)' {
        $source = Get-Content -LiteralPath $script:LauncherSource -Raw
        $source | Should Match 'public int RunAndWait\(string file, string arguments\)\s*\{\s*ProcessStartInfo info = new ProcessStartInfo\(file, arguments\);\s*info\.UseShellExecute = false;\s*info\.CreateNoWindow = true;'
    }
}

Describe 'Launcher (1.2): the "downloaded" mark comes off its own files before any script runs' {
    $root = 'C:\Users\someone\Downloads\PC Scanner'
    $run = { param($host_, [string[]]$arguments = @()) [PcScanner.Launcher]::Run($arguments, $root, $host_) }
    It 'once, for its own folder, before anything is started (also the task and Requirements.ps1)' {
        foreach ($case in @(@{}, @{ Major = 6 }, @{ Installed = $true; TaskExit = 0 })) {
            $h = New-Object PcScanner.FakeLauncherHost
            foreach ($k in $case.Keys) { $h.$k = $case[$k] }
            [void](& $run $h)
            $h.UnblockCalls | Should Be 1
            $h.CallsBeforeUnblock | Should Be 0
            $h.UnblockRoot | Should Be $root
            $h.Calls.Count | Should BeGreaterThan 0
        }
    }
    It 'it cannot (no rights): PC Scanner starts all the same, no message' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.UnblockThrows = $true
        & $run $h | Should Be 0
        $h.Error | Should BeNullOrEmpty
        $h.Calls.Count | Should Be 1
    }
    It 'on this PC: only src\ (no link followed), "PC Scanner.exe" and Start.bat lose the mark - nothing else in or out of its folder' {
        $app = Join-Path $TestDrive 'app'
        $outside = Join-Path $TestDrive 'outside'
        foreach ($dir in "$app\src\ui", "$app\assets", $outside) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $mark = "[ZoneTransfer]`r`nZoneId=3"
        $own = @("$app\src\PCScanner.ps1", "$app\src\ui\MainWindow.xaml", "$app\PC Scanner.exe", "$app\Start.bat")
        $notOwn = @("$app\assets\icon.png", "$app\notes.txt", "$outside\system.ps1")
        foreach ($file in $own + $notOwn) {
            Set-Content -LiteralPath $file -Value 'x'
            Set-Content -LiteralPath $file -Stream 'Zone.Identifier' -Value $mark
        }
        cmd /c mklink /J "$app\src\link" "$outside" | Out-Null      # a junction out of src\: never followed
        $hasMark = { param($Path) [bool](Get-Item -LiteralPath $Path -Stream 'Zone.Identifier' -ErrorAction SilentlyContinue) }
        (New-Object PcScanner.WindowsHost).UnblockOwnFiles($app) | Should Be 4
        foreach ($file in $own) { & $hasMark $file | Should Be $false }
        foreach ($file in $notOwn) { & $hasMark $file | Should Be $true }
        (New-Object PcScanner.WindowsHost).UnblockOwnFiles($app) | Should Be 0      # nothing left: nothing more to do
        cmd /c rmdir "$app\src\link" | Out-Null
    }
    It 'a folder that is not there: 0, no error' {
        (New-Object PcScanner.WindowsHost).UnblockOwnFiles((Join-Path $TestDrive 'nothing-here')) | Should Be 0
    }
}

Describe 'Launcher: on this PC' {
    $windows = New-Object PcScanner.WindowsHost
    It 'runs Windows'' own PowerShell by its full path, never one planted next to it' {
        $windows.PowerShellPath() | Should Be (Join-Path ([Environment]::GetFolderPath('System')) 'WindowsPowerShell\v1.0\powershell.exe')
    }
    It 'reads this Windows as 10 or newer' { $windows.WindowsMajor() | Should BeGreaterThan 9 }
    It 'takes every path from its own folder' {
        (Get-Content -LiteralPath $script:LauncherSource -Raw) | Should Match ([regex]::Escape('AppDomain.CurrentDomain.BaseDirectory'))
    }
    It 'the source is UTF-8 with a BOM (the compiler reads the Ukrainian texts right)' {
        $bytes = [IO.File]::ReadAllBytes($script:LauncherSource)
        ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should Be $true
    }
    It 'the old Cyrillic "Запустити PC Scanner.bat" is gone' {
        Test-Path -LiteralPath (Join-Path $script:RepoRoot 'Запустити PC Scanner.bat') | Should Be $false
    }
}

Describe 'Launcher: the .exe' {
    $exe = Join-Path $TestDrive 'out\PC Scanner.exe'
    $tools = Test-Path -LiteralPath $script:BuildLauncher
    if ($tools) { & $script:BuildLauncher -OutFile $exe | Out-Null }

    It 'builds, with the name, the company, the copyright and the version of this PC Scanner' {
        if (-not $tools) { Set-TestInconclusive 'tools\ is not in the public edition'; return }
        $info = (Get-Item -LiteralPath $exe).VersionInfo
        $info.ProductName | Should Be 'PC Scanner'
        $info.FileDescription | Should Be 'PC Scanner'
        $info.CompanyName | Should Be 'Bohdan Zvarych'
        $info.LegalCopyright | Should Be ('Copyright ' + [char]0xA9 + ' 2026 Bohdan Zvarych')
        $info.ProductVersion | Should Be $script:AppVersion
        $info.FileVersion | Should Be "$script:AppVersion.0"
    }
    It 'carries the green icon' {
        if (-not $tools) { Set-TestInconclusive 'tools\ is not in the public edition'; return }
        Add-Type -AssemblyName System.Drawing
        $icon = [Drawing.Icon]::ExtractAssociatedIcon($exe).ToBitmap()
        $green = 0
        for ($y = 0; $y -lt $icon.Height; $y++) { for ($x = 0; $x -lt $icon.Width; $x++) { $c = $icon.GetPixel($x, $y); if ($c.A -gt 200 -and $c.G -gt $c.R + 40 -and $c.G -gt $c.B + 40) { $green++ } } }
        $green | Should BeGreaterThan ($icon.Width * $icon.Height / 3)
    }
    It 'asks for nothing itself (asInvoker): it asks for the rights, so a declined prompt still gives view-only' {
        if (-not $tools) { Set-TestInconclusive 'tools\ is not in the public edition'; return }
        $text = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($exe))
        $text | Should Match 'level="asInvoker"'
        $text | Should Not Match 'requireAdministrator'
    }
    It 'is a window program (no console window flashes) and is not signed here' {
        if (-not $tools) { Set-TestInconclusive 'tools\ is not in the public edition'; return }
        $bytes = [IO.File]::ReadAllBytes($exe)
        $pe = [BitConverter]::ToInt32($bytes, 0x3C)
        [BitConverter]::ToUInt16($bytes, $pe + 24 + 68) | Should Be 2      # IMAGE_SUBSYSTEM_WINDOWS_GUI
        (Get-AuthenticodeSignature -FilePath $exe).Status | Should Be 'NotSigned'
    }
}

Describe 'Launcher: in the public release' {
    $export = Join-Path $script:RepoRoot 'tools\Export-Public.ps1'
    $tools = Test-Path -LiteralPath $export
    $out = Join-Path $TestDrive 'public'
    if ($tools) {
        $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        & $ps -NoProfile -ExecutionPolicy Bypass -File $export -OutDir $out -NoSign | Out-Null          # a test never signs for real (1.2 item 3e)
        $code = $LASTEXITCODE
    }
    It 'has a fresh "PC Scanner.exe", in files.manifest too (the updater copies it, and knows it), and no Cyrillic .bat' {
        if (-not $tools) { Set-TestInconclusive 'tools\ is not in the public edition'; return }
        $code | Should Be 0
        Test-Path -LiteralPath (Join-Path $out 'PC Scanner.exe') | Should Be $true
        (Get-Item -LiteralPath (Join-Path $out 'PC Scanner.exe')).VersionInfo.ProductVersion | Should Be $script:AppVersion
        @(Get-Content -LiteralPath (Join-Path $out 'files.manifest') -Encoding UTF8) -contains 'PC Scanner.exe' | Should Be $true
        @(Get-ChildItem -LiteralPath $out -Filter '*.bat' | ForEach-Object Name | Sort-Object) -join ',' | Should Be 'Start.bat'
        Test-Path -LiteralPath (Join-Path $out 'Запустити PC Scanner.bat') | Should Be $false
    }
    It 'and no other .exe' {
        if (-not $tools) { Set-TestInconclusive 'tools\ is not in the public edition'; return }
        @(Get-ChildItem -LiteralPath $out -Recurse -Filter '*.exe' | ForEach-Object { $_.FullName.Substring($out.Length + 1) }) -join ',' | Should Be 'PC Scanner.exe'
    }
    It 'only what a person needs to run it: no tests, docs or developer files' {
        if (-not $tools) { Set-TestInconclusive 'tools\ is not in the public edition'; return }
        @(Get-ChildItem -LiteralPath $out -Force | ForEach-Object Name | Sort-Object) -join ',' |
            Should Be 'assets,files.manifest,LICENSE,logs,PC Scanner.exe,README.md,README-USB.txt,reports,src,Start.bat'
    }
    It 'files.manifest lists exactly the files of the copy (but logs and reports)' {
        if (-not $tools) { Set-TestInconclusive 'tools\ is not in the public edition'; return }
        $listed = @(Get-Content -LiteralPath (Join-Path $out 'files.manifest') -Encoding UTF8 | Where-Object { $_ -and -not $_.StartsWith('#') } | Sort-Object)
        $there = @(Get-ChildItem -LiteralPath $out -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($out.Length + 1) } |
                Where-Object { $_ -ne 'files.manifest' -and $_ -notlike 'logs\*' -and $_ -notlike 'reports\*' } | Sort-Object)
        ($listed -join '|') | Should Be ($there -join '|')
        $listed -contains 'src\PCScanner.ps1' | Should Be $true
        @($listed | Where-Object { $_ -like 'tests\*' -or $_ -like 'docs\*' -or $_ -eq 'RunTests.bat' }).Count | Should Be 0
    }
}

Describe 'Launcher (3c): an installed copy with "start without prompt" starts through its task' {
    $root = 'C:\Program Files\PC Scanner'
    $ps = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
    $task = 'wait|C:\Windows\System32\schtasks.exe|/run /tn "\PC Scanner\Start without prompt - S-1-5-21-1-2-3-1001"'
    $run = { param($host_, [string[]]$arguments = @()) [PcScanner.Launcher]::Run($arguments, $root, $host_) }
    It 'installed, not elevated, the task starts: no UAC prompt - exit 0' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Installed = $true; $h.TaskExit = 0
        & $run $h | Should Be 0
        @($h.Calls) -join ' || ' | Should Be $task
    }
    It 'no such task (or it does not start): the UAC prompt as always' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Installed = $true; $h.TaskExit = 1
        & $run $h | Should Be 0
        $h.Calls.Count | Should Be 2
        $h.Calls[0] | Should Be $task
        $h.Calls[1] | Should Match '^runas\|hidden\|'
    }
    It 'a portable copy never looks for a task; neither does an elevated start, /demo or /debug' {
        foreach ($case in @(@{ Installed = $false; Elevated = $false; Args = @() }, @{ Installed = $true; Elevated = $true; Args = @() },
                @{ Installed = $true; Elevated = $false; Args = @('/demo') }, @{ Installed = $true; Elevated = $false; Args = @('/debug') })) {
            $h = New-Object PcScanner.FakeLauncherHost; $h.Installed = $case.Installed; $h.Elevated = $case.Elevated; $h.TaskExit = 0
            [void](& $run $h $case.Args)
            @($h.Calls | Where-Object { $_ -match 'schtasks' }).Count | Should Be 0
        }
    }
    It 'no account SID: the UAC prompt' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Installed = $true; $h.TaskExit = 0; $h.Sid = ''
        [void](& $run $h)
        @($h.Calls | Where-Object { $_ -match 'schtasks' }).Count | Should Be 0
    }
    It 'the same task names as ElevatedTask.ps1; on this PC: schtasks.exe and Program Files from Windows itself' {
        [PcScanner.Launcher]::TaskFolder | Should Be $script:ElevatedTaskFolder
        [PcScanner.Launcher]::TaskPrefix | Should Be $script:ElevatedTaskPrefix
        $windows = New-Object PcScanner.WindowsHost
        $windows.SchtasksPath() | Should Be (Join-Path ([Environment]::GetFolderPath('System')) 'schtasks.exe')
        $windows.InProgramFiles((Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'PC Scanner')) | Should Be $true
        $windows.InProgramFiles('C:\Program Files Evil\PC Scanner') | Should Be $false
        $windows.InProgramFiles($script:RepoRoot) | Should Be $false
        $windows.UserSid() | Should Be ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
        (Get-Content -LiteralPath $script:LauncherSource -Raw) | Should Not Match 'GetEnvironmentVariable\("SystemRoot"\)'
    }
}

Describe 'Launcher (1.2): it never dies silently - it waits for the sign of life of PCScanner.ps1' {
    $root = 'C:\Users\someone\Downloads\PC Scanner'
    $installed = 'C:\Program Files\PC Scanner'
    $run = { param($host_, [string[]]$arguments = @(), [string]$at = $root) [PcScanner.Launcher]::Run($arguments, $at, $host_) }

    It 'the window came: exit 0, no message; it waited 45 seconds at most, for the PowerShell it started' {
        $h = New-Object PcScanner.FakeLauncherHost
        & $run $h | Should Be 0
        $h.Error | Should BeNullOrEmpty
        @($h.Waits) | Should Be 'process 1|45000'
        [PcScanner.Launcher]::ReadyTimeoutMs | Should Be 45000
    }
    It 'PowerShell ended without it (an antivirus stopped it): exit 1 and a message in English and Ukrainian - the exit code, the causes, the log, /debug' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Wait = 'Exited'; $h.WaitExitCode = -1073741502
        & $run $h | Should Be 1
        $h.Error | Should Match 'PC Scanner did not start'
        $h.Error | Should Match 'PC Scanner не запустився'
        $h.Error | Should Match ([regex]::Escape('exit code -1073741502 (0xC0000142)'))
        $h.Error | Should Match ([regex]::Escape('код виходу -1073741502 (0xC0000142)'))
        $h.Error | Should Match 'antivirus \(for example ESET\)'
        $h.Error | Should Match 'антивірус \(наприклад ESET\)'
        $h.Error | Should Match 'Group Policy'
        $h.Error | Should Match 'групова політика'
        $h.Error | Should Match ([regex]::Escape('"PC Scanner.exe" /debug'))
        $h.Error | Should Match ([regex]::Escape("$root\logs"))
    }
    It 'the way in without the .exe: Start.bat in the same folder, in English and Ukrainian - the first thing to do' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Wait = 'Exited'; $h.WaitExitCode = 1
        [void](& $run $h)
        $h.Error | Should Match ([regex]::Escape('What to do:' + "`r`n" + ' - run Start.bat in the same folder as "PC Scanner.exe": it opens the same PC Scanner without the .exe;'))
        $h.Error | Should Match ([regex]::Escape('Що зробити:' + "`r`n" + ' - запустіть Start.bat у тій самій папці, що й "PC Scanner.exe": він відкриває той самий PC Scanner без .exe;'))
    }
    It 'no sign in 45 seconds: exit 4 and a message that it may still open, with the same help' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Wait = 'TimedOut'
        & $run $h | Should Be 4
        $h.Error | Should Match 'has not opened its window in 45 seconds'
        $h.Error | Should Match 'не відкрив вікно за 45 секунд'
        $h.Error | Should Match ([regex]::Escape('/debug'))
        $h.Error | Should Match ([regex]::Escape('Start.bat'))
        $h.Error | Should Match ([regex]::Escape("$root\logs"))
    }
    It 'an installed copy: the log folder is the account''s own (%LOCALAPPDATA%\PCScanner\logs), as DataPaths.ps1 has it' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Wait = 'TimedOut'; $h.Installed = $true
        [void](& $run $h @() $installed)
        $h.Error | Should Match ([regex]::Escape('C:\Users\someone\AppData\Local\PCScanner\logs'))
        $h.Error | Should Not Match ([regex]::Escape("$installed\logs"))
    }
    It 'it ended with 3: Requirements.ps1 already said "Windows 10 or newer" - no second message' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Major = -1; $h.Wait = 'Exited'; $h.WaitExitCode = 3
        & $run $h | Should Be 3
        $h.Error | Should BeNullOrEmpty
    }
    It 'view-only (UAC declined) waits for the PowerShell it started then; the window came: exit 2' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.DeclineUac = $true
        & $run $h | Should Be 2
        @($h.Waits) | Should Be 'process 1|45000'
        $h = New-Object PcScanner.FakeLauncherHost; $h.DeclineUac = $true; $h.Wait = 'Exited'; $h.WaitExitCode = 1
        & $run $h | Should Be 1
        $h.Error | Should Match 'PC Scanner did not start'
    }
    It 'the task "start without prompt" started: waits for the sign only (no process to watch); none: the message' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Installed = $true; $h.TaskExit = 0
        & $run $h @() $installed | Should Be 0
        @($h.Waits) | Should Be 'no process|45000'
        $h = New-Object PcScanner.FakeLauncherHost; $h.Installed = $true; $h.TaskExit = 0; $h.Wait = 'TimedOut'
        & $run $h @() $installed | Should Be 4
        $h.Error | Should Match 'has not opened its window'
    }
    It '/debug: no waiting (its PowerShell window is visible and stays open), and no -NonInteractive (a question there can be read)' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.Wait = 'TimedOut'
        & $run $h @('/debug') | Should Be 0
        $h.Prepared | Should Be $false
        $h.Waits.Count | Should Be 0
        $h.Calls[0] | Should Not Match 'NonInteractive'
    }
    It 'nothing waited for when nothing was started (no script; Windows too old)' {
        $h = New-Object PcScanner.FakeLauncherHost; $h.ScriptThere = $false
        [void](& $run $h)
        $h.Waits.Count | Should Be 0
        $h = New-Object PcScanner.FakeLauncherHost; $h.Major = 6
        [void](& $run $h)
        $h.Waits.Count | Should Be 0
    }
    It 'PowerShell is started -NonInteractive: a script-policy question in its hidden window fails instead of waiting forever' {
        [PcScanner.Launcher]::AppArguments('C:\x\src\PCScanner.ps1', $false, $false) | Should Match '^-NonInteractive '
        [PcScanner.Launcher]::AppArguments('C:\x\src\PCScanner.ps1', $true, $false) | Should Match '^-NonInteractive .* -HideConsole -Demo$'
    }
    It 'the same sign-of-life name as PCScanner.ps1' {
        [PcScanner.Launcher]::ReadySignalName | Should Be $script:ReadySignalName
    }
}

Describe 'Launcher (1.2): the sign of life on this PC (WindowsHost, a real PowerShell)' {
    $ps = Join-Path ([Environment]::GetFolderPath('System')) 'WindowsPowerShell\v1.0\powershell.exe'
    $wait = {
        param([string]$Command, [int]$TimeoutMs = 20000)
        $windows = New-Object PcScanner.WindowsHost
        $windows.PrepareReadySignal()
        $process = $windows.Start($ps, "-NoProfile -NonInteractive -Command `"$Command`"", $false, $true)
        $code = 0
        $result = $windows.WaitUntilReady($process, $TimeoutMs, [ref]$code)
        try { if (-not $process.HasExited) { $process.Kill() } } catch { }
        [pscustomobject]@{ Result = [string]$result; Code = $code }
    }
    It 'PowerShell gives the sign (as PCScanner.ps1 does when its window is on the screen): Ready' {
        $set = '$s = $null; if ([Threading.EventWaitHandle]::TryOpenExisting(''Local\PCScanner.Ready'', [Security.AccessControl.EventWaitHandleRights]::Modify, [ref]$s)) { [void]$s.Set() }; Start-Sleep -Seconds 5'
        (& $wait $set).Result | Should Be 'Ready'
    }
    It 'PowerShell ends without it: Exited, with its exit code' {
        $r = & $wait 'exit 7'
        $r.Result | Should Be 'Exited'
        $r.Code | Should Be 7
    }
    It 'PowerShell runs on without it: TimedOut' {
        (& $wait 'Start-Sleep -Seconds 30' 1500).Result | Should Be 'TimedOut'
    }
    It 'a sign left set by an earlier start does not count for the next one' {
        $old = New-Object PcScanner.WindowsHost
        $old.PrepareReadySignal()
        $s = $null
        [void][Threading.EventWaitHandle]::TryOpenExisting('Local\PCScanner.Ready', [ref]$s); [void]$s.Set()
        (& $wait 'Start-Sleep -Seconds 30' 1500).Result | Should Be 'TimedOut'
        $s.Dispose()
    }
}
