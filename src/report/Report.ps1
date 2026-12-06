<#
    HTML report: one self-contained file (inline CSS, no scripts, no external links) in reports\,
    opened in the default browser afterwards. Language: chosen in the save dialog (EN, UA or both = two
    files), independent of the UI language. Shows the PC profile.

    PRIVACY: the report is built only from what the cards / header already show. On top of that every
    text goes through Protect-ReportText, which removes e-mail addresses, GUIDs, device instance IDs,
    MAC addresses and account SIDs. Wi-Fi passwords, keys and serial numbers are never read by PC Scanner at all.
    "Hide names" replaces the PC name / user name with PC-1 / User everywhere (also in paths and the file
    name), and the Wi-Fi name / organisation / domain with WiFi-1 / Org-1 / domain-1 (in their own fields,
    plus in free text when the value cannot be confused with a normal word).
#>

$script:ReportLanguages = [ordered]@{ en = 'EN'; uk = 'UA' }     # language code -> file name suffix

$script:ReportPrivacyPatterns = @(
    @{ Pattern = '[\w.+-]+@[\w-]+(\.[\w-]+)+'; Key = 'report.hiddenEmail' }
    @{ Pattern = '\{?[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\}?'; Key = 'report.hiddenId' }
    @{ Pattern = '\b(?:PCI|USB|USBSTOR|HID|ACPI|ACPI_HAL|SWD|ROOT|HDAUDIO|DISPLAY|STORAGE|SCSI|NVME|UMB|BTH|BTHENUM|BTHLE|BTHLEDEVICE|INTELAUDIO|MONITOR|SD|WPDBUSENUM|SWC|TS_USB_HUB)\\[^\s''"<>;|,)]+'; Key = 'report.hiddenId' }
    @{ Pattern = '\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b'; Key = 'report.hiddenId' }
    # account SIDs (local / domain S-1-5-21-..., Entra ID S-1-12-1-...)
    @{ Pattern = $script:SidPattern; Key = 'report.hiddenId' }
    # IPv6 addresses (from fix outputs such as ipconfig): 4+ groups or a "::" - times like 12:00:00 never match
    @{ Pattern = '\b(?:[0-9A-Fa-f]{1,4}:){3,7}[0-9A-Fa-f]{1,4}\b|\b(?:[0-9A-Fa-f]{1,4}:){1,6}:(?:[0-9A-Fa-f]{1,4})?(?:%\d+)?'; Key = 'report.hiddenId' }
)

# Names to replace in free text when "Hide names" is ticked: longest first ("PC\user" before "user").
# Wi-Fi / organisation / domain names only when they cannot be an ordinary word (they contain a space,
# digit, dot or underscore); their own fields are always replaced (Get-ReportInfo / Get-ReportResult).
function Get-ReportNameMap {
    $context = if ($script:LastScan) { $script:LastScan.Context }
    $info = Get-ContextInfo -Info (Get-SystemInfo)
    $c = $info.Computer
    # PC: NetBIOS name and the full DNS name; user: account name and the profile folder name (jdoe.CONTOSO)
    $local = -not $context -or $context.Source -eq 'Local'
    $pcNames = @($(if ($context) { $context.TargetHost }), $(if ($local) { $env:COMPUTERNAME }), $(if ($c) { $c.Name }), $(if ($local -and $env:USERDNSDOMAIN) { "$env:COMPUTERNAME.$env:USERDNSDOMAIN" })) | Where-Object { $_ } | Select-Object -Unique
    $users = @($(if ($local) { $env:USERNAME }), $(if ($c -and $c.User) { ($c.User -split '\\')[-1] }), $(if ($local) { Split-Path -Leaf ([Environment]::GetFolderPath('UserProfile')) })) | Where-Object { $_ } | Select-Object -Unique
    $map = New-Object System.Collections.Generic.List[object]
    foreach ($n in $pcNames) { $map.Add(@{ From = $n; To = 'PC-1' }) }
    foreach ($u in $users) { $map.Add(@{ From = $u; To = 'User' }) }
    # the NetBIOS domain in "CONTOSO\user" (when it is a real domain, not the PC itself)
    if (-not $local) {
        if ($context.TargetIP) { $map.Add(@{ From = $context.TargetIP; To = 'IP-1' }) }
        if ($context.OperatorHost) { $map.Add(@{ From = $context.OperatorHost; To = 'PC-2' }) }
        if ($context.OperatorUser) { $map.Add(@{ From = ($context.OperatorUser -split '\\')[-1]; To = 'User' }) }
    }
    if ($local -and $env:USERDOMAIN -and $env:USERDOMAIN -ne $env:COMPUTERNAME) { $map.Add(@{ From = $env:USERDOMAIN; To = 'domain-1' }) }
    $ssid = if ($info.Network -and $info.Network.Wifi) { [string]$info.Network.Wifi.Ssid }
    $others = @(
        @{ From = $ssid; To = 'WiFi-1' }
        @{ From = $(if ($c) { [string]$c.Tenant }); To = 'Org-1' }
        @{ From = $(if ($c) { [string]$c.Domain }); To = 'domain-1' }
    )
    foreach ($o in $others) { if ($o.From -and $o.From -match '[\s\d_.]') { $map.Add($o) } }
    return @($map | Sort-Object { $_.From.Length } -Descending)
}

