<#
    "This is my setting": a finding the person accepts as intended on THIS PC (the UAC prompt off, many startup
    items, a public network profile, ...). Presentation only - no check changes what it finds.

      which      only the text keys in $script:AcknowledgeableKeys (settings a person can choose), rated Warning or
                 Info. Critical only for $script:AcknowledgeableCriticalKeys (automatic sign-in with a stored
                 password - a kiosk does it on purpose) and only after a separate warning.
                 Windows Firewall off is one only while ANOTHER firewall is active (secFirewallThirdParty, Info).
                 Without one (secFirewallOff / Policy / Stopped) never, and an older record does not silence it.
                 Defender off is never one: it costs nothing only while ANOTHER antivirus is active, and then the check
                 itself says OK (Defender.ps1). Without one the PC is unprotected; an older record does not silence it.
                 Faults are never settings: hardware, disk (SMART), file damage, blue screens, updates, Defender
                 signatures / threats, licence - not listed, and Set-Acknowledgement refuses them directly. A feature
                 switched OFF on purpose is a setting (Search, memory dumps, the time service); the same feature
                 failing is not (Search stopped or with errors, a clock that is off, blue screens themselves).
                 Audit 1.2 (11.2026): sizes (caches, index, Outlook data), Office out of support, old profiles and a
                 muted / missing speaker or microphone stay off the list - a state or a risk, not a choice.
      level      the record keeps the level it was accepted at: accepted as Warning and rated Critical later = a
                 problem again (a worse state than the one the person agreed to).
      matched    by result Id + TextKey (never by text): a finding that changes ("not asked" -> "UAC off") is new.
      kept       acknowledged.json next to Start.bat, per machine: MachineGuid (HKLM\SOFTWARE\Microsoft\Cryptography),
                 so a renamed PC keeps its choices and another PC on the same stick never sees them. Records of the
                 first version were kept per PC name: they still count on that PC and move to its MachineGuid at
                 the next change.
      shown      in their own section "Your settings" at the end of the list, as Info with "Accepted by you" and a
                 button to count it as a problem again; not in the health score, never offered for fixing (no button on
                 the card or in Quick tools, one shared "next" line and no steps - Get-ResultText). "Enable again"
                 stays: it takes back PC Scanner's own change. tests\Acknowledged.Tests.ps1 goes through the list. The
                 ticket and the report say "accepted by the user", so IT sees it was a choice. Only Live results.
#>

$script:AcknowledgeableKeys = @(
    # security settings a person or company can choose on purpose
    'secUacNoPrompt', 'secFirewallThirdParty', 'secSmb1Client', 'secRdpNoNla', 'secAutoLogon', 'secAutoRunOn', 'secAdminDaily',
    'secBuiltinOn', 'secLockLong', 'secLockNone', 'secRemoteTools'
    # the milder sides of the same choices (Info): Remote Desktop with NLA, a domain password that never expires
    'secRdpOn', 'usrPasswordNever'
    # performance habits and settings (a page file switched off with plenty of RAM: Info, as with little RAM)
    'perfStartupMany', 'perfPagefileOff', 'perfPagefileOffBigRam', 'perfPagefileSmall', 'perfPowerSaver', 'perfUptimeLong'
    # Windows features switched off on purpose: Search (speed), memory dumps (disk space), the time service (a VM
    # synchronised by its host, another NTP client - a clock that is really off still shows on its own card), camera /
    # microphone access (privacy)
    'srchServiceDisabled', 'stabDumpsOff', 'timeServiceDisabled', 'audPrivacyBlocked'
    # network and access (DNS set by hand: Info, as an unusual one can be accepted)
    'nacNetPublic', 'nacProxySet', 'nacDnsUnusual', 'nacDnsManual', 'nacHostsMoved'
    # a work laptop used outside the office: its office drives, proxy and printer are not reachable at home
    'nacDrivesDown', 'nacProxyDead', 'prnDefaultProblem', 'prnDefaultOffline'
    # encryption, firmware
    'encOffLaptop', 'supSecureBootOff', 'supLegacyBios', 'supWin10Ended'
    # OneDrive off in any of its ways: not using it is a choice, not a fault
    'odNotRunning', 'odPolicyOff', 'odNotSignedIn', 'odNotInstalled'
    # ... and in its parts: Desktop / Documents not backed up to it (Warning on a Work PC), only a personal account
    'odKfmOff', 'odPersonalOnly'
    # a vendor overclocking utility that is not used (thresholds.json vendorUtilities): Info
    'hygVendorUtility'
    # other choices
    'hygServicesStopped', 'offOfficePreview', 'prnSpoolerDisabled', 'offTeamsClassic', 'timeKeyboardUs'
    # auto sign-in of a kiosk (Critical: only with the extra warning)
    'secAutoLogonPassword'
)
$script:AcknowledgeableSeverities = @('Warning', 'Info')
# Settings that may be accepted also when the check rates them Critical: a kiosk signs in by itself on purpose - a
# fault never is a choice, and neither is a PC without an active antivirus or firewall.
$script:AcknowledgeableCriticalKeys = @('secAutoLogonPassword')

