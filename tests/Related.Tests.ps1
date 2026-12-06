. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
. (Join-Path $script:RepoRoot 'src\checks\Hardware.Collect.ps1')

# One fault, one penalty: cards that EXACTLY point to the same root cause cost points once (the most serious card),
# the others stay visible with their buttons, marked related. Different faults, or no key to match = counted as before.

$script:T0 = $script:FixedNow.AddDays(-2)          # one crash moment used by several checks
function Ev { param([hashtable]$Item) [pscustomobject]$Item }
function Card { param([string]$Id, [string]$Check, [string]$Severity, [string]$Key, [object[]]$Evidence)
    New-ScanResult -Id $Id -CheckId $Check -Severity $Severity -TextKey $Key -Evidence $Evidence }
function Score { param([object[]]$Results) Get-HealthScore -Results $Results }

# ---------- real cards built by the checks (not hand-made) ----------
function New-HwFacts { param([object[]]$Whea = @(), [object[]]$DiskEvents = @(), $MemoryTest = $null, [object[]]$Usb = @(), [object[]]$Adapters = @(), $DiskSmart = $null)
    [pscustomobject]@{
        Days = 30; Now = $script:FixedNow; Whea = $Whea; DiskEvents = $DiskEvents; MemoryTest = $MemoryTest; Throttle = @()
        Clock = [pscustomobject]@{ BaseMHz = 2400; MHz = 2400; LoadPercent = 10; OnBattery = $false }
        Bios = [pscustomobject]@{ ReleaseDate = $script:FixedNow.AddDays(-365); Version = '1'; Maker = 'Contoso' }
        Display = [pscustomobject]@{ Adapters = $(if ($Adapters.Count) { $Adapters } else { @([pscustomobject]@{ Name = 'GPU'; Basic = $false; Code = 0; Key = 'drv-gpu' }) }); Monitors = @() }
        Usb = $Usb; Errors = @{}; Wakes = @($script:FixedNow.AddDays(-20)); DiskSmart = $DiskSmart
    }
}
function Get-HwCards { param($Facts) @(ConvertTo-HardwareResults -Facts $Facts) }
function New-StabFacts { param([object[]]$Bsods = @(), [object[]]$Dumps = @(), $DumpRecent = $null, $DiskSmart = $null)
    $f = New-StabilityFacts
    $f.BugChecks = @($Bsods)
    $f.DumpCount = @($Dumps).Count
    $f.DumpNewest = $(if (@($Dumps).Count) { @($Dumps | Sort-Object Time -Descending)[0].Time } else { $null })
    $f | Add-Member -NotePropertyName DumpCulprits -NotePropertyValue @($Dumps) -Force
    $f | Add-Member -NotePropertyName DumpRecentCount -NotePropertyValue $(if ($null -ne $DumpRecent) { $DumpRecent } else { @($Dumps).Count }) -Force
    $f | Add-Member -NotePropertyName DiskSmart -NotePropertyValue $DiskSmart -Force
    $f
}
function Bsod { param([datetime]$Time, [string]$Code) [pscustomobject]@{ Time = $Time; Code = $Code; Params = @() } }
function Dump { param([datetime]$Time, [string]$Code) [pscustomobject]@{ Time = $Time; Code = $Code; Driver = $null; Reason = 'noMatch' } }
function Get-StabCards { param($Facts) @(ConvertTo-StabilityResults -Facts $Facts | Where-Object { $_.Id -in 'stab-1-bsod', 'stab-3-dumps' }) }

