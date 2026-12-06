<#
    REAL check: Windows Update. Read-only - nothing is searched for, downloaded or installed.
    Facts: Get-UpdateFacts (Updates.Collect.ps1).

      wu-1-last      newest successful install (Get-HotFix + Windows Update history)   Warning > 40 d, Critical > 70 d
                     Work PC: also Warning when the monthly update came out more than workPatchDays (14) ago and
                     nothing was installed since (Cyber Essentials)
      wu-2-reboot    RebootRequired / RebootPending registry keys                     Warning if a restart is waiting
      wu-3-service   wuauserv state and start type                                    Warning if Disabled
      wu-4-failed    WindowsUpdateClient 20 with the error code, last failedDays (30)  Warning if not installed since;
                     Info when all of them were installed later
    Texts: src\lang\*.json under result.wu*.
#>

# From src\config\thresholds.json (section "updates").
$script:UpdateLimits = @{
    WarningDays  = Get-Threshold 'updates.warningDays'
    CriticalDays = Get-Threshold 'updates.criticalDays'
    WorkPatchDays = [int](Get-Threshold 'updates.workPatchDays')
    FailedDays   = [int](Get-Threshold 'updates.failedDays')
}

# Error codes explained in plain words (texts under wu.code); any other code gets a general explanation.
$script:KnownUpdateCodes = @('0x80070002', '0x80070005', '0x80070643', '0x800705B4', '0x80073712', '0x800F081F', '0x800F0922', '0x80240034', '0x8024402C')

$script:UpdateCommands = @{
    Last    = 'Get-HotFix | Sort-Object InstalledOn -Descending | Select-Object -First 5 HotFixID, Description, InstalledOn'
    Reboot  = "Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'; Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'"
    Service = 'Get-Service wuauserv | Select-Object Status, StartType'
    Failed  = "Get-WinEvent -FilterHashtable @{ LogName='System'; ProviderName='Microsoft-Windows-WindowsUpdateClient'; Id=20; StartTime=(Get-Date).AddDays(-DAYS) } | Select-Object TimeCreated, @{ n = 'Code'; e = { '0x{0:X8}' -f [int]`$_.Properties[0].Value } }, @{ n = 'Update'; e = { `$_.Properties[1].Value } }"
}

# The newest monthly security update (second Tuesday) released at least -GraceDays ago.
function Get-DuePatchTuesday {
    param([Parameter(Mandatory)][datetime]$Now, [int]$GraceDays = 14)
    $month = New-Object DateTime $Now.Year, $Now.Month, 1
    while ($true) {
        $tuesday = $month.AddDays(((2 - [int]$month.DayOfWeek + 7) % 7) + 7)
        if ($tuesday.AddDays($GraceDays) -le $Now) { return $tuesday }
        $month = $month.AddMonths(-1)
    }
}

# "KB5127936: 0xC1800109 x2, ..." per update and code, newest first. The KB number when the title has one.
function Format-FailedUpdates {
    param([object[]]$Failed)
    $rows = @($Failed | Sort-Object Time -Descending | ForEach-Object {
            $name = if ($_.Title -match 'KB\d+') { $Matches[0] } else { $_.Title }
            if ($_.Code) { '{0}: {1}' -f $name, $_.Code } else { [string]$name }      # code not readable: the name only
        })
    (@($rows | Group-Object | Select-Object -First 5 | ForEach-Object { if ($_.Count -gt 1) { '{0} x{1}' -f $_.Name, $_.Count } else { $_.Name } }) -join ', ')
}

