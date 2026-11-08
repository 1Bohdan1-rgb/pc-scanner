. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\fixes\Fix.Run.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Disk.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\System.Collect.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Time.Collect.ps1')

# The known limitations fixed for v1.

Describe 'v1: only real data drives get the free-space rules' {
    $efi = [pscustomobject]@{ GptType = '{C12A7328-F81F-11D2-BA4B-00A0C93EC93B}'; Type = 'System'; IsSystem = $true; IsHidden = $true; DiskNumber = 0 }
    $recovery = [pscustomobject]@{ GptType = '{de94bba4-06d1-4d40-a16a-bfd50179d6ac}'; Type = 'Recovery'; IsSystem = $false; IsHidden = $true; DiskNumber = 0 }
    $basic = [pscustomobject]@{ GptType = '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'; Type = 'Basic'; IsSystem = $false; IsHidden = $false; DiskNumber = 0 }
    $cases = @(
        @{ Name = 'the Windows drive is always data';            Drive = 'C:'; Size = 5;   Label = 'RECOVERY'; Part = $null;     Known = $true;  Bus = '';                    Expected = 'data' }
        @{ Name = 'EFI partition with a letter = system';        Drive = 'S:'; Size = 0.1; Label = '';         Part = $efi;      Known = $true;  Bus = 'NVMe';                Expected = 'system' }
        @{ Name = 'recovery partition with a letter = system';   Drive = 'R:'; Size = 20;  Label = 'Recovery'; Part = $recovery; Known = $true;  Bus = 'NVMe';                Expected = 'system' }
        @{ Name = 'Google Drive / RAM disk (no partition) = virtual'; Drive = 'G:'; Size = 100; Label = 'Google Drive'; Part = $null; Known = $true; Bus = '';              Expected = 'virtual' }
        @{ Name = 'mounted VHD = virtual';                       Drive = 'V:'; Size = 50;  Label = 'Backup';   Part = $basic;    Known = $true;  Bus = 'File Backed Virtual'; Expected = 'virtual' }
        @{ Name = 'labelled RECOVERY, partition info unknown = system'; Drive = 'D:'; Size = 25; Label = 'RECOVERY'; Part = $null; Known = $false; Bus = '';             Expected = 'system' }
        @{ Name = '4 GB partition = small';                      Drive = 'E:'; Size = 4;   Label = 'TOOLS';    Part = $basic;    Known = $true;  Bus = 'SATA';                Expected = 'small' }
        @{ Name = '200 GB second disk = data';                   Drive = 'D:'; Size = 200; Label = 'Data';     Part = $basic;    Known = $true;  Bus = 'SATA';                Expected = 'data' }
        @{ Name = 'partitions unknown, normal drive = data';     Drive = 'D:'; Size = 200; Label = 'Data';     Part = $null;     Known = $false; Bus = '';                    Expected = 'data' }
    )
    foreach ($c in $cases) {
        It $c.Name {
            Get-VolumeKind -Drive $c.Drive -SizeGB $c.Size -Label $c.Label -Partition $c.Part -PartitionsKnown $c.Known -BusType $c.Bus -SystemDrive 'C:' -MinDataGB 8 | Should Be $c.Expected
        }
    }
    It 'a nearly full virtual drive = Info card, not Critical' {
        $facts = New-DiskFacts -FreeGB 1 -SizeGB 100
        $facts.Volumes[0].drive = 'G:'
        $facts.Volumes[0] | Add-Member -NotePropertyName kind -NotePropertyValue 'virtual' -Force
        $card = Get-Card (ConvertTo-DiskResults -Facts $facts) 'disk-space-G'
        $card.Severity | Should Be 'Info'
        Get-ResultText $card 'details' | Should Match 'virtual or cloud drive'
    }
    It 'a data drive keeps its rules (8 GB free = Critical)' {
        $facts = New-DiskFacts -FreeGB 8 -SizeGB 476
        $facts.Volumes[0] | Add-Member -NotePropertyName kind -NotePropertyValue 'data' -Force
        (Get-Card (ConvertTo-DiskResults -Facts $facts) 'disk-space-C').Severity | Should Be 'Critical'
    }
    It 'the header bar of a non-data drive is never coloured' {
        $row = New-DiskRow -Disk ([pscustomobject]@{ drive = 'R:'; label = 'Recovery'; sizeGB = 1; freeGB = 0.1; kind = 'system' })
        $row.Children[1].ReadLocalValue([Windows.Controls.Control]::ForegroundProperty).ResourceKey | Should Be 'AccentBrush'
    }
    It 'the size limit comes from thresholds.json (disk.minDataDriveGB = 8)' { Get-Threshold 'disk.minDataDriveGB' | Should Be 8 }
}

