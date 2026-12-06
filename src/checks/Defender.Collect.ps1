<#
    Data collection for the Defender check. Read-only, BACKGROUND worker, built-in cmdlets only.
    The rules (OK / Warning / Critical) are applied in Defender.ps1.
#>

# Exact names only: "Bitdefender ..." also contains "defender" but is another antivirus.
function Test-DefenderProduct {
    param([string]$Name, [string]$Path)
    return ($Path -like 'windowsdefender*' -or $Name -in 'Windows Defender', 'Microsoft Defender Antivirus', 'Microsoft Defender')
}

# Antivirus products registered in Windows Security Center (not on Windows Server).
# productState, bits 12-15: 0 off, 1 on, 2 snoozed, 3 expired. Only "on" protects: the bit 0x1000 alone is also set for
# "expired". Read the same way as the firewall's (Security.Collect.ps1).
# Microsoft does NOT document this bit layout officially (only the four states, WSC_SECURITY_PRODUCT_STATE): it is taken
# from the community and checked on the development PC, where only "on" could be seen (Defender = 0x061100).
function Get-RegisteredAntivirus {
    foreach ($product in @(Get-CimInstance -Namespace 'root/SecurityCenter2' -ClassName AntivirusProduct -ErrorAction Stop)) {
        $state = [int]$product.productState
        [pscustomobject]@{
            Name      = [string]$product.displayName
            Enabled   = (($state -shr 12) -band 0xF) -eq 1
            IsDefender = Test-DefenderProduct -Name ([string]$product.displayName) -Path ([string]$product.pathToSignedProductExe)
        }
    }
}

# WinDefend, for when Defender reports no status: 'Stopped', 'Running', ... 'absent' = removed; $null = not readable.
function Get-DefenderServiceState {
    try { [string](Get-Service -Name WinDefend -ErrorAction Stop).Status }
    catch { if ($_.FullyQualifiedErrorId -like 'NoServiceFoundForGivenName*') { 'absent' } else { $null } }
}

# Group Policy / Intune values that switch Defender parts off (only reported, never changed).
function Get-DefenderPolicy {
    $base = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender'
    $read = {
        param($Path, $Name)
        try { (Get-ItemProperty -Path $Path -Name $Name -ErrorAction Stop).$Name } catch { $null }
    }
    [pscustomobject]@{
        DefenderOff = (& $read $base 'DisableAntiSpyware') -eq 1
        RealtimeOff = (& $read "$base\Real-Time Protection" 'DisableRealtimeMonitoring') -eq 1
    }
}

<#
    OtherAv      names of enabled non-Defender antivirus products (Defender is then passive)
    Status       Get-MpComputerStatus essentials, or $null with StatusError
    Service      WinDefend's state, read only when there is no Status
    Policy       policy switches
    Threats      detections of the last 30 days: Name, Time, Removed
#>
function Get-DefenderFacts {
    param([int]$ThreatDays = 30)
    $facts = [pscustomobject]@{
        OtherAv = @(); OtherAvError = $null
        Status = $null; StatusError = $null; Service = $null
        Policy = $null
        Threats = @(); ThreatsError = $null
        Now = Get-Date
    }
    try { $facts.OtherAv = @(Get-RegisteredAntivirus | Where-Object { $_.Enabled -and -not $_.IsDefender } | ForEach-Object { $_.Name }) }
    catch { $facts.OtherAvError = $_.Exception.Message }

    try {
        $s = Get-MpComputerStatus -ErrorAction Stop
        $facts.Status = [pscustomobject]@{
            Mode          = [string]$s.AMRunningMode          # Normal / Passive Mode / EDR Block Mode
            # $null stays $null ("not reported"): [bool]$null would read as "off" and turn into a Critical finding
            Antivirus     = $(if ($null -ne $s.AntivirusEnabled) { [bool]$s.AntivirusEnabled } else { $null })
            RealTime      = $(if ($null -ne $s.RealTimeProtectionEnabled) { [bool]$s.RealTimeProtectionEnabled } else { $null })
            Tamper        = [bool]$s.IsTamperProtected
            SigUpdated    = $s.AntivirusSignatureLastUpdated
            SigVersion    = [string]$s.AntivirusSignatureVersion
            QuickScanEnd  = $s.QuickScanEndTime
        }
    }
    catch { $facts.StatusError = $_.Exception.Message; $facts.Service = Get-DefenderServiceState }
    $facts.Policy = Get-DefenderPolicy

    try {
        $since = (Get-Date).AddDays(-$ThreatDays)
        $detections = @(Get-MpThreatDetection -ErrorAction Stop | Where-Object { $_.InitialDetectionTime -gt $since })
        if ($detections.Count) {
            $names = @{}
            foreach ($threat in @(Get-MpThreat -ErrorAction SilentlyContinue)) { $names[[string]$threat.ThreatID] = [string]$threat.ThreatName }
            $facts.Threats = @($detections | Sort-Object InitialDetectionTime -Descending | ForEach-Object {
                    [pscustomobject]@{
                        Name    = $(if ($names[[string]$_.ThreatID]) { $names[[string]$_.ThreatID] } else { "ThreatID $($_.ThreatID)" })
                        Time    = $_.InitialDetectionTime
                        Removed = [bool]$_.ActionSuccess
                    }
                })
        }
    }
    catch { $facts.ThreatsError = $_.Exception.Message }
    return $facts
}