Describe 'Related: the rules' {
    It 'a card without evidence is never related, even next to the same fault' {
        $a = Card 'a' 'disk' 'Critical' 'diskHealthBad' @((Ev @{ Type = 'disk'; Disk = '0' }))
        $b = Card 'b' 'hardware' 'Critical' 'hwDiskErrors' @()
        (Get-RelatedFindings -Results @($a, $b)).Count | Should Be 0
        Score @($a, $b) | Should Be 70
    }
    It 'a card with one item that has no key keeps its penalty' {
        $a = Card 'a' 'disk' 'Critical' 'diskHealthBad' @((Ev @{ Type = 'disk'; Disk = '0' }))
        $b = Card 'b' 'hardware' 'Critical' 'hwDiskErrors' @((Ev @{ Type = 'disk'; Disk = '0' }), (Ev @{ Type = 'self' }))
        (Get-RelatedFindings -Results @($a, $b)).Count | Should Be 0
    }
    It 'OK / Info cards never take part, and the related card stays in the list with its buttons' {
        $a = Card 'a' 'printers' 'Critical' 'prnSpoolerStopped' @((Ev @{ Type = 'service'; Name = 'Spooler' }))
        $b = Card 'b' 'hygiene' 'Warning' 'hygServicesStopped' @((Ev @{ Type = 'service'; Name = 'spooler' }))
        $results = @(Set-RelatedFindings -Results @($a, $b))
        $results.Count | Should Be 2
        $results[1].RelatedTo | Should Be 'a'
        $results[0].RelatedTo | Should BeNullOrEmpty
        $results[1].Severity | Should Be 'Warning'          # severity shown as the check said
    }
    It 'the related card says so, in both languages' {
        Get-Text -Key 'card.related.note' | Should Match 'counted once'
        Set-Language -Code 'uk'
        try { Get-Text -Key 'card.related.note' | Should Match 'один раз' } finally { Set-Language -Code 'en' }
    }
}

Describe 'Cluster 1: dying disk (SMART + hw-2 + disk blue screen + its dump) = one penalty' {
    $smart = @([pscustomobject]@{ Target = 'disk 0'; Drives = @('C:'); Health = 'Unhealthy'; ReadErrors = 12; WriteErrors = 0 })
    $diskFacts = New-DiskFacts -FreeGB 100 -SizeGB 476; $diskFacts.Physical[0].Health = 'Unhealthy'
    $diskCard = Get-Card @(ConvertTo-DiskResults -Facts $diskFacts) 'disk-health-0'
    $hw2 = Get-Card (Get-HwCards (New-HwFacts -DiskSmart $smart -DiskEvents @(
                [pscustomobject]@{ Time = $script:T0; Id = 7; Source = 'disk'; Target = 'disk 0' }
                [pscustomobject]@{ Time = $script:T0; Id = 55; Source = 'ntfs'; Target = 'C:' }))) 'hw-2-disk'
    $stab = Get-StabCards (New-StabFacts -Bsods @((Bsod $script:T0 '0x0000007a')) -Dumps @((Dump $script:T0.AddMinutes(1) '0x0000007A')) -DiskSmart $smart)
    $all = @($diskCard) + @($hw2) + $stab

    It 'four cards, every one still shown' {
        $all.Count | Should Be 4
        @($all | Where-Object { $_.Severity -in 'Critical', 'Warning' }).Count | Should Be 4
    }
    It 'the disk is penalised once: three are related to the first card' {
        $related = Get-RelatedFindings -Results $all
        $related.Count | Should Be 3
        Score $all | Should Be 85
    }
    It 'an NTFS event on "C:" is matched to disk 0 through its drive letter' {
        @($hw2.Evidence | ForEach-Object Disk) -join ',' | Should Be '0,0'
    }
    It 'TWO different disks failing = two penalties' {
        $f2 = New-DiskFacts -FreeGB 100 -SizeGB 476; $f2.Physical[0].Health = 'Unhealthy'; $f2.Physical[0].Id = '1'
        $disk1 = Get-Card @(ConvertTo-DiskResults -Facts $f2) 'disk-health-1'
        $hw2only0 = Get-Card (Get-HwCards (New-HwFacts -DiskSmart $smart -DiskEvents @([pscustomobject]@{ Time = $script:T0; Id = 7; Source = 'disk'; Target = 'disk 0' }))) 'hw-2-disk'
        $results = @($diskCard, $disk1, $hw2only0)
        (Get-RelatedFindings -Results $results).Count | Should Be 1        # hw-2 about disk 0 = disk 0's card
        Score $results | Should Be 70
    }
    It 'a storage blue screen on a PC with TWO disks names no disk: counted on its own' {
        $two = @($smart[0], [pscustomobject]@{ Target = 'disk 1'; Drives = @('D:'); Health = 'Healthy'; ReadErrors = 0; WriteErrors = 0 })
        $bsod = Get-Card (Get-StabCards (New-StabFacts -Bsods @((Bsod $script:T0 '0x0000007a')) -DiskSmart $two)) 'stab-1-bsod'
        (Get-RelatedFindings -Results @($diskCard, $bsod)).Count | Should Be 0
        Score @($diskCard, $bsod) | Should Be 70
    }
    It 'an event about an unknown drive letter (no disk known for it) keeps hw-2 counted' {
        $hwX = Get-Card (Get-HwCards (New-HwFacts -DiskSmart $smart -DiskEvents @([pscustomobject]@{ Time = $script:T0; Id = 7; Source = 'disk'; Target = 'disk 0' }
                    [pscustomobject]@{ Time = $script:T0; Id = 55; Source = 'ntfs'; Target = 'E:' }))) 'hw-2-disk'
        (Get-RelatedFindings -Results @($diskCard, $hwX)).Count | Should Be 0
    }
}