function ConvertTo-UpdateResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:UpdateCommands
    $limits = $script:UpdateLimits
    if ($Facts.HistoryError) { Write-Log "Windows Update history unavailable, using Get-HotFix only: $($Facts.HistoryError)" }

    # 1. newest install: whichever source is more recent
    $candidates = @()
    if ($Facts.HotFix) { $candidates += [pscustomobject]@{ Date = $Facts.HotFix.Date; Name = $Facts.HotFix.Id } }
    if ($Facts.History) { $candidates += [pscustomobject]@{ Date = $Facts.History.Date; Name = $Facts.History.Title } }
    $last = $candidates | Sort-Object -Property Date -Descending | Select-Object -First 1
    if ($last) {
        $days = [int][math]::Floor(($Facts.Now - $last.Date).TotalDays)
        $due = Get-DuePatchTuesday -Now $Facts.Now -GraceDays $limits.WorkPatchDays
        $key = if ($days -gt $limits.CriticalDays) { 'wuLastVeryOld' }
        elseif ($days -gt $limits.WarningDays) { 'wuLastOld' }
        elseif ($script:Profile -ne 'home' -and $last.Date -lt $due) { 'wuLastWorkOld' }
        else { 'wuLastOK' }
        New-ScanResult -Id 'wu-1-last' -CheckId 'updates' -Severity @{ wuLastVeryOld = 'Critical'; wuLastOld = 'Warning'; wuLastWorkOld = 'Warning'; wuLastOK = 'OK' }[$key] `
            -TextKey $key -Command $cmd.Last -TextArgs @{
                date = $last.Date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture); days = $days; name = $last.Name
                patch = $due.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
            }
    }
    else {
        $why = @($Facts.HotFixError, $Facts.HistoryError | Where-Object { $_ }) -join ' / '
        New-CheckFailedResult -CheckId 'updates' -Id 'wu-1-error' -PartKey 'wu.part.last' -Message $(if ($why) { $why } else { '@wu.noHistory' }) -Command $cmd.Last
    }

    # 2. restart waiting
    if ($Facts.RebootError) {
        New-CheckFailedResult -CheckId 'updates' -Id 'wu-2-error' -PartKey 'wu.part.reboot' -Message $Facts.RebootError -Command $cmd.Reboot
    }
    else {
        $pending = $Facts.RebootWu -or $Facts.RebootCbs
        New-ScanResult -Id 'wu-2-reboot' -CheckId 'updates' -Severity $(if ($pending) { 'Warning' } else { 'OK' }) `
            -TextKey $(if ($pending) { 'wuRebootPending' } else { 'wuRebootNone' }) -Command $cmd.Reboot `
            -TextArgs @{
                wu  = $(if ($Facts.RebootWu) { '@wu.yes' } else { '@wu.no' })
                cbs = $(if ($Facts.RebootCbs) { '@wu.yes' } else { '@wu.no' })
            }
    }

    # 3. service
    if (-not $Facts.Service) {
        New-CheckFailedResult -CheckId 'updates' -Id 'wu-3-error' -PartKey 'wu.part.service' -Message $Facts.ServiceError -Command $cmd.Service
    }
    else {
        $disabled = $Facts.Service.StartType -eq 'Disabled'
        New-ScanResult -Id 'wu-3-service' -CheckId 'updates' -Severity $(if ($disabled) { 'Warning' } else { 'OK' }) `
            -TextKey $(if ($disabled) { 'wuServiceDisabled' } else { 'wuServiceOK' }) -Command $cmd.Service `
            -TextArgs @{
                status = Get-TextRef -Prefix 'wu.status' -Value $Facts.Service.Status
                start  = Get-TextRef -Prefix 'wu.start' -Value $Facts.Service.StartType
            }
    }

    # 4. failed installs: codes and update names only
    $failedCommand = $cmd.Failed.Replace('DAYS', [string]$Facts.FailedDays)
    if ($Facts.FailedError) {
        New-CheckFailedResult -CheckId 'updates' -Id 'wu-4-error' -PartKey 'wu.part.failed' -Message $Facts.FailedError -Command $failedCommand
    }
    elseif ($null -ne $Facts.Failed) {
        $failed = @($Facts.Failed)
        $open = @($failed | Where-Object { -not $_.Resolved } | Sort-Object Time -Descending)
        $failedArgs = @{ days = $Facts.FailedDays; count = $failed.Count; open = $open.Count; list = (Format-FailedUpdates -Failed $(if ($open.Count) { $open } else { $failed })) }
        if ($open.Count) {
            $code = [string]$open[0].Code
            $failedArgs.last = $open[0].Time.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
            # a code the event did not give in a readable form ($null): no explanation, and no crash of the whole check
            $hex = if ($code -match '^0x') { 'x' + $code.Substring(2) } else { '' }
            $failedArgs.meaning = $(if ($hex -and $script:KnownUpdateCodes -contains $code) { "@wu.code.$hex" } else { '@wu.code.unknown' })
            # an update that fails with a dead-end code (0x800F0915: no repair source) fails on the damaged component store -
            # the same fault as the System files card (Related.ps1). Any other failed update keeps this card's own points.
            $deadEndCodes = @($script:SystemFilesConfig.DeadEndCodes)
            $evidence = @($(if (@($open | Where-Object { $deadEndCodes -contains [string]$_.Code }).Count) { [pscustomobject]@{ Type = 'store' } })
                $(if (@($open | Where-Object { $deadEndCodes -notcontains [string]$_.Code }).Count) { [pscustomobject]@{ Type = 'self' } }))
            New-ScanResult -Id 'wu-4-failed' -CheckId 'updates' -Severity Warning -TextKey 'wuFailed' -Command $failedCommand -TextArgs $failedArgs -Evidence $evidence
        }
        elseif ($failed.Count) { New-ScanResult -Id 'wu-4-failed' -CheckId 'updates' -Severity Info -TextKey 'wuFailedResolved' -Command $failedCommand -TextArgs $failedArgs }
        else { New-ScanResult -Id 'wu-4-failed' -CheckId 'updates' -Severity OK -TextKey 'wuFailedNone' -Command $failedCommand -TextArgs $failedArgs }
    }
}