# ---------- which machine ----------
# 'guid:<MachineGuid>' - unique per Windows installation, survives a rename; 'pc:<name>' when it cannot be read.
function Get-MachineId {
    if ($script:MachineIdCache) { return $script:MachineIdCache }
    $guid = $null
    try {
        $hklm = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', 'Registry64')      # also from a 32-bit PowerShell
        try { $key = $hklm.OpenSubKey('SOFTWARE\Microsoft\Cryptography'); if ($key) { $guid = [string]$key.GetValue('MachineGuid'); $key.Dispose() } }
        finally { $hklm.Dispose() }
    }
    catch { }
    $script:MachineIdCache = if ($guid -match '^[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}$') { "guid:$($guid.ToLowerInvariant())" } else { "pc:$env:COMPUTERNAME" }
    $script:MachineIdCache
}

# A key of the first version of the file (a bare PC name), not a machine id.
function Test-LegacyAckKey { param([string]$Key) $Key -and $Key -notmatch '^(guid|pc):' }

# ---------- the file: { "guid:<MachineGuid>": [ { "id", "key", "sev", "at", "pc" } ] } ----------
function Read-Acknowledgements {
    $all = @{}
    if (-not (Test-MachineDataUsable)) { return $all }      # an installed copy's machine folder that is not safe: nothing accepted
    try {
        if (Test-Path -LiteralPath $script:Paths.Acknowledged) {
            $parsed = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $script:Paths.Acknowledged -Raw -Encoding UTF8)
            foreach ($pc in @($parsed.PSObject.Properties)) {
                $all[$pc.Name] = @(foreach ($record in @($pc.Value)) {
                        if ($record.id -and $record.key) {
                            # the level it was accepted at; records of the first version were Warning / Info only
                            $sev = if ([string]$record.sev -in 'Critical', 'Warning', 'Info') { [string]$record.sev } else { 'Warning' }
                            [pscustomobject]@{ id = [string]$record.id; key = [string]$record.key; sev = $sev; at = [string]$record.at; pc = [string]$record.pc }
                        }
                    })
            }
        }
    }
    catch { Write-Log -Level WARN -Message "acknowledged.json could not be read, nothing is treated as accepted: $($_.Exception.Message)"; return @{} }
    $all
}

function Save-Acknowledgements {
    param([hashtable]$All)
    if (-not (Test-MachineDataUsable)) { Write-Log -Level WARN -Message 'acknowledged.json not saved: the machine data folder is not safe.'; return }
    try {
        $ordered = [ordered]@{}
        foreach ($pc in @($All.Keys | Sort-Object)) { if (@($All[$pc]).Count) { $ordered[$pc] = @($All[$pc]) } }
        $json = if ($ordered.Count) { ConvertTo-Json -InputObject $ordered -Depth 4 } else { '{}' }
        [IO.File]::WriteAllText($script:Paths.Acknowledged, $json, (New-Object Text.UTF8Encoding $false))
    }
    catch { Write-Log -Level WARN -Message "acknowledged.json could not be saved (read-only media?): $($_.Exception.Message)" }
}

