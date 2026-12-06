. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# 1.2: Guardian 24/7 - its start with Windows follows PRO by itself: registered automatically through ONE Windows
# confirmation (UAC), no consent box, no start / stop button; after a "No" nothing nags - the Premium block shows
# "Turn on 24/7 protection", which makes the same call; removed when PRO is gone. $script:SchedulerRegisterLive is ON in
# the 1.2 release; the Task Scheduler of this PC is never touched: the tests run with it off (tests\TestHelpers.ps1), and
# everything below runs on stand-ins.

Add-Type -AssemblyName PresentationFramework
$script:ConsentSource = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\premium\GuardianConsent.ps1') -Raw -Encoding UTF8

Describe 'Guardian 24/7: the switch - ON in the release, OFF in the tests (nothing is registered on this PC)' {
    It 'SchedulerRegisterLive is ON in src (the 1.2 release), no TODO left' {
        $script:ConsentSource | Should Match '\$script:SchedulerRegisterLive = \$true'
        $script:ConsentSource | Should Not Match ([regex]::Escape('TODO: перевірити на VM'))
    }
    It 'the tests run with it OFF (tests\TestHelpers.ps1)' {
        $script:SchedulerRegisterLive | Should Be $false
        Test-SchedulerRegisterLive | Should Be $false
    }
    It 'off: the registration starts nothing and asks Windows nothing - "notLive"' {
        Mock Start-Process { throw 'must not start anything' }
        Mock Write-Log { }
        (Register-GuardianScheduleElevated -Run { throw 'must not run' } -Verify { throw 'must not' }).State | Should Be 'notLive'
        Assert-MockCalled Start-Process -Times 0 -Exactly -Scope It
    }
    It 'off: PRO gone, its start with Windows there - not removed, only logged' {
        Mock Register-GuardianSchedule { throw 'must not touch the Task Scheduler' }
        Mock Write-Log { }
        Invoke-GuardianScheduleFollowPro -Unlocked $false -Scheduled $true | Should Be 'notLive'
        Assert-MockCalled Register-GuardianSchedule -Times 0 -Exactly -Scope It
    }
}

Describe 'Guardian 24/7: when it registers by itself (Get-GuardianScheduleAutoAction)' {
    $base = @{ Unlocked = $true; Demo = $false; Installed = $true; Scheduled = $false; Declined = $false; Tried = $false; Busy = $false }
    It 'PRO active, installed, not registered: at the start and right after the activation' {
        Get-GuardianScheduleAutoAction -Trigger startup @base | Should Be 'register'
        Get-GuardianScheduleAutoAction -Trigger activation @base | Should Be 'register'
    }
    It 'after a "No": the start asks no more (the button is there); a new activation asks once again' {
        $b = $base.Clone(); $b.Declined = $true
        Get-GuardianScheduleAutoAction -Trigger startup @b | Should Be 'none'
        Get-GuardianScheduleAutoAction -Trigger activation @b | Should Be 'register'
    }
    It 'the start: once per session' {
        $b = $base.Clone(); $b.Tried = $true
        Get-GuardianScheduleAutoAction -Trigger startup @b | Should Be 'none'
        Get-GuardianScheduleAutoAction -Trigger activation @b | Should Be 'register'
    }
    It 'never: PRO not active, demo mode, a working copy (not installed), already registered, registering right now' {
        foreach ($change in @(@{ Unlocked = $false }, @{ Demo = $true }, @{ Installed = $false }, @{ Scheduled = $true }, @{ Busy = $true })) {
            foreach ($trigger in 'activation', 'startup') {
                $b = $base.Clone(); foreach ($k in $change.Keys) { $b[$k] = $change[$k] }
                Get-GuardianScheduleAutoAction -Trigger $trigger @b | Should Be 'none'
            }
        }
    }
}