Describe 'Cluster 2: WHEA fatal error + hardware blue screen + its dump = one penalty' {
    $whea = @([pscustomobject]@{ Time = $script:T0.AddMinutes(2); Id = 18 })
    $hw1 = Get-Card (Get-HwCards (New-HwFacts -Whea $whea)) 'hw-1-whea'
    $stab = Get-StabCards (New-StabFacts -Bsods @((Bsod $script:T0 '0x00000124')) -Dumps @((Dump $script:T0.AddMinutes(1) '0x00000124')))
    $all = @($hw1) + $stab
    It 'one penalty for the three cards' {
        $hw1.Severity | Should Be 'Critical'
        (Get-RelatedFindings -Results $all).Count | Should Be 2
        Score $all | Should Be 85
    }
    It 'a blue screen with another stop code at another time = its own penalty' {
        $other = Get-StabCards (New-StabFacts -Bsods @((Bsod $script:T0.AddDays(-3) '0x000000d1')))
        $results = @($hw1) + $other
        (Get-RelatedFindings -Results $results).Count | Should Be 0
        Score $results | Should Be 70
    }
    It 'a hardware blue screen hours away from the WHEA error is not matched' {
        $far = Get-StabCards (New-StabFacts -Bsods @((Bsod $script:T0.AddHours(-6) '0x00000124')))
        (Get-RelatedFindings -Results (@($hw1) + $far)).Count | Should Be 0
    }
}

Describe 'Cluster 3: Print Spooler / audio service stopped, flagged again by Hygiene = one penalty' {
    $printer = Get-Card @(ConvertTo-PrinterResults -Facts ([pscustomobject]@{
                Service = [pscustomobject]@{ Status = 'Stopped'; StartType = 'Automatic' }; ServiceError = $null
                Printers = @([pscustomobject]@{ Name = 'Office printer'; IsVirtual = $false; IsDefault = $true; Status = 'Normal'; Offline = $false }); Jobs = @() })) 'prn-1-spooler'
    function New-HygFacts { param([object[]]$Stopped)
        [pscustomobject]@{ Errors = @{}; Services = [pscustomobject]@{ Stopped = $Stopped; NormalCount = 0 }; Gpo = $null; Mdm = $null; Certs = $null } }
    It 'spooler: printers card + hygiene card about the same service = one penalty' {
        $hyg = Get-Card @(ConvertTo-HygieneResults -Facts (New-HygFacts @([pscustomobject]@{ Name = 'Spooler'; DisplayName = 'Print Spooler'; ExitCode = 0 }))) 'hyg-1-services'
        $printer.Severity | Should Be 'Critical'
        (Get-RelatedFindings -Results @($printer, $hyg))['hyg-1-services'] | Should Be 'prn-1-spooler'
        Score @($printer, $hyg) | Should Be 85
    }
    It 'hygiene lists the spooler AND another stopped service = still counted (another problem on it)' {
        $hyg = Get-Card @(ConvertTo-HygieneResults -Facts (New-HygFacts @(
                    [pscustomobject]@{ Name = 'Spooler'; DisplayName = 'Print Spooler'; ExitCode = 0 }
                    [pscustomobject]@{ Name = 'ContosoVpn'; DisplayName = 'Contoso VPN'; ExitCode = 1067 }))) 'hyg-1-services'
        (Get-RelatedFindings -Results @($printer, $hyg)).Count | Should Be 0
        Score @($printer, $hyg) | Should Be 81
    }
    It 'audio: Windows Audio stopped on the audio card and on hygiene = one penalty' {
        $audio = Card 'aud-1-services' 'audio' 'Critical' 'audServicesStopped' @((Ev @{ Type = 'service'; Name = 'Audiosrv' }))
        $hyg = Get-Card @(ConvertTo-HygieneResults -Facts (New-HygFacts @([pscustomobject]@{ Name = 'Audiosrv'; DisplayName = 'Windows Audio'; ExitCode = 0 }))) 'hyg-1-services'
        Score @($audio, $hyg) | Should Be 85
    }
    It 'different services (spooler on one card, VPN on the other) = two penalties' {
        $hyg = Get-Card @(ConvertTo-HygieneResults -Facts (New-HygFacts @([pscustomobject]@{ Name = 'ContosoVpn'; DisplayName = 'Contoso VPN'; ExitCode = 1 }))) 'hyg-1-services'
        Score @($printer, $hyg) | Should Be 81
    }
}

