<#
    Data collection for the Time sync check. Read-only, BACKGROUND, built-in only.
    The offset is measured with one NTP sample (w32tm /stripchart), with a hard timeout.
    Uses src\engine: region and keyboard layouts are read for the user signed in at the screen.
#>

# Region, keyboard layouts (Preload, in order, through Substitutes) of the user at the screen, and the PC's time zone.
# Only region codes, layout numbers and the zone's Windows name leave this function.
function Get-RegionalFacts {
    $user = Get-SignedInUser
    $layouts = @(foreach ($number in 1..20) {
            $code = [string](Get-UserRegValue -User $user -SubKey 'Keyboard Layout\Preload' -Name ([string]$number))
            if (-not $code) { break }
            $real = [string](Get-UserRegValue -User $user -SubKey 'Keyboard Layout\Substitutes' -Name $code)
            if ($real) { $real } else { $code }
        })
    [pscustomobject]@{
        User      = [pscustomobject]@{ Source = $user.Source; OtherUser = -not $user.IsProcessUser }
        Locale    = [string](Get-UserRegValue -User $user -SubKey 'Control Panel\International' -Name 'LocaleName')
        GeoName   = [string](Get-UserRegValue -User $user -SubKey 'Control Panel\International\Geo' -Name 'Name')
        GeoNation = [string](Get-UserRegValue -User $user -SubKey 'Control Panel\International\Geo' -Name 'Nation')
        Layouts   = $layouts
        TimeZone  = [string](Get-RegistryValue -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\TimeZoneInformation' -Name 'TimeZoneKeyName')
    }
}

function Invoke-W32tm {
    param([string[]]$Arguments, [int]$TimeoutMs = 6000)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Join-Path ([Environment]::SystemDirectory) 'w32tm.exe'
    $psi.Arguments = $Arguments -join ' '
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::Start($psi)
    $stdout = $process.StandardOutput.ReadToEndAsync()
    if (-not $process.WaitForExit($TimeoutMs)) { try { $process.Kill() } catch { }; throw "w32tm $($psi.Arguments): no answer within $([int]($TimeoutMs / 1000)) s" }
    [pscustomobject]@{ ExitCode = $process.ExitCode; Lines = @(($stdout.Result -split "`r?`n") | Where-Object { $_.Trim() }) }
}

<#
    Service      w32time Status / StartType
    Source       configured / current time source
    LastSync     last successful sync (text as Windows writes it), $null if the service is stopped
    OffsetSec    w32tm's NTP offset = internet time minus this PC, in seconds
                 (+ = this PC is BEHIND, - = this PC is ahead)
#>
<#
    Which clock to compare with. Domain PCs follow their domain (Kerberos needs the same time as the domain
    controller), so they are compared with the domain time source, not with time.windows.com:
      1. "w32tm /query /source" when it names a real server (it needs Administrator)
      2. else the logon server (%LOGONSERVER%) when it is not this PC itself (local sign-in)
      3. else the internet default
#>
function Select-TimeReference {
    param([bool]$PartOfDomain, [string]$QuerySource, [string]$LogonServer, [string]$ComputerName = $env:COMPUTERNAME, [string]$Default = 'time.windows.com')
    if (-not $PartOfDomain) { return [pscustomobject]@{ Server = $Default; Kind = 'internet' } }
    $source = ([string]$QuerySource).Trim() -replace ',0x\w+$', ''
    if ($source -match '^[A-Za-z0-9][\w.-]*$' -and $source -notmatch '^(Local|Free|VM)') { return [pscustomobject]@{ Server = $source; Kind = 'domain' } }
    $logon = ([string]$LogonServer).TrimStart('\')
    if ($logon -and $logon -ne $ComputerName) { return [pscustomobject]@{ Server = $logon; Kind = 'domain' } }
    return [pscustomobject]@{ Server = $Default; Kind = 'internet' }
}

function Get-TimeFacts {
    param([string]$Server)
    if (-not $Server) {
        $partOfDomain = $false
        try { $partOfDomain = [bool](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).PartOfDomain } catch { }
        $querySource = $null
        if ($partOfDomain) {
            try {
                $query = Invoke-W32tm -Arguments @('/query', '/source')
                if ($query.ExitCode -eq 0) { $querySource = [string]($query.Lines | Where-Object { $_.Trim() } | Select-Object -First 1) }
            }
            catch { }
        }
        $reference = Select-TimeReference -PartOfDomain $partOfDomain -QuerySource $querySource -LogonServer $env:LOGONSERVER
        $Server = $reference.Server
    }
    $facts = [pscustomobject]@{
        Server = $Server; Service = $null; ServiceError = $null
        Source = $null; LastSync = $null
        OffsetSec = $null; OffsetError = $null
        Regional = $null; RegionalError = $null
    }
    try { $facts.Regional = Get-RegionalFacts } catch { $facts.RegionalError = Hide-UserText $_.Exception.Message }
    try {
        $service = Get-Service -Name 'w32time' -ErrorAction Stop
        $facts.Service = [pscustomobject]@{ Status = [string]$service.Status; StartType = [string]$service.StartType }
    }
    catch { $facts.ServiceError = $_.Exception.Message }

    # configured source (works even while the service is stopped)
    try {
        $parameters = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters' -ErrorAction Stop
        $facts.Source = if ($parameters.Type -eq 'NT5DS') { 'domain hierarchy (NT5DS)' } else { (([string]$parameters.NtpServer -split '\s+')[0] -replace ',0x\w+$', '') }
    }
    catch { }

    # live status: the lines are translated, but their order is fixed (7th = last sync, 8th = source)
    if ($facts.Service -and $facts.Service.Status -eq 'Running') {
        try {
            $status = Invoke-W32tm -Arguments @('/query', '/status')
            $values = @($status.Lines | Where-Object { $_ -match ':\s' } | ForEach-Object { ($_ -split ':\s*', 2)[1].Trim() })
            if ($status.ExitCode -eq 0 -and $values.Count -ge 8) { $facts.LastSync = $values[6]; $facts.Source = $values[7] -replace ',0x\w+$', '' }
        }
        catch { }
    }

    try {
        $chart = Invoke-W32tm -Arguments @("/stripchart", "/computer:$Server", '/samples:1', '/dataonly')
        $last = [string]($chart.Lines | Select-Object -Last 1)
        if ($last -match '([+-]\d+[.,]\d+)s\s*$') { $facts.OffsetSec = [double]($Matches[1].Replace(',', '.')) }
        else { $facts.OffsetError = $last.Trim() }
    }
    catch { $facts.OffsetError = $_.Exception.Message }
    return $facts
}
