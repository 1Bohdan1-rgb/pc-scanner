<#
    Data collection for the Battery check. Read-only, BACKGROUND worker, built-in only.
    Capacities come from root\wmi (mWh). Many laptops fail BatteryStaticData ("Generic failure");
    then powercfg's XML battery report is used, written to PC Scanner's own reports\ folder.
#>

# The XML holds the PC name, BIOS and battery serial: it is a TEMPORARY file (reports\ next to Start.bat,
# or %TEMP% on a read-only stick), read and deleted at once - nothing stays behind.
function Get-PowercfgBattery {
    param([string]$ReportDir)
    $name = '.battery-{0}.xml' -f [guid]::NewGuid().ToString('N')
    $file = $null
    foreach ($dir in @($ReportDir, [IO.Path]::GetTempPath() | Where-Object { $_ })) {
        try {
            if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null }
            $candidate = Join-Path $dir $name
            [IO.File]::WriteAllText($candidate, '')          # writable?
            $file = $candidate
            break
        }
        catch { }
    }
    if (-not $file) { throw 'no writable folder for the temporary battery report' }
    try {
        $out = & "$env:SystemRoot\System32\powercfg.exe" /batteryreport /xml /output $file 2>&1
        if ($LASTEXITCODE -ne 0 -or -not (Get-Item -LiteralPath $file).Length) { throw "powercfg failed: $(($out | Out-String).Trim())" }
        [xml]$xml = Get-Content -LiteralPath $file -Raw
        $ns = New-Object System.Xml.XmlNamespaceManager $xml.NameTable
        $ns.AddNamespace('b', $xml.DocumentElement.NamespaceURI)
        $battery = $xml.SelectSingleNode('//b:Batteries/b:Battery', $ns)
        if (-not $battery) { throw 'powercfg report lists no battery' }
        [pscustomobject]@{
            Design = [double]$battery.DesignCapacity
            Full   = [double]$battery.FullChargeCapacity
            Cycles = [int]$battery.CycleCount
            File   = $null
        }
    }
    finally { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
}

<#
    Present   $false on desktops
    DesignWh / FullWh / Health(%) / Cycles ($null when not reported)
    Source    'wmi' or 'powercfg' (+ ReportFile)
#>
function Get-BatteryHealthFacts {
    param([string]$ReportDir)
    $facts = [pscustomobject]@{
        Present = $false; Name = $null; DesignWh = $null; FullWh = $null; Health = $null; Cycles = $null
        Source = $null; ReportFile = $null; Error = $null; Note = $null; IsUps = $false
    }
    $battery = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction Stop)[0]
    if (-not $battery) { return $facts }
    $facts.Name = [string]$battery.Name
    # a desktop PC with a USB UPS: Windows lists the UPS as a battery - shown as Info, never judged
    if (-not (Get-IsPortablePC)) { $facts.IsUps = $true; return $facts }
    $facts.Present = $true

    $design = $null; $full = $null; $cycles = $null
    try {
        $design = [double]@(Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryStaticData -ErrorAction Stop)[0].DesignedCapacity
        $full = [double]@(Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryFullChargedCapacity -ErrorAction Stop)[0].FullChargedCapacity
        try { $cycles = [int]@(Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryCycleCount -ErrorAction Stop)[0].CycleCount } catch { }
        if ($design -gt 0 -and $full -gt 0) { $facts.Source = 'wmi' }
    }
    catch { $facts.Note = "root\wmi battery classes unavailable ($($_.Exception.Message.Trim())), using powercfg" }

    if (-not $facts.Source) {
        try {
            $report = Get-PowercfgBattery -ReportDir $ReportDir
            $design = $report.Design; $full = $report.Full; $cycles = $report.Cycles
            $facts.Source = 'powercfg'; $facts.ReportFile = $report.File
        }
        catch { $facts.Error = $_.Exception.Message; return $facts }
    }
    if (-not ($design -gt 0)) { $facts.Error = 'Design capacity not reported'; return $facts }
    # 0 / missing full-charge capacity = not reported, not "0 % health" (that would read as a dead battery)
    if (-not ($full -gt 0)) { $facts.Error = 'Full charge capacity not reported'; return $facts }
    $facts.DesignWh = [math]::Round($design / 1000, 1)
    $facts.FullWh = [math]::Round($full / 1000, 1)
    $facts.Health = [int][math]::Round(100 * $full / $design)
    $facts.Cycles = $(if ($cycles -gt 0) { $cycles } else { $null })     # 0 = not reported by most laptops
    return $facts
}