Describe 'Cluster 4: USB / display device on a Hardware card, flagged again by Drivers = one penalty' {
    $usbId = 'USB\VID_1234&PID_5678\0001'
    $gpuId = 'PCI\VEN_10DE&DEV_1C8D\4&1'
    $drivers = @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = @(
                    [pscustomobject]@{ Name = 'USB Hub'; Class = 'USB'; Code = 43; DeviceId = $usbId; Present = $true }
                    [pscustomobject]@{ Name = 'NVIDIA GPU'; Class = 'Display'; Code = 43; DeviceId = $gpuId; Present = $true }) }))
    It 'the Hardware collector key equals the Drivers card id (same hash, never the ID itself)' {
        Get-DeviceKey -DeviceId $usbId | Should Be (Get-DeviceCardId -DeviceId $usbId)
        Get-DeviceKey -DeviceId $usbId | Should Not Match 'VID_'
    }
    It 'USB device on hw-7 and on its Drivers card = one penalty' {
        $hw7 = Get-Card (Get-HwCards (New-HwFacts -Usb @([pscustomobject]@{ Name = 'USB Hub'; Class = 'USB'; Code = 43; Key = (Get-DeviceKey $usbId) }))) 'hw-7-usb'
        $drvUsb = @($drivers | Where-Object { $_.TextArgs.name -eq 'USB Hub' })[0]
        (Get-RelatedFindings -Results @($drvUsb, $hw7))['hw-7-usb'] | Should Be $drvUsb.Id
        Score @($drvUsb, $hw7) | Should Be 96
    }
    It 'graphics adapter with an error on hw-6 and on its Drivers card (Critical) = one penalty' {
        $hw6 = Get-Card (Get-HwCards (New-HwFacts -Adapters @([pscustomobject]@{ Name = 'NVIDIA GPU'; Basic = $false; Code = 43; Key = (Get-DeviceKey $gpuId) }))) 'hw-6-display'
        $drvGpu = @($drivers | Where-Object { $_.TextArgs.name -eq 'NVIDIA GPU' })[0]
        $drvGpu.Severity | Should Be 'Critical'
        Score @($drvGpu, $hw6) | Should Be 85
    }
    It 'two different devices (hw-7 about another USB device) = two penalties' {
        $hw7 = Get-Card (Get-HwCards (New-HwFacts -Usb @([pscustomobject]@{ Name = 'Webcam'; Class = 'USB'; Code = 43; Key = (Get-DeviceKey 'USB\VID_9999&PID_0001\X') }))) 'hw-7-usb'
        $drvUsb = @($drivers | Where-Object { $_.TextArgs.name -eq 'USB Hub' })[0]
        Score @($drvUsb, $hw7) | Should Be 92
    }
    It 'a device without a key (older facts) is never matched' {
        $hw7 = Get-Card (Get-HwCards (New-HwFacts -Usb @([pscustomobject]@{ Name = 'USB Hub'; Class = 'USB'; Code = 43 }))) 'hw-7-usb'
        $drvUsb = @($drivers | Where-Object { $_.TextArgs.name -eq 'USB Hub' })[0]
        (Get-RelatedFindings -Results @($drvUsb, $hw7)).Count | Should Be 0
    }
}

