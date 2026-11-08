<#
    REAL check: Microsoft Defender. Read-only. Facts: Get-DefenderFacts (Defender.Collect.ps1).

      def-1-protection   real-time protection on/off (+ tamper protection, shown only)  Critical if off
                         - another active antivirus: one OK card, Defender is not judged
      def-2-signatures   age of the antivirus signatures        Warning > 3 days, Critical > 7 days
      def-3-scan         last quick scan                        Warning > 14 days or never
      def-4-threats      detections of the last 30 days         Critical if one was not removed; all removed = Info (history)
    Texts: src\lang\*.json under result.def*.
#>

# From src\config\thresholds.json (section "defender").
$script:DefenderLimits = @{
    SigWarningDays  = Get-Threshold 'defender.signatureWarningDays'
    SigCriticalDays = Get-Threshold 'defender.signatureCriticalDays'
    ScanWarningDays = Get-Threshold 'defender.quickScanWarningDays'
    ThreatDays      = Get-Threshold 'defender.threatHistoryDays'
}

$script:DefenderCommands = @{
    Status  = 'Get-MpComputerStatus | Select-Object AMRunningMode, RealTimeProtectionEnabled, IsTamperProtected, AntivirusSignatureLastUpdated, AntivirusSignatureVersion, QuickScanEndTime'
    OtherAv = 'Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntivirusProduct | Select-Object displayName, productState'
    Threats = ('$since = (Get-Date).AddDays(-{0}); Get-MpThreatDetection | Where-Object InitialDetectionTime -gt $since | Select-Object ThreatID, InitialDetectionTime, ActionSuccess; Get-MpThreat | Select-Object ThreatID, ThreatName' -f $script:DefenderLimits.ThreatDays)
}

function Format-DayCount {
    param([datetime]$Since, [datetime]$Now)
    [int][math]::Floor(($Now - $Since).TotalDays)
}

function ConvertTo-DefenderResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:DefenderCommands
    $limits = $script:DefenderLimits
    if ($Facts.OtherAvError) { Write-Log "Security Center antivirus list unavailable: $($Facts.OtherAvError)" }

    # Another antivirus is active: Defender is passive by design, so it is not a problem.
    if (@($Facts.OtherAv).Count) {
        New-ScanResult -Id 'def-1-protection' -CheckId 'defender' -Severity OK -TextKey 'defOtherAv' -Command $cmd.OtherAv `
            -TextArgs @{ name = (@($Facts.OtherAv) -join ', ') }
        return
    }
    $s = $Facts.Status
    if (-not $s) {
        New-CheckFailedResult -CheckId 'defender' -Id 'def-1-error' -PartKey 'def.part.status' -Message $Facts.StatusError -Command $cmd.Status
        return
    }
    $onOff = { param([bool]$Value) if ($Value) { '@def.on' } else { '@def.off' } }

    # 1. real-time protection (+ tamper protection, shown only)
    $realtimeOn = $s.RealTime -and $s.Antivirus
    New-ScanResult -Id 'def-1-protection' -CheckId 'defender' -Severity $(if ($realtimeOn) { 'OK' } else { 'Critical' }) `
        -TextKey $(if ($realtimeOn) { 'defRealtimeOK' } else { 'defRealtimeOff' }) -Command $cmd.Status `
        -TextArgs @{
            tamper = & $onOff $s.Tamper
            policy = $(if ($Facts.Policy.RealtimeOff -or $Facts.Policy.DefenderOff) { '@def.policyYes' } else { '@def.policyNo' })
            mode   = Get-TextRef -Prefix 'def.mode' -Value $s.Mode
        }

    # 2. signatures
    if ($s.SigUpdated) {
        $days = Format-DayCount -Since $s.SigUpdated -Now $Facts.Now
        $key = if ($days -gt $limits.SigCriticalDays) { 'defSigVeryOld' } elseif ($days -gt $limits.SigWarningDays) { 'defSigOld' } else { 'defSigOK' }
        New-ScanResult -Id 'def-2-signatures' -CheckId 'defender' -Severity @{ defSigVeryOld = 'Critical'; defSigOld = 'Warning'; defSigOK = 'OK' }[$key] `
            -TextKey $key -Command $cmd.Status `
            -TextArgs @{ date = $s.SigUpdated.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture); days = $days; version = $s.SigVersion }
    }

    # 3. last quick scan
    if ($s.QuickScanEnd) {
        $days = Format-DayCount -Since $s.QuickScanEnd -Now $Facts.Now
        $old = $days -gt $limits.ScanWarningDays
        New-ScanResult -Id 'def-3-scan' -CheckId 'defender' -Severity $(if ($old) { 'Warning' } else { 'OK' }) `
            -TextKey $(if ($old) { 'defScanOld' } else { 'defScanOK' }) -Command $cmd.Status `
            -TextArgs @{ date = $s.QuickScanEnd.ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture); days = $days }
    }
    else {
        New-ScanResult -Id 'def-3-scan' -CheckId 'defender' -Severity Warning -TextKey 'defScanNever' -Command $cmd.Status
    }

    # 4. threats of the last 30 days (name and date only)
    if ($Facts.ThreatsError) {
        New-CheckFailedResult -CheckId 'defender' -Id 'def-4-error' -PartKey 'def.part.threats' -Message $Facts.ThreatsError -Command $cmd.Threats
    }
    elseif (@($Facts.Threats).Count) {
        $notRemoved = @($Facts.Threats | Where-Object { -not $_.Removed }).Count
        New-ScanResult -Id 'def-4-threats' -CheckId 'defender' -Severity $(if ($notRemoved) { 'Critical' } else { 'Info' }) `
            -TextKey 'defThreats' -Command $cmd.Threats `
            -TextArgs @{
                count = @($Facts.Threats).Count
                list  = (@($Facts.Threats | Select-Object -First 5 | ForEach-Object { [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0} ({1:yyyy-MM-dd})', $_.Name, $_.Time) }) -join '; ')
            }
    }
    else {
        New-ScanResult -Id 'def-4-threats' -CheckId 'defender' -Severity OK -TextKey 'defThreatsNone' -Command $cmd.Threats
    }
}
