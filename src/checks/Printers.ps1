<#
    REAL check: Printers. Read-only. Facts: Get-PrinterFacts (Printers.Collect.ps1).
    Built-in software printers (Print to PDF, XPS, OneNote, Fax) do not count as printers.
      prn-1-spooler    Print Spooler: Critical if it is NOT disabled but does not run while real printers are
                       installed (crashed / does not start); Warning if only the built-in ones exist (Print to PDF
                       stops working). Disabled (startup type Disabled) = Warning at most: often done on purpose
                       against PrintNightmare, or nobody prints - may be accepted as "my setting".
                       OK when there are no printers at all (switched off on purpose is fine)
      prn-2-printers   "No printers" (OK), list with status (OK). The default printer:
                         in an ERROR state (paper jam, no paper / toner, door open, error ...) = Warning, may be
                         accepted as "my setting"
                         only OFFLINE - switched off / not connected / not reachable (Offline, WorkOffline,
                         NotAvailable, ServerUnknown), its driver installed (Windows lists it) = Info "prnDefaultOffline",
                         no points, may be "my setting": a printer that is off is not a fault (calibrated from a real
                         user). thresholds.json printers.offlineWarningHome / offlineWarningWork = 1 rates it Warning
                         again for that profile. A document waiting for it is still caught by prn-3 (the printer is
                         then being used and does not print).
                       Away from the office (a domain PC on no domain network) a NETWORK default printer that is
                       offline = Info: it is in the office
      prn-3-jobs       jobs with an error status or older than printers.stuckJobMinutes (60) = Warning
                       (only when the spooler runs - otherwise Windows cannot list jobs); away from the office and
                       only for network printers = Info: they print when the PC is back on that network
#>

# From src\config\thresholds.json (section "printers").
$script:PrinterLimits = @{
    StuckJobMinutes = Get-Threshold 'printers.stuckJobMinutes'
    # an offline default printer rated Warning (1) or Info (0, the default) - per profile
    OfflineWarningHome = Get-Threshold 'printers.offlineWarningHome'
    OfflineWarningWork = Get-Threshold 'printers.offlineWarningWork'
}

$script:PrinterCommands = @{
    Spooler  = 'Get-Service -Name Spooler | Select-Object Status, StartType'
    Printers = 'Get-Printer | Select-Object Name, PrinterStatus, PortName, DriverName; Get-CimInstance Win32_Printer | Select-Object Name, Default, WorkOffline'
    Jobs     = 'Get-Printer | ForEach-Object { Get-PrintJob -PrinterName $_.Name } | Select-Object PrinterName, Id, JobStatus, SubmittedTime'
}

# Printer states that mean "this printer cannot print right now": a fault of the printer itself ...
$script:PrinterErrorStates = @('Error', 'PaperJam', 'PaperOut', 'PaperProblem', 'NoToner', 'UserIntervention', 'OutOfMemory', 'DoorOpen', 'OutputBinFull')
# ... or only not reachable: switched off, unplugged, its network / print server out of reach (not a fault)
$script:PrinterOfflineStates = @('Offline', 'NotAvailable', 'ServerUnknown')
$script:PrinterProblemStates = @($script:PrinterErrorStates + $script:PrinterOfflineStates)

# "HP LaserJet (ready) - default; Office printer (offline)" in the current language.
function Format-PrinterList {
    param([object[]]$Printers = $script:PrinterListShown)
    @($Printers | ForEach-Object {
            $state = if ($_.Offline) { Get-Text -Key 'prn.status.Offline' } else { Format-Text -Text '{s}' -Arguments @{ s = (Get-TextRef -Prefix 'prn.status' -Value $_.Status) } }
            '{0} ({1}){2}' -f $_.Name, $state, $(if ($_.IsDefault) { ' - ' + (Get-Text -Key 'prn.default') } else { '' })
        }) -join '; '
}

function Test-PrintJobStuck {
    param([Parameter(Mandatory)]$Job, [datetime]$Now, [double]$MaxMinutes)
    if ($Job.Status -match 'Error|Offline|PaperOut|Blocked|UserIntervention|Retained|Deleting') { return $true }
    return ($Job.Submitted -and ($Now - $Job.Submitted).TotalMinutes -gt $MaxMinutes)
}

