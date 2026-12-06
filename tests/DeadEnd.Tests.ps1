. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Stability.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Updates.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Integrity.Collect.ps1')

# System files: a modified Windows build and the component store dead end (0x800F0915) - DETECTION only.
# DISM, Windows Update events, the registry and dism.log are fakes here: nothing is read from or changed on this PC.

function New-BuildSigns {
    param([string]$Product = 'Windows 10 Pro', [string]$Edition = 'Professional', [string]$Owner = 'User', [string]$Org = '',
        [string]$OemMaker = '', [string[]]$Missing = @(), [string]$Failure)
    [pscustomobject]@{ ProductName = $Product; EditionID = $Edition; Owner = $Owner; Organization = $Org; OemManufacturer = $OemMaker
        OemModel = $null; OemSupportUrl = $null; MissingServices = @($Missing); Error = $(if ($Failure) { $Failure } else { $null }) }
}

function New-DeadEndSigns {
    param([object[]]$Updates = @(), [int]$Dism = 0)
    [pscustomobject]@{ Days = 30; Updates = @($Updates); UpdatesError = $null; DismCount = $Dism; DismLast = $(if ($Dism) { Get-Date '2026-11-20 10:11:12' } else { $null }); DismError = $null }
}

function New-FailedUpdate {
    param([string]$Code = '0x800F0915', [string]$Title = '2026-11 Cumulative Update for Windows 10 (KB5048652)', [bool]$Resolved = $false)
    [pscustomobject]@{ Title = $Title; Code = $Code; Time = (Get-Date '2026-11-12 03:00'); Resolved = $Resolved }
}

function New-StoreFacts {
    param([string]$State = 'Repairable', $Build = (New-BuildSigns), $DeadEnd = (New-DeadEndSigns))
    [pscustomobject]@{ State = $State; RestartNeeded = $false; Error = $null; Build = $Build; DeadEnd = $DeadEnd }
}

function Get-SysCard { param($Facts, [string]$Id) @(ConvertTo-IntegrityResults -Facts $Facts | Where-Object { $_.Id -eq $Id })[0] }

# A Windows Update result with failed installs (the wu-4 card) - as ConvertTo-UpdateResults gets it.
function New-FailedUpdateFacts {
    param([object[]]$Failed)
    $facts = New-UpdateFacts -DaysSinceUpdate 5
    $facts | Add-Member -NotePropertyName FailedDays -NotePropertyValue 30 -Force
    $facts | Add-Member -NotePropertyName Failed -NotePropertyValue @($Failed) -Force
    $facts | Add-Member -NotePropertyName FailedError -NotePropertyValue $null -Force
    $facts
}

