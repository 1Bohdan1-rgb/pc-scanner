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
# productState: the second byte tells whether real-time scanning is on (0x10 bit).
function Get-RegisteredAntivirus {
    foreach ($product in @(Get-CimInstance -Namespace 'root/SecurityCenter2' -ClassName AntivirusProduct -ErrorAction Stop)) {
        $state = [int]$product.productState
        [pscustomobject]@{
            Name      = [string]$product.displayName
            Enabled   = (($state -shr 8) -band 0x10) -ne 0
            IsDefender = Test-DefenderProduct -Name ([string]$product.displayName) -Path ([string]$product.pathToSignedProductExe)
        }
    }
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
    Policy       policy switches
    Threats      detections of the last 30 days: Name, Time, Removed
#>
function Get-DefenderFacts {
    param([int]$ThreatDays = 30)
    $facts = [pscustomobject]@{
        OtherAv = @(); OtherAvError = $null
        Status = $null; StatusError = $null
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
            Antivirus     = [bool]$s.AntivirusEnabled
            RealTime      = [bool]$s.RealTimeProtectionEnabled
            Tamper        = [bool]$s.IsTamperProtected
            SigUpdated    = $s.AntivirusSignatureLastUpdated
            SigVersion    = [string]$s.AntivirusSignatureVersion
            QuickScanEnd  = $s.QuickScanEndTime
        }
    }
    catch { $facts.StatusError = $_.Exception.Message }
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