Describe 'Guardian 24/7: a "No" is remembered (settings.json)' {
    $saved = $script:SettingsExtra
    try {
        Mock Save-Settings { }
        It 'kept as a round-trip date and read back; cleared again; nothing kept = $null; unreadable = $null' {
            $script:SettingsExtra = [ordered]@{}
            Get-GuardianScheduleDeclinedAt | Should BeNullOrEmpty
            $at = [datetime]'2026-12-01T09:30:00'
            Save-GuardianScheduleDeclined -At $at
            $script:SettingsExtra['guardianScheduleDeclinedAt'] | Should Match '^2026-12-01T09:30:00'
            (Get-GuardianScheduleDeclinedAt) | Should Be $at
            Clear-GuardianScheduleDeclined
            $script:SettingsExtra.Contains('guardianScheduleDeclinedAt') | Should Be $false
            Assert-MockCalled Save-Settings -Times 2 -Exactly -Scope It
            Clear-GuardianScheduleDeclined      # nothing kept: nothing saved
            Assert-MockCalled Save-Settings -Times 2 -Exactly -Scope It
            $script:SettingsExtra['guardianScheduleDeclinedAt'] = 'not a date'
            Get-GuardianScheduleDeclinedAt | Should BeNullOrEmpty
        }
    }
    finally { $script:SettingsExtra = $saved }
}

Describe 'Guardian 24/7: the registration as Administrator, one UAC (stand-ins; the switch on only inside these tests)' {
    $saved = $script:SchedulerRegisterLive
    try {
        $script:SchedulerRegisterLive = $true
        Mock Write-Log { }
        It 'Start-Guardian.ps1 -Schedule on, in its own PowerShell, hidden; registered only when the Task Scheduler then has it' {
            $script:ConsentRun = $null
            $run = { param($File, $Arguments) $script:ConsentRun = @{ File = $File; Args = $Arguments }; 0 }
            (Register-GuardianScheduleElevated -Script 'C:\x\src\guardian\Start-Guardian.ps1' -Run $run -Verify { $true }).State | Should Be 'registered'
            $script:ConsentRun.File | Should Be (Join-Path $PSHOME 'powershell.exe')
            $script:ConsentRun.Args | Should Match ([regex]::Escape('-File "C:\x\src\guardian\Start-Guardian.ps1" -Schedule on'))
        }
        It 'its default run asks Windows for Administrator rights (UAC: -Verb RunAs) once, and waits with the window alive' {
            $script:ConsentSource | Should Match '-Verb RunAs -WindowStyle Hidden -PassThru -ErrorAction Stop'
            $script:ConsentSource | Should Match 'Wait-GuardianElevatedProcess -Process \$process'
            ([regex]::Matches($script:ConsentSource, '-Verb RunAs -WindowStyle')).Count | Should Be 1
        }
        It 'the wait: the exit code once the process ends; a process that never ends = an error, not a hang' {
            $done = [pscustomobject]@{ HasExited = $true; ExitCode = 3 }
            Wait-GuardianElevatedProcess -Process $done | Should Be 3
            $never = [pscustomobject]@{ HasExited = $false; ExitCode = 0 }
            { Wait-GuardianElevatedProcess -Process $never -TimeoutSeconds 0 } | Should Throw 'did not finish'
        }
        It 'its default script: the guardian''s own Start-Guardian.ps1 (src\guardian)' {
            $script:ConsentRun = $null
            [void](Register-GuardianScheduleElevated -Run { param($File, $Arguments) $script:ConsentRun = $Arguments; 0 } -Verify { $true })
            $script:ConsentRun | Should Match ([regex]::Escape((Join-Path $script:RepoRoot 'src\guardian\Start-Guardian.ps1')))
        }
        It 'the UAC "No" (Win32 1223, cancelled): "cancelled" - nothing claimed' {
            $run = { throw (New-Object ComponentModel.Win32Exception 1223) }
            (Register-GuardianScheduleElevated -Run $run -Verify { throw 'not asked' }).State | Should Be 'cancelled'
        }
        It 'Windows refuses, or the task is not there afterwards: "failed" with the reason - never "registered"' {
            $r = Register-GuardianScheduleElevated -Run { throw 'Access is denied' } -Verify { $true }
            $r.State | Should Be 'failed'; $r.Reason | Should Match 'Access is denied'
            $r = Register-GuardianScheduleElevated -Run { 1 } -Verify { $false }
            $r.State | Should Be 'failed'; $r.Reason | Should Match 'exit code 1'
        }
        It 'PRO gone, its start with Windows there: removed (Register-GuardianSchedule -Disable); PRO active or nothing there: left alone' {
            Mock Register-GuardianSchedule { [pscustomobject]@{ Registered = $false; Removed = @('PC Scanner Guardian (log on)'); Tasks = @(); Errors = @() } }
            Invoke-GuardianScheduleFollowPro -Unlocked $false -Scheduled $true | Should Be 'removed'
            Assert-MockCalled Register-GuardianSchedule -Times 1 -Exactly -Scope It -ParameterFilter { $Disable }
            Invoke-GuardianScheduleFollowPro -Unlocked $true -Scheduled $true | Should Be 'none'
            Invoke-GuardianScheduleFollowPro -Unlocked $false -Scheduled $false | Should Be 'none'
            Assert-MockCalled Register-GuardianSchedule -Times 1 -Exactly -Scope It
        }
    }
    finally { $script:SchedulerRegisterLive = $saved }
}

