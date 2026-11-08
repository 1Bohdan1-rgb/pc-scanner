<#
    Data collection for the Stability (BSOD) check. Read-only, BACKGROUND worker, built-in only.
    Event log query is limited by time (StartTime) and count (MaxEvents) so it stays fast.
    Minidump files are only listed, never opened.
    Read-SystemEvents is shared with the Hardware health check (Hardware.Collect.ps1 is loaded after this file).
#>

# Events from an event log (System by default), or an empty list when there are none: Get-WinEvent reports
# "no events found" as an error - that is the good case. Any other error is thrown to the caller.
function Read-SystemEvents {
    param([Parameter(Mandatory)][hashtable]$Filter, [int]$MaxEvents = 300)
    $query = $Filter.Clone()
    if (-not $query.ContainsKey('LogName')) { $query.LogName = 'System' }
    try { @(Get-WinEvent -FilterHashtable $query -MaxEvents $MaxEvents -ErrorAction Stop) }
    catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { @() }
        else { throw }
    }
}

# Crashed programs from Application Error events: file name and count, most crashes first. Pure.
# Only the first event field (the program's file name) is looked at: other fields hold paths with the user name.
function Select-CrashedApps {
    param([object[]]$Events, [int]$Top = 5)
    $names = @(foreach ($event in @($Events | Where-Object { $_ })) {
            $name = [string]@($event.Properties)[0].Value -replace '^.*[\\/]', ''
            if ($name -match '\.exe$') { $name }
        })
    [pscustomobject]@{
        Total = $names.Count
        Apps  = @($names | Group-Object | Sort-Object Count, Name -Descending | Select-Object -First $Top | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Count = $_.Count } })
    }
}

function Get-StabilityFacts {
    param([int]$Days = 7, [int]$CrashDays = 7)
    $since = (Get-Date).AddDays(-$Days)
    $facts = [pscustomobject]@{
        Days = $Days; Since = $since; Now = Get-Date
        BugChecks = @(); Shutdowns = @(); EventsError = $null
        CrashDays = $CrashDays; Crashes = $null; CrashesError = $null
        DumpCount = 0; DumpNewest = $null; DumpFolder = (Join-Path $env:SystemRoot 'Minidump'); DumpsError = $null
    }
    try { $events = @(Read-SystemEvents -Filter @{ Id = 41, 1001, 6008; StartTime = $since }) }
    catch { $events = @(); $facts.EventsError = $_.Exception.Message }
    $facts.BugChecks = @($events | Where-Object { $_.Id -eq 1001 -and $_.ProviderName -in 'Microsoft-Windows-WER-SystemErrorReporting', 'BugCheck' } | ForEach-Object {
            $text = @($_.Properties | ForEach-Object { [string]$_.Value }) -join ' '
            if (-not $text) { $text = [string]$_.Message }
            $code = if ($text -match '0x[0-9a-fA-F]{1,8}') { $Matches[0] } else { $null }
            [pscustomobject]@{ Time = $_.TimeCreated; Code = $code }
        })
    $facts.Shutdowns = @($events | Where-Object {
            ($_.Id -eq 41 -and $_.ProviderName -eq 'Microsoft-Windows-Kernel-Power') -or ($_.Id -eq 6008 -and $_.ProviderName -eq 'EventLog')
        } | ForEach-Object { [pscustomobject]@{ Time = $_.TimeCreated; Id = $_.Id } })

    try {
        if (Test-Path -LiteralPath $facts.DumpFolder) {
            $dumps = @(Get-ChildItem -LiteralPath $facts.DumpFolder -Filter '*.dmp' -File -ErrorAction Stop)
            $facts.DumpCount = $dumps.Count
            if ($dumps.Count) { $facts.DumpNewest = ($dumps | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime }
        }
    }
    catch { $facts.DumpsError = $_.Exception.Message }

    # Provider 'Application Error' only: 'Windows Error Reporting' 1001 also logs reports that are not crashes
    try { $facts.Crashes = Select-CrashedApps -Events @(Read-SystemEvents -Filter @{ LogName = 'Application'; ProviderName = 'Application Error'; Id = 1000, 1001; StartTime = (Get-Date).AddDays(-$CrashDays) } -MaxEvents 500) }
    catch { $facts.CrashesError = $_.Exception.Message }
    return $facts
}
