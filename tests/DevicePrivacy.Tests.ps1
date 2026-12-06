. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

# A driver for the device with an error (1.2, item 2), H - privacy: a device's Hardware IDs, Compatible IDs and full
# Device ID (its instance part is a USB device's serial number) stay in memory. They never reach the "Copy for ticket"
# text, the HTML report, the guardian's state file / notification, the fix's dialog, step, report or log line.

$script:SerialId = 'USB\VID_0781&PID_5567\4C530001090625117214'          # a USB stick: the instance part is its serial number
$script:ReaderId = 'PCI\VEN_10EC&DEV_525A&SUBSYS_08551028&REV_01\4&2B8260C2&0&00E5'

Describe 'Device privacy (H): a device without a name is never named by its full Device ID' {
    It 'its own name when it has one; else its Device ID without the instance part' {
        Get-DeviceShownName -Device ([pscustomobject]@{ Name = 'Realtek PCIE CardReader'; DeviceId = $script:ReaderId }) | Should Be 'Realtek PCIE CardReader'
        Get-DeviceShownName -Device ([pscustomobject]@{ Name = $script:SerialId; DeviceId = $script:SerialId }) | Should Be 'USB\VID_0781&PID_5567\*'
        Get-DeviceShownName -Device ([pscustomobject]@{ Name = ''; DeviceId = $script:SerialId }) | Should Be 'USB\VID_0781&PID_5567\*'
        Get-DeviceShownName -Device ([pscustomobject]@{ Name = '  '; DeviceId = $script:SerialId }) | Should Be 'USB\VID_0781&PID_5567\*'
    }
    It 'the device card and the "disabled" list: no serial number' {
        $facts = [pscustomobject]@{ Devices = @(
                [pscustomobject]@{ Name = $script:SerialId; Class = 'DiskDrive'; Code = 10; DeviceId = $script:SerialId; Present = $true },
                [pscustomobject]@{ Name = 'USB\VID_1234&PID_0001\SERIAL0099'; Class = 'USB'; Code = 22; DeviceId = 'USB\VID_1234&PID_0001\SERIAL0099'; Present = $true }) }
        $results = @(ConvertTo-DriverResults -Facts $facts)
        $all = ($results | ForEach-Object { foreach ($field in 'title', 'summary', 'details') { Get-ResultText -Result $_ -Field $field } }) -join ' '
        $all | Should Not Match '4C530001090625117214|SERIAL0099'
        $all | Should Match 'VID_0781&PID_5567'          # still tells which device it is
        @($results | Where-Object { $_.Id -eq 'drv-disabled' })[0].TextArgs.list | Should Be 'USB\VID_1234&PID_0001\*'
    }
    It 'the guardian: the finding (its notification and state file) has no serial number' {
        $facts = [pscustomobject]@{ ReadAt = (Get-Date); Volumes = $null; VolumesError = 'x'; Disks = $null; DisksError = 'x'; Smart = @(); SmartError = $null
            Devices = , @([pscustomobject]@{ Name = $script:SerialId; Class = 'DiskDrive'; Code = 10; DeviceId = $script:SerialId; Present = $true })
            DevicesError = $null; Whea = $null; WheaError = 'x' }
        $findings = @((ConvertTo-GuardianEmergencySignals -Facts $facts -Config (Get-GuardianConfig)).Findings)
        $findings.Count | Should Be 1
        $findings[0].Args.name | Should Be 'USB\VID_0781&PID_5567\*'
        ($findings[0] | ConvertTo-Json -Depth 5 -Compress) | Should Not Match '4C530001090625117214'
        $findings[0].Key | Should Be ('device:' + (Get-DeviceCardId -DeviceId $script:SerialId))          # a hash, never the ID
    }
}

