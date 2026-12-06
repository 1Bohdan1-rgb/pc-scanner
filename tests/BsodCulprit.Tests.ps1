. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Stability.Collect.ps1')

# Blue screens: the likely driver from the minidump (Read-KernelMinidump, Find-MinidumpCulprit, Get-BsodCulprit).
# The dumps here are built byte by byte in the layout of a 64-bit Windows small memory dump (see Stability.Collect.ps1).

function ConvertTo-U64 { param([string]$Hex) [uint64]::Parse($Hex, 'HexNumber') }

# A fake 64-bit triage dump. -Stride = size of one driver entry; -OffsetBase 0x2000 = offsets counted from the
# triage header instead of from the start of the file (both are accepted by the reader).
function New-FakeMinidump {
    param(
        [uint32]$Code = 0xD1, [string[]]$Params = @('0', '2', '0', 'FFFFF80512345678'),
        [object[]]$Drivers = @(
            @{ Name = 'ntoskrnl.exe'; Base = 'FFFFF80510000000'; Size = 0x1046000 }
            @{ Name = 'nvlddmkm.sys'; Base = 'FFFFF80512000000'; Size = 0x4000000 }
            @{ Name = 'tcpip.sys'; Base = 'FFFFF80520000000'; Size = 0x300000 }
        ),
        [int]$Stride = 0xA8, [int]$OffsetBase = 0, [uint32]$DumpType = 4, [string]$Signature = 'PAGEDU64', [string]$NamePrefix = '\SystemRoot\System32\drivers\'
    )
    $listStart = 0x2100
    $poolStart = $listStart + $Stride * $Drivers.Count
    $names = New-Object System.Collections.Generic.List[byte[]]          # (a pipeline would unroll the byte arrays)
    foreach ($d in $Drivers) { $names.Add([Text.Encoding]::Unicode.GetBytes($NamePrefix + $d.Name)) }
    $poolSize = 0; foreach ($n in $names) { $poolSize += 4 + $n.Length + 2 + 8 }
    $bytes = New-Object byte[] ($poolStart + $poolSize + 0x100)
    $put = { param([int]$At, [byte[]]$Value) [Array]::Copy($Value, 0, $bytes, $At, $Value.Length) }
    & $put 0 ([Text.Encoding]::ASCII.GetBytes($Signature))
    & $put 0x38 ([BitConverter]::GetBytes([uint32]$Code))
    for ($i = 0; $i -lt 4; $i++) { & $put (0x40 + 8 * $i) ([BitConverter]::GetBytes((ConvertTo-U64 $Params[$i]))) }
    & $put 0xF98 ([BitConverter]::GetBytes([uint32]$DumpType))
    & $put 0x2030 ([BitConverter]::GetBytes([uint32]($listStart - $OffsetBase)))
    & $put 0x2034 ([BitConverter]::GetBytes([uint32]$Drivers.Count))
    & $put 0x2038 ([BitConverter]::GetBytes([uint32]($poolStart - $OffsetBase)))
    & $put 0x203C ([BitConverter]::GetBytes([uint32]$poolSize))
    $at = $poolStart
    for ($i = 0; $i -lt $Drivers.Count; $i++) {
        $e = $listStart + $Stride * $i
        & $put $e ([BitConverter]::GetBytes([uint32]($at - $OffsetBase)))
        & $put ($e + 0x38) ([BitConverter]::GetBytes((ConvertTo-U64 $Drivers[$i].Base)))
        & $put ($e + 0x48) ([BitConverter]::GetBytes([uint32]$Drivers[$i].Size))
        & $put $at ([BitConverter]::GetBytes([uint32]($names[$i].Length / 2)))
        & $put ($at + 4) $names[$i]
        $at += 4 + $names[$i].Length + 2
        $at += (8 - $at % 8) % 8
    }
    , $bytes
}

function New-Dump { param([string]$Driver, [string]$Code = '0x000000D1', [double]$MinutesAfter = 1, $Reason = $null) [pscustomobject]@{ Time = $script:FixedNow.AddDays(-3).AddMinutes($MinutesAfter); Code = $Code; Driver = $Driver; Reason = $Reason } }
function New-BsodFacts {
    param([object[]]$Dumps = @(), [string]$Code = '0x000000d1', $CulpritsError = $null)
    $facts = New-StabilityFacts -BsodDaysAgo @(3)
    $facts.BugChecks[0].Code = $Code
    $facts.DumpCount = @($Dumps).Count
    if (@($Dumps).Count) { $facts.DumpNewest = $script:FixedNow.AddDays(-3) }
    $facts | Add-Member -NotePropertyName DumpCulprits -NotePropertyValue @($Dumps)
    $facts | Add-Member -NotePropertyName DumpCulpritsError -NotePropertyValue $CulpritsError
    $facts
}
function Get-BsodCard { param($Facts) Get-Card (ConvertTo-StabilityResults -Facts $Facts) 'stab-1-bsod' }

