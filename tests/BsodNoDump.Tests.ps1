. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Stability.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Hardware.Collect.ps1')

# Blue screens WITHOUT a readable minidump: the event log (BugCheck 1001, Kernel-Power 41) and SMART still say what kind
# of cause it looks like - clearly marked as less accurate, never a driver name.

function New-Bsod { param([string]$Code = '0x000000d1', [string[]]$Params = @(), [int]$DaysAgo = 3)
    [pscustomobject]@{ Time = $script:FixedNow.AddDays(-$DaysAgo); Code = $Code; Params = $Params } }
function New-NoDumpFacts {
    param([object[]]$BugChecks = @(New-Bsod), [object[]]$Shutdowns = @(), $Smart = $null, $SmartError = $null, $DumpsEnabled = 3, [object[]]$Dumps = @())
    $facts = New-StabilityFacts
    $facts.BugChecks = @($BugChecks)
    $facts.Shutdowns = @($Shutdowns)
    $facts.DumpCount = @($Dumps).Count
    if (@($Dumps).Count) { $facts.DumpNewest = $script:FixedNow.AddDays(-3) }
    $facts | Add-Member DumpCulprits @($Dumps)
    $facts | Add-Member DumpCulpritsError $null
    $facts | Add-Member DiskSmart $Smart
    $facts | Add-Member DiskSmartError $SmartError
    $facts | Add-Member DumpConfig ([pscustomobject]@{ Enabled = $DumpsEnabled; Folder = 'C:\Windows\Minidump'; FolderExists = $true })
    $facts
}
function New-Smart { param([string]$Health = 'Healthy', $Read = 0, $Write = 0) [pscustomobject]@{ Target = 'disk 0'; Health = $Health; ReadErrors = $Read; WriteErrors = $Write } }
function Get-Bsod { param($Facts) Get-Card (ConvertTo-StabilityResults -Facts $Facts) 'stab-1-bsod' }
function Get-Details { param($Facts) Get-ResultText (Get-Bsod $Facts) 'details' }
function Get-Summary { param($Facts) Get-ResultText (Get-Bsod $Facts) 'summary' }

Describe 'Blue screen without a dump: the event log' {
    It 'event 1001 keeps the stop code AND its 4 parameters (no dump file needed)' {
        $p = ConvertFrom-BugCheckText -Text '0x0000007a (0x0000000000000004, 0xffffffffc000009c, 0x0000000000000000, 0xfffff80512345678) C:\Windows\MEMORY.DMP 2b6e7a1c'
        $p.Code | Should Be '0x0000007a'
        $p.Params -join ',' | Should Be '0x0000000000000004,0xffffffffc000009c,0x0000000000000000,0xfffff80512345678'
    }
    It 'only a stop code in the text: the code, no parameters; nothing at all: nothing' {
        $p = ConvertFrom-BugCheckText -Text 'The bugcheck was: 0x00000124.'
        $p.Code | Should Be '0x00000124'
        @($p.Params).Count | Should Be 0
        (ConvertFrom-BugCheckText -Text '').Code | Should BeNullOrEmpty
    }
    It 'Kernel-Power 41 parameters become hex' {
        ConvertTo-HexParams -Values @([uint64]3, [uint64]::Parse('FFFFC00012345678', 'HexNumber'), 0, 'not a number') | Should Be @('0x3', '0xFFFFC00012345678', '0x0')
    }
    It 'a Kernel-Power 41 with a stop code and no 1001 (Windows wrote no dump) is a blue screen on the card too' {
        $down = [pscustomobject]@{ Time = $script:FixedNow.AddDays(-2); Id = 41; Bugcheck = 0x124; Params = @('0x0', '0xFFFFA00000001000', '0xBE000000', '0x800400') }
        $card = Get-Bsod (New-NoDumpFacts -BugChecks @() -Shutdowns @($down))
        $card.Severity | Should Be 'Critical'
        $card.TextArgs.count | Should Be 1
        $card.TextArgs.code | Should Be '0x00000124'
        $card.TextArgs.cause | Should Be 'hardware'
    }
    It 'a 41 written at the same start as a 1001 is that same blue screen: counted once' {
        $bsod = New-Bsod '0x0000009f'
        $down = [pscustomobject]@{ Time = $bsod.Time.AddMinutes(-1); Id = 41; Bugcheck = 0x9F; Params = @() }
        (Get-Bsod (New-NoDumpFacts -BugChecks @($bsod) -Shutdowns @($down))).TextArgs.count | Should Be 1
    }
    It 'a 41 without a stop code (power cut) is not a blue screen' {
        $down = [pscustomobject]@{ Time = $script:FixedNow.AddDays(-2); Id = 41; Bugcheck = 0; Params = @() }
        (Get-Bsod (New-NoDumpFacts -BugChecks @() -Shutdowns @($down))).TextKey | Should Be 'stabBsodNone'
    }
}

