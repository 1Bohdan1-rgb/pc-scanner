. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# 1.2: the start of PCScanner.ps1 never dies silently. Whatever stops it (an antivirus, a script policy of the
# organisation, a restricted PowerShell, a missing file) ends in a message in English and Ukrainian - with its own texts,
# not Get-Text - in the log ("Boot:" first), and in the sign of life for the launcher (tests\Launcher.Tests.ps1).

$script:AppScript = Join-Path $script:RepoRoot 'src\PCScanner.ps1'

if (-not ('PcScannerTests.TopWindows' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
namespace PcScannerTests {
    public static class TopWindows {
        delegate bool EnumProc(IntPtr hwnd, IntPtr lParam);
        [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, IntPtr lParam);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd, StringBuilder text, int max);
        [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, uint message, IntPtr wParam, IntPtr lParam);
        // the visible dialog windows (#32770: a message box) of one process
        public static IntPtr[] Dialogs(int processId) {
            List<IntPtr> found = new List<IntPtr>();
            EnumWindows(delegate (IntPtr hwnd, IntPtr unused) {
                uint pid; GetWindowThreadProcessId(hwnd, out pid);
                StringBuilder name = new StringBuilder(64); GetClassName(hwnd, name, 64);
                if (pid == processId && IsWindowVisible(hwnd) && name.ToString() == "#32770") found.Add(hwnd);
                return true;
            }, IntPtr.Zero);
            return found.ToArray();
        }
    }
}
'@
}
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes

# A copy of src\ in which one file stands for one an antivirus or a policy blocked: it throws on loading.
function New-BrokenCopy {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$File)
    $app = Join-Path $TestDrive $Name
    Copy-Item -LiteralPath (Join-Path $script:RepoRoot 'src') -Destination (Join-Path $app 'src') -Recurse
    [IO.File]::WriteAllText((Join-Path $app "src\$File"), "throw 'Blocked by the test, as an antivirus would block it'", [Text.Encoding]::UTF8)
    $app
}

<#
    Starts the copy as "PC Scanner.exe" does (hidden PowerShell, -NonInteractive, -HideConsole), waits for its message,
    reads its text (UI Automation) and closes it. Returns what came: Text, ExitCode, Signal (the sign of life was set
    before the message), Log.
#>
function Invoke-BrokenStart {
    param([Parameter(Mandatory)][string]$App)
    $signal = New-Object Threading.EventWaitHandle($false, [Threading.EventResetMode]::ManualReset, 'Local\PCScanner.Ready')
    $signal.Reset()
    $info = New-Object Diagnostics.ProcessStartInfo (Join-Path ([Environment]::GetFolderPath('System')) 'WindowsPowerShell\v1.0\powershell.exe'),
        ('-NonInteractive -NoProfile -ExecutionPolicy Bypass -STA -File "{0}" -HideConsole' -f (Join-Path $App 'src\PCScanner.ps1'))
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $process = [Diagnostics.Process]::Start($info)
    $text = $null
    $signalled = $false
    try {
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $dialog = [IntPtr]::Zero
        while ($clock.Elapsed.TotalSeconds -lt 90 -and -not $process.HasExited) {
            $found = @([PcScannerTests.TopWindows]::Dialogs($process.Id))
            if ($found.Count) { $dialog = $found[0]; break }
            Start-Sleep -Milliseconds 200
        }
        if ($dialog -ne [IntPtr]::Zero) {
            Start-Sleep -Milliseconds 300
            $signalled = $signal.WaitOne(0)
            $element = [Windows.Automation.AutomationElement]::FromHandle($dialog)
            $names = @($element.FindAll([Windows.Automation.TreeScope]::Descendants, [Windows.Automation.Condition]::TrueCondition) | ForEach-Object { $_.Current.Name })
            $text = $names -join "`n"
            [void][PcScannerTests.TopWindows]::PostMessage($dialog, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)      # WM_CLOSE = its OK
        }
        if (-not $process.WaitForExit(30000)) { $process.Kill(); throw 'PowerShell did not end after its message was closed' }
    }
    finally {
        if (-not $process.HasExited) { $process.Kill() }
        $signal.Dispose()
    }
    $logs = @(Get-ChildItem -LiteralPath (Join-Path $App 'logs') -Filter 'pcscanner-*.log' -ErrorAction SilentlyContinue)
    [pscustomobject]@{
        Text = $text; ExitCode = $process.ExitCode; Signal = $signalled
        Log = if ($logs.Count) { [IO.File]::ReadAllText($logs[0].FullName) } else { '' }
    }
}