function Protect-ReportText {
    param([string]$Text)
    if (-not $Text) { return $Text }
    foreach ($name in $script:ReportNames) {
        $Text = [regex]::Replace($Text, '(?<![\w-])' + [regex]::Escape($name.From) + '(?![\w-])', $name.To, 'IgnoreCase')
    }
    foreach ($rule in $script:ReportPrivacyPatterns) {
        $Text = [regex]::Replace($Text, $rule.Pattern, (Get-Text -Key $rule.Key))
    }
    return $Text
}

# Protected + HTML-encoded: every piece of text in the report goes through here.
function ConvertTo-ReportHtml {
    param([string]$Text)
    [Net.WebUtility]::HtmlEncode((Protect-ReportText -Text $Text))
}

# Driver cards carry the device instance ID: replaced by "hidden", and the per-device command by the general one.
# With "Hide names": Wi-Fi name, organisation and domain arguments are replaced too.
function Get-ReportResult {
    param([Parameter(Mandatory)]$Result, [switch]$HideNames)
    $anon = @{ ssid = 'WiFi-1'; tenant = 'Org-1'; domain = 'domain-1' }
    $isDriver = $Result.CheckId -eq 'drivers' -and $Result.TextArgs.ContainsKey('id')
    $hasNames = $HideNames -and @($anon.Keys | Where-Object { $Result.TextArgs.ContainsKey($_) }).Count -gt 0
    if (-not $isDriver -and -not $hasNames) { return $Result }
    $copy = $Result.PSObject.Copy()
    $copy.TextArgs = @{} + $Result.TextArgs
    if ($isDriver) {
        $copy.TextArgs.id = '@report.hiddenId'
        $copy.Command = $script:DriverCommands.All
    }
    if ($hasNames) {
        foreach ($key in $anon.Keys) {
            $value = [string]$copy.TextArgs[$key]
            if ($value -and -not $value.StartsWith('@')) { $copy.TextArgs[$key] = $anon[$key] }    # '@disk.unknown' stays
        }
    }
    return $copy
}

# Header facts for the report; with "Hide names" a copy with Wi-Fi name / organisation / domain replaced.
# The system info with the PC and user names of the scan (ScanContext). Before the first scan: as it is.
function Get-ContextInfo {
    param([Parameter(Mandatory)]$Info)
    $context = if ($script:LastScan) { $script:LastScan.Context }
    if (-not $context) { return $Info }
    # another PC's scan describes that PC: never this PC's Windows, disks or network
    if ($context.Source -ne 'Local') {
        $Info = Get-TargetSystemInfo
    }
    $copy = $Info.PSObject.Copy()
    $copy | Add-Member -NotePropertyName TargetHost -NotePropertyValue $context.TargetHost -Force
    if ($Info.Computer) {
        $computer = $Info.Computer.PSObject.Copy()
        $computer.Name = $context.TargetHost
        $computer.User = $context.OperatorUser
        $copy.Computer = $computer
    }
    $copy
}