Describe 'Blue screen without a dump: the kind of cause from the stop code' {
    $cases = @(
        @{ Code = '0x00000124'; Family = 'hardware' }; @{ Code = '0x0000009C'; Family = 'hardware' }; @{ Code = '0x00000101'; Family = 'hardware' }
        @{ Code = '0x000000D1'; Family = 'driver' }; @{ Code = '0x0000000A'; Family = 'driver' }; @{ Code = '0x00000050'; Family = 'driver' }
        @{ Code = '0x1000007E'; Family = 'driver' }; @{ Code = '0x0000007E'; Family = 'driver' }; @{ Code = '0x00000116'; Family = 'driver' }
        @{ Code = '0x0000007A'; Family = 'storage' }; @{ Code = '0x000000F4'; Family = 'storage' }; @{ Code = '0x00000024'; Family = 'storage' }
        @{ Code = '0x00000154'; Family = 'storage' }; @{ Code = '0x0000007B'; Family = 'storage' }
        @{ Code = '0x0000001A'; Family = 'memory' }
        @{ Code = '0x000000EF'; Family = $null }; @{ Code = '0x00000139'; Family = $null }; @{ Code = 'garbage'; Family = $null }; @{ Code = ''; Family = $null }
    )
    foreach ($c in $cases) {
        It "$($c.Code) = $(if ($c.Family) { $c.Family } else { 'nothing said' })" { Get-StopCodeFamily -Code $c.Code | Should Be $c.Family }
    }
    It 'the disk read error in the stop code''s own parameter (0x7A parameter 2, 0x77 parameter 1)' {
        Test-DiskStatusInParams -Code '0x0000007a' -Params @('0x4', '0xffffffffc000009c', '0x0', '0x0') | Should Be $true
        Test-DiskStatusInParams -Code '0x0000007a' -Params @('0x4', '0xffffffffc0000185', '0x0', '0x0') | Should Be $true
        Test-DiskStatusInParams -Code '0x00000077' -Params @('0xc000016a', '0x0', '0x0', '0x0') | Should Be $true
        Test-DiskStatusInParams -Code '0x0000007a' -Params @('0x4', '0xffffffffc000000d', '0x0', '0x0') | Should Be $false     # some other status
        Test-DiskStatusInParams -Code '0x0000007a' -Params @() | Should Be $false
        Test-DiskStatusInParams -Code '0x000000d1' -Params @('0x4', '0xffffffffc000009c', '0x0', '0x0') | Should Be $false     # not a disk stop code
    }
    It 'SMART verdict: a problem or uncorrected errors = bad; all healthy = good; nothing / unreadable = unknown' {
        Get-SmartVerdict -Facts (New-NoDumpFacts -Smart @(New-Smart 'Unhealthy')) | Should Be 'bad'
        Get-SmartVerdict -Facts (New-NoDumpFacts -Smart @(New-Smart 'Warning')) | Should Be 'bad'
        Get-SmartVerdict -Facts (New-NoDumpFacts -Smart @((New-Smart), (New-Smart 'Healthy' 12))) | Should Be 'bad'
        Get-SmartVerdict -Facts (New-NoDumpFacts -Smart @((New-Smart), (New-Smart))) | Should Be 'good'
        Get-SmartVerdict -Facts (New-NoDumpFacts -Smart @(New-Smart 'Unknown')) | Should Be 'unknown'
        Get-SmartVerdict -Facts (New-NoDumpFacts -Smart $null -SmartError 'Access denied') | Should Be 'unknown'
        Get-SmartVerdict -Facts (New-StabilityFacts) | Should Be 'unknown'          # facts from before this version
    }
}