Describe 'Start failure (1.2): why the start was stopped (Get-BootDiagnosis)' {
    $policy = { param($Scope, $Value) [pscustomobject]@{ Scope = $Scope; ExecutionPolicy = $Value } }
    $normal = @((& $policy 'MachinePolicy' 'Undefined'), (& $policy 'UserPolicy' 'Undefined'), (& $policy 'Process' 'Bypass'), (& $policy 'LocalMachine' 'RemoteSigned'))

    It 'a restricted PowerShell (WDAC / AppLocker): language:ConstrainedLanguage' {
        @(Get-BootDiagnosis -LanguageMode 'ConstrainedLanguage' -Policies $normal) | Should Be 'language:ConstrainedLanguage'
    }
    It 'a script policy of the organisation (Group Policy) is named with its scope; one set on this PC alone is not' {
        $set = $normal + @((& $policy 'MachinePolicy' 'AllSigned'))
        @(Get-BootDiagnosis -LanguageMode 'FullLanguage' -Policies $set) | Should Be 'policy:MachinePolicy=AllSigned'
        @(Get-BootDiagnosis -LanguageMode 'FullLanguage' -Policies @((& $policy 'UserPolicy' 'RemoteSigned'))) | Should Be 'policy:UserPolicy=RemoteSigned'
        @(Get-BootDiagnosis -LanguageMode 'FullLanguage' -Policies @((& $policy 'MachinePolicy' 'Bypass'), (& $policy 'LocalMachine' 'AllSigned'))) | Should Be 'unknown'
    }
    It 'an antivirus refused a script (AMSI: ScriptContainedMaliciousContent): antivirus' {
        $error_ = New-Object Management.Automation.ErrorRecord((New-Object Management.Automation.ParseException 'This script contains malicious content and has been blocked by your antivirus software.'),
            'ScriptContainedMaliciousContent', 'ParserError', $null)
        @(Get-BootDiagnosis -ErrorRecord $error_ -LanguageMode 'FullLanguage' -Policies $normal) | Should Be 'antivirus'
    }
    It 'the script policy refused a script (PSSecurityException, UnauthorizedAccess): scriptBlocked - with the policy that did it' {
        $error_ = New-Object Management.Automation.ErrorRecord((New-Object Management.Automation.PSSecurityException 'File x.ps1 cannot be loaded.'), 'UnauthorizedAccess', 'SecurityError', $null)
        @(Get-BootDiagnosis -ErrorRecord $error_ -LanguageMode 'FullLanguage' -Policies @((& $policy 'MachinePolicy' 'AllSigned'))) -join ',' | Should Be 'policy:MachinePolicy=AllSigned,scriptBlocked'
    }
    It 'nothing to be seen: unknown' {
        $error_ = New-Object Management.Automation.ErrorRecord((New-Object InvalidOperationException 'something'), 'X', 'NotSpecified', $null)
        @(Get-BootDiagnosis -ErrorRecord $error_ -LanguageMode 'FullLanguage' -Policies $normal) | Should Be 'unknown'
    }
}