Describe 'Dead end: reading the signs (collector, fakes only)' {
    It 'dism.log: only lines with the code, with a readable time, within the period; any case of the code' {
        $lines = @(
            '2026-11-20 10:11:12, Error                 DISM   DISM Package Manager: PID=1 Failed finalizing changes. - CDISMPackageManager::Internal_Finalize(hr:0x800f0915)'
            '2026-11-21 09:00:00, Info                  DISM   Something else (hr:0x80070005)'
            '2026-09-01 09:00:00, Error                 DISM   Old one (hr:0x800F0915)'
            'no time here 0x800f0915'
            '2026-11-22 08:30:00, Error                 DISM   Again 0X800F0915'
        )
        $hits = @(Select-DismLogHits -Lines $lines -Codes @('0x800F0915') -Since (Get-Date '2026-10-24'))
        $hits.Count | Should Be 2
        $hits[0].Code | Should Be '0x800F0915'
        $hits[1].Time | Should Be (Get-Date '2026-11-22 08:30:00')
        @(Select-DismLogHits -Lines $lines -Codes @() -Since (Get-Date '2026-10-24')).Count | Should Be 0
    }
    It 'Windows Update: only failed installs with a dead-end code; DISM log read when it is there' {
        Mock Read-SystemEvents { @() }
        Mock Select-FailedUpdates { @((New-FailedUpdate), (New-FailedUpdate -Code '0x80070002' -Title 'KB1')) }
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*dism.log' }
        Mock Read-LogTail { @('2099-01-01 00:00:00, Error DISM x (hr:0x800f0915)') }
        Mock Get-DismArchives { @() }          # no archive: never the real logs of this PC
        $signs = Get-StoreDeadEndSigns -Days 30 -Codes @('0x800F0915')
        @($signs.Updates).Count | Should Be 1
        $signs.Updates[0].Code | Should Be '0x800F0915'
        $signs.DismCount | Should Be 1
        $signs.UpdatesError | Should Be $null
    }
    It 'nothing readable: errors are kept, no sign is made up' {
        Mock Read-SystemEvents { throw 'event log not readable' }
        Mock Test-Path { $true } -ParameterFilter { $LiteralPath -like '*dism.log' }
        Mock Read-LogTail { throw 'access denied' }
        Mock Get-DismArchives { @() }
        $signs = Get-StoreDeadEndSigns
        @($signs.Updates).Count | Should Be 0
        $signs.DismCount | Should Be 0
        $signs.UpdatesError | Should Match 'not readable'
        $signs.DismError | Should Match 'access denied'
    }
    It 'build signs: names from the registry and the core services whose keys are gone' {
        Mock Get-ItemProperty { [pscustomobject]@{ ProductName = 'Windows 10 Pro Tiny10'; EditionID = 'Professional'; RegisteredOwner = 'x'; RegisteredOrganization = '' } } -ParameterFilter { $LiteralPath -like '*Windows NT\CurrentVersion' }
        Mock Get-ItemProperty { $null } -ParameterFilter { $LiteralPath -like '*OEMInformation' }
        Mock Test-Path { $LiteralPath -notmatch 'WinDefend|wuauserv' } -ParameterFilter { $LiteralPath -like 'HKLM:\SYSTEM\*' }
        $signs = Get-WindowsBuildSigns -CoreServices @('TrustedInstaller', 'wuauserv', 'WinDefend')
        $signs.ProductName | Should Be 'Windows 10 Pro Tiny10'
        ($signs.MissingServices -join ',') | Should Be 'wuauserv,WinDefend'
        $signs.Error | Should Be $null
    }
    It 'the whole collector with DISM mocked: it only asks CheckHealth' {
        Mock Repair-WindowsImage { [pscustomobject]@{ ImageHealthState = 'Repairable'; RestartNeeded = $false } }
        Mock Get-WindowsBuildSigns { New-BuildSigns }
        Mock Get-StoreDeadEndSigns { New-DeadEndSigns -Dism 2 }
        $facts = Get-IntegrityFacts -DeadEndDays 30 -DeadEndCodes @('0x800F0915') -CoreServices @('wuauserv')
        $facts.State | Should Be 'Repairable'
        $facts.DeadEnd.DismCount | Should Be 2
        Assert-MockCalled Repair-WindowsImage -Times 1 -Exactly -Scope It -ParameterFilter { $CheckHealth -and -not $RestoreHealth -and -not $ScanHealth }
    }
    It 'nothing is run or changed: no repair, no process, no write in the collector' {
        $text = Get-Content (Join-Path $script:RepoRoot 'src\checks\Integrity.Collect.ps1') -Raw
        $text | Should Not Match 'RestoreHealth|ScanHealth|StartComponentCleanup|Start-Process|Set-ItemProperty|New-Item|Remove-Item|Out-File|Set-Content|dism\.exe'
    }
}

