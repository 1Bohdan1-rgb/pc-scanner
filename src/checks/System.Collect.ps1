<#
    Header data (all tiles: Computer, Windows, Network, Battery, Disks), read at start-up and after
    each scan in the BACKGROUND
    worker so the window opens immediately. Read-only, built-in cmdlets only.
    Needs Disk.Collect.ps1 and Network.Collect.ps1 loaded in the same job. Loading their modules
    here also "warms up" the worker, so the scan's Disk and Network checks start fast.
#>

function Get-WindowsFacts {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    $cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
    # DisplayVersion = "24H2" style (Windows 10 20H2+); older builds only have ReleaseId ("1909").
    $version = if ($cv.DisplayVersion) { [string]$cv.DisplayVersion } elseif ($cv.ReleaseId) { [string]$cv.ReleaseId } else { '' }
    $build = if ($null -ne $cv.UBR) { '{0}.{1}' -f $os.BuildNumber, $cv.UBR } else { [string]$os.BuildNumber }
    [pscustomobject]@{
        # Caption, not the registry ProductName: on Windows 11 ProductName still says "Windows 10".
        Name         = ([string]$os.Caption -replace '^Microsoft\s+', '').Trim()
        Version      = $version
        Build        = $build
        Architecture = [string]$os.OSArchitecture
    }
}

# Computer name, user, maker/model and how the PC is joined (domain / Entra ID / workgroup).
function Get-ComputerFacts {
    param([System.Collections.Generic.List[string]]$Warnings)
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
    $facts = [pscustomobject]@{
        Name         = $env:COMPUTERNAME
        User         = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        Manufacturer = ([string]$cs.Manufacturer -replace '(,?\s+(Inc\.?|Ltd\.?|Co\.?,?|Corporation|Corp\.?))+$', '').Trim()
        Model        = ([string]$cs.Model).Trim()
        Domain       = $(if ($cs.PartOfDomain) { [string]$cs.Domain } else { $null })
        Workgroup    = $(if ($cs.PartOfDomain) { $null } else { [string]$cs.Workgroup })
        EntraJoined  = $false
        EntraRegistered = $false
        Tenant       = $null
    }
    # dsregcmd /status only reads; its "Name : Value" labels are not translated.
    try {
        $status = @{}
        foreach ($line in @(& "$env:SystemRoot\System32\dsregcmd.exe" /status 2>$null)) {
            if ([string]$line -match '^\s*([A-Za-z]+)\s*:\s*(.*?)\s*$' -and -not $status.ContainsKey($Matches[1])) { $status[$Matches[1]] = $Matches[2] }
        }
        $facts.EntraJoined = $status['AzureAdJoined'] -eq 'YES'
        $facts.EntraRegistered = $status['WorkplaceJoined'] -eq 'YES'
        $facts.Tenant = @($status['TenantName'], $status['WorkplaceTenantName'] | Where-Object { $_ })[0]
    }
    catch {
        if ($Warnings) { $Warnings.Add("dsregcmd /status unavailable: $($_.Exception.Message)") }
    }
    return $facts
}

# Chassis types of laptops, notebooks, tablets, convertibles (SMBIOS): only there a battery is a real battery.
$script:PortableChassisTypes = @(8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32)

# $true = a laptop-like PC. Unknown chassis (1 Other / 2 Unknown / none) counts as portable, so a real
# laptop battery is never hidden; PCSystemType 2 (Mobile) is portable too.
function Test-PortableChassis {
    param([int[]]$ChassisTypes = @(), [int]$PCSystemType = 0)
    if ($PCSystemType -eq 2) { return $true }
    $known = @($ChassisTypes | Where-Object { $_ -notin 1, 2 })
    if (-not $known.Count) { return $true }
    return [bool](@($known | Where-Object { $script:PortableChassisTypes -contains $_ }).Count)
}

function Get-IsPortablePC {
    try {
        $types = @((Get-CimInstance -ClassName Win32_SystemEnclosure -ErrorAction Stop).ChassisTypes | ForEach-Object { [int]$_ })
        $system = [int](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).PCSystemType
        return Test-PortableChassis -ChassisTypes $types -PCSystemType $system
    }
    catch { return $true }
}

# Charge and power state. No battery (desktop PC) = Present $false; a UPS on a desktop is not a battery.
function Get-BatteryFacts {
    $battery = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction Stop)[0]
    if (-not $battery -or -not (Get-IsPortablePC)) { return [pscustomobject]@{ Present = $false; Percent = $null; State = $null } }
    # Win32_Battery.BatteryStatus: 1,4,5 on battery; 2 on AC; 3 full; 6-9 charging; 11 partially charged
    $state = switch ([int]$battery.BatteryStatus) {
        { $_ -in 1, 4, 5 } { 'discharging' }
        3 { 'full' }
        { $_ -in 6, 7, 8, 9 } { 'charging' }
        { $_ -in 2, 11 } { 'ac' }
        default { $null }
    }
    [pscustomobject]@{ Present = $true; Percent = [int]$battery.EstimatedChargeRemaining; State = $state }
}

function Get-HeaderFacts {
    $warnings = New-Object System.Collections.Generic.List[string]
    $facts = [pscustomobject]@{
        Windows = $null; WindowsError = $null
        Computer = $null; ComputerError = $null
        Battery = $null; BatteryError = $null
        Disks = $null; DisksError = $null
        Network = $null
        Warnings = $warnings
    }
    try { $facts.Windows = Get-WindowsFacts } catch { $facts.WindowsError = $_.Exception.Message }
    try { $facts.Computer = Get-ComputerFacts -Warnings $warnings } catch { $facts.ComputerError = $_.Exception.Message }
    try { $facts.Battery = Get-BatteryFacts } catch { $facts.BatteryError = $_.Exception.Message }
    try { $facts.Disks = @(Get-LocalVolumes -Warnings $warnings) } catch { $facts.DisksError = $_.Exception.Message }
    $facts.Network = Get-NetworkFacts -BasicsOnly
    # Warm-up only: the physical disk cmdlets are what the scan's Disk check needs.
    try { $null = Get-PhysicalDisk -ErrorAction Stop } catch { }
    return $facts
}