Describe 'Device privacy (H): the whole device driver flow - ticket, report, dialog, step, report line' {
    $readerCard = Get-DeviceCardId -DeviceId $script:ReaderId
    $offer = [pscustomobject]@{ Id = '11111111-2222-3333-4444-555555555555'; Title = 'Realtek Semiconductor Corp. - Extension - 10.0.22000.21355'; Model = 'Realtek Card Reader'
        Manufacturer = 'Realtek'; Provider = 'Realtek'; Class = 'Extension'; HardwareId = 'PCI\VEN_10EC&DEV_525A&SUBSYS_08551028'; Version = '10.0.22000.21355'; Date = (Get-Date '2024-05-02')
        Current = [pscustomobject]@{ DeviceId = $script:ReaderId; Name = 'Realtek PCIE CardReader'; HardwareId = 'PCI\VEN_10EC&DEV_525A&SUBSYS_08551028&REV_01'; Version = '10.0.1'; Date = (Get-Date '2021-01-01') }
        ForDevices = @([pscustomobject]@{ CardId = $readerCard; Match = 'exact' }) }
    $stepFacts = [pscustomobject]@{ Online = $true; Error = $null; ResultCode = 2; InstalledError = $null; DevicesError = $null; Updates = @($offer) }
    $results = @(ConvertTo-DriverResults -Facts ([pscustomobject]@{ Devices = @([pscustomobject]@{ Name = 'Realtek PCIE CardReader'; Class = 'MTD'; Code = 28; DeviceId = $script:ReaderId; Present = $true }) })) +
        @(ConvertTo-DriverUpdateResults -Facts $stepFacts)
    foreach ($r in $results) { $r | Add-Member -NotePropertyName ProducedBy -NotePropertyValue $r.CheckId -Force; $r.Source = 'Live' }
    $saved = @{ Last = $script:LastScan; Info = $script:SystemInfo; Step = $script:DriverStep; Facts = $script:CheckFacts; History = $script:FixHistory.Count; Demo = $script:DemoMode }
    $script:DemoMode = $false
    $script:LastScan = [pscustomobject]@{ Mode = 'Full'; Started = $script:FixedNow; Finished = $script:FixedNow; Results = $results; Profile = 'work'; Context = [pscustomobject]@{ Source = 'Local' } }
    $script:SystemInfo = [pscustomobject]@{ Computer = $null; Windows = $null; Network = $null; Battery = $null; disks = @() }
    $script:DriverStep = @{ State = 'done' }
    $script:CheckFacts = @{ driverupdates = $stepFacts }
    # what the install left: the step's command and its output, as the fix history keeps them
    $steps = @(Get-DeviceDriverSteps -Chosen @($offer.Id) -CardId $readerCard -Install (Get-DeviceDriverInstallOffers -CardId $readerCard -Code 28 -Facts $stepFacts))
    $command = Get-FixCommandText -Steps $steps
    $script:FixHistory.Add([pscustomobject]@{ Time = $script:FixedNow; FixId = 'installDeviceDriver'; Command = $command; ExitCode = '0'; Outcome = 'fixed'; ResultId = $readerCard
            Reason = $null; Recheck = 'drivers 1/1 OK'; Output = 'Installed: Realtek Semiconductor Corp. - Extension - 10.0.22000.21355'; RecheckCheckId = 'drivers'; RecheckTotal = 1; RecheckOk = 1; Target = $null })
    $ids = 'VEN_10EC|DEV_525A|SUBSYS_|2B8260C2'
    try {
        It 'the card on screen says what is offered and how to install it - by name, not by ID' {
            $line = Get-DeviceDriverOfferText -CardId $readerCard
            $line | Should Match 'Realtek Card Reader'
            $line | Should Not Match $ids
        }
        It '"Copy for ticket": no Hardware ID, no Device ID, in both languages' {
            foreach ($code in 'en', 'uk') {
                Set-Language -Code $code
                try { Get-TicketSummary | Should Not Match $ids }
                finally { Set-Language -Code 'en' }
            }
        }
        It 'the HTML report: no Hardware ID, no Device ID - also from the driver update card or the fix history' {
            foreach ($code in 'en', 'uk') {
                $html = New-HtmlReport -Language $code
                $html | Should Match 'Realtek'
                $html | Should Not Match $ids
            }
        }
        It 'the dialog, the step and its command: an update id and the card''s hash only' {
            $choice = Get-DeviceDriverChoice -Context @{ ResultId = $readerCard }
            ($choice | ConvertTo-Json -Depth 5 -Compress) | Should Not Match $ids
            $command | Should Match "^Install-DeviceDriver -CardId '$readerCard' -UpdateId '11111111-2222-3333-4444-555555555555'$"
        }
        It 'the report after it and its log line: names and codes only' {
            $context = @{ ResultId = $readerCard; Chosen = @($offer.Id); DriverNames = @{ $offer.Id = 'Realtek Card Reader' }; DeviceDisplay = $false
                Run = [pscustomobject]@{ Steps = @([pscustomobject]@{ Item = $offer.Id; Error = $null; TimedOut = $false; Skipped = $false; Data = @{ Installed = $true; RebootRequired = $false; Title = $offer.Title } }) } }
            $summary = Get-DeviceDriverInstallSummary -Context $context -Results @()
            ($summary | ConvertTo-Json -Depth 5 -Compress) | Should Not Match $ids
            (Get-Text -Key $summary.Key -Arguments $summary.Arguments) | Should Not Match $ids
        }
        It 'the facts of the Drivers step keep no device''s own IDs from the matching: only the card''s hash and the match' {
            @($offer.ForDevices[0].PSObject.Properties.Name | Sort-Object) -join ',' | Should Be 'CardId,Match'
        }
    }
    finally {
        $script:LastScan = $saved.Last; $script:SystemInfo = $saved.Info; $script:DriverStep = $saved.Step; $script:CheckFacts = $saved.Facts; $script:DemoMode = $saved.Demo
        while ($script:FixHistory.Count -gt $saved.History) { $script:FixHistory.RemoveAt($script:FixHistory.Count - 1) }
    }
}
