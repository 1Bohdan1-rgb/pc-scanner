<#
    Data collection for the Printers check. Read-only, BACKGROUND worker, built-in only.
    Document names of print jobs are never read (they can be private) - only status and time.
#>

# Built-in "software" printers (save to PDF / XPS / OneNote, fax): installed on almost every PC,
# not real printers. Recognised by port or driver.
# A printer reached over the network (shared on a server, WSD, a TCP/IP port, IPP): offline away from its network.
function Test-NetworkPrinter {
    param([string]$PortName, [string]$Type, [string]$Name)
    if ($Type -eq 'Connection' -or $Name -like '\\*') { return $true }
    $PortName -match '^(WSD|IP_|TCP|\\\\|https?:)' -or $PortName -match '^\d{1,3}(\.\d{1,3}){3}(_\d+)?$'
}

# 'away' = a domain PC on no network Windows recognises as the domain's (NLA); 'office' = on it; $null = not a
# domain PC or not known.
function Get-WorkNetworkState {
    try {
        if (-not [bool](Get-CimInstance -ClassName Win32_ComputerSystem -Property PartOfDomain -ErrorAction Stop).PartOfDomain) { return $null }
        $profiles = @(Get-NetConnectionProfile -ErrorAction Stop)
    }
    catch { return $null }
    if (-not $profiles.Count) { return $null }
    if (@($profiles | Where-Object { [string]$_.NetworkCategory -eq 'DomainAuthenticated' }).Count) { 'office' } else { 'away' }
}

function Test-VirtualPrinter {
    param([string]$PortName, [string]$DriverName)
    if ($PortName -match '^(PORTPROMPT:|nul:|SHRFAX:|FILE:|XPSPort:)$' -or $PortName -match 'OneNote') { return $true }
    return ($DriverName -match 'Microsoft Print To PDF|XPS Document Writer|OneNote|Shared Fax|Microsoft Software Printer')
}

<#
    Service          Status / StartType of the Print Spooler, or ServiceError
    Printers         Name, Status (Get-Printer PrinterStatus), Offline, IsDefault, IsVirtual
    PrintersError    Get-Printer failed (usually: spooler stopped) - then Printers come from the registry
    Jobs             Printer, Id, Status, Submitted (no document names)
#>
function Get-PrinterFacts {
    $facts = [pscustomobject]@{
        Service = $null; ServiceError = $null
        Printers = @(); PrintersError = $null; FromRegistry = $false
        Jobs = @(); JobsError = $null; JobsSkipped = @()
        Now = Get-Date; WorkNetwork = $null
    }
    $facts.WorkNetwork = Get-WorkNetworkState
    try {
        $s = Get-Service -Name Spooler -ErrorAction Stop
        $facts.Service = [pscustomobject]@{ Status = [string]$s.Status; StartType = [string]$s.StartType }
    }
    catch { $facts.ServiceError = $_.Exception.Message }

    try {
        $default = @(Get-CimInstance -ClassName Win32_Printer -ErrorAction Stop | ForEach-Object { [pscustomobject]@{ Name = [string]$_.Name; Default = [bool]$_.Default; WorkOffline = [bool]$_.WorkOffline } })
        $facts.Printers = @(Get-Printer -ErrorAction Stop | ForEach-Object {
                $name = [string]$_.Name
                $wmi = @($default | Where-Object { $_.Name -eq $name })[0]
                [pscustomobject]@{
                    Name      = $name
                    Status    = [string]$_.PrinterStatus
                    Offline   = [bool]($wmi -and $wmi.WorkOffline) -or [string]$_.PrinterStatus -eq 'Offline'
                    IsDefault = [bool]($wmi -and $wmi.Default)
                    IsVirtual = Test-VirtualPrinter -PortName ([string]$_.PortName) -DriverName ([string]$_.DriverName)
                    IsNetwork = Test-NetworkPrinter -PortName ([string]$_.PortName) -Type ([string]$_.Type) -Name $name
                }
            })
    }
    catch {
        # spooler stopped: Windows cannot list printers, but the installed ones are in the registry
        $facts.PrintersError = $_.Exception.Message
        try {
            $facts.Printers = @(Get-ChildItem -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Print\Printers' -ErrorAction Stop | ForEach-Object {
                    $values = Get-ItemProperty -Path $_.PSPath -ErrorAction SilentlyContinue
                    [pscustomobject]@{
                        Name = $_.PSChildName; Status = 'Unknown'; Offline = $false; IsDefault = $false
                        IsVirtual = Test-VirtualPrinter -PortName ([string]$values.Port) -DriverName ([string]$values.'Printer Driver')
                    }
                })
            $facts.FromRegistry = $true
        }
        catch { }
    }

    if ($facts.Service -and $facts.Service.Status -eq 'Running' -and -not $facts.PrintersError) {
        # per printer: one unreachable network printer must not hide the queues of the others
        $failed = New-Object System.Collections.Generic.List[string]
        $facts.Jobs = @(foreach ($printer in $facts.Printers) {
                try {
                    Get-PrintJob -PrinterName $printer.Name -ErrorAction Stop | ForEach-Object {
                        [pscustomobject]@{ Printer = $printer.Name; Id = [int]$_.Id; Status = [string]$_.JobStatus; Submitted = $_.SubmittedTime }
                    }
                }
                catch { $failed.Add("$($printer.Name): $($_.Exception.Message)") }
            })
        if ($failed.Count -and $failed.Count -eq @($facts.Printers).Count) { $facts.JobsError = $failed -join '; ' }
        $facts.JobsSkipped = @($failed)
    }
    return $facts
}
