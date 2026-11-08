<#
    Data collection for the Windows Update check. Read-only, BACKGROUND worker, built-in only.
    Nothing is searched for, downloaded or installed - only history, registry and service state are read.
#>

# Newest successfully installed Windows update from the Windows Update history (COM, read-only).
# Defender intelligence/platform updates and Microsoft Store apps are left out: they arrive daily and
# would hide a Windows that has not been updated for months. Filtered by source and KB number, not
# by title, because titles are translated.
function Get-LastHistoryInstall {
    $searcher = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
    $count = $searcher.GetTotalHistoryCount()
    if ($count -eq 0) { return $null }
    $entry = @($searcher.QueryHistory(0, [math]::Min(300, $count))) | Where-Object {
        $_.Operation -eq 1 -and $_.ResultCode -in 2, 3 -and                       # installation, succeeded (with errors)
        [string]$_.ClientApplicationID -notmatch 'Defender|Acquisition|Store' -and
        [string]$_.Title -notmatch 'KB2267602|KB4052623|KB5007651'                # Defender intelligence / platform, Windows Security platform
    } | Sort-Object -Property Date -Descending | Select-Object -First 1
    if (-not $entry) { return $null }
    [pscustomobject]@{ Date = $entry.Date.ToLocalTime(); Title = [string]$entry.Title }
}

# WindowsUpdateClient writes the error code as a number (negative when read as Int32) or as text: always "0x80073712".
function ConvertTo-UpdateErrorCode {
    param($Value)
    $text = [string]$Value
    if ($text -match '^0x[0-9a-fA-F]+$') { return '0x{0:X8}' -f [Convert]::ToInt64($text.Substring(2), 16) }
    $number = [long]0
    if ([long]::TryParse($text, [ref]$number)) { return '0x{0:X8}' -f ($number -band 0xFFFFFFFFL) }
    $null
}

<#
    Failed installs from WindowsUpdateClient events 20 (failed: Properties 0 = code, 1 = title) and 19 (installed:
    Properties 0 = title). Pure. Microsoft Store apps ("9WZDNCRFJBH4-Microsoft.Windows.Photos", usually 0x80073D02 = the
    app was open) and Defender signature / platform updates are left out, like the newest-install card does.
    Resolved = the same update was installed after it failed.
#>
function Select-FailedUpdates {
    param([object[]]$Events)
    $installed = @($Events | Where-Object { $_ -and $_.Id -eq 19 })
    foreach ($event in @($Events | Where-Object { $_ -and $_.Id -eq 20 })) {
        $title = [string]@($event.Properties)[1].Value
        if ($title -match '^[0-9A-Z]{12}-|KB2267602|KB4052623|KB5007651') { continue }
        $time = $event.TimeCreated
        [pscustomobject]@{
            Time     = $time
            Code     = ConvertTo-UpdateErrorCode -Value @($event.Properties)[0].Value
            Title    = $title
            Resolved = @($installed | Where-Object { [string]@($_.Properties)[0].Value -eq $title -and $_.TimeCreated -gt $time }).Count -gt 0
        }
    }
}

function Get-UpdateFacts {
    param([int]$FailedDays = 30)
    $facts = [pscustomobject]@{
        HotFix = $null; HotFixError = $null
        History = $null; HistoryError = $null
        FailedDays = $FailedDays; Failed = $null; FailedError = $null
        RebootWu = $false; RebootCbs = $false; RebootError = $null
        Service = $null; ServiceError = $null
        Now = Get-Date
    }
    try {
        $newest = @(Get-HotFix -ErrorAction Stop | Where-Object { $_.InstalledOn }) | Sort-Object -Property InstalledOn -Descending | Select-Object -First 1
        if ($newest) { $facts.HotFix = [pscustomobject]@{ Id = [string]$newest.HotFixID; Date = $newest.InstalledOn } }
    }
    catch { $facts.HotFixError = $_.Exception.Message }

    try { $facts.History = Get-LastHistoryInstall } catch { $facts.HistoryError = $_.Exception.Message }

    try {
        $facts.RebootWu = Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
        $facts.RebootCbs = Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
    }
    catch { $facts.RebootError = $_.Exception.Message }

    try {
        $service = Get-Service -Name 'wuauserv' -ErrorAction Stop
        $facts.Service = [pscustomobject]@{ Status = [string]$service.Status; StartType = [string]$service.StartType }
    }
    catch { $facts.ServiceError = $_.Exception.Message }

    try { $facts.Failed = @(Select-FailedUpdates -Events @(Read-SystemEvents -Filter @{ ProviderName = 'Microsoft-Windows-WindowsUpdateClient'; Id = 19, 20; StartTime = (Get-Date).AddDays(-$FailedDays) } -MaxEvents 1000)) }
    catch { $facts.FailedError = $_.Exception.Message }
    return $facts
}