Describe 'Guardian 24/7: the registration carried out (Invoke-GuardianScheduleRegister)' {
    $savedState = $script:GuardianScheduleState
    try {
        Mock Write-Log { }
        Mock Save-GuardianScheduleDeclined { }
        Mock Clear-GuardianScheduleDeclined { }
        Mock Show-ConfirmDialog { $script:ConsentNotice = $Message; $true }
        BeforeEach { $script:GuardianScheduleState = $null; $script:ConsentNotice = $null }
        It 'registered: the Premium block shows "Turning on..." while Windows asks, then "on"; an earlier "No" forgotten; no box' {
            $script:SeenWhileAsking = $null
            Mock Update-GuardianOffer { if (-not $script:SeenWhileAsking) { $script:SeenWhileAsking = $script:GuardianScheduleState } }
            Invoke-GuardianScheduleRegister -Trigger auto -Register { @{ State = 'registered' } } | Should Be 'registered'
            $script:SeenWhileAsking | Should Be 'registering'
            Assert-MockCalled Update-GuardianOffer -Times 2 -Exactly -Scope It
            Assert-MockCalled Clear-GuardianScheduleDeclined -Times 1 -Exactly -Scope It
            Assert-MockCalled Save-GuardianScheduleDeclined -Times 0 -Exactly -Scope It
            $script:ConsentNotice | Should BeNullOrEmpty
        }
        It 'automatic, "No" in Windows'' prompt or refused: remembered, NO box (nothing nags) - the block shows it' {
            Mock Update-GuardianOffer { }
            Invoke-GuardianScheduleRegister -Trigger auto -Register { @{ State = 'cancelled' } } | Should Be 'cancelled'
            Invoke-GuardianScheduleRegister -Trigger auto -Register { @{ State = 'failed'; Reason = 'x' } } | Should Be 'failed'
            Assert-MockCalled Save-GuardianScheduleDeclined -Times 2 -Exactly -Scope It
            $script:ConsentNotice | Should BeNullOrEmpty
            $script:GuardianScheduleState | Should Be 'failed'
        }
        It 'the button, not registered: says what happened, with the reason - never "on"' {
            Mock Update-GuardianOffer { }
            Invoke-GuardianScheduleRegister -Trigger button -Register { @{ State = 'cancelled' } } | Should Be 'cancelled'
            $script:ConsentNotice | Should Be (Get-Text -Key 'premium.schedule.cancelled')
            Invoke-GuardianScheduleRegister -Trigger button -Register { @{ State = 'failed'; Reason = 'Access is denied' } } | Should Be 'failed'
            $script:ConsentNotice | Should Match 'Access is denied'
            Invoke-GuardianScheduleRegister -Trigger button -Register { @{ State = 'notLive' } } | Should Be 'notLive'
            $script:ConsentNotice | Should Be (Get-Text -Key 'premium.schedule.notReady')
        }
        It 'switched off in this version: nothing remembered as a "No" (it was not one)' {
            Mock Update-GuardianOffer { }
            Invoke-GuardianScheduleRegister -Trigger auto -Register { @{ State = 'notLive' } } | Should Be 'notLive'
            Assert-MockCalled Save-GuardianScheduleDeclined -Times 0 -Exactly -Scope It
        }
        It 'already registering (a second click while Windows asks): "busy", nothing more' {
            Mock Update-GuardianOffer { }
            $script:GuardianScheduleState = 'registering'
            Invoke-GuardianScheduleRegister -Trigger button -Register { throw 'must not register twice' } | Should Be 'busy'
        }
        It 'the registration throws: "failed", never a crash' {
            Mock Update-GuardianOffer { }
            Invoke-GuardianScheduleRegister -Trigger auto -Register { throw 'boom' } | Should Be 'failed'
        }
        It 'by default it goes to Register-GuardianScheduleElevated - which, switched off, registers nothing' {
            Mock Update-GuardianOffer { }
            Mock Register-ScheduledTask { throw 'must not' }
            Mock Start-Process { throw 'must not' }
            Invoke-GuardianScheduleRegister -Trigger button | Should Be 'notLive'
            Assert-MockCalled Register-ScheduledTask -Times 0 -Exactly -Scope It
            Assert-MockCalled Start-Process -Times 0 -Exactly -Scope It
        }
    }
    finally { $script:GuardianScheduleState = $savedState }
}