Describe 'Blue screen card without a dump' {
    It 'a driver stop code: "looks like a driver", no name, clearly marked as less accurate, how to get the name' {
        $facts = New-NoDumpFacts -BugChecks @(New-Bsod '0x000000d1')
        Get-Summary $facts | Should Match '0x000000D1 DRIVER_IRQL_NOT_LESS_OR_EQUAL · looks like a driver$'
        $d = Get-Details $facts
        $d | Should Match 'The driver could not be determined: Windows kept no minidump of this crash\.'
        $d | Should Match 'Without a dump - less accurate, from the stop code in the event log only: looks like a driver - which one cannot be told without a dump\.'
        $d | Should Match 'To name the driver, a minidump is needed'
        $d | Should Not Match '\.sys'
    }
    It 'a hardware stop code: "looks like hardware"' {
        $facts = New-NoDumpFacts -BugChecks @(New-Bsod '0x00000124')
        Get-Summary $facts | Should Match '· looks like hardware$'
        Get-Details $facts | Should Match 'less accurate, from the stop code in the event log only: looks like hardware \(processor, memory, power supply or overheating\), not a program\.'
    }
    It 'a disk stop code + the disk''s SMART reports a problem: "probably the disk", back up' {
        $facts = New-NoDumpFacts -BugChecks @(New-Bsod '0x000000f4') -Smart @((New-Smart), (New-Smart 'Unhealthy'))
        (Get-Bsod $facts).TextArgs.cause | Should Be 'disk'
        Get-Summary $facts | Should Match '· probably the disk$'
        $d = Get-Details $facts
        $d | Should Match 'less accurate, from the stop code in the event log only: probably the disk\.'
        $d | Should Match 'The disk itself reports a problem \(SMART\): back up your data now\.'
    }
    It 'a disk stop code whose own parameter says the read failed: "probably the disk", also with healthy SMART' {
        $facts = New-NoDumpFacts -BugChecks @(New-Bsod '0x0000007a' @('0x4', '0xffffffffc000009c', '0x0', '0x0')) -Smart @(New-Smart)
        (Get-Bsod $facts).TextArgs.cause | Should Be 'disk'
        Get-Details $facts | Should Match 'The stop code itself says a read from the disk failed'
    }
    It 'a disk stop code with healthy SMART: the disk OR its connection, honestly' {
        $facts = New-NoDumpFacts -BugChecks @(New-Bsod '0x000000f4') -Smart @(New-Smart)
        (Get-Bsod $facts).TextArgs.cause | Should Be 'storage'
        Get-Summary $facts | Should Match '· looks like the disk or its connection$'
        Get-Details $facts | Should Match 'SMART says the disks are healthy, so a driver, the cable or the controller is more likely'
    }
    It 'a disk stop code, SMART not readable: the disk cannot be ruled out' {
        $facts = New-NoDumpFacts -BugChecks @(New-Bsod '0x0000007a') -SmartError 'Access denied'
        (Get-Bsod $facts).TextArgs.cause | Should Be 'storage'
        Get-Details $facts | Should Match 'SMART state could not be read, so the disk itself cannot be ruled out'
    }
    It 'SMART is only weighed for disk stop codes: a bad disk does not turn a driver crash into "the disk"' {
        (Get-Bsod (New-NoDumpFacts -BugChecks @(New-Bsod '0x000000d1') -Smart @(New-Smart 'Unhealthy'))).TextArgs.cause | Should Be 'driver'
    }
    It 'a stop code that says nothing about the cause: honestly "cause not determined"' {
        $facts = New-NoDumpFacts -BugChecks @(New-Bsod '0x000000ef')
        Get-Summary $facts | Should Match '· cause not determined$'
        Get-Details $facts | Should Match 'Without a dump the cause cannot be told from this stop code either: the stop code above remains the main clue\.'
    }
    It 'no data at all (no stop code in the event, no dump, no SMART): honest, no error, the card is still there' {
        $facts = New-NoDumpFacts -BugChecks @(New-Bsod $null)
        { Get-Bsod $facts } | Should Not Throw
        $card = Get-Bsod $facts
        $card.Severity | Should Be 'Critical'
        Get-ResultText $card 'summary' | Should Match '· cause not determined$'
        Get-ResultText $card 'details' | Should Match 'could not be determined'
    }
    It 'the hint: dumps off -> turn them on (the card in this section); a dump without rights -> run as administrator' {
        Get-Details (New-NoDumpFacts -DumpsEnabled 0) | Should Match 'To name the driver next time: turn memory dumps on - see the card "Memory dumps are turned off" in this section\.'
        $noRights = [pscustomobject]@{ Time = $script:FixedNow.AddDays(-3).AddMinutes(1); Code = '0x000000D1'; Driver = $null; Reason = 'noAccess' }
        $d = Get-Details (New-NoDumpFacts -Dumps @($noRights))
        $d | Should Match 'To name the driver: run PC Scanner as administrator'
        $d | Should Match 'less accurate'
    }
    It 'with a driver from the dump nothing of this is added (no "less accurate")' {
        $found = [pscustomobject]@{ Time = $script:FixedNow.AddDays(-3).AddMinutes(1); Code = '0x000000D1'; Driver = 'nvlddmkm.sys'; Reason = $null }
        $d = Get-Details (New-NoDumpFacts -Dumps @($found) -Smart @(New-Smart 'Unhealthy'))
        $d | Should Match 'Likely cause: nvlddmkm\.sys'
        $d | Should Not Match 'less accurate'
    }
    It 'fail-safe: strange SMART data, odd parameters - no exception, the stop code stays' {
        $facts = New-NoDumpFacts -BugChecks @(New-Bsod '0x0000007a' @('x', $null, '0xZZ')) -Smart @('text', $null, [pscustomobject]@{ Health = $null; ReadErrors = 'many' })
        { Get-Bsod $facts } | Should Not Throw
        Get-Summary $facts | Should Match '0x0000007A KERNEL_DATA_INPAGE_ERROR'
    }
    It 'in Ukrainian' {
        Set-Language -Code 'uk'
        try {
            $facts = New-NoDumpFacts -BugChecks @(New-Bsod '0x0000007a') -Smart @(New-Smart 'Unhealthy')
            Get-Summary $facts | Should Match '· ймовірно, диск$'
            $d = Get-Details $facts
            $d | Should Match 'Без дампа — менш точно, лише за стоп-кодом із журналу подій: ймовірно, диск\.'
            $d | Should Match 'Диск сам повідомляє про проблему \(SMART\)'
            Get-Summary (New-NoDumpFacts -BugChecks @(New-Bsod '0x00000124')) | Should Match '· схоже на залізо$'
            Get-Summary (New-NoDumpFacts -BugChecks @(New-Bsod '0x000000d1')) | Should Match '· схоже на драйвер$'
            Get-Summary (New-NoDumpFacts -BugChecks @(New-Bsod '0x000000ef')) | Should Match '· причину не визначено$'
        }
        finally { Set-Language -Code 'en' }
    }
    It 'every text in both languages; the new stop codes have a meaning' {
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($k in 'hardware', 'disk', 'storage', 'memory', 'driver') {
                    foreach ($prefix in 'stab.estimate.kind', 'stab.estimate.short') { $script:Strings.ContainsKey("$prefix.$k") | Should Be $true }
                }
                foreach ($k in 'bad', 'status', 'good', 'unknown') { $script:Strings.ContainsKey("stab.estimate.smart.$k") | Should Be $true }
                foreach ($k in 'admin', 'dumpsOff', 'noDump') { $script:Strings.ContainsKey("stab.estimate.hint.$k") | Should Be $true }
                foreach ($hex in '7A', '77', '24', 'ED', '9C') { $script:Strings.ContainsKey("stop.x$hex") | Should Be $true }
            }
            finally { Set-Language -Code 'en' }
        }
    }
}