Describe 'Minidump: reading a 64-bit small memory dump' {
    It 'stop code, its parameters and every loaded driver with its address range' {
        $dump = Read-KernelMinidump -Bytes (New-FakeMinidump)
        $dump.Ok | Should Be $true
        $dump.Code | Should Be 0xD1
        '{0:X}' -f $dump.Params[3] | Should Be 'FFFFF80512345678'
        @($dump.Modules | ForEach-Object { $_.Name }) -join ',' | Should Be 'ntoskrnl.exe,nvlddmkm.sys,tcpip.sys'
        '{0:X}' -f $dump.Modules[1].Base | Should Be 'FFFFF80512000000'
        $dump.Modules[1].Size | Should Be 0x4000000
    }
    It 'the driver entry size differs between Windows versions: 0x90, 0xA0, 0xA8, 0xB0 are all read' {
        foreach ($stride in 0x90, 0xA0, 0xA8, 0xB0) {
            $dump = Read-KernelMinidump -Bytes (New-FakeMinidump -Stride $stride)
            "$stride $($dump.Ok) $(@($dump.Modules).Count)" | Should Be "$stride True 3"
        }
    }
    It 'offsets counted from the triage header are read too' {
        (Read-KernelMinidump -Bytes (New-FakeMinidump -OffsetBase 0x2000)).Ok | Should Be $true
    }
    It 'DRIVER_IRQL_NOT_LESS_OR_EQUAL (0xD1): parameter 4 is in nvlddmkm.sys' {
        $culprit = Find-MinidumpCulprit -Dump (Read-KernelMinidump -Bytes (New-FakeMinidump))
        $culprit.Driver | Should Be 'nvlddmkm.sys'
        $culprit.Reason | Should BeNullOrEmpty
    }
    It 'per stop code the right parameter: 0x50 = 3rd, 0x1000007E = 2nd, 0x116 = 2nd' {
        $in = 'FFFFF80520001234'        # tcpip.sys
        (Find-MinidumpCulprit -Dump (Read-KernelMinidump -Bytes (New-FakeMinidump -Code 0x50 -Params @('FFFF0000DEAD0000', '0', $in, '2')))).Driver | Should Be 'tcpip.sys'
        (Find-MinidumpCulprit -Dump (Read-KernelMinidump -Bytes (New-FakeMinidump -Code 0x1000007E -Params @('C0000005', $in, '0', '0')))).Driver | Should Be 'tcpip.sys'
        (Find-MinidumpCulprit -Dump (Read-KernelMinidump -Bytes (New-FakeMinidump -Code 0x116 -Params @('FFFFA00000001000', 'FFFFF80512000100', '0', '0')))).Driver | Should Be 'nvlddmkm.sys'
    }
    It 'the Windows kernel itself is named as it is (ntoskrnl.exe)' {
        (Find-MinidumpCulprit -Dump (Read-KernelMinidump -Bytes (New-FakeMinidump -Code 0x3B -Params @('C0000005', 'FFFFF80510123456', '0', '0')))).Driver | Should Be 'ntoskrnl.exe'
    }
    It 'not determined - with the reason, never a guess' {
        (Find-MinidumpCulprit -Dump (Read-KernelMinidump -Bytes (New-FakeMinidump -Params @('0', '2', '0', 'FFFFF80599990000')))).Reason | Should Be 'notInModule'
        (Find-MinidumpCulprit -Dump (Read-KernelMinidump -Bytes (New-FakeMinidump -Code 0xEF -Params @('FFFFA00000001000', '0', '0', '0')))).Reason | Should Be 'code'
        $whea = Find-MinidumpCulprit -Dump (Read-KernelMinidump -Bytes (New-FakeMinidump -Code 0x124 -Params @('0', 'FFFFF80512000100', '0', '0')))
        $whea.Driver | Should BeNullOrEmpty
        $whea.Reason | Should Be 'hardware'
    }
    It 'broken data: wrong signature, not a small dump, cut off, garbage, empty - Ok = false, no exception' {
        $full = New-FakeMinidump
        $cut = New-Object byte[] 0x2100; [Array]::Copy($full, $cut, $cut.Length)
        $random = New-Object byte[] 0x8000; (New-Object Random 7).NextBytes($random)
        $cases = @(
            @{ Bytes = (New-FakeMinidump -Signature 'MDMP____'); Error = 'format' }       # a user-mode (program) dump
            @{ Bytes = (New-FakeMinidump -DumpType 1); Error = 'format' }                 # a complete memory dump
            @{ Bytes = $cut; Error = 'broken' }
            @{ Bytes = $random; Error = 'format' }
            @{ Bytes = [byte[]]@(); Error = 'format' }
            @{ Bytes = $null; Error = 'format' }
        )
        foreach ($c in $cases) {
            $dump = Read-KernelMinidump -Bytes $c.Bytes
            $dump.Ok | Should Be $false
            $dump.Error | Should Be $c.Error
            (Find-MinidumpCulprit -Dump $dump).Driver | Should BeNullOrEmpty
        }
    }
    It 'damaged driver list (address not in kernel space, odd name, huge count): not read, no guess' {
        foreach ($drivers in @(
                @(@{ Name = 'nvlddmkm.sys'; Base = '0000000012000000'; Size = 0x1000 }),
                @(@{ Name = 'evil''name.sys'; Base = 'FFFFF80512000000'; Size = 0x4000000 }),
                @(@{ Name = 'nvlddmkm.sys'; Base = 'FFFFF80512000000'; Size = 0 }))) {
            $dump = Read-KernelMinidump -Bytes (New-FakeMinidump -Drivers $drivers)
            $dump.Ok | Should Be $false
            $dump.Error | Should Be 'broken'
            $dump.Code | Should Be 0xD1                  # the stop code is still known
        }
        $bytes = New-FakeMinidump
        [Array]::Copy([BitConverter]::GetBytes([uint32]100000), 0, $bytes, 0x2034, 4)
        (Read-KernelMinidump -Bytes $bytes).Error | Should Be 'broken'
    }
}