function Get-ReportInfo {
    param([switch]$HideNames)
    $info = Get-ContextInfo -Info (Get-SystemInfo)
    if (-not $HideNames) { return $info }
    $copy = $info.PSObject.Copy()
    if ($info.Network -and $info.Network.Wifi -and $info.Network.Wifi.Ssid) {
        $net = $info.Network.PSObject.Copy()
        $wifi = $info.Network.Wifi.PSObject.Copy()
        $wifi.Ssid = 'WiFi-1'
        $net.Wifi = $wifi
        $copy.Network = $net
    }
    if ($info.Computer) {
        $computer = $info.Computer.PSObject.Copy()
        if ($computer.Tenant) { $computer.Tenant = 'Org-1' }
        if ($computer.Domain) { $computer.Domain = 'domain-1' }
        $copy.Computer = $computer
    }
    return $copy
}

function Get-ReportCss {
    @'
:root{--text:#1f2328;--muted:#59636e;--line:#d8dee4;--bg:#f6f8fa;--accent:#0b63c5;
--crit:#c62828;--crit-bg:#fdecea;--warn:#a15c00;--warn-bg:#fff4e0;--ok:#2e7d32;--ok-bg:#e9f5ea;
--info:#0b63c5;--info-bg:#e7f0fb;--unk:#6e7781;--unk-bg:#eef0f2}
*{box-sizing:border-box}
body{margin:0;background:#fff;color:var(--text);font:14px/1.5 "Segoe UI",Arial,sans-serif}
.page{max-width:960px;margin:0 auto;padding:28px 24px 40px}
header.top{display:flex;justify-content:space-between;align-items:flex-end;gap:16px;border-bottom:3px solid var(--accent);padding-bottom:12px}
h1{margin:0;font-size:24px}
.sub{color:var(--muted);font-size:13px}
.meta{text-align:right;font-size:13px;color:var(--muted)}
.meta b{color:var(--text)}
h2{font-size:17px;margin:26px 0 10px}
.tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:10px}
.tile{border:1px solid var(--line);border-radius:8px;padding:10px 12px;background:var(--bg);break-inside:avoid}
.tile .cap{font-size:11px;font-weight:600;letter-spacing:.06em;color:var(--muted);text-transform:uppercase}
.tile .val{font-weight:600;font-size:15px;word-break:break-word}
.tile .det{font-size:12px;color:var(--muted);word-break:break-word}
.disk{font-size:12px;margin-top:4px}
.bar{height:6px;background:#e3e7eb;border-radius:3px;overflow:hidden;margin-top:2px}
.bar i{display:block;height:100%}
.counts{display:flex;flex-wrap:wrap;gap:10px}
.count{flex:1 1 120px;border-radius:8px;padding:10px 14px;border:1px solid var(--line);break-inside:avoid}
.count .n{font-size:24px;font-weight:700;line-height:1.1}
.count .l{font-size:12px;color:var(--muted)}
.card{border:1px solid var(--line);border-left:6px solid var(--unk);border-radius:8px;padding:12px 16px;margin:0 0 12px;break-inside:avoid;page-break-inside:avoid}
.card h3{margin:2px 0 0;font-size:15.5px}
.card .summary{margin:2px 0 0;color:var(--muted)}
.card .row{display:flex;gap:8px;align-items:center;flex-wrap:wrap}
.pill{display:inline-block;font-size:11.5px;font-weight:600;padding:1px 9px;border-radius:10px}
.cat{font-size:12px;color:var(--muted);font-weight:600}
.card h4{margin:10px 0 2px;font-size:11px;letter-spacing:.06em;color:var(--muted);text-transform:uppercase}
.card p{margin:0}
.card ol{margin:2px 0 0;padding-left:22px}
pre{margin:4px 0 0;padding:8px 10px;background:var(--bg);border:1px solid var(--line);border-radius:6px;font:12px/1.45 Consolas,"Cascadia Mono",monospace;white-space:pre-wrap;word-break:break-all}
.fixed{margin-top:8px;font-size:13px;font-weight:600}
.Critical{border-left-color:var(--crit)} .Critical .pill,.count.Critical{background:var(--crit-bg);color:var(--crit)}
.Warning{border-left-color:var(--warn)} .Warning .pill,.count.Warning{background:var(--warn-bg);color:var(--warn)}
.OK{border-left-color:var(--ok)} .OK .pill,.count.OK{background:var(--ok-bg);color:var(--ok)}
.Info{border-left-color:var(--info)} .Info .pill,.count.Info{background:var(--info-bg);color:var(--info)}
.Unknown{border-left-color:var(--unk)} .Unknown .pill,.count.Unknown{background:var(--unk-bg);color:var(--unk)}
.count.Critical,.count.Warning,.count.OK,.count.Info,.count.Unknown{border-color:transparent}
table{width:100%;border-collapse:collapse;font-size:12.5px}
th,td{border:1px solid var(--line);padding:6px 8px;text-align:left;vertical-align:top}
th{background:var(--bg);font-weight:600}
td code{font:12px Consolas,monospace;word-break:break-all}
tr{break-inside:avoid}
.note{color:var(--muted);font-size:12.5px}
footer{margin-top:28px;padding-top:10px;border-top:1px solid var(--line);font-size:12px;color:var(--muted)}
@page{size:A4;margin:14mm 12mm}
@media print{.page{max-width:none;padding:0}h2{break-after:avoid}thead{display:table-header-group}
*{-webkit-print-color-adjust:exact;print-color-adjust:exact}}
'@
}

function New-ReportTile {
    param([string]$CaptionKey, [string]$Value, [string]$Detail, [string]$ExtraHtml = '')
    $detailHtml = if ($Detail) { '<div class="det">{0}</div>' -f (ConvertTo-ReportHtml $Detail) } else { '' }
    '<div class="tile"><div class="cap">{0}</div><div class="val">{1}</div>{2}{3}</div>' -f (ConvertTo-ReportHtml (Get-Text -Key $CaptionKey)), (ConvertTo-ReportHtml $Value), $detailHtml, $ExtraHtml
}

function New-ReportCard {
    param([Parameter(Mandatory)]$Result)
    $r = Get-ReportResult -Result $Result -HideNames:$script:ReportHideNames
    $sev = $r.Severity
    $html = New-Object System.Text.StringBuilder
    $tag = if ($r.Source -eq 'Mock') { Get-Text -Key 'badge.mock' } else { '' }
    $accepted = $r.PSObject.Properties['Acknowledged'] -and $r.Acknowledged
    [void]$html.AppendFormat('<section class="card {0}"><div class="row"><span class="pill">{1}</span><span class="cat">{2}</span>{3}</div>',
        $sev, (ConvertTo-ReportHtml (Get-Text -Key $(if ($accepted) { 'severity.acknowledged' } else { "severity.$sev" }))), (ConvertTo-ReportHtml (Get-CategoryText -Result $r)),
        $(if ($tag) { '<span class="cat">· ' + (ConvertTo-ReportHtml $tag) + '</span>' } else { '' }))
    [void]$html.AppendFormat('<h3>{0}</h3><p class="summary">{1}</p>', (ConvertTo-ReportHtml (Get-ResultText $r 'title')), (ConvertTo-ReportHtml (Get-ResultText $r 'summary')))
    if ($accepted) { [void]$html.AppendFormat('<div class="fixed">{0}</div>', (ConvertTo-ReportHtml (Get-Text -Key 'report.ackNote' -Arguments @{ severity = "@severity.$($r.OriginalSeverity)" }))) }

    $details = Get-ResultText $r 'details'
    if ($details) {
        $caption = if ($sev -in 'OK', 'Info') { 'card.whatChecked' } else { 'card.whatsWrong' }
        [void]$html.AppendFormat('<h4>{0}</h4><p>{1}</p>', (ConvertTo-ReportHtml (Get-Text -Key $caption)), (ConvertTo-ReportHtml $details))
    }
    $why = Get-ResultText $r 'why'
    if ($why) { [void]$html.AppendFormat('<h4>{0}</h4><p>{1}</p>', (ConvertTo-ReportHtml (Get-Text -Key 'card.why')), (ConvertTo-ReportHtml $why)) }
    $steps = @(Get-ResultText $r 'steps' | Where-Object { $_ })
    if ($steps.Count) {
        [void]$html.AppendFormat('<h4>{0}</h4><ol>', (ConvertTo-ReportHtml (Get-Text -Key 'card.howToFix')))
        foreach ($step in $steps) { [void]$html.AppendFormat('<li>{0}</li>', (ConvertTo-ReportHtml $step)) }
        [void]$html.Append('</ol>')
    }
    if ($r.Command) {
        [void]$html.AppendFormat('<h4>{0}</h4><pre>{1}</pre>', (ConvertTo-ReportHtml (Get-Text -Key 'card.commandCheck')), (ConvertTo-ReportHtml $r.Command))
    }
    $fixOutcomes = if ($r.Source -eq 'Agent') { $script:AgentFixOutcomes } elseif ($r.Source -in 'Live', 'Mock') { $script:FixOutcomes }
    if ($fixOutcomes -and $fixOutcomes.ContainsKey($r.Id)) {
        [void]$html.AppendFormat('<div class="fixed">{0}</div>', (ConvertTo-ReportHtml (Get-Text -Key 'report.cardFixed' -Arguments @{ outcome = "@fix.outcome.$($fixOutcomes[$r.Id])" })))
    }
    [void]$html.Append('</section>')
    return $html.ToString()
}

# Builds the report in -Language (en / uk), whatever the UI language is; the UI language is restored afterwards.
function New-HtmlReport {
    param([string]$Language = $script:Language, [switch]$HideNames)
    $uiLanguage = $script:Language
    try {
        Set-Language -Code $Language
        $script:ReportMode = $true          # {tool:...} in steps: "... in PC Scanner" instead of "... below"
        $script:ReportHideNames = [bool]$HideNames
        $script:ReportNames = if ($HideNames) { Get-ReportNameMap } else { @() }
        return (New-HtmlReportBody -HideNames:$HideNames)
    }
    finally {
        $script:ReportMode = $false
        $script:ReportHideNames = $false
        $script:ReportNames = @()
        Set-Language -Code $uiLanguage
    }
}

function New-HtmlReportBody {
    param([switch]$HideNames)
    $info = Get-ReportInfo -HideNames:$HideNames
    $scan = $script:LastScan
    $results = if ($scan) { @($scan.Results) } else { @() }
    $now = Get-Date
    $h = { param($text) ConvertTo-ReportHtml $text }
    $isRemote = $scan -and $scan.Context -and $scan.Context.Source -ne 'Local'

    $out = New-Object System.Text.StringBuilder
    [void]$out.AppendFormat('<!DOCTYPE html><html lang="{0}"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">', $script:Language)
    $computer = Get-ComputerHeaderText -Info $info
    [void]$out.AppendFormat('<title>{0}</title><style>{1}</style></head><body><div class="page">',
        (& $h (Get-Text -Key 'report.pageTitle' -Arguments @{ pc = $computer.Title; date = $now.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) })), (Get-ReportCss))

    # --- title + meta
    $scanText = if ($scan) { Get-Text -Key 'report.scan' -Arguments @{ mode = "@mode.$($scan.Mode)"; time = $scan.Finished.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) } } else { Get-Text -Key 'report.noScan' }
    [void]$out.AppendFormat('<header class="top"><div><h1>{0}</h1><div class="sub">{1}</div></div><div class="meta">',
        (& $h (Get-Text -Key 'report.title')), (& $h (Get-Text -Key 'report.subtitle')))
    [void]$out.AppendFormat('<div>{0}: <b>{1}</b></div>', (& $h (Get-Text -Key 'report.profile')), (& $h (Get-Text -Key "profile.$script:Profile")))
    if ($isRemote) { [void]$out.AppendFormat('<div><b>{0}</b></div>', (& $h (Get-Text -Key 'ticket.remote' -Arguments @{ name = $scan.Context.TargetHost; ip = [string]$scan.Context.TargetIP; operator = $scan.Context.OperatorUser; operatorPc = $scan.Context.OperatorHost }))) }
    [void]$out.AppendFormat('<div>{0}</div>', (& $h $scanText))
    [void]$out.AppendFormat('<div>{0}</div>', (& $h (Get-Text -Key 'report.created' -Arguments @{ time = $now.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) })))
    [void]$out.AppendFormat('<div>{0}</div></div></header>', (& $h (Get-Text -Key $(if ($(if ($scan -and $scan.Context) { $scan.Context.Elevated } else { Test-IsAdmin })) { 'report.admin' } else { 'report.notAdmin' }))))

    # --- system
    [void]$out.AppendFormat('<h2>{0}</h2><div class="tiles">', (& $h (Get-Text -Key 'report.system')))
    [void]$out.Append((New-ReportTile -CaptionKey 'header.computer' -Value $computer.Title -Detail ((@($computer.Detail, $computer.Join) | Where-Object { $_ }) -join ' · ')))
    $windows = Get-WindowsHeaderText -Info $info
    [void]$out.Append((New-ReportTile -CaptionKey 'header.windows' -Value $windows.Title -Detail $windows.Detail))
    $network = Get-NetworkHeaderText -Info $info
    [void]$out.Append((New-ReportTile -CaptionKey 'header.network' -Value $network.Title -Detail $network.Detail))
    $battery = $info.Battery
    if ($battery -and $battery.Present) { $batteryValue = '{0}%' -f $battery.Percent; $batteryDetail = if ($battery.State) { Get-Text -Key "battery.$($battery.State)" } else { '' } }
    elseif ($battery) { $batteryValue = Get-Text -Key 'header.batteryNone'; $batteryDetail = Get-Text -Key 'header.batteryNoneDetail' }
    else { $batteryValue = Get-Text -Key 'header.readError'; $batteryDetail = '' }
    [void]$out.Append((New-ReportTile -CaptionKey 'header.battery' -Value $batteryValue -Detail $batteryDetail))
    $diskHtml = foreach ($disk in @($info.disks | Where-Object { $_ })) {
        $size = [double]$disk.sizeGB; $free = [double]$disk.freeGB
        $usedPct = if ($size -gt 0) { [math]::Round(100 * ($size - $free) / $size) } else { 0 }
        $severity = if ($size -gt 0 -and (-not $disk.kind -or $disk.kind -eq 'data')) { Get-FreeSpaceSeverity -FreeGB $free -FreePercent (100 * $free / $size) } else { 'OK' }
        $color = @{ Critical = 'var(--crit)'; Warning = 'var(--warn)'; OK = 'var(--accent)' }[$severity]
        '<div class="disk"><b>{0}</b> {1}<div class="bar"><i style="width:{2}%;background:{3}"></i></div></div>' -f (& $h $disk.drive),
            (& $h (Get-Text -Key 'report.diskLine' -Arguments @{ free = $free; size = $size })), $usedPct, $color
    }
    [void]$out.Append((New-ReportTile -CaptionKey 'header.disks' -Value '' -ExtraHtml ($diskHtml -join '')))
    [void]$out.Append('</div>')

    # --- summary counters
    [void]$out.AppendFormat('<h2>{0}</h2><div class="counts">', (& $h (Get-Text -Key 'report.summary')))
    foreach ($sev in 'Critical', 'Warning', 'OK', 'Info', 'Unknown') {
        $n = @($results | Where-Object { $_.Severity -eq $sev }).Count
        if ($sev -in 'Info', 'Unknown' -and $n -eq 0) { continue }
        [void]$out.AppendFormat('<div class="count {0}"><div class="n">{1}</div><div class="l">{2}</div></div>', $sev, $n, (& $h (Get-Text -Key "severity.$sev")))
    }
    [void]$out.Append('</div>')

    # --- results (already sorted: most severe first)
    [void]$out.AppendFormat('<h2>{0}</h2>', (& $h (Get-Text -Key 'report.results' -Arguments @{ count = $results.Count })))
    if (-not $results.Count) { [void]$out.AppendFormat('<p class="note">{0}</p>', (& $h (Get-Text -Key 'report.noScan'))) }
    foreach ($result in $results) { [void]$out.Append((New-ReportCard -Result $result)) }

    # --- fixes of this session (same data as the action log)
    [void]$out.AppendFormat('<h2>{0}</h2>', (& $h (Get-Text -Key 'report.fixes')))
    $history = @(Get-ScanFixHistory -Context $(if ($scan) { $scan.Context }))
    if ($history.Count) {
        $rp = $script:RestorePointStatus
        if ($rp -and -not $isRemote) {
            [void]$out.AppendFormat('<p class="note">{0}</p>', (& $h (Get-Text -Key 'ticket.restorePoint' -Arguments @{
                            status = Get-Text -Key "fix.rp.status.$($rp.Key)" -Arguments @{ time = $(if ($rp.Time) { $rp.Time.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture) } else { '' }) } })))
        }
        [void]$out.Append('<table><thead><tr>')
        foreach ($col in 'time', 'fix', 'command', 'exit', 'result') { [void]$out.AppendFormat('<th>{0}</th>', (& $h (Get-Text -Key "report.col.$col"))) }
        [void]$out.Append('</tr></thead><tbody>')
        foreach ($entry in $history) {
            $resultText = Get-FixOutcomeText -Outcome $entry.Outcome -Reason $(if ($entry.PSObject.Properties['Reason']) { $entry.Reason })
            if ($entry.RecheckCheckId) {
                $resultText += ' · ' + (Get-Text -Key 'report.recheck' -Arguments @{ category = "@category.$($entry.RecheckCheckId)"; ok = $entry.RecheckOk; total = $entry.RecheckTotal })
            }
            # the program's own output stays as Windows wrote it (its language), shown as raw output
            $outputHtml = if ($entry.Output) { '<br><code>{0}</code>' -f (& $h $entry.Output) } else { '' }
            [void]$out.AppendFormat('<tr><td>{0}</td><td>{1}</td><td><code>{2}</code></td><td>{3}</td><td>{4}{5}</td></tr>',
                $entry.Time.ToString('HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture), (& $h (Get-Text -Key "fixes.$($entry.FixId).title")), (& $h $entry.Command), (& $h $entry.ExitCode), (& $h $resultText), $outputHtml)
        }
        [void]$out.Append('</tbody></table>')
    }
    else { [void]$out.AppendFormat('<p class="note">{0}</p>', (& $h (Get-Text -Key 'report.fixesNone'))) }

    # --- "What's using space": generic names only
    $spaceDrives = @(if (-not $isRemote) { Get-SpaceSummary })
    if ($spaceDrives.Count) {
        [void]$out.AppendFormat('<h2>{0}</h2>', (& $h (Get-Text -Key 'report.space')))
        foreach ($drive in $spaceDrives) {
            [void]$out.AppendFormat('<p class="note">{0}</p><table><tbody>', (& $h (Get-Text -Key 'ticket.spaceDrive' -Arguments @{ drive = $drive.Drive; skipped = $drive.Skipped })))
            foreach ($item in $drive.Items) { [void]$out.AppendFormat('<tr><td>{0}</td><td>{1}</td></tr>', (& $h $item.Name), (& $h $item.Size)) }
            [void]$out.Append('</tbody></table>')
        }
    }

    # --- summary of the last "Fix all safe issues" run
    $batch = if ($isRemote) { $null } else { $script:BatchSummary }
    if ($batch) {
        $totals = Get-BatchTotals -Items $batch.Items
        [void]$out.AppendFormat('<h2>{0}</h2><p class="note">{1}</p><table><thead><tr><th>{2}</th><th>{3}</th><th>{4}</th><th>{5}</th></tr></thead><tbody>',
            (& $h (Get-Text -Key 'fixes.fixAllSafe.title')),
            (& $h (Get-Text -Key 'batch.reportLine' -Arguments @{ time = $batch.Started.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture); duration = (Format-Duration -Milliseconds $batch.DurationMs); fixed = $totals.Fixed; still = $totals.Still; failed = $totals.Failed; unverified = $totals.Unverified })),
            (& $h (Get-Text -Key 'report.col.result')), (& $h (Get-Text -Key 'report.col.fix')), (& $h (Get-Text -Key 'report.col.command')), (& $h (Get-Text -Key 'report.col.exit')))
        foreach ($item in $batch.Items) {
            [void]$out.AppendFormat('<tr><td>{0}</td><td>{1}</td><td><code>{2}</code></td><td>{3}</td></tr>',
                (& $h (Get-Text -Key "batch.outcome.$($item.Outcome)")), (& $h (Get-Text -Key "fixes.$($item.FixId).title")), (& $h $item.Command), (& $h $item.ExitCode))
        }
        [void]$out.Append('</tbody></table>')
    }

    # --- footer
    [void]$out.AppendFormat('<footer><div>{0}</div><div>{1}</div>', (& $h (Get-Text -Key 'report.footer')), (& $h (Get-Text -Key 'report.privacy')))
    if ($HideNames) { [void]$out.AppendFormat('<div>{0}</div>', (& $h (Get-Text -Key 'report.namesHidden'))) }
    [void]$out.Append('</footer></div></body></html>')
    return $out.ToString()
}