Describe 'Dead end: a rotated dism.log still counts (Windows moves it to dism_<time>.log)' {
    # A DISM folder of fakes in $TestDrive, as Windows left it on a real PC on 2026-11-26: a fresh dism.log without the
    # code, the archive it rotated at 05:27 with the code lines of the last weeks, an archive older than the period.
    $now = Get-Date '2026-11-26 06:00'
    $folder = Join-Path $TestDrive 'DISM'
    New-Item -ItemType Directory -Path $folder | Out-Null
    $write = { param($Name, [string[]]$Lines, [datetime]$Time) $p = Join-Path $folder $Name; Set-Content -LiteralPath $p -Value $Lines -Encoding UTF8; (Get-Item -LiteralPath $p).LastWriteTime = $Time; $p }
    [void](& $write 'dism.log' @('2026-11-26 05:33:00, Info DISM fresh log, nothing about the store') $now.AddMinutes(-27))
    [void](& $write 'dism_2026-11-26-05-27-32.log' @(
            '2026-10-29 19:04:46, Error DISM Failed finalizing changes. (hr:0x800f0915)'
            '2026-11-20 21:48:40, Error DISM Failed to restore the image health. (hr:0x800f0915)'
            '2026-11-21 10:00:00, Info DISM unrelated (hr:0x80070005)') (Get-Date '2026-11-25 20:51'))
    [void](& $write 'dism_2026-09-30-08-00-00.log' @('2026-09-15 10:00:00, Error DISM old (hr:0x800f0915)') (Get-Date '2026-09-30 08:00'))
    [void](& $write 'other.log' @('2026-11-25 10:00:00, Error x (hr:0x800f0915)') $now)

    It 'the archives of the period only: written within the period, dism_*.log, newest first' {
        $archives = @(Get-DismArchives -Folder $folder -Since $now.AddDays(-30) | ForEach-Object { Split-Path -Leaf $_ })
        ($archives -join ',') | Should Be 'dism_2026-11-26-05-27-32.log'
        @(Get-DismArchives -Folder (Join-Path $TestDrive 'none') -Since $now.AddDays(-30)).Count | Should Be 0
    }
    It 'an archived log: only its lines naming a code (any case), read in full' {
        $lines = @(Read-DismArchiveLines -Path (Join-Path $folder 'dism_2026-11-26-05-27-32.log') -Codes @('0x800F0915'))
        $lines.Count | Should Be 2
        @(Read-DismArchiveLines -Path (Join-Path $folder 'dism_2026-11-26-05-27-32.log') -Codes @()).Count | Should Be 0
    }
    It 'after the rotation the signs are still there: the archive''s code lines within 30 days count, the old archive does not' {
        Mock Read-SystemEvents { @() }
        $signs = Get-StoreDeadEndSigns -Days 30 -Codes @('0x800F0915') -DismFolder $folder -Now $now
        $signs.DismCount | Should Be 2
        $signs.DismLast | Should Be (Get-Date '2026-11-20 21:48:40')
        $signs.DismLogs | Should Be 2                                         # dism.log + the one archive of the period
        $signs.DismError | Should Be $null
        (Get-StoreDeadEnd -State 'Repairable' -Signs $signs -Codes @('0x800F0915')) | Should Not Be $null       # the dead end, not just "damaged"
    }
    It 'the period still rules: 5 days back, the archive''s lines are too old - no dead end made up' {
        Mock Read-SystemEvents { @() }
        $signs = Get-StoreDeadEndSigns -Days 5 -Codes @('0x800F0915') -DismFolder $folder -Now $now
        $signs.DismCount | Should Be 0
        (Get-StoreDeadEnd -State 'Repairable' -Signs $signs -Codes @('0x800F0915')) | Should Be $null
    }
    It 'an archive that cannot be read keeps its error; dism.log and the other archives still count' {
        Mock Read-SystemEvents { @() }
        Mock Get-DismArchives { @((Join-Path $folder 'dism_locked.log'), (Join-Path $folder 'dism_2026-11-26-05-27-32.log')) }
        $signs = Get-StoreDeadEndSigns -Days 30 -Codes @('0x800F0915') -DismFolder $folder -Now $now
        $signs.DismCount | Should Be 2
        $signs.DismError | Should Match 'dism_locked\.log'
    }
    It 'by default the folder of this PC''s DISM logs (SystemRoot\Logs\DISM)' {
        (Get-Command Get-StoreDeadEndSigns).ScriptBlock.ToString() | Should Match ([regex]::Escape("[string]`$DismFolder = (Join-Path `$env:SystemRoot 'Logs\DISM')"))
    }
}