Describe 'Minidump: the newest files in the folder' {
    $folder = Join-Path $script:TestTemp 'minidump'
    if (Test-Path $folder) { Remove-Item $folder -Recurse -Force }
    New-Item -ItemType Directory -Path $folder | Out-Null
    try {
        It 'the 3 newest are read; a broken one says so and does not stop the others' {
            $files = @(
                @{ Name = '111125-01.dmp'; Bytes = (New-FakeMinidump); Age = 4 }
                @{ Name = '111225-01.dmp'; Bytes = (New-FakeMinidump -Code 0x50 -Params @('FFFF0000DEAD0000', '0', 'FFFFF80520001234', '2')); Age = 3 }
                @{ Name = '111325-01.dmp'; Bytes = [byte[]](1..200 | ForEach-Object { 7 }); Age = 2 }
                @{ Name = '111425-01.dmp'; Bytes = (New-FakeMinidump); Age = 1 }
            )
            foreach ($f in $files) {
                $path = Join-Path $folder $f.Name
                [IO.File]::WriteAllBytes($path, $f.Bytes)
                (Get-Item $path).LastWriteTime = (Get-Date).AddDays(-$f.Age)
            }
            $result = @(Get-MinidumpCulprits -Folder $folder)
            $result.Count | Should Be 3
            "$($result[0].Code) $($result[0].Driver)" | Should Be '0x000000D1 nvlddmkm.sys'
            $result[1].Driver | Should BeNullOrEmpty
            $result[1].Reason | Should Be 'format'
            "$($result[2].Code) $($result[2].Driver)" | Should Be '0x00000050 tcpip.sys'
        }
        It 'no rights to read a dump (not run as administrator): "noAccess", no exception' {
            Mock Read-MinidumpBytes { throw (New-Object UnauthorizedAccessException "Access to the path 'C:\Windows\Minidump\x.dmp' is denied.") }
            $result = @(Get-MinidumpCulprits -Folder $folder)
            $result.Count | Should Be 3
            foreach ($r in $result) { "$($r.Driver)|$($r.Reason)" | Should Be '|noAccess' }
        }
        It 'a read error of another kind (file still being written, gone): "broken", no exception' {
            Mock Read-MinidumpBytes { throw (New-Object IO.IOException 'The process cannot access the file.') }
            @(Get-MinidumpCulprits -Folder $folder | ForEach-Object { $_.Reason }) -join ',' | Should Be 'broken,broken,broken'
        }
        It 'a file larger than a minidump can be is not read' {
            Mock Get-ChildItem { [pscustomobject]@{ FullName = 'x.dmp'; Length = 2GB; LastWriteTime = (Get-Date) } }
            Mock Read-MinidumpBytes { throw 'must not be read' }
            (Get-MinidumpCulprits -Folder $folder).Reason | Should Be 'tooLarge'
        }
        It 'Get-StabilityFacts: a failing dump read never fails the scan' {
            Mock Read-SystemEvents { @() }
            Mock Get-CrashDumpConfig { [pscustomobject]@{ Enabled = 3; Folder = 'C:\Windows\Minidump'; FolderExists = $true } }
            Mock Test-Path { $true }
            Mock Get-ChildItem { @([pscustomobject]@{ LastWriteTime = (Get-Date) }) }
            Mock Get-MinidumpCulprits { throw 'Access to the path is denied.' }
            $facts = Get-StabilityFacts
            $facts.DumpCount | Should Be 1
            $facts.DumpsError | Should BeNullOrEmpty
            $facts.DumpCulpritsError | Should Match 'denied'
            @($facts.DumpCulprits).Count | Should Be 0
        }
    }
    finally { Remove-Item $folder -Recurse -Force }
}