Describe 'Guardian 24/7: by itself (Request-GuardianScheduleAuto)' {
    $saved = @{ Unlock = $script:ProUnlock; Demo = $script:DemoMode; Kind = $script:InstallKind; Tried = $script:GuardianScheduleAutoTried; Extra = $script:SettingsExtra; State = $script:GuardianScheduleState }
    try {
        Mock Write-Log { }
        Mock Test-GuardianScheduled { $false }
        Mock Update-GuardianOffer { }
        Mock Save-Settings { }
        It 'PRO active, installed, not registered: registers once at the start - a second start call in the session does nothing' {
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }; $script:DemoMode = $false; $script:InstallKind = 'installed'
            $script:GuardianScheduleAutoTried = $false; $script:SettingsExtra = [ordered]@{}; $script:GuardianScheduleState = $null
            $script:AutoCalls = 0
            Request-GuardianScheduleAuto -Trigger startup -Register { $script:AutoCalls++; @{ State = 'registered' } } | Should Be 'registered'
            Request-GuardianScheduleAuto -Trigger startup -Register { $script:AutoCalls++; @{ State = 'registered' } } | Should Be 'none'
            $script:AutoCalls | Should Be 1
        }
        It 'after a "No": the next start does not ask again; the activation does' {
            $script:GuardianScheduleAutoTried = $false; $script:SettingsExtra = [ordered]@{}; $script:GuardianScheduleState = $null
            Request-GuardianScheduleAuto -Trigger startup -Register { @{ State = 'cancelled' } } | Should Be 'cancelled'
            $script:GuardianScheduleAutoTried = $false      # the next start of PC Scanner
            Request-GuardianScheduleAuto -Trigger startup -Register { throw 'must not ask again' } | Should Be 'none'
            Request-GuardianScheduleAuto -Trigger activation -Register { @{ State = 'registered' } } | Should Be 'registered'
            $script:SettingsExtra.Contains('guardianScheduleDeclinedAt') | Should Be $false      # registered: the "No" forgotten
        }
        It 'PRO not active, or a working copy: not asked' {
            $script:GuardianScheduleAutoTried = $false; $script:SettingsExtra = [ordered]@{}; $script:GuardianScheduleState = $null
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $false }
            Request-GuardianScheduleAuto -Trigger startup -Register { throw 'must not ask' } | Should Be 'none'
            $script:ProUnlock = [pscustomobject]@{ Unlocked = $true }; $script:InstallKind = 'portable'
            Request-GuardianScheduleAuto -Trigger activation -Register { throw 'must not ask' } | Should Be 'none'
        }
    }
    finally {
        $script:ProUnlock = $saved.Unlock; $script:DemoMode = $saved.Demo; $script:InstallKind = $saved.Kind
        $script:GuardianScheduleAutoTried = $saved.Tried; $script:SettingsExtra = $saved.Extra; $script:GuardianScheduleState = $saved.State
    }
}