Describe 'Dead end: the component store dead end is grouped and explained' {
    It 'store damaged + Windows Update failed with 0x800F0915: ONE explanation card, Info, linked to the store card' {
        $results = @(ConvertTo-IntegrityResults -Facts (New-StoreFacts -DeadEnd (New-DeadEndSigns -Updates @(New-FailedUpdate))))
        $card = @($results | Where-Object Id -eq 'sys-2-deadend')[0]
        $card.Severity | Should Be 'Info'
        @($results | Where-Object Id -like 'sys-2*').Count | Should Be 1
        Get-ResultText $card 'title' | Should Be 'Component store dead end (0x800F0915)'
        Get-ResultText $card 'whyLine' | Should Match 'standard online repair cannot help here: its source is blocked\. An offline source \(Windows ISO\) is needed'
        Get-ResultText $card 'next' | Should Match 'Nothing is started by itself\. The button below repairs from a Windows ISO you choose'
        Get-ResultText $card 'details' | Should Match 'KB5048652: 0x800F0915'
        Get-ResultText $card 'details' | Should Match 'same fault as the "component store" card above'
        @($results | Where-Object Id -eq 'sys-1')[0].Severity | Should Be 'Warning'        # the existing card, as it was
    }
    It 'the DISM log alone is a sign too (a repair that already ran into it)' {
        $card = Get-SysCard (New-StoreFacts -State 'NonRepairable' -DeadEnd (New-DeadEndSigns -Dism 3)) 'sys-2-deadend'
        Get-ResultText $card 'details' | Should Match 'DISM log: 3 line\(s\) with this code, the last on 2026-11-20'
        Get-ResultText $card 'details' | Should Match 'no failed install with this code'
    }
    It 'without signs nothing is made up: healthy store, no code, or store not read = no dead-end card' {
        foreach ($facts in @(
                (New-StoreFacts -State 'Healthy' -DeadEnd (New-DeadEndSigns -Updates @(New-FailedUpdate) -Dism 5)),
                (New-StoreFacts -State 'Repairable' -DeadEnd (New-DeadEndSigns)),
                (New-StoreFacts -State 'Repairable' -DeadEnd (New-DeadEndSigns -Updates @(New-FailedUpdate -Code '0x80070002'))),
                [pscustomobject]@{ State = $null; Error = 'DISM not available'; Build = (New-BuildSigns); DeadEnd = (New-DeadEndSigns -Updates @(New-FailedUpdate) -Dism 2) },
                (New-StoreFacts -State 'Repairable' -DeadEnd $null))) {
            @(ConvertTo-IntegrityResults -Facts $facts | Where-Object Id -eq 'sys-2-deadend').Count | Should Be 0
        }
    }
    It 'the failed update and the damaged store are ONE fault: one penalty, not two' {
        $store = @(ConvertTo-IntegrityResults -Facts (New-StoreFacts -DeadEnd (New-DeadEndSigns -Updates @(New-FailedUpdate))))
        $wu = @(ConvertTo-UpdateResults -Facts (New-FailedUpdateFacts -Failed @(New-FailedUpdate)) | Where-Object Id -eq 'wu-4-failed')
        $wu[0].Severity | Should Be 'Warning'
        $all = @($store + $wu)
        $related = Get-RelatedFindings -Results $all
        $related['wu-4-failed'] | Should Be 'sys-1'
        Get-HealthScore -Results $all | Should Be 96                 # one Warning (4), the dead-end card is Info
    }
    It 'a failed update with ANOTHER code as well keeps its own points (better counted twice than hidden)' {
        $store = @(ConvertTo-IntegrityResults -Facts (New-StoreFacts))
        $wu = @(ConvertTo-UpdateResults -Facts (New-FailedUpdateFacts -Failed @((New-FailedUpdate), (New-FailedUpdate -Code '0x80070002' -Title 'KB1'))) | Where-Object Id -eq 'wu-4-failed')
        (Get-RelatedFindings -Results @($store + $wu)).ContainsKey('wu-4-failed') | Should Be $false
        Get-HealthScore -Results @($store + $wu) | Should Be 92
    }
    It 'a failed update with only other codes: as before, not linked' {
        $wu = @(ConvertTo-UpdateResults -Facts (New-FailedUpdateFacts -Failed @(New-FailedUpdate -Code '0x80070002' -Title 'KB1')) | Where-Object Id -eq 'wu-4-failed')
        @($wu[0].Evidence | Where-Object { $_.Type -eq 'store' }).Count | Should Be 0
    }
    It 'Ukrainian' {
        try {
            Set-Language -Code 'uk'
            $card = Get-SysCard (New-StoreFacts -DeadEnd (New-DeadEndSigns -Dism 1)) 'sys-2-deadend'
            Get-ResultText $card 'whyLine' | Should Be 'Стандартний онлайн-ремонт тут не допоможе, бо джерело заблоковане; потрібне офлайн-джерело (ISO).'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Dead end: a modified Windows build' {
    It 'detected by a name (whole word, any case, in any field Windows keeps about itself): Info, never a problem' {
        foreach ($build in @((New-BuildSigns -Product 'Windows 10 Pro Tiny10 x64'), (New-BuildSigns -Org 'ghost spectre'), (New-BuildSigns -OemMaker 'AtlasOS'))) {
            $card = Get-SysCard (New-StoreFacts -State 'Healthy' -Build $build) 'sys-3-build'
            $card.Severity | Should Be 'Info'
            $card.TextKey | Should Be 'sysModifiedBuild'
        }
        $card = Get-SysCard (New-StoreFacts -State 'Healthy' -Build (New-BuildSigns -Product 'Windows 10 Pro Tiny10')) 'sys-3-build'
        Get-ResultText $card 'whyLine' | Should Be 'Looks like a modified Windows build; repairing system files here may do harm - not started automatically.'
        Get-ResultText $card 'details' | Should Match 'Tiny10 \(ProductName\)'
    }
    It 'detected by removed core components (at least integrity.minMissingCoreServices)' {
        $card = Get-SysCard (New-StoreFacts -Build (New-BuildSigns -Missing @('WinDefend', 'wuauserv'))) 'sys-3-build'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'details' | Should Match 'removed: WinDefend, wuauserv'
    }
    It 'not detected: no card at all - the build is not called "genuine" either' {
        @(ConvertTo-IntegrityResults -Facts (New-StoreFacts -State 'Healthy') | Where-Object Id -like 'sys-3*').Count | Should Be 0
        @(ConvertTo-IntegrityResults -Facts (New-StoreFacts -Build (New-BuildSigns -Product 'Windows 11 Pro (Tiny10Tools edition)')) | Where-Object Id -like 'sys-3*').Count | Should Be 0   # not a whole word
    }
    It 'one sign only (one component, or an unknown edition): "Not checked", nothing claimed' {
        foreach ($build in @((New-BuildSigns -Missing @('WinDefend')), (New-BuildSigns -Edition 'SuperEdition'))) {
            $card = Get-SysCard (New-StoreFacts -State 'Healthy' -Build $build) 'sys-3-build'
            $card.Severity | Should Be 'Unknown'
            Get-ResultText $card 'whyLine' | Should Match 'not enough to be sure, so nothing is claimed'
        }
    }
    It 'the signs could not be read: "Not checked"; not collected (older facts): nothing' {
        $card = Get-SysCard (New-StoreFacts -Build (New-BuildSigns -Failure 'registry not readable')) 'sys-3-error'
        $card.Severity | Should Be 'Unknown'
        @(ConvertTo-IntegrityResults -Facts ([pscustomobject]@{ State = 'Healthy'; Error = $null }) | Where-Object Id -like 'sys-3*').Count | Should Be 0
    }
    It 'Ukrainian: the sentence asked for' {
        try {
            Set-Language -Code 'uk'
            $card = Get-SysCard (New-StoreFacts -Build (New-BuildSigns -Product 'Tiny10')) 'sys-3-build'
            Get-ResultText $card 'whyLine' | Should Be 'Схоже на модифіковану збірку Windows; відновлення системних файлів тут може нашкодити — автоматично не запускаємо'
        }
        finally { Set-Language -Code 'en' }
    }
}

Describe 'Dead end: the health score' {
    It 'the explanation cards cost nothing: modified build (Info), one sign (Unknown), dead end (Info)' {
        $plain = @(ConvertTo-IntegrityResults -Facts (New-StoreFacts -State 'Healthy'))
        Get-HealthScore -Results $plain | Should Be 100
        $all = @(ConvertTo-IntegrityResults -Facts (New-StoreFacts -State 'Healthy' -Build (New-BuildSigns -Product 'Tiny10')))
        Get-HealthScore -Results $all | Should Be 100
        $unsure = @(ConvertTo-IntegrityResults -Facts (New-StoreFacts -State 'Healthy' -Build (New-BuildSigns -Missing @('BITS'))))
        Get-HealthScore -Results $unsure | Should Be 100
        $damaged = @(ConvertTo-IntegrityResults -Facts (New-StoreFacts -State 'Repairable'))
        $withDeadEnd = @(ConvertTo-IntegrityResults -Facts (New-StoreFacts -State 'Repairable' -DeadEnd (New-DeadEndSigns -Dism 4)))
        Get-HealthScore -Results $withDeadEnd | Should Be (Get-HealthScore -Results $damaged)
    }
    It 'the store card keeps its own severity: Repairable Warning, NonRepairable Critical' {
        (Get-SysCard (New-StoreFacts -State 'Repairable' -DeadEnd (New-DeadEndSigns -Dism 1)) 'sys-1').Severity | Should Be 'Warning'
        (Get-SysCard (New-StoreFacts -State 'NonRepairable' -DeadEnd (New-DeadEndSigns -Dism 1)) 'sys-1').Severity | Should Be 'Critical'
    }
}

Describe 'Dead end: the file''s lists load as they are - a one-item list too' {
    $original = $script:Paths.Thresholds
    $temp = Join-Path $script:TestTemp 'thresholds-deadend-one.json'
    try {
        It 'thresholds.json as it is: no warning about systemFiles (["0x800F0915"] is a list, not a text)' {
            $global:DeadEndLog = New-Object Collections.ArrayList
            Mock Write-Log { [void]$global:DeadEndLog.Add([string]$Message) }
            Import-Thresholds
            (@($global:DeadEndLog | Where-Object { $_ -match 'systemFiles' }) -join ' | ') | Should Be ''
            ($script:SystemFilesConfig.DeadEndCodes -join ',') | Should Be '0x800F0915'
        }
        It 'a one-item list with another code is the file''s (not replaced by the built-in one); a plain text still is not a list' {
            $text = (Get-Content -LiteralPath $original -Raw -Encoding UTF8)
            Set-Content -LiteralPath $temp -Value $text.Replace('"deadEndCodes":    ["0x800F0915"]', '"deadEndCodes":    ["0x800F081F"]') -Encoding UTF8
            $script:Paths.Thresholds = $temp
            Import-Thresholds
            ($script:SystemFilesConfig.DeadEndCodes -join ',') | Should Be '0x800F081F'
            Set-Content -LiteralPath $temp -Value $text.Replace('"deadEndCodes":    ["0x800F0915"]', '"deadEndCodes":    "0x800F081F"') -Encoding UTF8
            Import-Thresholds
            ($script:SystemFilesConfig.DeadEndCodes -join ',') | Should Be '0x800F0915'
        }
    }
    finally {
        $script:Paths.Thresholds = $original
        Import-Thresholds
        Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue
    }
}

Describe 'Dead end: the config' {
    $json = Get-Content -LiteralPath $script:Paths.Thresholds -Raw -Encoding UTF8 | ConvertFrom-Json
    It 'lists and texts are in thresholds.json "systemFiles"; the texts equal the built-in copy' {
        @($json.systemFiles.deadEndCodes) -contains '0x800F0915' | Should Be $true
        ($script:SystemFilesConfig.CoreServices -join ',') | Should Be (@($json.systemFiles.coreServices) -join ',')
        foreach ($name in $script:SystemFilesTextKeys.Keys) {
            $entry = $json.systemFiles.texts.$name
            if (-not $entry -or -not $entry.description -or -not $entry.source) { throw "incomplete: systemFiles.texts.$name" }
            foreach ($code in 'en', 'uk') {
                $builtIn = Import-LanguageFile -Code $code
                foreach ($key in $script:SystemFilesTextKeys[$name]) { $entry.$code | Should BeExactly $builtIn[$key] }
            }
        }
    }
    It 'the check gets its lists from the config' {
        $check = @($script:CheckRegistry | Where-Object Id -eq 'integrity')[0]
        $parameters = Get-BackgroundParameters -Background $check.Background
        ($parameters.DeadEndCodes -join ',') | Should Be '0x800F0915'
        $parameters.DeadEndDays | Should Be ([int](Get-Threshold 'integrity.deadEndDays'))
        @($parameters.CoreServices).Count | Should BeGreaterThan 1
    }
    $original = $script:Paths.Thresholds
    $temp = Join-Path $script:TestTemp 'thresholds-deadend.json'
    try {
        It 'a broken list falls back to the built-in one; a text set in the config is what the card says' {
            $text = (Get-Content -LiteralPath $original -Raw -Encoding UTF8).Replace('"deadEndCodes":    ["0x800F0915"]', '"deadEndCodes":    ["not a code"]').Replace(
                '"en": "Nothing is started. Repair system files only if you know what this build removed."', '"en": "Ask IT first."')
            Set-Content -LiteralPath $temp -Value $text -Encoding UTF8
            $script:Paths.Thresholds = $temp
            Import-Thresholds
            Set-Language -Code 'en'
            ($script:SystemFilesConfig.DeadEndCodes -join ',') | Should Be '0x800F0915'
            Get-Text -Key 'result.sysModifiedBuild.next' | Should Be 'Ask IT first.'
        }
    }
    finally {
        $script:Paths.Thresholds = $original
        Import-Thresholds
        Set-Language -Code 'en'
        Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue
    }
}