Describe 'Start failure (1.2): the message (Get-BootFailureText), English and Ukrainian, with its own texts' {
    $text = Get-BootFailureText -Message 'Blocked here' -Reasons @('language:ConstrainedLanguage', 'policy:MachinePolicy=AllSigned', 'antivirus', 'scriptBlocked', 'unknown') `
        -LogFolder 'D:\PC Scanner\logs' -AppRoot 'D:\PC Scanner'
    It 'English first, then Ukrainian: what stopped it, why, what to do, the log' {
        $text.IndexOf('PC Scanner could not start.') | Should Be 0
        $text.IndexOf('PC Scanner не вдалося запустити.') | Should BeGreaterThan $text.IndexOf('----------')
        foreach ($part in 'What stopped it:', 'Why:', 'What to do:', 'Що зупинило:', 'Чому:', 'Що зробити:') { $text | Should Match ([regex]::Escape($part)) }
        ([regex]::Matches($text, 'Blocked here')).Count | Should Be 2
        ([regex]::Matches($text, [regex]::Escape('Log: D:\PC Scanner\logs'))).Count | Should Be 1
        ([regex]::Matches($text, [regex]::Escape('Лог: D:\PC Scanner\logs'))).Count | Should Be 1
        ([regex]::Matches($text, [regex]::Escape('"PC Scanner.exe" /debug'))).Count | Should Be 2
    }
    It 'each reason in both languages' {
        $text | Should Match 'ConstrainedLanguage mode: a security policy of this PC \(WDAC or AppLocker\)'
        $text | Should Match 'режимі ConstrainedLanguage: політика безпеки цього ПК'
        $text | Should Match ([regex]::Escape('Group Policy: MachinePolicy = AllSigned'))
        $text | Should Match ([regex]::Escape('групова політика: MachinePolicy = AllSigned'))
        $text | Should Match 'An antivirus \(for example ESET\) blocked a script'
        $text | Should Match 'Антивірус \(наприклад ESET\) заблокував скрипт'
        $text | Should Match 'The PowerShell script policy refused a script'
        $text | Should Match 'Політика скриптів PowerShell не дозволила скрипт'
        $text | Should Match 'this copy is incomplete or damaged'
        $text | Should Match 'ця копія неповна чи пошкоджена'
    }
    It 'a very long error is cut, the rest of the message stays' {
        $long = Get-BootFailureText -Message ('x' * 5000) -Reasons @('unknown') -LogFolder 'L' -AppRoot 'R'
        $long.Length | Should BeLessThan 3500
        $long | Should Match 'Лог: L$'
    }
    It 'does not depend on Get-Text or on any other file (they may be what is blocked)' {
        foreach ($name in 'Get-BootFailureText', 'Get-BootDiagnosis', 'Show-BootFailure', 'Stop-BootFailure', 'Write-BootLog', 'Get-BootLogFolder', 'Send-ReadySignal') {
            $body = (Get-Command $name).ScriptBlock.ToString()
            $body | Should Not Match 'Get-Text|Get-ResultText|Write-Log |\. \(Join-Path'
        }
    }
}

Describe 'Start failure (1.2): the log before DataPaths.ps1 (Get-BootLogFolder, Write-BootLog)' {
    It 'portable: <app>\logs; inside Program Files: %LOCALAPPDATA%\PCScanner\logs (as DataPaths.ps1); "Program Files Evil" is not' {
        Get-BootLogFolder -AppRoot 'E:\Tools\PC Scanner' -ProgramFiles @('C:\Program Files') -LocalAppData 'C:\Users\a\AppData\Local' | Should Be 'E:\Tools\PC Scanner\logs'
        Get-BootLogFolder -AppRoot 'C:\Program Files\PC Scanner' -ProgramFiles @('C:\Program Files', 'C:\Program Files (x86)') -LocalAppData 'C:\Users\a\AppData\Local' | Should Be 'C:\Users\a\AppData\Local\PCScanner\logs'
        Get-BootLogFolder -AppRoot 'C:\Program Files (x86)\PC Scanner' -ProgramFiles @('C:\Program Files', 'C:\Program Files (x86)') -LocalAppData 'C:\L' | Should Be 'C:\L\PCScanner\logs'
        Get-BootLogFolder -AppRoot 'C:\Program Files Evil\PC Scanner' -ProgramFiles @('C:\Program Files') -LocalAppData 'C:\L' | Should Be 'C:\Program Files Evil\PC Scanner\logs'
    }
    It 'the same folder as the app''s own log for this copy (Resolve-DataPaths)' {
        Get-BootLogFolder -AppRoot $script:RepoRoot | Should Be (Get-DataPaths -AppRoot $script:RepoRoot -Kind portable).Logs
    }
    It 'writes the same file and line format as Write-Log, and never throws' {
        $folder = Join-Path $TestDrive 'bootlog'
        $saved = $script:BootLogFolder
        try {
            $script:BootLogFolder = $folder
            Write-BootLog 'Boot: a test'
            $file = Join-Path $folder ('pcscanner-{0}.log' -f (Get-Date).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture))
            [IO.File]::ReadAllText($file) | Should Match '^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d \[INFO\] Boot: a test\r\n$'
            $script:BootLogFolder = 'Z:\no\such\drive\really'
            { Write-BootLog 'nowhere' } | Should Not Throw
        }
        finally { $script:BootLogFolder = $saved }
    }
    It 'uses .NET only (it runs before -FromTask has set PSModulePath): no cmdlet of a module' {
        foreach ($name in 'Write-BootLog', 'Get-BootLogFolder', 'Send-ReadySignal') {
            (Get-Command $name).ScriptBlock.ToString() | Should Not Match 'New-Object|Join-Path|Split-Path|Add-Content|Set-Content|Out-File|Get-Date|Test-Path|New-Item'
        }
    }
}

Describe 'Start failure (1.2): PCScanner.ps1 itself' {
    $source = [IO.File]::ReadAllText($script:AppScript)
    $ast = [Management.Automation.Language.Parser]::ParseInput($source, [ref]$null, [ref]$null)
    It 'one trap for the whole file (its top level), which shows the message and ends with exit code 1 - or, dot-sourced (tests), passes the error on' {
        $traps = @($ast.EndBlock.Traps)
        $traps.Count | Should Be 1
        $body = $traps[0].Body.Extent.Text
        $body | Should Match 'if \(\$script:BootDotSourced\) \{ break \}'
        $body | Should Match 'Stop-BootFailure -ErrorRecord \$_'
        $body | Should Match 'exit 1'
    }
    It '"Boot:" is the first line of the log: written before the -FromTask check, before any other file is loaded' {
        $boot = $source.IndexOf("Write-BootLog ('Boot:")
        $boot | Should BeGreaterThan 0
        $boot -lt $source.IndexOf('if ($FromTask) {') | Should Be $true
        $boot -lt $source.IndexOf('. (Join-Path $PSScriptRoot') | Should Be $true
        $boot -lt $source.IndexOf('. ([IO.Path]::Combine($PSScriptRoot') | Should Be $true
    }
    It 'the sign of life: when the window is on the screen, and right before the app''s own error message' {
        $source | Should Match ([regex]::Escape('$script:UI.Root.Add_ContentRendered({ Send-ReadySignal })'))
        $final = $source.Substring($source.LastIndexOf("if (`$MyInvocation.InvocationName -ne '.') {"))
        $final.IndexOf('Send-ReadySignal      # its own message') -lt $final.IndexOf('[Windows.MessageBox]::Show($message') | Should Be $true
    }
}