Describe 'Blue screen card: the likely driver' {
    It 'found: summary and details name the driver and say what it is' {
        $card = Get-BsodCard (New-BsodFacts -Dumps @(New-Dump 'nvlddmkm.sys'))
        $card.Severity | Should Be 'Critical'
        Get-ResultText $card 'summary' | Should Match '0x000000D1 DRIVER_IRQL_NOT_LESS_OR_EQUAL · likely nvlddmkm\.sys$'
        Get-ResultText $card 'details' | Should Match 'Likely cause: nvlddmkm\.sys - looks like the NVIDIA graphics card driver\.'
    }
    It 'in Ukrainian' {
        Set-Language -Code 'uk'
        try {
            $card = Get-BsodCard (New-BsodFacts -Dumps @(New-Dump 'nvlddmkm.sys'))
            Get-ResultText $card 'details' | Should Match 'Ймовірна причина: nvlddmkm\.sys — схоже на драйвер відеокарти NVIDIA\.'
            Get-ResultText $card 'summary' | Should Match 'ймовірно nvlddmkm\.sys$'
            $none = Get-BsodCard (New-BsodFacts)
            Get-ResultText $none 'details' | Should Match 'Драйвер визначити не вдалось: Windows не зберіг мінідамп цього збою\.'
        }
        finally { Set-Language -Code 'en' }
    }
    It 'the same driver in several dumps is said' {
        $card = Get-BsodCard (New-BsodFacts -Dumps @((New-Dump 'nvlddmkm.sys'), (New-Dump 'nvlddmkm.sys' -MinutesAfter -3000), (New-Dump 'tcpip.sys' -MinutesAfter -6000)))
        Get-ResultText $card 'details' | Should Match 'The same driver is named in 2 of the 3 newest dumps\.'
    }
    It 'plain words for common drivers; an unknown one is "a third-party driver"' {
        Get-DriverKind 'nvlddmkm.sys' | Should Be 'nvidia'
        Get-DriverKind 'amdkmdag.sys' | Should Be 'amd'
        Get-DriverKind 'igdkmdn64.sys' | Should Be 'intelGpu'
        Get-DriverKind 'dxgkrnl.sys' | Should Be 'graphics'
        Get-DriverKind 'ntoskrnl.exe' | Should Be 'kernel'
        Get-DriverKind 'Netwtw10.sys' | Should Be 'wifi'
        Get-DriverKind 'rt640x64.sys' | Should Be 'ethernet'
        Get-DriverKind 'tcpip.sys' | Should Be 'network'
        Get-DriverKind 'stornvme.sys' | Should Be 'storage'
        Get-DriverKind 'Ntfs.sys' | Should Be 'filesystem'
        Get-DriverKind 'WdFilter.sys' | Should Be 'defender'
        Get-DriverKind 'vgk.sys' | Should Be 'anticheat'
        Get-DriverKind 'somevendor64.sys' | Should Be 'other'
        foreach ($code in 'en', 'uk') {
            Set-Language -Code $code
            try {
                foreach ($kind in @($script:DriverKinds | ForEach-Object { $_[1] }) + 'other') { $script:Strings.ContainsKey("stab.driverKind.$kind") | Should Be $true }
                foreach ($reason in $script:CulpritReasons) { $script:Strings.ContainsKey("stab.culpritReason.$reason") | Should Be $true }
            }
            finally { Set-Language -Code 'en' }
        }
    }
    It 'the dump of the latest blue screen: same restart first, else the same stop code, else none' {
        $facts = New-BsodFacts -Dumps @((New-Dump 'tcpip.sys' -Code '0x00000050' -MinutesAfter -9000), (New-Dump 'nvlddmkm.sys' -Code '0x000000D1' -MinutesAfter 5))
        (Get-BsodCulprit -Facts $facts -Bsod $facts.BugChecks[0]).Driver | Should Be 'nvlddmkm.sys'
        $facts = New-BsodFacts -Dumps @(New-Dump 'nvlddmkm.sys' -Code '0x000000D1' -MinutesAfter -9000)
        (Get-BsodCulprit -Facts $facts -Bsod $facts.BugChecks[0]).Driver | Should Be 'nvlddmkm.sys'
        $facts = New-BsodFacts -Dumps @(New-Dump 'tcpip.sys' -Code '0x00000050' -MinutesAfter -9000)
        $other = Get-BsodCulprit -Facts $facts -Bsod $facts.BugChecks[0]
        $other.Driver | Should BeNullOrEmpty
        $other.Reason | Should Be 'noMatch'
    }
    $notFound = @(
        @{ Name = 'no minidump at all';               Facts = { New-BsodFacts };                                                            Text = 'Windows kept no minidump of this crash' }
        @{ Name = 'no rights to read it';             Facts = { New-BsodFacts -Dumps @(New-Dump $null -Reason 'noAccess') };                 Text = 'needs Administrator rights' }
        @{ Name = 'a damaged dump';                   Facts = { New-BsodFacts -Dumps @(New-Dump $null -Reason 'broken') };                   Text = 'damaged or incomplete' }
        @{ Name = 'an unknown format';                Facts = { New-BsodFacts -Dumps @(New-Dump $null -Reason 'format') };                   Text = 'format PC Scanner does not know' }
        @{ Name = 'the stop code names hardware';     Facts = { New-BsodFacts -Code '0x00000124' -Dumps @(New-Dump $null -Code '0x00000124' -Reason 'hardware') }; Text = 'hardware error' }
        @{ Name = 'the collector failed';             Facts = { New-BsodFacts -CulpritsError 'Access denied' };                            Text = 'damaged or incomplete' }
        @{ Name = 'an unknown reason from the facts'; Facts = { New-BsodFacts -Dumps @(New-Dump $null -Reason 'x''; Remove-Item C:\') };   Text = 'damaged or incomplete' }
        @{ Name = 'a driver name that is not a file name'; Facts = { New-BsodFacts -Dumps @(New-Dump "a'; Remove-Item C:\ #.sys") };      Text = 'damaged or incomplete' }
    )
    foreach ($c in $notFound) {
        It "not determined ($($c.Name)): the card says so honestly and keeps its stop code" {
            $card = Get-BsodCard (& $c.Facts)
            $card.Severity | Should Be 'Critical'
            # no driver name; without the dump only the kind of cause (0xD1 = a driver, 0x124 = hardware)
            Get-ResultText $card 'summary' | Should Match '· (looks like a driver|looks like hardware)$'
            Get-ResultText $card 'summary' | Should Match ' · 0x0000[0-9A-F]{4} '
            $details = Get-ResultText $card 'details'
            $details | Should Match ([regex]::Escape('The driver could not be determined: '))
            $details | Should Match ([regex]::Escape($c.Text))
            $details | Should Not Match 'Likely cause:'
        }
    }
    It 'facts from before this version (no DumpCulprits at all): "not determined", no error' {
        $card = Get-BsodCard (New-StabilityFacts -BsodDaysAgo @(3))
        Get-ResultText $card 'details' | Should Match 'The driver could not be determined: Windows kept no minidump'
    }
    It 'no blue screen: no driver line' {
        $card = Get-BsodCard (New-BsodFacts -Dumps @(New-Dump 'nvlddmkm.sys'))
        $ok = Get-Card (ConvertTo-StabilityResults -Facts (New-StabilityFacts)) 'stab-1-bsod'
        Get-ResultText $ok 'details' | Should Not Match 'Likely cause|could not be determined'
    }
    It 'no card text shows a path' {
        foreach ($facts in @((New-BsodFacts -Dumps @(New-Dump 'nvlddmkm.sys')), (New-BsodFacts -Dumps @(New-Dump $null -Reason 'noAccess')))) {
            $card = Get-BsodCard $facts
            foreach ($part in 'title', 'summary', 'details', 'why') { Get-ResultText $card $part | Should Not Match '[A-Za-z]:\\|\\SystemRoot' }
        }
    }
}