Describe 'Blue screen without a dump: the collector' {
    $now = Get-Date
    $script:Events = @(
        [pscustomobject]@{ Id = 1001; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; TimeCreated = $now.AddDays(-1); Message = ''
            Properties = @([pscustomobject]@{ Value = '0x0000007a (0x0000000000000004, 0xffffffffc000009c, 0x0000000000000000, 0xfffff80512345678)' }, [pscustomobject]@{ Value = 'C:\Windows\MEMORY.DMP' }) }
        [pscustomobject]@{ Id = 41; ProviderName = 'Microsoft-Windows-Kernel-Power'; TimeCreated = $now.AddDays(-5); Message = ''
            Properties = @(@(292, [uint64]0, [uint64]::Parse('FFFFA00000001000', 'HexNumber'), [uint64]::Parse('BE000000', 'HexNumber'), [uint64]0x800400, $false) | ForEach-Object { [pscustomobject]@{ Value = $_ } }) }
    )
    Mock Read-SystemEvents { if ($Filter.LogName -eq 'Application') { @() } else { $script:Events } }
    Mock Get-CrashDumpConfig { [pscustomobject]@{ Enabled = 3; Folder = 'C:\Windows\Minidump'; FolderExists = $false } }
    Mock Test-Path { $false }
    It 'reads the stop code and parameters from 1001 and 41, and the disks'' SMART (there were blue screens)' {
        Mock Get-DiskSmartFacts { @([pscustomobject]@{ Target = 'disk 0'; Health = 'Unhealthy'; ReadErrors = 3; WriteErrors = 0 }) }
        $facts = Get-StabilityFacts
        $facts.BugChecks[0].Code | Should Be '0x0000007a'
        $facts.BugChecks[0].Params[1] | Should Be '0xffffffffc000009c'
        $s = @($facts.Shutdowns | Where-Object Id -eq 41)[0]
        $s.Bugcheck | Should Be 292
        $s.Params -join ',' | Should Be '0x0,0xFFFFA00000001000,0xBE000000,0x800400'
        $facts.DiskSmart[0].Health | Should Be 'Unhealthy'
        $facts.DumpCount | Should Be 0
    }
    It 'SMART cannot be read: noted, the scan goes on' {
        Mock Get-DiskSmartFacts { throw 'Access denied' }
        $facts = Get-StabilityFacts
        $facts.DiskSmartError | Should Match 'denied'
        $facts.BugChecks.Count | Should Be 1
    }
    It 'no blue screen: SMART is not read at all' {
        $script:Events = @()
        Mock Get-DiskSmartFacts { throw 'must not be read' }
        $facts = Get-StabilityFacts
        $facts.DiskSmart | Should BeNullOrEmpty
        $facts.DiskSmartError | Should BeNullOrEmpty
        Assert-MockCalled Get-DiskSmartFacts -Exactly 0 -Scope It
    }
    It 'the stability check loads the SMART reader (Hardware.Collect.ps1) after its own collector' {
        $check = $script:CheckRegistry | Where-Object Id -eq 'stability'
        @($check.Background.Files | ForEach-Object { Split-Path $_ -Leaf }) -join ',' | Should Be 'Stability.Collect.ps1,Hardware.Collect.ps1'
    }
}
