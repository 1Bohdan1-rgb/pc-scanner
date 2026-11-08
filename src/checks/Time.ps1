<#
    REAL check: Time sync. Read-only. Facts: Get-TimeFacts (Time.Collect.ps1).
      time-1-offset    difference to internet time        Warning > 1 min, Critical > 5 min (Kerberos limit)
      time-2-service   w32time state, source, last sync   Warning if Disabled
      time-3-zone      time zone against the region of the user at the screen    Info if it does not fit (UK, Ireland, Ukraine)
      time-4-keyboard  keyboard layouts of that user      Info if a US layout is in use on a UK PC (swaps @ and ")
#>

# From src\config\thresholds.json (section "time").
$script:TimeLimits = @{
    WarningSec  = Get-Threshold 'time.offsetWarningSec'
    CriticalSec = Get-Threshold 'time.offsetCriticalSec'
}

$script:TimeCommands = @{
    Offset  = 'w32tm /stripchart /computer:SERVER /samples:1 /dataonly'
    Service = 'Get-Service w32time | Select-Object Status, StartType; w32tm /query /status'
    Zone    = "(Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\TimeZoneInformation').TimeZoneKeyName; Get-ItemProperty 'HKCU:\Control Panel\International\Geo' | Select-Object Name, Nation"
    Layout  = "Get-ItemProperty 'HKCU:\Keyboard Layout\Preload'; (Get-ItemProperty 'HKCU:\Control Panel\International').LocaleName"
}

# Windows' geo numbers of the regions judged below (used when Geo\Name is missing).
$script:GeoNations = @{ '242' = 'GB'; '68' = 'IE'; '241' = 'UA' }
# Regions with one time zone. Larger countries are not judged: several zones are right there.
$script:RegionTimeZones = @{ GB = 'GMT Standard Time'; IE = 'GMT Standard Time'; UA = 'FLE Standard Time' }

# Home location first; the regional format only when Windows has no home location. 'GB', 'UA', ... or ''.
function Get-RegionCode {
    param($Regional)
    if ($Regional.GeoName) { return ([string]$Regional.GeoName).ToUpper() }
    if ($script:GeoNations.ContainsKey([string]$Regional.GeoNation)) { return $script:GeoNations[[string]$Regional.GeoNation] }
    if ([string]$Regional.Locale -match '-([A-Za-z]{2})$') { return $Matches[1].ToUpper() }
    ''
}

# Layout number -> 'us' (US, US-International: @ on the 2 key, " on the ' key, the other way round on a UK keyboard) / 'uk' / 'other'.
function Get-KeyboardKind {
    param([string]$Layout)
    switch -Regex ($Layout) {
        '^000[02]0409$' { return 'us' }
        '^0000(0809|0452)$' { return 'uk' }
        default { return 'other' }
    }
}

# "0.41 s" / "4 min 12 s" in the current language (called when the card text is drawn).
# No sign: the direction is said in words ("ahead" / "behind").
function Format-Offset {
    param([double]$Seconds)
    $abs = [math]::Abs($Seconds)
    if ($abs -lt 60) { return Get-Text -Key 'time.unitSec' -Arguments @{ s = $abs.ToString('0.0#', $script:Culture) } }
    return Get-Text -Key 'time.unitMin' -Arguments @{ m = [int][math]::Floor($abs / 60); s = [int]($abs % 60) }
}

function ConvertTo-TimeResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:TimeCommands
    $offsetCommand = $cmd.Offset.Replace('SERVER', $Facts.Server)

    # 1. offset
    if ($null -eq $Facts.OffsetSec) {
        New-CheckFailedResult -CheckId 'time' -Id 'time-1-error' -PartKey 'time.part.offset' -Message $Facts.OffsetError -Command $offsetCommand
    }
    else {
        $abs = [math]::Abs($Facts.OffsetSec)
        $key = if ($abs -gt $script:TimeLimits.CriticalSec) { 'timeOffsetBad' } elseif ($abs -gt $script:TimeLimits.WarningSec) { 'timeOffsetWarn' } else { 'timeOffsetOK' }
        New-ScanResult -Id 'time-1-offset' -CheckId 'time' -Severity @{ timeOffsetBad = 'Critical'; timeOffsetWarn = 'Warning'; timeOffsetOK = 'OK' }[$key] `
            -TextKey $key -Command $offsetCommand `
            -TextArgs @{ offset = [scriptblock]::Create('Format-Offset -Seconds {0}' -f $Facts.OffsetSec.ToString([Globalization.CultureInfo]::InvariantCulture)); server = $Facts.Server; ahead = $(if ($Facts.OffsetSec -le 0) { '@time.ahead' } else { '@time.behind' }) }   # NTP offset: + = PC behind
    }

    # 2. Windows Time service
    if (-not $Facts.Service) {
        New-CheckFailedResult -CheckId 'time' -Id 'time-2-error' -PartKey 'time.part.service' -Message $Facts.ServiceError -Command $cmd.Service
    }
    else {
        $s = $Facts.Service
        $key = if ($s.StartType -eq 'Disabled') { 'timeServiceDisabled' } elseif ($s.Status -eq 'Running') { 'timeServiceRunning' } else { 'timeServiceIdle' }
        New-ScanResult -Id 'time-2-service' -CheckId 'time' -Severity $(if ($key -eq 'timeServiceDisabled') { 'Warning' } else { 'OK' }) `
            -TextKey $key -Command $cmd.Service `
            -TextArgs @{
                status   = Get-TextRef -Prefix 'wu.status' -Value $s.Status
                start    = Get-TextRef -Prefix 'wu.start' -Value $s.StartType
                source   = $(if ($Facts.Source) { $Facts.Source } else { '@disk.unknown' })
                lastSync = $(if ($Facts.LastSync) { $Facts.LastSync } else { '@time.lastSyncUnknown' })
            }
    }

    # 3 + 4. time zone and keyboard layout: never more than Info, the user may be abroad or may like this layout
    if ($Facts.RegionalError) {
        New-CheckFailedResult -CheckId 'time' -Id 'time-3-error' -PartKey 'time.part.regional' -Message $Facts.RegionalError -Command $cmd.Zone
        return
    }
    $regional = $Facts.Regional
    if (-not $regional) { return }
    $region = Get-RegionCode -Regional $regional
    $who = Get-UserSourceArg -User $regional.User
    $regionText = $(if ($region) { $region } else { '@disk.unknown' })

    if ($regional.TimeZone) {
        $expected = $script:RegionTimeZones[$region]
        $wrong = $expected -and $regional.TimeZone -ne $expected
        New-ScanResult -Id 'time-3-zone' -CheckId 'time' -Severity $(if ($wrong) { 'Info' } else { 'OK' }) -TextKey $(if ($wrong) { 'timeZoneWrong' } else { 'timeZoneOK' }) -Command $cmd.Zone `
            -TextArgs @{ zone = $regional.TimeZone; expected = [string]$expected; region = $regionText; who = $who }
    }

    $kinds = @(@($regional.Layouts) | Where-Object { $_ } | ForEach-Object { Get-KeyboardKind -Layout $_ })
    if ($kinds.Count) {
        $ukPc = $region -eq 'GB' -or $regional.Locale -eq 'en-GB'
        $usInUse = $kinds[0] -eq 'us' -or ($kinds -contains 'us' -and $kinds -notcontains 'uk')
        $warn = $ukPc -and $usInUse
        New-ScanResult -Id 'time-4-keyboard' -CheckId 'time' -Severity $(if ($warn) { 'Info' } else { 'OK' }) -TextKey $(if ($warn) { 'timeKeyboardUs' } else { 'timeKeyboardOK' }) -Command $cmd.Layout `
            -TextArgs @{ layout = "@time.keyboard.$($kinds[0])"; count = $kinds.Count; region = $regionText; who = $who }
    }
}