Describe 'Guardian 24/7: wired where it belongs - and no consent box, no start / stop button' {
    It 'after a successful activation (a new key, or the same key checked again)' {
        foreach ($name in 'Complete-PremiumActivation', 'Complete-PremiumReuse') {
            (Get-Command $name).Definition | Should Match ([regex]::Escape('Start-GuardianScheduleAuto -Trigger activation'))
        }
        # only after "done": the failed activation returns before it
        $def = (Get-Command Complete-PremiumActivation).Definition
        $def.IndexOf('Start-GuardianScheduleAuto') | Should BeGreaterThan $def.IndexOf("-State 'done'")
    }
    It 'at the start of PC Scanner (not in demo mode): PRO gone = removed; PRO active = registered, a moment after the window shows' {
        $app = (Get-Command Initialize-App).Definition
        $else = $app.IndexOf('else {', $app.IndexOf('if ($script:DemoMode) {'))
        $app.IndexOf('[void](Invoke-GuardianScheduleFollowPro)') | Should BeGreaterThan $else
        $app.IndexOf('Start-GuardianScheduleAuto -Trigger startup') | Should BeGreaterThan $else
    }
    It 'never over the "What''s new" card: the timer waits until it is closed' {
        (Get-Command Start-GuardianScheduleAuto).Definition | Should Match 'if \(\$script:WhatsNewOpen\) \{ return \}'
    }
    It 'after every licence change: PRO gone = its start with Windows removed' {
        (Get-Command Update-PremiumAfterLicenceChange).Definition | Should Match ([regex]::Escape('Invoke-GuardianScheduleFollowPro -Unlocked $false'))
    }
    It 'Guardian checks PRO first: not active = it ends at once (Start-Guardian.ps1, Get-GuardianConfig: enabled = Test-ProUnlocked)' {
        $start = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'src\guardian\Start-Guardian.ps1') -Raw
        $start | Should Match ([regex]::Escape('if (-not (Get-GuardianConfig).enabled) { exit 0 }'))
        (Get-Command Get-GuardianConfig).Definition | Should Match ([regex]::Escape('$script:GuardianConfig.enabled = [bool](Test-ProUnlocked)'))
    }
    It 'the consent box is gone: no window, no "Allow" / "Later", none of its texts' {
        Test-Path -LiteralPath (Join-Path $script:RepoRoot 'src\ui\GuardianConsentDialog.xaml') | Should Be $false
        $script:Paths.ContainsKey('GuardianConsentXaml') | Should Be $false
        foreach ($name in 'New-GuardianConsentDialog', 'Show-GuardianConsentDialog', 'Request-GuardianConsent', 'Start-GuardianConsentOffer', 'Invoke-GuardianConsentAnswer', 'Start-GuardianFromApp') {
            Get-Command $name -ErrorAction SilentlyContinue | Should BeNullOrEmpty
        }
        Get-Text -Key 'premium.consent.allow' -Optional | Should BeNullOrEmpty
    }
}

Describe 'Guardian 24/7: the words' {
    It 'Ukrainian: the button, the states, what a "No" means' {
        Set-Language -Code 'uk'
        try {
            Get-Text -Key 'premium.manage.enableButton' | Should Be 'Увімкнути захист 24/7'
            Get-Text -Key 'premium.manage.monitorOn' | Should Be 'Захист 24/7 увімкнено · запускається з Windows'
            Get-Text -Key 'premium.manage.monitorOff' | Should Be 'Захист 24/7 не ввімкнено'
            Get-Text -Key 'premium.schedule.title' | Should Be 'Захист 24/7'
            Get-Text -Key 'premium.schedule.cancelled' | Should Match '«Увімкнути захист 24/7»'
            Get-Text -Key 'premium.activate.doneNote' | Should Match 'Windows один раз попросить підтвердження \(UAC\) — натисніть «Так», це нормально\.$'
        }
        finally { Set-Language -Code 'en' }
    }
    It 'English, the same meaning' {
        Get-Text -Key 'premium.manage.enableButton' | Should Be 'Turn on 24/7 protection'
        Get-Text -Key 'premium.manage.monitorOn' | Should Be '24/7 protection on · starts with Windows'
        Get-Text -Key 'premium.schedule.cancelled' | Should Match '"Turn on 24/7 protection"'
        Get-Text -Key 'premium.activate.doneNote' | Should Match 'Windows will ask once for confirmation \(UAC\)'
    }
    It 'both languages hold the same keys, and no word about AI' {
        foreach ($code in 'en', 'uk') {
            $json = Get-Content -LiteralPath (Join-Path $script:RepoRoot "src\lang\$code.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            @($json.premium.schedule.PSObject.Properties.Name | Sort-Object) -join ',' | Should Be 'cancelled,failed,notReady,title'
            @($json.premium.PSObject.Properties.Name) -contains 'consent' | Should Be $false
            ($json.premium.schedule | ConvertTo-Json) + ($json.premium.manage | ConvertTo-Json) | Should Not Match '\bAI\b|Claude|ШІ'
        }
    }
}