Describe 'v1: SFC result on any Windows language (CBS.log)' {
    $cbs = {
        param([string[]]$Sr)
        @($Sr | ForEach-Object { '2026-10-29 21:00:00, Info                  CSI    00000001 [SR] ' + $_ })
    }
    It 'clean run (German Windows output) = no problems found' {
        $lines = & $cbs @('Verifying 100 components', 'Beginning Verify and Repair transaction', 'Verify complete', 'Repairing 0 components', 'Repair complete')
        Get-SfcOutcome -Output 'Der Windows-Ressourcenschutz hat keine Integritätsverletzungen gefunden.' -CbsLines $lines | Should Be 'clean'
    }
    It 'repaired' {
        $lines = & $cbs @('Verify complete', 'Repairing 1 components', 'Repairing corrupted file \??\C:\Windows\System32\x.dll from store', 'Repair complete')
        Get-SfcOutcome -Output 'Ochrana prostředků systému Windows našla poškozené soubory' -CbsLines $lines | Should Be 'repaired'
    }
    It 'could not repair everything' {
        $lines = & $cbs @('Verify complete', 'Repairing 1 components', 'Cannot repair member file [l:10]"x.dll" of y', 'Repair complete')
        Get-SfcOutcome -Output '' -CbsLines $lines | Should Be 'partial'
    }
    It 'no CBS lines and a non-English message = unknown (never guessed)' {
        Get-SfcOutcome -Output 'Der Windows-Ressourcenschutz hat keine Integritätsverletzungen gefunden.' -CbsLines @() | Should Be 'unknown'
    }
    It 'reads only the [SR] lines written since SFC started' {
        $log = Join-Path $TestDrive 'CBS.log'
        Set-Content -Path $log -Encoding UTF8 -Value @(
            '2026-10-29 10:00:00, Info  CSI 00000001 [SR] Cannot repair member file old run'
            '2026-10-29 21:00:05, Info  CBS Starting TrustedInstaller'
            '2026-10-29 21:00:10, Info  CSI 00000002 [SR] Verify complete'
        )
        $lines = @(Get-CbsSrLines -Since (Get-Date '2026-10-29 21:00:00') -Path $log)
        $lines.Count | Should Be 1
        Get-SfcOutcome -Output '' -CbsLines $lines | Should Be 'clean'
    }
    It 'the SFC step asks the runner for the CBS lines' { @(Resolve-FixSteps -Fix $script:FixRegistry['repairSystem'])[1].ReadCbs | Should Be $true }
}

Describe 'v1: dependent services are started again' {
    Mock Get-RunningDependentServices { @('TestDependentA', 'TestDependentB') }
    Mock Invoke-AllowedCmdlet { [pscustomobject]@{ Command = $Name; ExitCode = 0; TimedOut = $false; Output = ''; Error = $null } }
    It 'Stop-Service -Force X ... Start-Service X also starts the dependents that were running' {
        $run = Invoke-FixSteps -Steps @(
            @{ Cmdlet = 'Stop-Service'; Parameters = @{ Name = 'PCScannerTestSvc'; Force = $true } }
            @{ Cmdlet = 'Start-Service'; Parameters = @{ Name = 'PCScannerTestSvc' } }
        )
        Assert-MockCalled Invoke-AllowedCmdlet -Times 1 -Exactly -ParameterFilter { $Name -eq 'Start-Service' -and $Parameters.Name -eq 'TestDependentA' }
        Assert-MockCalled Invoke-AllowedCmdlet -Times 1 -Exactly -ParameterFilter { $Name -eq 'Start-Service' -and $Parameters.Name -eq 'TestDependentB' }
        $run.Steps[1].Output | Should Match 'TestDependentA, TestDependentB'
        $run.Success | Should Be $true
    }
    It 'a dependent that does not start again makes the step fail (and says which one)' {
        Mock Invoke-AllowedCmdlet { [pscustomobject]@{ Command = $Name; ExitCode = $(if ($Parameters.Name -eq 'TestDependentB') { 1 } else { 0 }); TimedOut = $false; Output = ''; Error = $(if ($Parameters.Name -eq 'TestDependentB') { 'cannot start' }) } }
        $run = Invoke-FixSteps -Steps @(
            @{ Cmdlet = 'Stop-Service'; Parameters = @{ Name = 'PCScannerTestSvc'; Force = $true } }
            @{ Cmdlet = 'Start-Service'; Parameters = @{ Name = 'PCScannerTestSvc' } }
        )
        $run.Success | Should Be $false
        $run.Steps[1].Error | Should Match 'NOT started again: TestDependentB'
    }
}