# Writes reports\PCScanner_<PC>_<date>_<time>_<EN|UA>.html, one file per language (same time stamp),
# opens them and returns the full paths.
function Save-HtmlReport {
    param([string[]]$Languages = @($script:Language), [switch]$HideNames, [switch]$NoOpen)
    $pc = if ($HideNames) { 'PC-1' } elseif ($script:LastScan -and $script:LastScan.Context) { $script:LastScan.Context.TargetHost } else { $env:COMPUTERNAME }
    $pc = $pc -replace '[^\w-]', '_'
    if (-not (Test-Path -LiteralPath $script:Paths.Reports)) { New-Item -ItemType Directory -Path $script:Paths.Reports -Force | Out-Null }
    $stamp = (Get-Date).ToString('yyyy-MM-dd_HH-mm-ss', [Globalization.CultureInfo]::InvariantCulture)
    foreach ($language in $Languages) {
        $file = Join-Path $script:Paths.Reports ('PCScanner_{0}_{1}_{2}.html' -f $pc, $stamp, $script:ReportLanguages[$language])
        $html = New-HtmlReport -Language $language -HideNames:$HideNames
        [IO.File]::WriteAllText($file, $html, (New-Object Text.UTF8Encoding $false))
        Write-Log "HTML report saved: $file (names hidden: $([bool]$HideNames), language: $language, profile: $script:Profile)"
        if (-not $NoOpen) { Start-Process -FilePath $file }
        $file
    }
}