# This machine's accepted findings: its MachineGuid records, plus first-version records kept under its PC name.
function Get-MyAcknowledgements {
    param([string]$Machine = (Get-MachineId), [string]$Pc = $env:COMPUTERNAME, [hashtable]$All = (Read-Acknowledgements))
    $records = @($All[$Machine] | Where-Object { $_ })
    if ((Test-LegacyAckKey $Pc) -and $All.ContainsKey($Pc)) {
        foreach ($old in @($All[$Pc] | Where-Object { $_ })) {
            if (-not @($records | Where-Object { $_.id -eq $old.id -and $_.key -eq $old.key }).Count) { $records += $old }
        }
    }
    $records
}

# ---------- decisions ----------
# The severity the check gave, also for a card that is shown as accepted.
function Get-ResultBaseSeverity {
    param([Parameter(Mandatory)]$Result)
    if ($Result.PSObject.Properties['OriginalSeverity'] -and $Result.OriginalSeverity) { return [string]$Result.OriginalSeverity }
    [string]$Result.Severity
}

# Can this finding be accepted as "my setting"? This PC's own result, a listed setting, Warning or Info; Critical only
# for the protection settings in $script:AcknowledgeableCriticalKeys.
function Test-CanAcknowledge {
    param([Parameter(Mandatory)]$Result)
    $key = [string]$Result.TextKey
    $severity = Get-ResultBaseSeverity -Result $Result
    [bool]($Result.Source -eq 'Live' -and $script:AcknowledgeableKeys -contains $key -and
        ($script:AcknowledgeableSeverities -contains $severity -or ($severity -eq 'Critical' -and $script:AcknowledgeableCriticalKeys -contains $key)))
}

# Accepting it needs the extra "this switches protection off" warning (a Critical setting).
function Test-AcknowledgeNeedsWarning {
    param([Parameter(Mandatory)]$Result)
    (Get-ResultBaseSeverity -Result $Result) -eq 'Critical'
}

# Does the record still cover the finding? Not when the check now rates it worse than when it was accepted.
function Test-AckRecordCovers {
    param([Parameter(Mandatory)]$Record, [Parameter(Mandatory)]$Result)
    $rank = @{ Critical = 0; Warning = 1; Info = 2 }
    $now = Get-ResultBaseSeverity -Result $Result
    $accepted = if ($rank.ContainsKey([string]$Record.sev)) { [string]$Record.sev } else { 'Warning' }
    $rank.ContainsKey($now) -and $rank[$now] -ge $rank[$accepted]
}

# Accepted ones become Info with Acknowledged / OriginalSeverity; everything else is as the check said. Can run again
# on the same results (it first puts back what the check said). Returns the results.
function Apply-Acknowledgements {
    param([object[]]$Results, [object[]]$Records = @(Get-MyAcknowledgements))
    foreach ($r in @($Results | Where-Object { $_ })) {
        if ($r.PSObject.Properties['OriginalSeverity'] -and $r.OriginalSeverity) {
            $r.Severity = $r.OriginalSeverity
            $r.OriginalSeverity = $null
            $r.Acknowledged = $false
        }
        $accepted = @($Records | Where-Object { $_ -and $_.id -eq $r.Id -and $_.key -eq $r.TextKey -and (Test-AckRecordCovers -Record $_ -Result $r) }).Count -gt 0
        if ($accepted -and (Test-CanAcknowledge -Result $r)) {
            $r | Add-Member -NotePropertyName OriginalSeverity -NotePropertyValue $r.Severity -Force
            $r | Add-Member -NotePropertyName Acknowledged -NotePropertyValue $true -Force
            $r.Severity = 'Info'
        }
        $r
    }
}