Describe 'Start failure (1.2): a real start that is stopped (a copy with a blocked file)' {
    It 'a file loaded early (setup\ProUnlock.ps1) blocked: a message in English and Ukrainian, the sign of life, exit 1, "Boot:" and the error in the log' {
        $app = New-BrokenCopy -Name 'early' -File 'setup\ProUnlock.ps1'
        $r = Invoke-BrokenStart -App $app
        $r.Text | Should Not BeNullOrEmpty
        $r.Text | Should Match 'PC Scanner could not start'
        $r.Text | Should Match 'PC Scanner не вдалося запустити'
        $r.Text | Should Match 'Blocked by the test, as an antivirus would block it'
        $r.Text | Should Match ([regex]::Escape("Log: $app\logs"))
        $r.Signal | Should Be $true
        $r.ExitCode | Should Be 1
        $r.Log | Should Match '^\S+ \S+ \[INFO\] Boot: PowerShell 5\.1'
        $r.Log | Should Match '\[ERROR\] Start stopped \(unknown\): Blocked by the test'
    }
    It 'a file loaded later (checks\Hygiene.ps1) blocked: the same' {
        $app = New-BrokenCopy -Name 'later' -File 'checks\Hygiene.ps1'
        $r = Invoke-BrokenStart -App $app
        $r.Text | Should Match 'PC Scanner could not start'
        $r.Text | Should Match 'Blocked by the test'
        $r.ExitCode | Should Be 1
    }
    It 'dot-sourced (as the tests load it): the error goes to the caller - no window, no exit, no log' {
        $app = New-BrokenCopy -Name 'dotted' -File 'setup\ProUnlock.ps1'
        $script = Join-Path $TestDrive 'dot.ps1'
        [IO.File]::WriteAllText($script, ("try {{ . '{0}' }} catch {{ 'caught: ' + `$_.Exception.Message }}; 'still here'" -f (Join-Path $app 'src\PCScanner.ps1')), [Text.Encoding]::UTF8)
        $info = New-Object Diagnostics.ProcessStartInfo (Join-Path ([Environment]::GetFolderPath('System')) 'WindowsPowerShell\v1.0\powershell.exe'), "-NoProfile -NonInteractive -ExecutionPolicy Bypass -STA -File `"$script`""
        $info.UseShellExecute = $false; $info.CreateNoWindow = $true; $info.RedirectStandardOutput = $true
        $p = [Diagnostics.Process]::Start($info)
        $out = $p.StandardOutput.ReadToEnd()
        if (-not $p.WaitForExit(60000)) { $p.Kill() }
        $out | Should Match 'caught: Blocked by the test'
        $out | Should Match 'still here'
        Test-Path -LiteralPath (Join-Path $app 'logs') | Should Be $false
    }
}
