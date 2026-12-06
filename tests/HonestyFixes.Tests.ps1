. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')      # background runner functions (nothing runs on load)

# 1.2 honesty / safety: "stopped" is proved, and what was not proved is not said.
#   1  a timeout ends the step itself (Job Object); destructive step + stop not confirmed = blocked until a restart;
#      any other step = failed, no block
#   2  Defender's scan and real-time protection are not "safe"
#   3  "administrator rights needed" only when that is the reason
#   4  browser cache: each browser its own result and its own reason
#   5  a timeout and a failed cleanup never read as success
#
# SAFETY: these tests also have to be safe against code WITHOUT the fixes (that is how they are proved), where an action
# runs in THIS process. So: the processes are real, what they do is not - test functions that only sleep and write into
# $TestDrive (each ends by itself within 12 s), ping to loopback. Everything else is mocked, and whatever would run a real
# fix step is behind "Get-Command <new function> -ErrorAction Stop". The gate is a key of this run's own in HKCU.

$script:TestGate = "Software\PCScanner-tests-honesty-$PID"
$script:FixGateName = $script:TestGate
$script:FixGateMachine = $false

# The only actions a step's process can run here.
$script:HarmlessCode = @'
function Test-Echo { param($Text) $script:StepData = @{ Deleted = 2 }; "echo: $Text" }
function Test-Fail { throw (New-FixFailure -Reason inUse -Message 'locked') }
function Test-ViewOnlyState { "view-only=$([bool]$script:ViewOnlyMode)" }
function Test-Writer {
    param($Path)
    $powershell = [IO.Path]::Combine([Environment]::SystemDirectory, 'WindowsPowerShell\v1.0\powershell.exe')
    $psi = New-Object Diagnostics.ProcessStartInfo $powershell, ('-NoProfile -Command "$c = [Diagnostics.Stopwatch]::StartNew(); while ($c.Elapsed.TotalSeconds -lt 12) { try { [IO.File]::AppendAllText(''' + $Path + ''', ''g'') } catch { }; Start-Sleep -Milliseconds 20 }"')
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $grandchild = [Diagnostics.Process]::Start($psi)
    [IO.File]::WriteAllText("$Path.pids", "$PID,$($grandchild.Id)")
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt 12) { Start-Sleep -Milliseconds 100 }
}
'@
. ([scriptblock]::Create($script:HarmlessCode))
$script:HarmlessNames = @('Test-Echo', 'Test-Fail', 'Test-ViewOnlyState', 'Test-Writer')

function Get-HarmlessSource {
    $files = @('src\engine\Facts.ps1', 'src\engine\SignedInUser.ps1', 'src\engine\Reads.ps1', 'src\fixes\Fix.Run.ps1' | ForEach-Object { Join-Path $script:RepoRoot $_ })
    $code = @($files | ForEach-Object { Read-ScriptCode -Path $_ }) -join "`n"          # without the signature blocks, as Fix.Run.ps1 reads them
    $code + "`n" + $script:HarmlessCode + "`n`$AllowedActions = @('$($script:HarmlessNames -join "','")'); `$AllowedCmdlets = @(); `$ContainedFunctions = @()`n"
}

function Clear-TestGate {
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKey($script:TestGate, $false)
}

function Set-TestGate {
    param([hashtable]$Values)
    Clear-TestGate
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($script:TestGate)
    try { foreach ($name in $Values.Keys) { $key.SetValue($name, $Values[$name]) } } finally { $key.Dispose() }
}

function Test-StillRunning {
    param([int]$Id)
    try { $p = [Diagnostics.Process]::GetProcessById($Id) } catch { return $false }
    try { -not $p.HasExited } catch { $true } finally { $p.Dispose() }
}

function New-TestStep {
    param([string]$Command = 'x', $ExitCode = 0, [string]$Problem, [string]$Reason, $ErrorCode, $NativeCode, [bool]$TimedOut, [bool]$Stopped, [bool]$Skipped, [string]$Item, $Data)
    [pscustomobject]@{ Command = $Command; ExitCode = $ExitCode; Error = $Problem; Reason = $Reason; ErrorCode = $ErrorCode; NativeCode = $NativeCode
        TimedOut = $TimedOut; Stopped = $Stopped; Skipped = $Skipped; Item = $Item; Data = $Data; Output = ''; RebootNeeded = $false }
}

function New-TestRun {
    param([object[]]$Steps = @(), [bool]$Success, [bool]$Unconfirmed, [string]$Refused, $Before, $After)
    [pscustomobject]@{ Steps = @($Steps); Success = $Success; StopUnconfirmed = $Unconfirmed; Refused = $Refused; Cancelled = $false
        RebootNeeded = $false; FreeBefore = $Before; FreeAfter = $After; DurationMs = 1 }
}

# ============================================================================
#  1. The job: real processes
# ============================================================================
Describe 'Honesty 1: a timeout really ends the step' {
    $saved = @{ Source = $script:FixStepSource; View = $script:ViewOnlyMode }
    $script:FixStepSource = Get-HarmlessSource
    $script:ViewOnlyMode = $false
    $AllowedActions = $script:HarmlessNames
    try {
        It 'timeout: the step and what IT started are gone when the runner returns, and nothing is written afterwards' {
            Clear-TestGate
            $StopConfirmableActions = @('Test-Writer')
            $file = Join-Path $TestDrive 'stopped.txt'
            $run = Invoke-FixSteps -Steps @(@{ Action = 'Test-Writer'; Arguments = @{ Path = $file } }) -TimeoutMs 4000
            $ids = @([IO.File]::ReadAllText("$file.pids") -split ',')
            $ids.Count | Should Be 2
            foreach ($id in $ids) { Test-StillRunning -Id ([int]$id) | Should Be $false }      # no wait: already true
            $size = if (Test-Path -LiteralPath $file) { (Get-Item -LiteralPath $file).Length } else { 0 }
            Start-Sleep -Seconds 1
            $(if (Test-Path -LiteralPath $file) { (Get-Item -LiteralPath $file).Length } else { 0 }) | Should Be $size
            $run.Steps[0].TimedOut | Should Be $true
            $run.Steps[0].Stopped | Should Be $true
            $run.Steps[0].Reason | Should Be 'timeoutStopped'
            $run.Success | Should Be $false
            $run.StopUnconfirmed | Should Be $false
            (Get-FixGateState).State | Should Be 'free'
        }
        It 'a destructive step that cannot be confirmed: killed all the same, but "stop not confirmed", never "stopped"' {
            Clear-TestGate
            $StopConfirmableActions = @()
            $BlockingSteps = @{ Action = @('Test-Writer') }
            $file = Join-Path $TestDrive 'risk.txt'
            $run = Invoke-FixSteps -Steps @(@{ Action = 'Test-Writer'; Arguments = @{ Path = $file } }, @{ Action = 'Test-Echo' }) -TimeoutMs 4000
            foreach ($id in ([IO.File]::ReadAllText("$file.pids") -split ',')) { Test-StillRunning -Id ([int]$id) | Should Be $false }
            $run.StopUnconfirmed | Should Be $true
            $run.Steps[0].Stopped | Should Be $false
            $run.Steps[0].Reason | Should Be 'stopUnconfirmed'
            $run.Steps[0].Error | Should Not Match '0 processes'
            $run.Steps[1].Skipped | Should Be $true
            (Get-FixGateState).State | Should Be 'blocked'
        }
        Context 'the next fix' {
            Mock Invoke-AllowedAction { [pscustomobject]@{ ExitCode = 0; Output = 'ran' } }
            It 'does not start while blocked' {
                Set-TestGate @{ Unconfirmed = 1 }
                $run = Invoke-FixSteps -Steps @(@{ Action = 'Test-Echo' })
                $run.Refused | Should Be 'blocked'
                Assert-MockCalled Invoke-AllowedAction -Times 0 -Exactly -Scope It
            }
        }
        It 'another PC Scanner (another process) sees the block' {
            Get-Command Get-FixGateState -ErrorAction Stop | Out-Null
            Set-TestGate @{ Unconfirmed = 1 }
            $code = ". '{0}'; `$script:FixGateName = '{1}'; (Get-FixGateState).State" -f (Join-Path $script:RepoRoot 'src\fixes\Fix.Job.ps1'), $script:TestGate
            $powershell = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
            (& $powershell -NoProfile -ExecutionPolicy Bypass -Command $code) -join '' | Should Be 'blocked'
        }
        It 'the block is a volatile key: Windows drops it at a restart' {
            Clear-TestGate
            (Set-FixGateUnconfirmed -What 'test') | Should Be $true
            $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:TestGate, $true)
            try {
                # Windows refuses a lasting key below a volatile one: the proof that this one is volatile
                $refused = $false
                try { $key.CreateSubKey('lasting').Dispose() } catch { $refused = $true }
                $refused | Should Be $true
            }
            finally { $key.Dispose() }
        }
        It 'a destructive program that times out: killed, its stop not confirmed, blocked' {
            Clear-TestGate
            $AllowedExecutables = @('ping.exe')
            $BlockingSteps = @{ Process = @('ping.exe') }
            $run = Invoke-FixSteps -Steps @(@{ File = 'ping.exe'; Args = @('-n', '20', '127.0.0.1') }) -TimeoutMs 1500
            $run.StopUnconfirmed | Should Be $true
            (Get-FixGateState).State | Should Be 'blocked'
        }
        It 'a safe step that times out: killed, "failed", not "stopped", no block - and the next fix runs' {
            Clear-TestGate
            $StopConfirmableActions = @()
            $file = Join-Path $TestDrive 'safe.txt'
            $run = Invoke-FixSteps -Steps @(@{ Action = 'Test-Writer'; Arguments = @{ Path = $file } }) -TimeoutMs 4000
            foreach ($id in ([IO.File]::ReadAllText("$file.pids") -split ',')) { Test-StillRunning -Id ([int]$id) | Should Be $false }
            $run.Success | Should Be $false
            $run.StopUnconfirmed | Should Be $false
            $run.Steps[0].Reason | Should Be 'timeoutUnverified'
            $run.Steps[0].Stopped | Should Be $false
            (Get-FixGateState).State | Should Be 'free'
            (Invoke-FixSteps -Steps @(@{ Action = 'Test-Echo' }) -TimeoutMs 20000).Success | Should Be $true
        }
        It 'a safe program that times out (as flushDns, gpupdate): failed, no block' {
            Clear-TestGate
            $AllowedExecutables = @('ping.exe')
            $run = Invoke-FixSteps -Steps @(@{ File = 'ping.exe'; Args = @('-n', '20', '127.0.0.1') }) -TimeoutMs 1500
            $run.Success | Should Be $false
            $run.StopUnconfirmed | Should Be $false
            $run.Steps[0].Reason | Should Be 'timeoutUnverified'
            (Get-FixGateState).State | Should Be 'free'
        }
        Context 'a job that cannot be emptied' {
            Mock Stop-StepJob { [void]$Step.Kill(5000); $false }          # really killed, reported as "could not"
            It 'a destructive step, even one its process does itself (disk cleanup): blocked' {
                Get-Command Stop-StepJob -ErrorAction Stop | Out-Null
                Clear-TestGate
                $StopConfirmableActions = @('Test-Writer')
                $BlockingSteps = @{ Action = @('Test-Writer') }
                $run = Invoke-FixSteps -Steps @(@{ Action = 'Test-Writer'; Arguments = @{ Path = (Join-Path $TestDrive 'stuck.txt') } }) -TimeoutMs 2500
                $run.StopUnconfirmed | Should Be $true
                (Get-FixGateState).State | Should Be 'blocked'
            }
            It 'a safe step: failed, no restart, and the steps after it do not start beside it' {
                Get-Command Stop-StepJob -ErrorAction Stop | Out-Null
                Clear-TestGate
                $run = Invoke-FixSteps -Steps @(@{ Action = 'Test-Writer'; Arguments = @{ Path = (Join-Path $TestDrive 'stuck-safe.txt') }; TimeoutMs = 2500 }, @{ Action = 'Test-Echo'; TimeoutMs = 20000 })
                $run.StopUnconfirmed | Should Be $false
                $run.Success | Should Be $false
                $run.Steps[1].Skipped | Should Be $true
                (Get-FixGateState).State | Should Not Be 'blocked'
            }
        }
        It 'a process that would not end is waited for (busy), and then it is free - no restart' {
            Get-Command Set-FixGateLingering -ErrorAction Stop | Out-Null
            Clear-TestGate
            $psi = New-Object Diagnostics.ProcessStartInfo (Join-Path ([Environment]::SystemDirectory) 'PING.EXE'), '-n 15 127.0.0.1'
            $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
            $process = [Diagnostics.Process]::Start($psi)
            try {
                $gate = (Enter-FixGate -What 'test').Gate
                Set-FixGateLingering -Gate $gate -Ids @($process.Id)
                Exit-FixGate -Gate $gate
                (Get-FixGateState).State | Should Be 'busy'
                $process.Kill()
                [void]$process.WaitForExit(5000)
                (Get-FixGateState).State | Should Be 'free'
            }
            finally { if (-not $process.HasExited) { $process.Kill() }; $process.Dispose() }
        }
        It 'a program that ends: its output and exit code, and no block' {
            Clear-TestGate
            $AllowedExecutables = @('ping.exe')
            $run = Invoke-FixSteps -Steps @(@{ File = 'ping.exe'; Args = @('-n', '1', '127.0.0.1') }) -TimeoutMs 15000
            $run.Success | Should Be $true
            $run.Steps[0].Output | Should Match '127\.0\.0\.1'
            (Get-FixGateState).State | Should Be 'free'
        }
        It 'an action''s result comes back whole: Ukrainian text, numbers, the reason of a failure' {
            Clear-TestGate
            $run = Invoke-FixSteps -Steps @(@{ Action = 'Test-Echo'; Arguments = @{ Text = 'Автозапуск «Програма»' } }, @{ Action = 'Test-Fail' }) -TimeoutMs 20000
            $run.Steps[0].Output | Should Be 'echo: Автозапуск «Програма»'
            $run.Steps[0].Data.Deleted | Should Be 2
            $run.Steps[1].Reason | Should Be 'inUse'
            $run.Steps[1].Error | Should Be 'locked'
        }
        It 'an action runs in a process of its own, not in PC Scanner''s' {
            Get-Command Invoke-ContainedCall -ErrorAction Stop | Out-Null
            Clear-TestGate
            $StopConfirmableActions = @('Test-Writer')
            $file = Join-Path $TestDrive 'own.txt'
            [void](Invoke-FixSteps -Steps @(@{ Action = 'Test-Writer'; Arguments = @{ Path = $file } }) -TimeoutMs 2500)
            [int]([IO.File]::ReadAllText("$file.pids") -split ',')[0] | Should Not Be $PID
        }
        It 'view-only holds in the step''s own process too' {
            Get-Command Invoke-ContainedCall -ErrorAction Stop | Out-Null
            Clear-TestGate
            $script:ViewOnlyMode = $true
            try {
                $result = Invoke-ContainedCall -Kind Action -Name 'Test-ViewOnlyState' -TimeoutMs 15000
                $result.Reason | Should Be 'viewOnly'
            }
            finally { $script:ViewOnlyMode = $false }
        }
        It 'the step''s own process has its own allowlist: a name outside it does not run' {
            Get-Command Invoke-ContainedCall -ErrorAction Stop | Out-Null
            (Invoke-ContainedCall -Kind Action -Name 'Test-NotListed' -TimeoutMs 15000).Error | Should Match 'allowlist'
        }
        It 'a process that never got ready changed nothing: an error, and no block' {
            Clear-TestGate
            $keep = $script:FixStepSource
            $script:FixStepSource = 'function Start-StepCall { }'
            try {
                $run = Invoke-FixSteps -Steps @(@{ Action = 'Test-Echo' })
                $run.Steps[0].Reason | Should Be 'notStarted'
                $run.StopUnconfirmed | Should Be $false
                (Get-FixGateState).State | Should Be 'free'
            }
            finally { $script:FixStepSource = $keep }
        }
        It 'while a step runs the gate is busy, a second run is refused, and "Close anyway" stops it for real' {
            Get-Command Get-FixGateState -ErrorAction Stop | Out-Null
            Clear-TestGate
            $control = [hashtable]::Synchronized(@{ Cancel = $false })
            $file = Join-Path $TestDrive 'cancel.txt'
            $ps = [PowerShell]::Create()
            [void]$ps.AddScript({
                    param($Root, $Gate, $Source, $Path, $Control)
                    . (Join-Path $Root 'src\engine\Facts.ps1')
                    $script:FixStepSource = $Source
                    . (Join-Path $Root 'src\fixes\Fix.Run.ps1')
                    $script:FixGateName = $Gate; $script:FixGateMachine = $false
                    $AllowedActions = @('Test-Writer'); $StopConfirmableActions = @('Test-Writer')
                    Invoke-FixSteps -Steps @(@{ Action = 'Test-Writer'; Arguments = @{ Path = $Path } }) -TimeoutMs 30000 -Progress $Control
                }.ToString()).AddArgument($script:RepoRoot).AddArgument($script:TestGate).AddArgument($script:FixStepSource).AddArgument($file).AddArgument($control)
            $handle = $ps.BeginInvoke()
            try {
                $clock = [Diagnostics.Stopwatch]::StartNew()
                while (-not (Test-Path -LiteralPath "$file.pids") -and $clock.Elapsed.TotalSeconds -lt 20) { Start-Sleep -Milliseconds 100 }
                Start-Sleep -Milliseconds 300
                (Get-FixGateState).State | Should Be 'busy'
                (Invoke-FixSteps -Steps @(@{ Action = 'Test-Echo' })).Refused | Should Be 'busy'
                $control.Cancel = $true
                $handle.AsyncWaitHandle.WaitOne(20000) | Should Be $true
                $run = @($ps.EndInvoke($handle))[-1]
                $run.Cancelled | Should Be $true
                $run.Steps[0].Reason | Should Be 'cancelled'
                foreach ($id in ([IO.File]::ReadAllText("$file.pids") -split ',')) { Test-StillRunning -Id ([int]$id) | Should Be $false }
                (Get-FixGateState).State | Should Be 'free'
            }
            finally { $control.Cancel = $true; [void]$handle.AsyncWaitHandle.WaitOne(20000); $ps.Dispose() }
        }
        foreach ($case in @(@{ Kind = 'a destructive'; List = "@('Test-Writer')"; State = 'blocked' }, @{ Kind = 'a safe'; List = '@()'; State = 'free' })) {
        It "PC Scanner killed in the middle of $($case.Kind) step: its processes end with it, and the gate is $($case.State)" {
            Get-Command Get-FixGateState -ErrorAction Stop | Out-Null
            Clear-TestGate
            $file = Join-Path $TestDrive "killed-$($case.State).txt"
            $sourceFile = Join-Path $TestDrive 'step-source.txt'
            [IO.File]::WriteAllText($sourceFile, $script:FixStepSource)
            $owner = Join-Path $TestDrive 'owner.ps1'
            [IO.File]::WriteAllText($owner, (@(
                        ". '$(Join-Path $script:RepoRoot 'src\engine\Facts.ps1')'"
                        "`$script:FixStepSource = [IO.File]::ReadAllText('$sourceFile')"
                        ". '$(Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')'"
                        "`$script:FixGateName = '$($script:TestGate)'; `$script:FixGateMachine = `$false"
                        "`$AllowedActions = @('Test-Writer'); `$StopConfirmableActions = @(); `$BlockingSteps = @{ Action = $($case.List) }"
                        "Invoke-FixSteps -Steps @(@{ Action = 'Test-Writer'; Arguments = @{ Path = '$file' } }) -TimeoutMs 30000"
                    ) -join "`r`n"), (New-Object Text.UTF8Encoding $true))
            $psi = New-Object Diagnostics.ProcessStartInfo (Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'), "-NoProfile -ExecutionPolicy Bypass -File `"$owner`""
            $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
            $process = [Diagnostics.Process]::Start($psi)
            try {
                $clock = [Diagnostics.Stopwatch]::StartNew()
                while (-not (Test-Path -LiteralPath "$file.pids") -and $clock.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 100 }
                Start-Sleep -Milliseconds 300
                $ids = @([IO.File]::ReadAllText("$file.pids") -split ',')
                $process.Kill()
                [void]$process.WaitForExit(5000)
                $clock.Restart()
                while (@($ids | Where-Object { Test-StillRunning -Id ([int]$_) }).Count -and $clock.Elapsed.TotalSeconds -lt 5) { Start-Sleep -Milliseconds 100 }
                @($ids | Where-Object { Test-StillRunning -Id ([int]$_) }).Count | Should Be 0
                (Get-FixGateState).State | Should Be $case.State
            }
            finally { if (-not $process.HasExited) { $process.Kill() }; $process.Dispose() }
        }
        }
    }
    finally {
        Clear-TestGate
        $script:FixStepSource = $saved.Source; $script:ViewOnlyMode = $saved.View
    }
}

# ============================================================================
#  1. What can be confirmed, and that nothing goes around the job
# ============================================================================
Describe 'Honesty 1: what may be called stopped' {
    $confirmable = 'Clear-TempFolders Clear-UserRecycleBin Clear-SpoolFolder Clear-WuDownloadCache Clear-BrowserCache Clear-TeamsCache Stop-TeamsProcesses Set-StartupItemState Set-UacDefault Set-RdpNla Remove-AutoLogon Set-AutoRunOff Reset-UserProxy Reset-SearchIndex Set-FastStartupOff Set-CrashDumpAuto'
    $handedOver = 'Disable-BuiltinAccount Connect-MappedDrives Set-NetworkCategoryPrivate Restart-OneDrive Reset-OneDrive Start-StoppedAutoService Set-VendorServiceManual Install-SafeDriverUpdate Install-DeviceDriver'
    It 'every action that changes something is classified on purpose: a new one has to be added here' {
        $changing = @($AllowedActions | Where-Object { $ViewOnlyActions -notcontains $_ } | Sort-Object) -join ','
        $changing | Should Be (@(("$confirmable $handedOver" -split ' ') | Sort-Object) -join ',')
        foreach ($name in $confirmable -split ' ') { Test-StopConfirmable -Kind Action -Name $name | Should Be $true }
        foreach ($name in $handedOver -split ' ') { Test-StopConfirmable -Kind Action -Name $name | Should Be $false }
    }
    It 'no cmdlet can be confirmed: Defender, services, firewall, optional features' {
        Get-Command Test-StopConfirmable -ErrorAction Stop | Out-Null
        foreach ($name in $AllowedCmdlets) { Test-StopConfirmable -Kind Cmdlet -Name $name | Should Be $false }
    }
    It 'DISM, SFC and the other tools that hand over to Windows cannot be confirmed' {
        Get-Command Test-StopConfirmable -ErrorAction Stop | Out-Null
        foreach ($file in 'dism.exe', 'sfc.exe', 'pnputil.exe', 'gpupdate.exe', 'w32tm.exe', 'ipconfig.exe', 'netsh.exe') { Test-StopConfirmable -Kind Process -Name $file -Arguments @('/x') | Should Be $false }
    }
    It 'a restore point and System Restore cannot be confirmed' {
        foreach ($name in 'New-RestorePoint', 'Start-SystemRestore') { Test-StopConfirmable -Kind Function -Name $name | Should Be $false }
    }
    It 'a job that could not be emptied is never "stopped"' {
        $done = [pscustomobject]@{ Ended = $false; TimedOut = $true; Cancelled = $false; NotStarted = $false; Stopped = $false; StopUnconfirmed = $true; RunMs = 5; ErrorText = '' }
        $result = New-ContainedResult -Command 'x' -Done $done
        $result.Stopped | Should Be $false
        $result.Reason | Should Be 'stopUnconfirmed'
    }
    $blocking = @{
        Process  = 'dism.exe sfc.exe'
        Cmdlet   = 'Disable-WindowsOptionalFeature Delete-DeliveryOptimizationCache'
        Function = 'Start-SystemRestore'
        Action   = 'Clear-TempFolders Clear-UserRecycleBin Clear-WuDownloadCache Clear-BrowserCache Clear-TeamsCache Clear-SpoolFolder'
    }
    It 'exactly the destructive steps block until a restart, and no other: a new one is added here on purpose' {
        $all = @{ Process = $AllowedExecutables; Cmdlet = $AllowedCmdlets; Function = $ContainedFunctions; Action = $AllowedActions }
        foreach ($kind in $blocking.Keys) {
            $found = @($all[$kind] | Where-Object { Test-StepBlocks -Kind $kind -Name $_ } | Sort-Object) -join ','
            $found | Should Be (@($blocking[$kind] -split ' ' | Sort-Object) -join ',')
        }
    }
    foreach ($id in 'flushDns', 'refreshPolicy', 'syncTime', 'renewIp', 'resetNetworkStack', 'restartAudio', 'restartWuService', 'scanHardware', 'defenderSignatures', 'defenderQuickScan', 'defenderRealtime', 'startSpooler', 'enableFirewall') {
        It "$id never asks for a restart after a timeout" {
            Get-Command Test-StepBlocks -ErrorAction Stop | Out-Null
            foreach ($step in $script:FixRegistry[$id].Steps) {
                $kind = if ($step.Cmdlet) { 'Cmdlet' } elseif ($step.Action) { 'Action' } else { 'Process' }
                $name = if ($step.Cmdlet) { $step.Cmdlet } elseif ($step.Action) { $step.Action } else { $step.File }
                Test-StepBlocks -Kind $kind -Name $name | Should Be $false
            }
        }
    }
    It 'every fix of "Fix all safe issues" is free of blocking steps' {
        Get-Command Test-StepBlocks -ErrorAction Stop | Out-Null
        foreach ($fix in @($script:FixRegistry.Values | Where-Object { Test-FixBatchSafe -Fix $_ })) {
            foreach ($step in $fix.Steps) {
                $kind = if ($step.Cmdlet) { 'Cmdlet' } elseif ($step.Action) { 'Action' } else { 'Process' }
                $name = if ($step.Cmdlet) { $step.Cmdlet } elseif ($step.Action) { $step.Action } else { $step.File }
                Test-StepBlocks -Kind $kind -Name $name | Should Be $false
            }
        }
    }
    $saved = $script:ViewOnlyMode
    $script:ViewOnlyMode = $false
    Mock Invoke-ContainedCall { [pscustomobject]@{ ExitCode = 0 } }
    Mock Invoke-ContainedProcess { [pscustomobject]@{ Ended = $true; ExitCode = 0; TimedOut = $false; Cancelled = $false; NotStarted = $false; Stopped = $false; StopUnconfirmed = $false; RunMs = 1; Lines = @(); ErrorText = '' } }
    try {
        It 'every changing action goes into a job' {
            Get-Command Invoke-ContainedCall -ErrorAction Stop | Out-Null      # without it the real action would run here
            $changing = @($AllowedActions | Where-Object { $ViewOnlyActions -notcontains $_ })
            foreach ($name in $changing) { [void](Invoke-AllowedAction -Name $name) }
            Assert-MockCalled Invoke-ContainedCall -Times $changing.Count -Exactly -Scope It
        }
        It 'every cmdlet goes into a job' {
            Get-Command Invoke-ContainedCall -ErrorAction Stop | Out-Null
            foreach ($name in $AllowedCmdlets) { [void](Invoke-AllowedCmdlet -Name $name) }
            Assert-MockCalled Invoke-ContainedCall -Times $AllowedCmdlets.Count -Exactly -Scope It
        }
        It 'every program that is waited for goes into a job' {
            Get-Command Invoke-ContainedProcess -ErrorAction Stop | Out-Null
            foreach ($file in $AllowedExecutables) { [void](Invoke-AllowedProcess -File $file -Arguments @('/x')) }
            Assert-MockCalled Invoke-ContainedProcess -Times $AllowedExecutables.Count -Exactly -Scope It
        }
        It 'Fix.Run.ps1 starts a process only for a window tool (-NoWait): everything else is the job''s' {
            $ast = [Management.Automation.Language.Parser]::ParseFile($script:Paths.FixRunner, [ref]$null, [ref]$null)
            $functions = $ast.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)
            @($functions | Where-Object { $_.Body.Extent.Text -match 'Process\]::Start\(' } | ForEach-Object Name) -join ',' | Should Be 'Invoke-AllowedProcess'
            (Get-Content -LiteralPath $script:Paths.FixRunner -Raw) | Should Not Match '\.BeginStop\('
        }
    }
    finally { $script:ViewOnlyMode = $saved }
}

Describe 'Honesty 1: the gate' {
    It 'owner alive = busy' { Resolve-FixGateState -Values @{ Owner = 7 } -Alive { $true } | Should Be 'busy' }
    It 'owner died between steps = free' { Resolve-FixGateState -Values @{ Owner = 7; AtRisk = 0 } -Alive { $false } | Should Be 'free' }
    It 'owner died in a step at risk = blocked' { Resolve-FixGateState -Values @{ Owner = 7; AtRisk = 1 } -Alive { $false } | Should Be 'blocked' }
    It 'owner died, its step still runs = busy' { Resolve-FixGateState -Values @{ Owner = 7; StepPid = 9 } -Alive { param($Id) $Id -eq 9 } | Should Be 'busy' }
    It 'not confirmed = blocked, whoever is alive' { Resolve-FixGateState -Values @{ Owner = 7; Unconfirmed = 1 } -Alive { $true } | Should Be 'blocked' }
    It 'a process that would not end = busy, not blocked' { Resolve-FixGateState -Values @{ Lingering = '9:1'; Released = 1 } -Alive { $true } | Should Be 'busy' }
    It '... and free when it has ended' { Resolve-FixGateState -Values @{ Lingering = '9:1'; Released = 1 } -Alive { $false } | Should Be 'free' }
    It 'being written = busy, never free' { Resolve-FixGateState -Values @{} -Alive { $false } | Should Be 'busy' }
}

Describe 'Honesty 1: what still runs after a stop that was not confirmed' {
    Mock Get-RunningDependentServices { @() }
    Mock Get-Service { [pscustomobject]@{ Status = 'Stopped' } }
    Mock Invoke-AllowedAction { [pscustomobject]@{ ExitCode = 0 } }
    Mock Invoke-AllowedCmdlet {
        $lost = $Name -eq 'Delete-DeliveryOptimizationCache'
        [pscustomobject]@{ Command = $Name; ExitCode = $(if (-not $lost) { 0 }); Output = ''; Error = $null; TimedOut = $lost; StopUnconfirmed = $lost }
    }
    try {
        It 'only what puts back: the service is started again, the deletion does not run' {
            Clear-TestGate
            $run = Invoke-FixSteps -Steps @(
                @{ Cmdlet = 'Stop-Service'; Parameters = @{ Name = 'TestSvc' } }
                @{ Cmdlet = 'Delete-DeliveryOptimizationCache'; Parameters = @{} }
                @{ Action = 'Clear-SpoolFolder' }
                @{ Cmdlet = 'Start-Service'; Parameters = @{ Name = 'TestSvc' } })
            $run.StopUnconfirmed | Should Be $true
            $run.Steps[2].Skipped | Should Be $true
            Assert-MockCalled Invoke-AllowedAction -Times 0 -Exactly -Scope It
            Assert-MockCalled Invoke-AllowedCmdlet -Times 1 -Exactly -Scope It -ParameterFilter { $Name -eq 'Start-Service' }
        }
        It 'the restart is the way out: the block does not stop it' {
            Set-TestGate @{ Unconfirmed = 1 }
            Mock Invoke-AllowedProcess { [pscustomobject]@{ Command = 'shutdown'; ExitCode = 0; Output = ''; Error = $null; TimedOut = $false } }
            $run = Invoke-FixSteps -Steps @(@{ File = 'shutdown.exe'; Args = @('/a') })      # mocked: nothing is started
            $run.Refused | Should BeNullOrEmpty
            Assert-MockCalled Invoke-AllowedProcess -Times 1 -Exactly -Scope It
            Test-StepIsRestart -Step @{ File = 'shutdown.exe'; Args = @('/r', '/t', '60') } | Should Be $true
            Test-StepIsRestart -Step @{ File = 'shutdown.exe'; Args = @('/s') } | Should Be $false
        }
    }
    finally { Clear-TestGate }
}

# ============================================================================
#  1. The window
# ============================================================================
Describe 'Honesty 1: the window blocks, says so, and offers the restart' {
    $saved = @{}
    foreach ($name in 'UI', 'TaskTimer', 'FixInProgress', 'IsScanning', 'FixBannerState', 'FixHistory', 'FixOutcomes', 'StopUnconfirmedHere', 'CloseWhenStopped', 'LastScan', 'ViewOnlyMode', 'RestorePointHandled', 'RunningFixSteps', 'BatchSummary', 'BatchSelectedCount') {
        $saved[$name] = Get-Variable -Name $name -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    }
    $savedTasks = $script:UiTasks.ToArray()
    $script:UI = Import-Xaml -Path $script:Paths.MainXaml
    Mock Show-ConfirmDialog { [void]$global:HonestyDialogs.Add(@{ Title = $Title; Message = $Message; Confirm = $ConfirmText; Cancel = $CancelText; Notes = @($Notes) }); $global:HonestyAnswer }
    Mock Write-ActionLog { [void]$global:HonestyLog.Add("$FixId | $Result"); if ($PassThru) { $true } }
    Mock Write-Log { }
    Mock Show-AppError { }          # never a message box in a test
    Mock Start-BackgroundJob { [pscustomobject]@{ Handle = [pscustomobject]@{ IsCompleted = $false }; State = @{ Started = (Get-Date) } } }
    Mock Stop-BackgroundJob { }
    Mock Start-FixRecheck { }
    Mock Start-BatchRecheck { }
    Mock Invoke-FixEmergencyRestore { }
    Mock Get-Service { }
    Mock Start-Service { }
    Mock Save-FixOutput { }
    Mock Clear-CheckCache { }
    Mock Show-ScanResults { }
    Mock Show-ResultsTop { }
    Mock Update-FixBanner { }
    Mock Update-BatchResult { }
    Mock Set-FixCompare { }
    Mock Set-ToolsResult { $global:HonestyTools = $Outcome }
    Mock Set-FixBusy { $script:FixInProgress = $Busy }
    Mock Complete-FixFlow { $global:HonestyOutcome = $OutcomeKey; $script:FixInProgress = $false }
    Mock Confirm-FixStart { $global:HonestyStarted = $Context }
    Mock Test-IsAdmin { $true }
    Mock Get-ResultCards { }
    $reset = {
        param([bool]$Answer)
        Clear-TestGate
        $script:TaskTimer = New-Object Windows.Threading.DispatcherTimer
        $script:TaskTimer.Interval = [TimeSpan]::FromHours(1)
        $script:UiTasks.Clear()
        $script:FixInProgress = $false; $script:IsScanning = $false; $script:ViewOnlyMode = $false
        $script:StopUnconfirmedHere = $false; $script:CloseWhenStopped = $false; $script:RestorePointHandled = $false
        $script:FixBannerState = @{}; $script:FixOutcomes = @{}; $script:LastScan = $null; $script:RunningFixSteps = $null
        $script:FixHistory = New-Object System.Collections.Generic.List[object]
        $global:HonestyDialogs = New-Object Collections.ArrayList
        $global:HonestyLog = New-Object Collections.ArrayList
        $global:HonestyAnswer = $Answer
        $global:HonestyOutcome = $null; $global:HonestyTools = $null; $global:HonestyStarted = $null
    }
    try {
        It 'stop not confirmed: no re-check, no "fixed" / "failed", and the restart is offered' {
            & $reset $false
            Complete-FixRun -Output (New-TestRun -Unconfirmed $true -Steps @(New-TestStep -Problem 'x' -TimedOut $true)) -Context @{ Fix = $script:FixRegistry['repairSystem']; ResultId = 'r'; Command = 'x'; Started = (Get-Date) }
            Assert-MockCalled Start-FixRecheck -Times 0 -Exactly -Scope It
            $global:HonestyOutcome | Should Be 'stopUnconfirmed'
            $script:FixHistory[0].Outcome | Should Be 'stopUnconfirmed'
            $global:HonestyDialogs[-1].Title | Should Be 'Stop not confirmed'
            $global:HonestyDialogs[-1].Confirm | Should Be 'Restart PC'
            $global:HonestyLog -join "`n" | Should Match 'STOP NOT CONFIRMED'
        }
        It 'the window''s own limit in a destructive step: not confirmed, and blocked' {
            & $reset $false
            Mock Get-BackgroundJobRunningMs { 999999 }
            $context = @{ Fix = $script:FixRegistry['syncTime']; ResultId = 'r'; Command = 'x'; Started = (Get-Date) }
            $job = [pscustomobject]@{ Handle = [pscustomobject]@{ IsCompleted = $false } }
            Start-UiTask -Job $job -OnDone 'Complete-FixRun' -Context $context -TimeoutMs 1000 -Control @{ Cancel = $false; Blocks = $true }
            Step-UiTasks
            $global:HonestyOutcome | Should Be 'stopUnconfirmed'
            Test-FixesBlocked | Should Be $true
            Assert-MockCalled Start-FixRecheck -Times 0 -Exactly -Scope It
        }
        It 'the window''s own limit in a safe step: failed and re-checked, no block, no restart offered' {
            & $reset $false
            Mock Get-BackgroundJobRunningMs { 999999 }
            $context = @{ Fix = $script:FixRegistry['syncTime']; ResultId = 'r'; Command = 'x'; Started = (Get-Date) }
            $context.Fix = $context.Fix.PSObject.Copy(); $context.Fix.RecheckDelayMs = 0
            Start-UiTask -Job ([pscustomobject]@{ Handle = [pscustomobject]@{ IsCompleted = $false } }) -OnDone 'Complete-FixRun' -Context $context -TimeoutMs 1000 -Control @{ Cancel = $false; Blocks = $false }
            Step-UiTasks
            Test-FixesBlocked | Should Be $false
            Assert-MockCalled Start-FixRecheck -Times 1 -Exactly -Scope It
            Get-FixFailureReason -Run $context.Run | Should Be 'timeoutUnverified'
            $global:HonestyDialogs.Count | Should Be 0
        }
        Context 'a restore point' {
            Mock Start-FixRun { }
            It 'a restore point that timed out: not a block - the usual "continue without it?", and "no" runs nothing' {
                & $reset $false
                Complete-RestorePoint -Output ([pscustomobject]@{ StopUnconfirmed = $false; Error = 'x'; Reason = 'timedOut' }) -Context @{ Fix = $script:FixRegistry['syncTime']; ResultId = 'r'; Command = 'x'; Started = (Get-Date) }
                $global:HonestyDialogs[-1].Confirm | Should Be (Get-Text -Key 'fix.rp.continueWithout')
                $global:HonestyDialogs[-1].Message | Should Match 'in the time allowed'
                Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It
                Test-FixesBlocked | Should Be $false
            }
        }
        It 'blocked: a fix does not start' {
            & $reset $false
            Set-TestGate @{ Unconfirmed = 1 }
            Invoke-Fix -FixId 'syncTime'
            $global:HonestyStarted | Should BeNullOrEmpty
            $global:HonestyTools | Should Be 'rebootRequired'
            $global:HonestyLog -join "`n" | Should Match 'blocked until the PC restarts'
        }
        It 'a change still running in this window: the next fix does not start' {
            & $reset $false
            Start-UiTask -Job ([pscustomobject]@{ Handle = [pscustomobject]@{ IsCompleted = $false } }) -OnDone 'Complete-FixRun' -Context @{} -Control @{ Cancel = $false }
            Invoke-Fix -FixId 'syncTime'
            $global:HonestyStarted | Should BeNullOrEmpty
            $global:HonestyTools | Should Be 'busy'
        }
        It 'blocked meanwhile, with the dialogs open: the run does not start either' {
            & $reset $false
            Set-TestGate @{ Unconfirmed = 1 }
            Start-FixRun -Context @{ Fix = $script:FixRegistry['syncTime']; ResultId = 'r'; Steps = @(); Command = 'x'; Started = (Get-Date) }
            Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
            $global:HonestyOutcome | Should Be 'rebootRequired'
        }
        It 'a restore point whose stop is not confirmed: no "continue without", and the fix does not run' {
            & $reset $true
            Mock Start-FixRun { }
            Complete-RestorePoint -Output ([pscustomobject]@{ StopUnconfirmed = $true; Error = 'x' }) -Context @{ Fix = $script:FixRegistry['syncTime']; ResultId = 'r'; Command = 'x'; Started = (Get-Date) }
            Assert-MockCalled Start-FixRun -Times 0 -Exactly -Scope It
            @($global:HonestyDialogs | Where-Object { $_.Confirm -eq (Get-Text -Key 'fix.rp.continueWithout') }).Count | Should Be 0
            $global:HonestyOutcome | Should Be 'stopUnconfirmed'
        }
        It 'a batch ends there: the next fix is not run, and nothing is called fixed' {
            & $reset $false
            $script:LastScan = [pscustomobject]@{ Results = @() }
            $items = @('restartWuService', 'syncTime' | ForEach-Object {
                    [pscustomobject]@{ Fix = $script:FixRegistry[$_]; ResultIds = @("card-$_"); Steps = @(); Command = $_; Run = $null; RunError = $null; Started = (Get-Date); Outcome = $null } })
            $context = @{ Items = $items; Index = 0; Started = (Get-Date); Fresh = @{}; Before = @() }
            Complete-BatchStep -Output (New-TestRun -Unconfirmed $true) -Context $context
            Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
            Assert-MockCalled Start-BatchRecheck -Times 0 -Exactly -Scope It
            @($script:BatchSummary.Items | ForEach-Object Outcome) -join ',' | Should Be 'stopUnconfirmed,notRun'
            Assert-MockCalled Set-FixCompare -Times 0 -Exactly -Scope It
        }
        It 'the panel and the button are there while blocked, and only then' {
            & $reset $false
            Update-FixButtonsEnabled
            $script:UI.FixBlockedPanel.Visibility | Should Be 'Collapsed'
            Set-TestGate @{ Unconfirmed = 1 }
            Update-FixButtonsEnabled
            $script:UI.FixBlockedPanel.Visibility | Should Be 'Visible'
            $script:UI.FixBlockedRestart.IsEnabled | Should Be $true
        }
        It 'blocked: fix buttons are off, the restart and the Windows tools stay' {
            & $reset $false
            Mock Test-FixesAllowed { $true }
            $script:UI.PermissionCheck.IsChecked = $true
            $script:UI.ToolsList.Children.Clear()
            foreach ($id in 'syncTime', 'restartPc', 'openSoundSettings') { [void]$script:UI.ToolsList.Children.Add((New-FixButton -Fix $script:FixRegistry[$id])) }
            Set-TestGate @{ Unconfirmed = 1 }
            Update-FixButtonsEnabled
            @($script:UI.ToolsList.Children | ForEach-Object { $_.IsEnabled }) -join ',' | Should Be 'False,True,True'
            $script:UI.BatchButton.IsEnabled | Should Be $false
        }
        It '"Restart PC" goes through restartPc''s own confirmation, for this PC, whatever results are shown' {
            & $reset $false
            Set-TestGate @{ Unconfirmed = 1 }
            Invoke-PcRestart
            $global:HonestyStarted.Fix.Id | Should Be 'restartPc'
            $global:HonestyStarted.Agent | Should BeNullOrEmpty
        }
        It 'view-only: no restart button, and the dialog does not offer one' {
            & $reset $false
            $script:ViewOnlyMode = $true
            Update-FixBlockedPanel -Blocked $true
            $script:UI.FixBlockedRestart.Visibility | Should Be 'Collapsed'
            Show-RestartRequired -TitleKey 'fix.block.title' -MessageKey 'fix.block.text'
            $global:HonestyDialogs[-1].Cancel | Should BeNullOrEmpty
        }
        It '"Close anyway": the step is cancelled, and the window waits for the confirmed end' {
            & $reset $true
            $control = @{ Cancel = $false }
            $script:FixInProgress = $true
            $script:FixBannerState = $null
            Start-UiTask -Job ([pscustomobject]@{ Handle = [pscustomobject]@{ IsCompleted = $false } }) -OnDone 'Complete-FixRun' -Context @{} -Control $control
            Confirm-CloseDuringFix | Should Be $false
            $control.Cancel | Should Be $true
        }
        It 'a restore point is made in a job' {
            & $reset $false
            Mock Set-FixStage { }
            Start-RestorePoint -Context @{ Fix = $script:FixRegistry['syncTime'] }
            Assert-MockCalled Start-BackgroundJob -Times 1 -Exactly -Scope It -ParameterFilter { $Command -eq 'Invoke-ContainedRestorePoint' }
        }
        It 'the texts say it in both languages, and that it has to be "Restart"' {
            try {
                Set-Language -Code 'en'
                Get-Text -Key 'fix.block.title' | Should Match 'Stop not confirmed.*blocked until the PC restarts'
                Get-Text -Key 'fix.block.restartNote' | Should Match '"Restart".*"Shut down"'
                Set-Language -Code 'uk'
                Get-Text -Key 'fix.block.title' | Should Match 'Зупинку не підтверджено.*заблоковано до перезавантаження ПК'
                Get-Text -Key 'fix.block.restart' | Should Be 'Перезавантажити ПК'
                Get-Text -Key 'fix.block.restartNote' | Should Match '«Перезавантажити».*«Завершити роботу»'
            }
            finally { Set-Language -Code 'en' }
        }
    }
    finally {
        Clear-TestGate
        if ($script:TaskTimer) { $script:TaskTimer.Stop() }
        $script:UiTasks.Clear()
        foreach ($task in $savedTasks) { $script:UiTasks.Add($task) }
        foreach ($name in $saved.Keys) { Set-Variable -Name $name -Scope Script -Value $saved[$name] }
    }
}

# ============================================================================
#  2. Defender
# ============================================================================
Describe 'Honesty 2: Defender is not "safe", and says what it may delete' {
    foreach ($id in 'defenderQuickScan', 'defenderRealtime') {
        It "$id is not in the safe fixes, whatever its flag says" {
            $fix = $script:FixRegistry[$id].PSObject.Copy()
            Test-FixBatchSafe -Fix $fix | Should Be $false
            $fix.BatchSafe = $true
            Test-FixBatchSafe -Fix $fix | Should Be $false
        }
        It "$id says in both languages that it may delete, and gets no low-risk line" {
            try {
                Set-Language -Code 'en'
                $notes = @(Get-FixRiskNotes -Fix $script:FixRegistry[$id]) -join "`n"
                $notes | Should Match 'may delete or quarantine'
                $notes | Should Not Match ': low|Reversible'
                Get-Text -Key "fixes.$id.what" | Should Match 'may delete or quarantine'
                Set-Language -Code 'uk'
                @(Get-FixRiskNotes -Fix $script:FixRegistry[$id]) -join "`n" | Should Match 'може видалити або ізолювати'
                Get-Text -Key "fixes.$id.short" | Should Match 'оже видалити'
            }
            finally { Set-Language -Code 'en' }
        }
        It "$id is logged before it starts, as what it is" {
            Mock Write-ActionLog { $global:HonestyLine = $Result; $true }
            Test-FixDeletes -Fix $script:FixRegistry[$id] | Should Be $true
            [void](Write-DeletionStart -FixId $id)
            $global:HonestyLine | Should Match 'may delete or quarantine'
        }
    }
}

# ============================================================================
#  3. "Administrator rights needed"
# ============================================================================
Describe 'Honesty 3: "administrator rights" only when that is the reason' {
    $codes = @(
        @{ Name = '0x80070005'; Step = (New-TestStep -Problem 'x' -ExitCode $null -ErrorCode -2147024891) }
        @{ Name = 'Windows error 5'; Step = (New-TestStep -Problem 'x' -ExitCode $null -NativeCode 5) }
        @{ Name = '0x800702E4'; Step = (New-TestStep -Problem 'x' -ExitCode $null -ErrorCode -2147024156) }
        @{ Name = 'exit code 5'; Step = (New-TestStep -ExitCode 5) }
    )
    foreach ($case in $codes) {
        It "$($case.Name) with the rights there: access refused, not 'rights needed'" {
            Get-FixFailureReason -Run (New-TestRun -Steps @($case.Step)) -IsAdmin $true | Should Be 'accessDenied'
        }
        It "$($case.Name) without them: rights needed" {
            Get-FixFailureReason -Run (New-TestRun -Steps @($case.Step)) -IsAdmin $false | Should Be 'admin'
        }
    }
    It '0x800704E4 is not "elevation required"' {
        Get-FixFailureReason -Run (New-TestRun -Steps @(New-TestStep -Problem 'x' -ExitCode $null -ErrorCode -2147023644)) | Should Be 'unknown'
    }
    $saved = @{ View = $script:ViewOnlyMode; Busy = $script:FixInProgress; Scan = $script:IsScanning; Last = $script:LastScan; Demo = $script:DemoMode }
    Mock Show-ConfirmDialog { $global:HonestyDialog = "$Title $Message"; $false }
    Mock Write-ActionLog { $true }
    Mock Set-ToolsResult { if ($Outcome) { $global:HonestyTools = $Outcome } }
    Mock Confirm-FixStart { }
    Mock Start-BackgroundJob { }
    Mock Start-UiTask { }
    Mock Set-FixStage { }
    Mock Set-FixBusy { }
    Mock Test-IsAdmin { $true }
    Mock Test-FixesAllowed { $true }
    $script:FixInProgress = $false; $script:IsScanning = $false; $script:LastScan = $null; $script:DemoMode = $false
    $prechecks = @(
        @{ Fix = 'repairSystem'; Missing = @('fix.precheck.internet'); Outcome = 'noInternet' }
        @{ Fix = 'repairSystem'; Missing = @('fix.precheck.space'); Outcome = 'noSpace' }
        @{ Fix = 'repairSystem'; Missing = @('fix.precheck.internet', 'fix.precheck.space'); Outcome = 'precheck' }
        @{ Fix = 'cleanWuCache'; Missing = @('fixes.cleanWuCache.precheck.reboot'); Outcome = 'pendingRestart' }
        @{ Fix = 'cleanWuCache'; Missing = @('fixes.cleanWuCache.precheck.installing'); Outcome = 'updatesInstalling' }
        @{ Fix = 'outlookSafeMode'; Missing = @('fixes.outlookSafeMode.precheck.running'); Outcome = 'programRunning' }
        @{ Fix = 'repairSystem'; Missing = @('fix.precheck.admin'); Outcome = 'blocked' }
    )
    try {
        foreach ($case in $prechecks) {
            It "pre-check $($case.Missing -join ' + '): $($case.Outcome)" {
                $script:ViewOnlyMode = $false
                $fix = $script:FixRegistry[$case.Fix]
                $keep = @{ PreCheck = $fix.PreCheck; SpaceFixId = $fix.SpaceFixId }
                $global:HonestyMissing = $case.Missing
                $fix.PreCheck = { $global:HonestyMissing }
                $fix.SpaceFixId = $null
                $global:HonestyTools = $null
                try { Invoke-Fix -FixId $case.Fix } finally { $fix.PreCheck = $keep.PreCheck; $fix.SpaceFixId = $keep.SpaceFixId }
                $global:HonestyTools | Should Be $case.Outcome
                foreach ($code in 'en', 'uk') {
                    Set-Language -Code $code
                    try {
                        $text = Get-FixOutcomeText -Outcome $case.Outcome
                        if ($case.Outcome -eq 'blocked') { $text | Should Match 'administrator|адміністратора' } else { $text | Should Not Match 'administrator|адміністратора|fix\.outcome' }
                    }
                    finally { Set-Language -Code 'en' }
                }
            }
        }
        It 'a fix in view-only: view-only, not rights' {
            $script:ViewOnlyMode = $true
            Invoke-Fix -FixId 'syncTime'
            $global:HonestyTools | Should Be 'viewOnly'
            Get-FixOutcomeText -Outcome 'viewOnly' | Should Not Match 'administrator'
        }
        It 'Undo in view-only: says view-only' {
            $script:ViewOnlyMode = $true
            Invoke-UndoChanges
            $global:HonestyDialog | Should Match 'view-only'
            Assert-MockCalled Start-BackgroundJob -Times 0 -Exactly -Scope It
            (Get-UndoButtonState -IsAdmin $true -ViewOnly $true -FixesDone $true).TooltipKey | Should Be 'undo.viewOnly'
        }
        It 'a check that could not run does not blame the rights, in both languages' {
            foreach ($code in 'en', 'uk') {
                Set-Language -Code $code
                try {
                    $text = @('summary', 'next', 'details', 'why', 'steps' | ForEach-Object { Get-Text -Key "result.checkFailed.$_" -Arguments @{ message = 'timeout' } }) -join ' '
                    $text | Should Not Match 'administrator|адміністратора|UAC'
                }
                finally { Set-Language -Code 'en' }
            }
        }
    }
    finally { $script:ViewOnlyMode = $saved.View; $script:FixInProgress = $saved.Busy; $script:IsScanning = $saved.Scan; $script:LastScan = $saved.Last; $script:DemoMode = $saved.Demo }
}

Describe 'Honesty 3: "could not read" blames the rights only for a scan without them' {
    $saved = @{ Last = $script:LastScan; Scanning = $script:IsScanning }
    $script:IsScanning = $false
    try {
        foreach ($rights in $false, $true) {
            It "the scan's own rights decide, not this process's: rights=$rights" {
                $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Local -Elevated $rights) }
                Test-ScanHadRights | Should Be $rights
                $facts = New-EncryptionFacts -Status 'EncryptionInProgress' -Protected $false
                $facts.Percent = $null
                $summary = Get-ResultText -Result @(ConvertTo-EncryptionResults -Facts $facts)[0] -Field 'summary'
                if ($rights) { $summary | Should Not Match 'Administrator' } else { $summary | Should Match 'without Administrator rights' }
            }
        }
        It 'every such text has a twin that does not blame them, in both languages' {
            foreach ($code in 'en', 'uk') {
                Set-Language -Code $code
                try {
                    foreach ($key in 'enc.percentUnknown', 'enc.unreadable.protectors', 'hw.rwErrorsUnknown', 'usr.sizeUnknown', 'sup.req.tpmUnknown', 'details.memory.unreadable', 'perf.partial', 'result.srchIndexUnknown.summary', 'result.supTpmVersionUnknown.summary') {
                        $twin = if ($key -like 'result.*') { $key -replace '\.summary$', 'Elevated.summary' } else { "${key}Elevated" }
                        Get-Text -Key $key | Should Match 'administrat|адміністратора'
                        $script:Strings.ContainsKey($twin) | Should Be $true
                        Get-Text -Key $twin | Should Not Match 'administrat|адміністратора'
                    }
                }
                finally { Set-Language -Code 'en' }
            }
        }
        It 'temp size: the 3 s limit is not "without Administrator rights"; a refusal without them is' {
            $script:LastScan = [pscustomobject]@{ Context = (New-ScanContext -Source Local -Elevated $false) }
            $base = [pscustomobject]@{ Temp = [pscustomobject]@{ Bytes = 5MB; Partial = $true; Denied = $false }; SystemDrive = 'C:'; Errors = @{} }
            $card = @(ConvertTo-PerformanceResults -Facts $base | Where-Object { $_.Id -eq 'perf-7-temp' })[0]
            $card.TextArgs.partial | Should Be '@perf.partialElevated'
            $base.Temp.Denied = $true
            $card = @(ConvertTo-PerformanceResults -Facts $base | Where-Object { $_.Id -eq 'perf-7-temp' })[0]
            $card.TextArgs.partial | Should Be '@perf.partial'
        }
    }
    finally { $script:LastScan = $saved.Last; $script:IsScanning = $saved.Scanning }
}

# ============================================================================
#  4. Browser cache
# ============================================================================
Describe 'Honesty 4: the browser cache says the real reason' {
    $saved = $script:ViewOnlyMode
    $script:ViewOnlyMode = $false
    Mock Get-SignedInUser { [pscustomobject]@{ Sid = 'S-1-5-21-1-2-3-4'; IsProcessUser = $false; Hive = 'HKCU:\Software\PCScanner-tests\none' } }
    Mock Get-BrowserProcesses { @() }
    Mock Get-PersonalFolders { 'C:\PCScanner-no-such-personal-folder' }
    Mock Get-BrowserBaseFolder { $TestDrive }
    Mock Get-BrowserCacheRoots { $global:HonestyRoot }
    $newCache = {
        $global:HonestyRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($global:HonestyRoot)
        $file = Join-Path $global:HonestyRoot 'data_0'
        [IO.File]::WriteAllText($file, 'x')
        $file
    }
    $reasonOf = {
        try { [void](Clear-BrowserCache -Kind edge); 'no error' }
        catch { [string](Get-StepFailureFacts -Exception $_.Exception).Reason }
    }
    try {
        It 'a file held by another program, the browser closed: "in use", not "still running"' {
            $file = & $newCache
            $lock = [IO.File]::Open($file, 'Open', 'Read', 'None')
            try { & $reasonOf | Should Be 'inUse' } finally { $lock.Dispose() }
        }
        It 'a file Windows refuses to delete: access refused' {
            $file = & $newCache
            [IO.File]::SetAttributes($file, 'ReadOnly')
            try { & $reasonOf | Should Be 'accessDenied' } finally { [IO.File]::SetAttributes($file, 'Normal') }
        }
        It 'the browser really runs: "still running"' {
            [void](& $newCache)
            Mock Get-BrowserProcesses { @([pscustomobject]@{ Id = 1 }) }
            & $reasonOf | Should Be 'browserRunning'
        }
        It 'a profile that cannot be found is not "no cache"' {
            Mock Get-BrowserProcesses { @() }
            Mock Get-BrowserCacheRoots { }
            Mock Get-BrowserBaseFolder { $null }
            & $reasonOf | Should Be 'profileUnknown'
        }
    }
    finally { $script:ViewOnlyMode = $saved }

    It 'one line and one reason per browser, in both languages' {
        $steps = @(
            New-TestStep -Item 'edge'
            New-TestStep -Item 'chrome' -ExitCode $null -Problem 'x' -Reason 'browserRunning'
            New-TestStep -Item 'firefox' -ExitCode $null -Problem 'x' -ErrorCode -2147024891
            New-TestStep -Item 'brave' -Data @{ Deleted = 4; Partial = $true; LeftReason = 'inUse' }
            New-TestStep -Item 'opera' -ExitCode $null -Problem 'x' -TimedOut $true -Stopped $true -Reason 'timeoutStopped'
        )
        $context = @{ Chosen = @('edge', 'chrome', 'firefox', 'brave', 'opera'); Run = (New-TestRun -Steps $steps) }
        $after = [pscustomobject]@{ Browser = [pscustomobject]@{ Browsers = @() } }
        try {
            Set-Language -Code 'en'
            $summary = Get-BrowserCacheSummary -Context $context -After $after -IsAdmin $true
            $lines = @($summary.Arguments.list -split "`n")
            $lines.Count | Should Be 5
            $lines[0] | Should Match 'Edge: cleared'
            $lines[1] | Should Match 'Chrome: not cleared - the browser is still running'
            $lines[2] | Should Match 'Firefox: not cleared - Windows refused access'
            $lines[3] | Should Match 'Brave: partly cleared \(a file is in use'
            $lines[4] | Should Match 'Opera: not cleared - took too long and was stopped'
            @($lines | Where-Object { $_ -match 'still running' }).Count | Should Be 1
            Set-Language -Code 'uk'
            $uk = @((Get-BrowserCacheSummary -Context $context -After $after -IsAdmin $true).Arguments.list -split "`n")
            $uk[1] | Should Match 'браузер ще працює'
            $uk[2] | Should Match 'Windows відмовила в доступі'
        }
        finally { Set-Language -Code 'en' }
    }
    It 'an error with no known reason is "reason unknown", not "still running"' {
        $context = @{ Chosen = @('edge'); Run = (New-TestRun -Steps @(New-TestStep -Item 'edge' -ExitCode $null -Problem 'disk I/O error')) }
        $summary = Get-BrowserCacheSummary -Context $context -After $null
        $text = Get-Text -Key $summary.Key -Arguments $summary.Arguments
        $text | Should Match 'reason unknown'
        $text | Should Not Match 'still running'
    }
}

# ============================================================================
#  5. Not success
# ============================================================================
Describe 'Honesty 1: a timeout of a safe step reads as "failed", in both languages' {
    It 'says failed and not blocked, never "stopped", never asks for a restart' {
        try {
            foreach ($code in 'en', 'uk') {
                Set-Language -Code $code
                Get-FixOutcomeText -Outcome 'failed' -Reason 'timeoutUnverified' | Should Match '^Fix failed|^Не вдалося'
                $text = Get-Text -Key 'fix.failed.timeoutUnverified.text'
                $text | Should Match 'not blocked|не заблоковано'
                $text | Should Not Match 'restart|перезавант|stopped it|зупинив'
            }
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Honesty 5: the log after a timeout is not a success' {
    Mock Write-ActionLog { $global:HonestyLine = $Result }
    $cases = @(
        @{ Name = 'stopped'; Run = (New-TestRun -Steps @(New-TestStep -ExitCode $null -TimedOut $true -Stopped $true -Problem 'x')); Match = '^FAILED, timed out and stopped \(0 processes' }
        @{ Name = 'no proof of the stop'; Run = (New-TestRun -Steps @(New-TestStep -ExitCode $null -TimedOut $true)); Match = '^FAILED, timed out, stop not confirmed' }
        @{ Name = 'stop not confirmed'; Run = (New-TestRun -Unconfirmed $true); Match = '^STOP NOT CONFIRMED' }
        @{ Name = 'no result'; Run = (New-TestRun); Match = '^FAILED, no result' }
        @{ Name = 'an error'; Run = (New-TestRun -Steps @(New-TestStep -ExitCode 1)); Match = '^FAILED with an error' }
    )
    foreach ($case in $cases) {
        It "$($case.Name): says FAILED / NOT CONFIRMED, never 'run ended'" {
            Write-DeletionEnd -FixId 'freeDiskSpace' -Run $case.Run
            $global:HonestyLine | Should Match $case.Match
            $global:HonestyLine | Should Not Match 'run ended'
        }
    }
}

Describe 'Honesty 5: a failed cleanup never says "Freed"' {
    $cases = @(
        @{ Name = 'disk: all failed'; Summary = { Get-CleanupSummary -Run (New-TestRun -Before 20GB -After 20GB -Steps @(New-TestStep -Item 'temp' -ExitCode $null -Problem 'x')) }; Key = 'freeDiskSpace.result.failed' }
        @{ Name = 'disk: failed while something else freed 1 GB'; Summary = { Get-CleanupSummary -Run (New-TestRun -Before 20GB -After 21GB -Steps @(New-TestStep -Item 'temp' -ExitCode $null -Problem 'x')) }; Key = 'freeDiskSpace.result.failed' }
        @{ Name = 'disk: timed out'; Summary = { Get-CleanupSummary -Run (New-TestRun -Before 20GB -After 20GB -Steps @(New-TestStep -Item 'temp' -ExitCode $null -TimedOut $true)) }; Key = 'freeDiskSpace.result.failed' }
        @{ Name = 'disk: skipped'; Summary = { Get-CleanupSummary -Run (New-TestRun -Before 20GB -After 20GB -Steps @(New-TestStep -Item 'temp' -ExitCode $null -Skipped $true)) }; Key = 'freeDiskSpace.result.failed' }
        @{ Name = 'disk: part failed, no gain'; Summary = { Get-CleanupSummary -Run (New-TestRun -Before 20GB -After 20GB -Steps @((New-TestStep -Item 'temp'), (New-TestStep -Item 'recycle' -ExitCode 1))) }; Key = 'freeDiskSpace.result.partialNoGain' }
        @{ Name = 'disk: no error, no gain'; Summary = { Get-CleanupSummary -Run (New-TestRun -Success $true -Before 20GB -After 20GB -Steps @(New-TestStep -Item 'temp')) }; Key = 'freeDiskSpace.result.noGain' }
        @{ Name = 'update cache: not cleaned'; Summary = { Get-WuCacheSummary -Run (New-TestRun -Before 20GB -After 20GB -Steps @((New-TestStep -Command 'Stop-Service' -ExitCode 1), (New-TestStep -Command 'Clear-WuDownloadCache' -Skipped $true), (New-TestStep -Command 'Start-Service'), (New-TestStep -Command 'Start-Service'))) }; Key = 'cleanWuCache.result.failed' }
        @{ Name = 'Teams: not cleared'; Summary = { Get-TeamsCacheSummary -Context @{ Chosen = @('newTeams'); Sizes = [pscustomobject]@{ newTeams = 100MB }; Run = (New-TestRun -Steps @((New-TestStep), (New-TestStep -ExitCode $null -Problem 'x'))) } -After ([pscustomobject]@{ Teams = [pscustomobject]@{ NewCacheBytes = 100MB } }) }; Key = 'clearTeamsCache.result.failed' }
    )
    foreach ($case in $cases) {
        It "$($case.Name)" {
            foreach ($code in 'en', 'uk') {
                Set-Language -Code $code
                try {
                    $summary = & $case.Summary
                    $summary.Key | Should Be "fixes.$($case.Key)"
                    Get-Text -Key $summary.Key -Arguments $summary.Arguments | Should Not Match '^Freed|^Звільнено|freed\.|звільнено 0'
                    $summary.Log | Should Not Match '^freed'
                }
                finally { Set-Language -Code 'en' }
            }
        }
    }
    It 'real files: nothing could be deleted = the action fails, with its reason' {
        $saved = $script:ViewOnlyMode
        $script:ViewOnlyMode = $false
        $root = Join-Path $TestDrive 'temp-root'
        [void][IO.Directory]::CreateDirectory($root)
        $file = Join-Path $root 'old.tmp'
        [IO.File]::WriteAllText($file, 'x')
        [IO.File]::SetLastWriteTime($file, (Get-Date).AddDays(-5))
        Mock Get-CleanupTempRoots { Join-Path $TestDrive 'temp-root' }
        Mock Get-PersonalFolders { 'C:\PCScanner-no-such-personal-folder' }
        $lock = [IO.File]::Open($file, 'Open', 'Read', 'None')
        try { { Clear-TempFolders } | Should Throw 'Nothing was deleted' }
        finally { $lock.Dispose(); $script:ViewOnlyMode = $saved }
    }
    It '"Free up space now" after a failed cleanup does not say "Freed 0"' {
        Mock Write-ActionLog { $global:HonestyLine = $Result }
        Mock Show-ConfirmDialog { $global:HonestyDialog = $Message; $false }
        $run = New-TestRun -Before 3GB -After 3GB -Steps @(New-TestStep -Item 'temp' -ExitCode $null -Problem 'x')
        $follow = @{ FreeBefore = 3GB; MinFreeGB = 10; BlockedFixId = 'repairSystem' }
        [void](Complete-SpaceUnblock -Context @{ Fix = $script:FixRegistry['freeDiskSpace']; Run = $run; FollowUp = $follow })
        $global:HonestyDialog | Should Not Match '^Freed'
        $global:HonestyLine | Should Not Match 'freed 0'
    }
}

# ============================================================================
#  1. Startup: what was switched off is in "Enable again", however the fix ended
# ============================================================================
Describe 'Honesty 1: a startup item switched off is recorded at once, also when "Close anyway" follows' {
    $saved = @{ Source = $script:FixStepSource; File = $script:Paths.StartupChanges }
    $savedVars = @{}
    foreach ($name in 'UI', 'TaskTimer', 'FixInProgress', 'ViewOnlyMode', 'FixBannerState', 'FixHistory', 'FixOutcomes', 'StopUnconfirmedHere', 'CloseWhenStopped', 'LastScan', 'RunningFixSteps', 'RestorePointHandled', 'CheckFacts') {
        $savedVars[$name] = Get-Variable -Name $name -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    }
    $savedTasks = $script:UiTasks.ToArray()
    # the real action in the real process of a step; only its registry places are a test key of this run
    $startupKey = "Software\PCScanner-tests-startup-$PID"
    $marker = Join-Path $TestDrive 'step-waits.txt'
    $source = (@('src\engine\Facts.ps1', 'src\engine\SignedInUser.ps1', 'src\engine\Reads.ps1', 'src\fixes\Fix.Run.ps1' |
                ForEach-Object { Read-ScriptCode -Path (Join-Path $script:RepoRoot $_) }) -join "`n") + @'

$AllowedActions = @('Set-StartupItemState'); $AllowedCmdlets = @(); $ContainedFunctions = @()
$StartupApprovedKeys = @{ 'HKCU-Run' = @{ Source = 'HKCU:\<key>\Run'; Approved = 'HKCU:\<key>\Approved' } }
function Get-SignedInUser { [pscustomobject]@{ Sid = 'test'; Source = 'process'; IsProcessUser = $true; Hive = 'HKCU:' } }
function Wait-Here { [IO.File]::WriteAllText('<marker>', 'x'); Start-Sleep -Seconds 40 }
function Get-ItemProperty {
    [CmdletBinding()] param($Path, $Name)
    if ($Name -eq 'B-waits-before') { Wait-Here }
    Microsoft.PowerShell.Management\Get-ItemProperty @PSBoundParameters
}
function New-ItemProperty {
    [CmdletBinding()] param($Path, $Name, $PropertyType, $Value, [switch]$Force)
    if ($Name -eq 'Refused') { throw 'the registry refused it' }
    Microsoft.PowerShell.Management\New-ItemProperty @PSBoundParameters | Out-Null
    if ($Name -eq 'B-waits-after') { Wait-Here }
}
'@.Replace('<key>', $startupKey).Replace('<marker>', $marker)

    $reset = {
        param([string[]]$Names)
        Clear-TestGate
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($startupKey, $false)
        $run = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$startupKey\Run")
        try { foreach ($name in $Names) { $run.SetValue($name, "C:\Test\$name.exe") } } finally { $run.Dispose() }
        Remove-Item -LiteralPath $marker -ErrorAction SilentlyContinue
        $script:Paths.StartupChanges = Join-Path $TestDrive ('startup-changes-{0}.json' -f [guid]::NewGuid().ToString('N'))
        $script:FixStepSource = $source
        $script:ViewOnlyMode = $false
    }
    # 3 = off, 2 = on, nothing = never switched
    $switch = {
        param([string]$Name)
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$startupKey\Approved")
        if ($key) { try { $value = $key.GetValue($Name); if ($value) { [int]$value[0] } } finally { $key.Dispose() } }
    }
    $listed = { @(Get-MyStartupChanges | ForEach-Object Name | Sort-Object) -join ',' }
    $switchOff = { param([string]$Name) Invoke-FixSteps -Steps @(ConvertTo-StartupStep -Value "HKCU-Run|$Name" -Enabled $false) -TimeoutMs 20000 }

    # the window's own flow and a real job: only the dialogs, the logs and the drawing are replaced
    Mock Show-ConfirmDialog { foreach ($check in @($Checks | Where-Object { $_ })) { $check.IsChecked = $true }; $true }
    Mock Write-ActionLog { }
    Mock Write-Log { }
    Mock Show-AppError { }
    Mock Set-FixStage { }
    Mock Update-FixBanner { }
    Mock Set-FixBusy { $script:FixInProgress = $Busy }
    Mock Complete-FixFlow { $script:FixInProgress = $false }
    Mock Set-ToolsResult { }
    Mock Save-FixOutput { }
    Mock Show-ScanResults { }
    Mock Start-FixRecheck { }
    try {
        foreach ($case in @(
                @{ How = 'switched off, interrupted before it could report back'; Items = @('B-waits-after'); Off = 'B-waits-after' }
                @{ How = 'one switched off, interrupted in the next one'; Items = @('A-done', 'B-waits-before'); Off = 'A-done' }
                @{ How = 'two switched off, interrupted in the second'; Items = @('A-done', 'B-waits-after'); Off = 'A-done,B-waits-after' }
                @{ How = 'interrupted before anything was switched off'; Items = @('B-waits-before'); Off = '' })) {
            It "$($case.How): `"Enable again`" has exactly [$($case.Off)]" {
                & $reset $case.Items
                $script:UI = $null
                $script:TaskTimer = New-Object Windows.Threading.DispatcherTimer
                $script:TaskTimer.Interval = [TimeSpan]::FromHours(1)
                $script:UiTasks.Clear()
                $script:FixInProgress = $false; $script:StopUnconfirmedHere = $false; $script:CloseWhenStopped = $false
                $script:RestorePointHandled = $true; $script:FixBannerState = @{}; $script:FixOutcomes = @{}; $script:LastScan = $null
                $script:FixHistory = New-Object System.Collections.Generic.List[object]
                $script:CheckFacts = @{ performance = [pscustomobject]@{ Startup = @($case.Items | ForEach-Object { [pscustomobject]@{ Name = $_; Location = 'HKCU-Run'; Enabled = $true; Kind = 'app'; Company = 'Contoso' } }) } }

                Confirm-FixStart -Context @{ Fix = $script:FixRegistry['disableStartup']; ResultId = $null; Steps = @(); Command = ''; Run = $null; RunError = $null; Started = (Get-Date) }
                $clock = [Diagnostics.Stopwatch]::StartNew()
                try {
                    while (-not (Test-Path -LiteralPath $marker) -and $clock.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 100 }
                    Test-Path -LiteralPath $marker | Should Be $true
                    foreach ($name in $case.Items) {
                        $expected = if ($case.Off.Split(',') -contains $name) { 3 } else { $null }
                        (& $switch $name) | Should Be $expected
                    }
                    $beforeClose = & $listed          # nobody knows yet that the fix will be interrupted
                    Confirm-CloseDuringFix | Should Be $false          # "Close anyway": the window waits for the step to end
                }
                finally {
                    foreach ($task in $script:UiTasks.ToArray()) { if ($task.Control) { $task.Control.Cancel = $true } }
                    $clock.Restart()
                    while (@($script:UiTasks.ToArray() | Where-Object { $_.Control }).Count -and $clock.Elapsed.TotalSeconds -lt 30) { Start-Sleep -Milliseconds 100; Step-UiTasks }
                }
                $script:FixHistory[0].Outcome | Should Be 'stopped'
                Assert-MockCalled Start-FixRecheck -Times 0 -Exactly -Scope It          # so the summary at the end never ran
                & $listed | Should Be $case.Off
                $beforeClose | Should Be $case.Off
                $enable = $script:FixRegistry['enableStartup']
                [bool](& $enable.AvailableWhen) | Should Be ([bool]$case.Off)
                (@(& $enable.DynamicItems | ForEach-Object { $_.Value.Split('|')[1] }) -join ',') | Should Be $case.Off
            }
        }
        It 'and it really can be switched back on from that list' {
            & $reset @('Plain')
            (& $switchOff 'Plain').Success | Should Be $true
            & $switch 'Plain' | Should Be 3
            $enable = $script:FixRegistry['enableStartup']
            $steps = @(& $enable.StepsForItems @(& $enable.DynamicItems | ForEach-Object { $_.Value }))
            $steps.Count | Should Be 1
            $run = Invoke-FixSteps -Steps $steps -TimeoutMs 20000
            $run.Success | Should Be $true
            & $switch 'Plain' | Should Be 2
            [void](Update-StartupChangesAfterRun -Context @{ Steps = $steps; Run = $run } -Enabled $true)
            & $listed | Should Be ''
        }
        It 'the other records stay, another PC''s too, and the summary at the end does not double the new one' {
            & $reset @('Plain')
            Save-StartupChanges -Changes @(
                [pscustomobject]@{ Pc = $env:COMPUTERNAME; Location = 'HKCU-Run'; Name = 'Steam'; Time = '2026-10-29 10:00' }
                [pscustomobject]@{ Pc = 'OTHER-PC'; Location = 'HKCU-Run'; Name = "Програма [1] O'Neil"; Time = '2026-10-28 10:00' })
            $steps = @(ConvertTo-StartupStep -Value 'HKCU-Run|Plain' -Enabled $false)
            $run = Invoke-FixSteps -Steps $steps -TimeoutMs 20000
            & $listed | Should Be 'Plain,Steam'
            @(Get-StartupChanges).Count | Should Be 3
            @(Get-StartupChanges | Where-Object { $_.Pc -eq 'OTHER-PC' })[0].Name | Should Be "Програма [1] O'Neil"
            [void](Update-StartupChangesAfterRun -Context @{ Steps = $steps; Run = $run } -Enabled $false)
            & $listed | Should Be 'Plain,Steam'
            @(Get-StartupChanges).Count | Should Be 3
        }
        It 'not switched off (the registry refused): not listed, and the file is byte for byte as it was' {
            & $reset @('Refused')
            [IO.File]::WriteAllText($script:Paths.StartupChanges, "[ ]`r`n", (New-Object Text.UTF8Encoding $true))
            $before = [BitConverter]::ToString([IO.File]::ReadAllBytes($script:Paths.StartupChanges))
            $run = & $switchOff 'Refused'
            $run.Steps[0].Error | Should Match 'the registry refused it'
            & $switch 'Refused' | Should Be $null
            [BitConverter]::ToString([IO.File]::ReadAllBytes($script:Paths.StartupChanges)) | Should Be $before
        }
        It 'no record can be written: nothing is switched off that could not be switched back on' {
            & $reset @('Plain')
            $script:Paths.StartupChanges = Join-Path $TestDrive 'no-such-folder\startup-changes.json'
            $run = & $switchOff 'Plain'
            $run.Success | Should Be $false
            $run.Steps[0].Error | Should Match 'nothing was switched off'
            & $switch 'Plain' | Should Be $null
        }
        It 'a list that cannot be read is not overwritten, and nothing is switched off' {
            & $reset @('Plain')
            [IO.File]::WriteAllText($script:Paths.StartupChanges, '[{"Pc":"X"')
            (& $switchOff 'Plain').Success | Should Be $false
            [IO.File]::ReadAllText($script:Paths.StartupChanges) | Should Be '[{"Pc":"X"'
            & $switch 'Plain' | Should Be $null
        }
        It 'a list open for reading elsewhere is still written' {
            & $reset @('Plain')
            Save-StartupChanges -Changes @()
            $reader = New-Object IO.FileStream $script:Paths.StartupChanges, 'Open', 'Read', 'ReadWrite'
            try { (& $switchOff 'Plain').Success | Should Be $true } finally { $reader.Dispose() }
            & $listed | Should Be 'Plain'
        }
        It 'the logged command stays as it was: the path of the list is not in it' {
            Get-FixCommandText -Steps @(ConvertTo-StartupStep -Value 'HKCU-Run|Plain' -Enabled $false) | Should Be "Set-StartupItemState -Enabled `$false -Location 'HKCU-Run' -Name 'Plain'"
        }
    }
    finally {
        Clear-TestGate
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($startupKey, $false)
        $script:FixStepSource = $saved.Source
        $script:Paths.StartupChanges = $saved.File
        $script:UiTasks.Clear()
        foreach ($task in $savedTasks) { $script:UiTasks.Add($task) }
        foreach ($name in @($savedVars.Keys)) { Set-Variable -Name $name -Scope Script -Value $savedVars[$name] }
    }
}
