<#
    REAL check: Driver updates (DETECTION only). Read-only. Facts: Get-DriverUpdateFacts (DriverUpdates.Collect.ps1).
    Only what the official Windows Update offers counts: PC Scanner never calls a driver old or bad on its own.
      drvupd-<id>         one card per driver update Windows Update offers = Info: no health points, never Warning or
                          Critical. Shows the device and, when known, current -> offered version / date. At most
                          driverUpdates.maxCards cards; the rest on one Info card (drvupd-more)
      drvupd-none         Windows Update offers no driver update = OK
      drvupd-notchecked   Windows Update could not be asked (offline, service off, error) = Unknown ("Not checked"),
                          not a problem; a timeout gives the usual grey card. Nothing is assumed.
    Nothing is installed here. The advice differs by profile (Home: optional updates in Settings; Work: ask IT).
    Texts: src\lang\*.json under result.drvUpd* and drvUpd.*; the label, reasons and advice can be set in
    thresholds.json "driverUpdateTexts".
#>

$script:DriverUpdateLimits = @{
    MaxCards  = [int](Get-Threshold 'driverUpdates.maxCards')
    TimeoutMs = [int](Get-Threshold 'driverUpdates.searchTimeoutMs')
}

$script:DriverUpdateCommands = @{
    Search = "(New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher().Search(`"IsInstalled=0 and Type='Driver'`").Updates | Select-Object Title, DriverModel, DriverManufacturer, DriverClass, DriverVerDate"
}

# Stable card id per offered update (a new scan finds the same card again).
function Get-DriverUpdateCardId {
    param([string]$Key)
    $md5 = [Security.Cryptography.MD5]::Create()
    $hash = ($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($Key)) | Select-Object -First 5 | ForEach-Object { $_.ToString('x2') }) -join ''
    "drvupd-$hash"
}

# "31.0.15.3623 (2023-05-10)", only the version, only the date, or "not known" - what is really known, nothing more.
function Format-DriverVersionText {
    param([string]$Version, $Date)
    $dateText = if ($Date -is [datetime]) { $Date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) } else { '' }
    if ($Version -and $dateText) { return '{0} ({1})' -f $Version, $dateText }
    if ($Version) { return $Version }
    if ($dateText) { return $dateText }
    '@drvUpd.unknown'
}

# The device an update is for: the driver's model, else the installed device's name, else the update's title.
function Get-DriverUpdateName {
    param([Parameter(Mandatory)]$Update)
    foreach ($name in @($Update.Model, $(if ($Update.Current) { $Update.Current.Name }), $Update.Title)) { if ([string]$name) { return [string]$name } }
    '@drvUpd.unknownDevice'
}

# Which of two offers is newer. Pure. The driver's date first; equal or unknown dates = the version (as [version], so
# 10.0.10 > 10.0.2). 1 = A newer, -1 = B newer, 0 = cannot be told apart.
function Compare-DriverOfferAge {
    param($A, $B)
    if ($A.Date -is [datetime] -and $B.Date -is [datetime] -and $A.Date.Date -ne $B.Date.Date) {
        return $(if ($A.Date -gt $B.Date) { 1 } else { -1 })
    }
    $va = $null; $vb = $null
    if ([version]::TryParse([string]$A.Version, [ref]$va) -and [version]::TryParse([string]$B.Version, [ref]$vb) -and $va -ne $vb) {
        return $(if ($va -gt $vb) { 1 } else { -1 })
    }
    0
}

<#
    The ONE driver to preselect for a device with an error (a device gets one driver, never several). Pure.
    -Offers: the offered updates tied to that device, each with its Match (exact / compatible, Find-DeviceDriverOffers).
      1. exact matches before generic (compatible) ones: a generic driver is preselected only when there is no exact one
      2. among those, the newest (Compare-DriverOfferAge)
      3. one that cannot be told newer than every other = nothing preselected: the person chooses
    Returns Selected (the update's Id or $null) and Offers in the order shown: exact first, newest first in each group.
#>
function Select-DeviceDriverOffer {
    param([object[]]$Offers)
    $all = @($Offers | Where-Object { $_ -and $_.Id })
    $exact = @($all | Where-Object { $_.Match -eq 'exact' })
    $candidates = if ($exact.Count) { $exact } else { $all }
    $selected = $null
    foreach ($offer in $candidates) {
        $others = @($candidates | Where-Object { -not [object]::ReferenceEquals($_, $offer) })
        if (-not @($others | Where-Object { (Compare-DriverOfferAge -A $offer -B $_) -ne 1 }).Count) { $selected = [string]$offer.Id; break }
    }
    # the order: insertion of each offer before the first one it is newer than, within its group
    $ordered = foreach ($group in @(@($all | Where-Object { $_.Match -eq 'exact' }), @($all | Where-Object { $_.Match -ne 'exact' }))) {
        $list = New-Object Collections.Generic.List[object]
        foreach ($offer in $group) {
            $at = $list.Count
            for ($i = 0; $i -lt $list.Count; $i++) { if ((Compare-DriverOfferAge -A $offer -B $list[$i]) -eq 1) { $at = $i; break } }
            $list.Insert($at, $offer)
        }
        $list.ToArray()
    }
    [pscustomobject]@{ Selected = $selected; Offers = @($ordered | Where-Object { $_ }) }
}

function ConvertTo-DriverUpdateResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:DriverUpdateCommands
    $next = "@drvUpd.next.$(if ($script:Profile -eq 'home') { 'home' } else { 'work' })"

    # Windows Update could not be asked: "Not checked" - never a problem, never a guess
    if ($Facts.Error) {
        Write-Log "Driver updates: Windows Update could not be asked - not checked: $($Facts.Error)"
        New-ScanResult -Id 'drvupd-notchecked' -CheckId 'driverupdates' -Severity Unknown -TextKey 'drvUpdNotChecked' -Command $cmd.Search `
            -TextArgs @{ message = (Hide-SidText ([string]$Facts.Error -replace '\s+', ' ').Trim()); vendor = '@drvUpd.vendorNote' }
        return
    }
    if ($Facts.ResultCode -eq 3) { Write-Log 'Driver updates: Windows Update answered "succeeded with errors" - showing what it offered.' }
    if ($Facts.InstalledError) { Write-Log "Driver updates: installed drivers not readable, current versions not shown: $($Facts.InstalledError)" }

    $updates = @($Facts.Updates | Where-Object { $_ } | Sort-Object @{ Expression = { Get-DriverUpdateName -Update $_ } }, Title)
    if (-not $updates.Count) {
        New-ScanResult -Id 'drvupd-none' -CheckId 'driverupdates' -Severity OK -TextKey 'drvUpdNone' -Command $cmd.Search -TextArgs @{ vendor = '@drvUpd.vendorNote' }
        return
    }
    foreach ($update in @($updates | Select-Object -First $script:DriverUpdateLimits.MaxCards)) {
        $current = $update.Current
        New-ScanResult -Id (Get-DriverUpdateCardId -Key $(if ($update.Id) { $update.Id } else { $update.Title })) -CheckId 'driverupdates' `
            -Severity Info -TextKey 'drvUpdAvailable' -Command $cmd.Search `
            -TextArgs @{
                label    = '@drvUpd.label'
                name     = Get-DriverUpdateName -Update $update
                title    = $(if ($update.Title) { [string]$update.Title } else { '@drvUpd.unknown' })
                maker    = $(if ($update.Manufacturer) { [string]$update.Manufacturer } elseif ($update.Provider) { [string]$update.Provider } else { '@drvUpd.unknown' })
                offered  = Format-DriverVersionText -Version $update.Version -Date $update.Date
                current  = $(if ($current) { Format-DriverVersionText -Version $current.Version -Date $current.Date } else { '@drvUpd.unknown' })
                next     = $next
                vendor   = '@drvUpd.vendorNote'
            }
    }
    if ($updates.Count -gt $script:DriverUpdateLimits.MaxCards) {
        $rest = @($updates | Select-Object -Skip $script:DriverUpdateLimits.MaxCards)
        Write-Log "Driver updates: $($updates.Count) offered, showing $($script:DriverUpdateLimits.MaxCards) cards."
        New-ScanResult -Id 'drvupd-more' -CheckId 'driverupdates' -Severity Info -TextKey 'drvUpdMore' -Command $cmd.Search `
            -TextArgs @{ count = [double]$rest.Count; list = (@($rest | Select-Object -First 8 | ForEach-Object { Get-DriverUpdateName -Update $_ }) -join '; '); next = $next; vendor = '@drvUpd.vendorNote' }
    }
}