# Accept (or count as a problem again) one finding on this machine, in the file. First-version records of this PC
# name move to the machine id here.
function Set-Acknowledgement {
    param([Parameter(Mandatory)]$Result, [bool]$On, [string]$Machine = (Get-MachineId), [string]$Pc = $env:COMPUTERNAME)
    if ($On -and -not (Test-CanAcknowledge -Result $Result)) { throw "This finding cannot be accepted as a setting: $($Result.TextKey) ($(Get-ResultBaseSeverity -Result $Result))" }
    $all = Read-Acknowledgements
    $mine = @(Get-MyAcknowledgements -Machine $Machine -Pc $Pc -All $all | Where-Object { -not ($_.id -eq $Result.Id -and $_.key -eq $Result.TextKey) })
    if ($On) {
        $mine += [pscustomobject]@{
            id = [string]$Result.Id; key = [string]$Result.TextKey; sev = (Get-ResultBaseSeverity -Result $Result)
            at = (Get-Date).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture); pc = [string]$Pc
        }
    }
    $all[$Machine] = $mine
    if ((Test-LegacyAckKey $Pc) -and $Pc -ne $Machine) { $all.Remove($Pc) }
    Save-Acknowledgements -All $all
}

# ---------- UI ----------
function Invoke-AcknowledgeFinding {
    param([Parameter(Mandatory)][string]$ResultId, [bool]$On)
    if (-not $script:LastScan) { return }
    $result = @($script:LastScan.Results | Where-Object { $_.Id -eq $ResultId })[0]
    if (-not $result) { return }
    if ($On) {
        if (-not (Test-CanAcknowledge -Result $result)) { return }
        # a Critical protection setting: a separate, plain warning that the PC stays unprotected
        $keys = if (Test-AcknowledgeNeedsWarning -Result $result) { 'card.ack.criticalTitle', 'card.ack.criticalText', 'card.ack.criticalButton' }
        else { 'card.ack.confirmTitle', 'card.ack.confirmText', 'card.ack.button' }
        $agreed = Show-ConfirmDialog -Title (Get-Text -Key $keys[0]) -Message (Get-Text -Key $keys[1]) `
            -Notes @(Get-ResultText -Result $result -Field 'title') -ConfirmText (Get-Text -Key $keys[2]) -CancelText (Get-Text -Key 'dialog.cancel')
        if (-not $agreed) { return }
    }
    Set-Acknowledgement -Result $result -On $On
    if ($On) { $script:ResultGroupExpanded[$script:MineGroup] = $true }      # the card moves to "Your settings": show it there
    Write-Log ("Finding {0} ({1}) {2} by the user." -f $result.Id, $result.TextKey, $(if ($On) { 'accepted as an intended setting' } else { 'counted as a problem again' }))
    Show-ScanResults -Results $script:LastScan.Results
}

function New-AcknowledgeButton {
    param([Parameter(Mandatory)]$Result)
    $on = -not ($Result.PSObject.Properties['Acknowledged'] -and $Result.Acknowledged)
    $button = New-Object Windows.Controls.Button
    $button.Margin = [Windows.Thickness]::new(0, 0, 8, 6)
    $button.Tag = @{ Acknowledge = $Result.Id; On = $on }
    $button.SetResourceReference([Windows.FrameworkElement]::ToolTipProperty, $(if ($on) { 'card.ack.tip' } else { 'card.ack.undoTip' }))
    $text = New-Object Windows.Controls.TextBlock
    $text.SetResourceReference([Windows.Controls.TextBlock]::TextProperty, $(if ($on) { 'card.ack.button' } else { 'card.ack.undo' }))
    $button.Content = $text
    $button.IsEnabled = -not $script:FixInProgress -and -not $script:IsScanning
    $button.add_Click({
        param($sender, $e)
        Invoke-UiAction { Invoke-AcknowledgeFinding -ResultId $sender.Tag.Acknowledge -On $sender.Tag.On }
    })
    $button
}