Describe 'Cluster 5: memory - WHEA memory errors and the memory test about the same fault = one penalty' {
    $burst47 = @(0..5 | ForEach-Object { [pscustomobject]@{ Time = $script:T0.AddMinutes($_); Id = 47 } })
    It 'memory errors since the last test: hw-1 (burst) + hw-3 "test advised" are the same events = one penalty' {
        $cards = Get-HwCards (New-HwFacts -Whea $burst47)
        $hw1 = Get-Card $cards 'hw-1-whea'; $hw3 = Get-Card $cards 'hw-3-memory'
        $hw1.Severity | Should Be 'Warning'; $hw3.Severity | Should Be 'Warning'
        (Get-RelatedFindings -Results @($hw1, $hw3)).Count | Should Be 1
        Score @($hw1, $hw3) | Should Be 96
    }
    It 'memory errors, then a failed memory test that confirms them = one penalty' {
        $test = [pscustomobject]@{ Time = $script:T0.AddDays(1); Id = 1101; Errors = $true }
        $cards = Get-HwCards (New-HwFacts -Whea $burst47 -MemoryTest $test)
        $hw1 = Get-Card $cards 'hw-1-whea'; $hw3 = Get-Card $cards 'hw-3-memory'
        $hw3.Severity | Should Be 'Critical'
        (Get-RelatedFindings -Results @($hw1, $hw3))['hw-1-whea'] | Should Be 'hw-3-memory'
        Score @($hw1, $hw3) | Should Be 85
    }
    It 'memory errors AFTER the failed test (a new fault since) = two penalties' {
        $test = [pscustomobject]@{ Time = $script:T0.AddDays(-3); Id = 1101; Errors = $true }
        $cards = Get-HwCards (New-HwFacts -Whea $burst47 -MemoryTest $test)
        $results = @((Get-Card $cards 'hw-1-whea'), (Get-Card $cards 'hw-3-memory'))
        (Get-RelatedFindings -Results $results).Count | Should Be 0
        Score $results | Should Be 81
    }
}

Describe 'Cluster 6: blue screen card + dump card of the SAME crash = counted once' {
    It 'one crash, its dump = one penalty' {
        $cards = Get-StabCards (New-StabFacts -Bsods @((Bsod $script:T0 '0x0000003b')) -Dumps @((Dump $script:T0.AddMinutes(1) '0x0000003B')))
        $cards.Count | Should Be 2
        (Get-RelatedFindings -Results $cards)['stab-3-dumps'] | Should Be 'stab-1-bsod'
        Score $cards | Should Be 85
    }
    It 'a dump of a different crash (other stop code) = its own penalty' {
        $cards = Get-StabCards (New-StabFacts -Bsods @((Bsod $script:T0 '0x0000003b')) -Dumps @((Dump $script:T0.AddMinutes(1) '0x000000D1')))
        (Get-RelatedFindings -Results $cards).Count | Should Be 0
        Score $cards | Should Be 81
    }
    It 'a dump at another time (independent crash, no event) = its own penalty' {
        $cards = Get-StabCards (New-StabFacts -Bsods @((Bsod $script:T0 '0x0000003b')) -Dumps @((Dump $script:T0.AddDays(-4) '0x0000003B')))
        Score $cards | Should Be 81
    }
    It 'more dumps in the period than were read = cannot be matched, counted' {
        $cards = Get-StabCards (New-StabFacts -Bsods @((Bsod $script:T0 '0x0000003b')) -Dumps @((Dump $script:T0.AddMinutes(1) '0x0000003B')) -DumpRecent 5)
        (Get-RelatedFindings -Results $cards).Count | Should Be 0
    }
}

Describe 'Related: real separate problems are never hidden' {
    It 'a full scan of unrelated problems keeps every penalty' {
        $results = @(
            (Card 'a' 'disk' 'Critical' 'diskHealthBad' @((Ev @{ Type = 'disk'; Disk = '0' })))
            (Card 'b' 'printers' 'Critical' 'prnSpoolerStopped' @((Ev @{ Type = 'service'; Name = 'Spooler' })))
            (Card 'c' 'stability' 'Critical' 'stabBsod' @((Ev @{ Type = 'crash'; Time = $script:T0; Code = '0x0000003b'; Family = 'driver'; Disk = $null })))
            (Card 'd' 'drivers' 'Warning' 'drvProblem' @((Ev @{ Type = 'device'; Key = 'drv-aaaa' })))
            (Card 'e' 'hardware' 'Warning' 'hwUsbErrors' @((Ev @{ Type = 'device'; Key = 'drv-bbbb' })))
            (Card 'f' 'security' 'Critical' 'secUacOff' @())
        )
        (Get-RelatedFindings -Results $results).Count | Should Be 0
        Score $results | Should Be 32
    }
    It 'the counter numbers in the header still count every card (only the score is deduplicated)' {
        $a = Card 'a' 'printers' 'Critical' 'prnSpoolerStopped' @((Ev @{ Type = 'service'; Name = 'Spooler' }))
        $b = Card 'b' 'hygiene' 'Warning' 'hygServicesStopped' @((Ev @{ Type = 'service'; Name = 'Spooler' }))
        @(@($a, $b) | Where-Object Severity -eq 'Warning').Count | Should Be 1
        Score @($a, $b) | Should Be 85
    }
}