# Top-bar button: asks where it goes and whether to hide names, then saves and opens the report.
function Invoke-SaveReport {
    if (-not $script:LastScan -and $script:FixHistory.Count -eq 0) { return }
    $option = @{ Text = Get-Text -Key 'report.hideNames'; IsChecked = $false }
    # language names are written in their own language, so they read the same in both UIs
    $choice = @{
        Caption  = Get-Text -Key 'report.langCaption'
        Options  = [ordered]@{ en = 'English'; uk = 'Українська'; both = Get-Text -Key 'report.langBoth' }
        Selected = $script:Language
    }
    $go = Show-ConfirmDialog -Title (Get-Text -Key 'report.dialogTitle') -Message (Get-Text -Key 'report.dialogText') `
        -Notes @((Get-Text -Key 'report.privacy')) -ConfirmText (Get-Text -Key 'report.save') -CancelText (Get-Text -Key 'dialog.cancel') `
        -Option $option -Choice $choice
    if (-not $go) { return }
    $languages = if ($choice.Selected -eq 'both') { @($script:ReportLanguages.Keys) } else { @($choice.Selected) }
    try { [void](Save-HtmlReport -Languages $languages -HideNames:([bool]$option.IsChecked)) }
    catch { throw (Get-Text -Key 'report.failed' -Arguments @{ message = $_.Exception.Message }) }
}