Describe 'v1: dates are always Gregorian yyyy-MM-dd HH:mm' {
    It 'with a Thai Windows culture the card shows 2026, not the Buddhist year 2569' {
        $saved = [Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('th-TH')
            $card = Get-Card (ConvertTo-DefenderResults -Facts (New-DefenderFacts -SignatureDays 10)) 'def-2-signatures'
            $card.TextArgs.date | Should Be '2026-10-18 12:00'
        }
        finally { [Threading.Thread]::CurrentThread.CurrentCulture = $saved }
    }
    It 'no date in the code is formatted with the system culture' {
        $bad = foreach ($file in Get-ChildItem (Join-Path $script:RepoRoot 'src') -Recurse -Filter '*.ps1') {
            $n = 0
            foreach ($line in Get-Content $file.FullName -Encoding UTF8) {
                $n++
                if ($line -match "ToString\('(yyyy|HH)" -and $line -notmatch 'InvariantCulture') { "$($file.Name):$n" }
                if ($line -match "'[^']*\{\d+:(yyyy|HH)" -and $line -notmatch 'InvariantCulture') { "$($file.Name):$n" }
            }
        }
        @($bad) -join ', ' | Should Be ''
    }
}

Describe 'v1: a UPS on a desktop is not a laptop battery' {
    $cases = @(
        @{ Name = 'desktop (3) = not portable';            Types = @(3);  System = 1; Expected = $false }
        @{ Name = 'tower (7) = not portable';              Types = @(7);  System = 1; Expected = $false }
        @{ Name = 'notebook (10) = portable';              Types = @(10); System = 2; Expected = $true }
        @{ Name = 'convertible (31) = portable';           Types = @(31); System = 0; Expected = $true }
        @{ Name = 'unknown chassis = portable (never hide a laptop battery)'; Types = @(2); System = 0; Expected = $true }
        @{ Name = 'desktop chassis but "Mobile" system type = portable'; Types = @(3); System = 2; Expected = $true }
    )
    foreach ($c in $cases) {
        It $c.Name { Test-PortableChassis -ChassisTypes $c.Types -PCSystemType $c.System | Should Be $c.Expected }
    }
    It 'UPS = Info card, not judged' {
        $card = Get-Card (ConvertTo-BatteryResults -Facts ([pscustomobject]@{ Present = $false; IsUps = $true; Name = 'APC Back-UPS 700'; Note = $null }))
        $card.Severity | Should Be 'Info'
        $card.TextKey | Should Be 'batUps'
    }
}

Describe 'v1: domain PCs compare the clock with the domain' {
    It 'not in a domain = time.windows.com' {
        (Select-TimeReference -PartOfDomain $false -QuerySource 'dc01.contoso.local' -LogonServer '\\DC01').Server | Should Be 'time.windows.com'
    }
    It 'domain PC: the source w32tm reports' {
        (Select-TimeReference -PartOfDomain $true -QuerySource "dc01.contoso.local`r`n" -LogonServer '\\DC02').Server | Should Be 'dc01.contoso.local'
    }
    It 'domain PC without that answer (not admin): the logon server' {
        (Select-TimeReference -PartOfDomain $true -QuerySource $null -LogonServer '\\DC02' -ComputerName 'PC7').Server | Should Be 'DC02'
    }
    It 'domain PC on a local clock source and a local sign-in: falls back to the internet' {
        $r = Select-TimeReference -PartOfDomain $true -QuerySource 'Local CMOS Clock' -LogonServer '\\PC7' -ComputerName 'PC7'
        $r.Server | Should Be 'time.windows.com'
        $r.Kind | Should Be 'internet'
    }
    It 'a w32tm flag suffix is removed' {
        (Select-TimeReference -PartOfDomain $true -QuerySource 'dc01.contoso.local,0x9' -LogonServer '').Server | Should Be 'dc01.contoso.local'
    }
}

Describe 'v1: repair results read by the user' {
    It 'log exit codes: Windows errors in hex, a skipped step says "skipped"' {
        $run = [pscustomobject]@{ Steps = @(
                [pscustomobject]@{ ExitCode = -2146498283; TimedOut = $false; Skipped = $false }
                [pscustomobject]@{ ExitCode = $null; TimedOut = $false; Skipped = $true }
            ) }
        Get-StepExitCodes -Run $run | Should Be '0x800F0915,skipped'
    }
    It 'DISM "repair files not found" (0x800F0915 / 0x800F081F) gets the install-image advice, other errors the general one' {
        $step = { param($code) [pscustomobject]@{ ExitCode = $code; Output = ''; Error = $null; TimedOut = $false; Skipped = $false } }
        $skipped = [pscustomobject]@{ ExitCode = $null; Output = ''; Error = $null; TimedOut = $false; Skipped = $true }
        foreach ($code in -2146498283, -2146498529) {
            (Get-RepairSummary -Run ([pscustomobject]@{ Steps = @((& $step $code), $skipped) })).Notes | Should Be 'fixes.repairSystem.result.dismSourceAdvice'
        }
        (Get-RepairSummary -Run ([pscustomobject]@{ Steps = @((& $step 5), $skipped) })).Notes | Should Be 'fixes.repairSystem.result.dismAdvice'
    }
}