function ConvertTo-PrinterResults {
    param([Parameter(Mandatory)]$Facts)
    $away = $Facts.PSObject.Properties['WorkNetwork'] -and $Facts.WorkNetwork -eq 'away'
    $cmd = $script:PrinterCommands
    $real = @($Facts.Printers | Where-Object { -not $_.IsVirtual })
    $virtual = @($Facts.Printers | Where-Object { $_.IsVirtual })
    $virtualList = if ($virtual.Count) { @($virtual | ForEach-Object { $_.Name }) -join ', ' } else { '@prn.noneBuiltIn' }

    # 1. Print Spooler
    if (-not $Facts.Service) {
        New-CheckFailedResult -CheckId 'printers' -Id 'prn-1-error' -PartKey 'prn.part.spooler' -Message $Facts.ServiceError -Command $cmd.Spooler
    }
    else {
        $s = $Facts.Service
        $running = $s.Status -eq 'Running'
        $disabled = $s.StartType -eq 'Disabled'
        $key = if ($running) { 'prnSpoolerOK' }
        elseif (-not $real.Count -and -not $virtual.Count) { 'prnSpoolerOffNoPrinters' }
        elseif ($disabled) { 'prnSpoolerDisabled' }      # a choice (PrintNightmare, no printing), not a fault
        elseif ($real.Count) { 'prnSpoolerStopped' }
        else { 'prnSpoolerStoppedVirtual' }
        $severity = @{ prnSpoolerOK = 'OK'; prnSpoolerOffNoPrinters = 'OK'; prnSpoolerDisabled = 'Warning'; prnSpoolerStopped = 'Critical'; prnSpoolerStoppedVirtual = 'Warning' }[$key]
        New-ScanResult -Id 'prn-1-spooler' -CheckId 'printers' -Severity $severity -TextKey $key -Command $cmd.Spooler `
            -Evidence @([pscustomobject]@{ Type = 'service'; Name = 'Spooler' }) `
            -TextArgs @{ status = Get-TextRef -Prefix 'wu.status' -Value $s.Status; start = Get-TextRef -Prefix 'wu.start' -Value $s.StartType; count = $real.Count }
    }

    # 2. printers
    if (-not $real.Count) {
        New-ScanResult -Id 'prn-2-printers' -CheckId 'printers' -Severity OK -TextKey 'prnNone' -Command $cmd.Printers -TextArgs @{ builtIn = $virtualList }
    }
    else {
        # computed when shown (like the time offset), so the states follow language switches
        $script:PrinterListShown = $real
        $list = [scriptblock]::Create('Format-PrinterList')
        $default = @($real | Where-Object { $_.IsDefault })[0]
        $defaultBad = $default -and ($default.Offline -or $script:PrinterProblemStates -contains $default.Status)
        $defaultError = $defaultBad -and $script:PrinterErrorStates -contains $default.Status
        # only offline (no error of its own): Info by default; Warning when the config says so for this profile
        $offlineWarns = [bool]$(if ($script:Profile -eq 'home') { $script:PrinterLimits.OfflineWarningHome } else { $script:PrinterLimits.OfflineWarningWork })
        $textArgs = @{ count = $real.Count; list = $list; builtIn = $virtualList
            name = $(if ($default) { $default.Name } else { '@prn.noDefault' })
            state = $(if ($default -and $default.Offline) { '@prn.status.Offline' } elseif ($default) { Get-TextRef -Prefix 'prn.status' -Value $default.Status } else { '' }) }
        # away from the office a network printer there is simply not reachable: not a problem of this PC
        $defaultAway = $defaultBad -and $away -and $default.PSObject.Properties['IsNetwork'] -and $default.IsNetwork
        $severity, $key = if ($defaultAway) { 'Info', 'prnDefaultAway' }
        elseif ($defaultError) { 'Warning', 'prnDefaultProblem' }
        elseif ($defaultBad -and $offlineWarns) { 'Warning', 'prnDefaultProblem' }
        elseif ($defaultBad) { 'Info', 'prnDefaultOffline' }
        else { 'OK', 'prnList' }
        New-ScanResult -Id 'prn-2-printers' -CheckId 'printers' -Severity $severity -TextKey $key -Command $cmd.Printers -TextArgs $textArgs
    }

    # 3. print jobs (only readable while the spooler runs)
    foreach ($skipped in @($Facts.JobsSkipped)) { Write-Log "Printers: print queue not readable for $skipped" }
    if ($Facts.JobsError) {
        New-CheckFailedResult -CheckId 'printers' -Id 'prn-3-error' -PartKey 'prn.part.jobs' -Message $Facts.JobsError -Command $cmd.Jobs
    }
    elseif ($Facts.Service -and $Facts.Service.Status -eq 'Running' -and @($Facts.Printers).Count) {
        $max = $script:PrinterLimits.StuckJobMinutes
        $stuck = @($Facts.Jobs | Where-Object { Test-PrintJobStuck -Job $_ -Now $Facts.Now -MaxMinutes $max })
        if ($stuck.Count) {
            $oldest = @($stuck | Where-Object { $_.Submitted } | Sort-Object Submitted)[0]
            # away from the office: jobs for the office's network printers wait until the PC is back there
            $stuckPrinters = @($stuck | ForEach-Object { $_.Printer } | Select-Object -Unique)
            $networkOnly = -not @($stuckPrinters | Where-Object { $n = $_; -not @($Facts.Printers | Where-Object { $_.Name -eq $n -and $_.PSObject.Properties['IsNetwork'] -and $_.IsNetwork }).Count }).Count
            $jobsAway = $away -and $networkOnly
            New-ScanResult -Id 'prn-3-jobs' -CheckId 'printers' -Severity $(if ($jobsAway) { 'Info' } else { 'Warning' }) -TextKey $(if ($jobsAway) { 'prnJobsAway' } else { 'prnJobsStuck' }) -Command $cmd.Jobs `
                -TextArgs @{
                    count   = $stuck.Count
                    total   = @($Facts.Jobs).Count
                    printers = (@($stuck | ForEach-Object { $_.Printer } | Select-Object -Unique) -join ', ')
                    oldest  = $(if ($oldest) { $oldest.Submitted.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) } else { '@disk.unknown' })
                }
        }
        else {
            New-ScanResult -Id 'prn-3-jobs' -CheckId 'printers' -Severity OK -TextKey 'prnJobsNone' -Command $cmd.Jobs -TextArgs @{ total = @($Facts.Jobs).Count }
        }
    }
}
