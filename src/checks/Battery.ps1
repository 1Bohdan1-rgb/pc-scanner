<#
    REAL check: Battery. Read-only. Facts: Get-BatteryHealthFacts (Battery.Collect.ps1).
      bat-1-health   full-charge capacity / design capacity      Warning < 70% (worn), < 50% (badly worn) - never
                     Critical: a worn battery only shortens the time away from the charger
                     desktop PC: one OK "No battery" card
    Texts: src\lang\*.json under result.bat*.
#>

# From src\config\thresholds.json (section "battery").
$script:BatteryLimits = @{
    WarningPercent  = Get-Threshold 'battery.warningHealthPercent'
    CriticalPercent = Get-Threshold 'battery.criticalHealthPercent'
}

$script:BatteryCommands = @{
    Wmi      = 'Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData | Select-Object DesignedCapacity; Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity | Select-Object FullChargedCapacity; Get-CimInstance -Namespace root\wmi -ClassName BatteryCycleCount | Select-Object CycleCount'
    Powercfg = 'powercfg /batteryreport /xml /output "FILE"'
    Present  = 'Get-CimInstance Win32_Battery | Select-Object Name, EstimatedChargeRemaining, BatteryStatus'
}

# Where the manual command saves its report. Another PC has no reports folder of ours: its collector uses its temp folder too.
function Get-BatteryReportFile {
    if (Test-ScanIsThisPc) { return Join-Path $script:Paths.Reports 'battery-report.xml' }
    '$env:TEMP\battery-report.xml'
}

function ConvertTo-BatteryResults {
    param([Parameter(Mandatory)]$Facts)
    $cmd = $script:BatteryCommands
    if ($Facts.Note) { Write-Log $Facts.Note }
    if ($Facts.IsUps) {
        New-ScanResult -Id 'bat-1-health' -CheckId 'battery' -Severity Info -TextKey 'batUps' -Command $cmd.Present -TextArgs @{ name = $Facts.Name }
        return
    }
    if (-not $Facts.Present) {
        New-ScanResult -Id 'bat-1-health' -CheckId 'battery' -Severity OK -TextKey 'batNone' -Command $cmd.Present
        return
    }
    $command = if ($Facts.Source -eq 'powercfg') { $cmd.Powercfg.Replace('FILE', (Get-BatteryReportFile)) } else { $cmd.Wmi }
    if ($Facts.Error) {
        New-CheckFailedResult -CheckId 'battery' -Id 'bat-1-error' -PartKey 'bat.part.health' -Message $Facts.Error `
            -Command $cmd.Powercfg.Replace('FILE', (Get-BatteryReportFile))
        return
    }
    $limits = $script:BatteryLimits
    $key = if ($Facts.Health -lt $limits.CriticalPercent) { 'batHealthBad' } elseif ($Facts.Health -lt $limits.WarningPercent) { 'batHealthWorn' } else { 'batHealthOK' }
    New-ScanResult -Id 'bat-1-health' -CheckId 'battery' -Severity @{ batHealthBad = 'Warning'; batHealthWorn = 'Warning'; batHealthOK = 'OK' }[$key] `
        -TextKey $key -Command $command `
        -TextArgs @{
            health = $Facts.Health
            full   = [double]$Facts.FullWh
            design = [double]$Facts.DesignWh
            cycles = $(if ($Facts.Cycles) { $Facts.Cycles } else { '@bat.cyclesUnknown' })
            name   = $Facts.Name
            source = "@bat.source.$($Facts.Source)"
        }
}
