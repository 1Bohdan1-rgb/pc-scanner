<#
    Data collection for the System files check. Read-only, BACKGROUND. Nothing is repaired, started or changed.
    Repair-WindowsImage -CheckHealth only reads the flag Windows keeps about component store
    corruption: it takes seconds, repairs nothing and needs Administrator.
    Also read, for two findings that only explain (Integrity.ps1):
      Build    signs of a modified / stripped-down Windows build (Tiny10 and the like): the names Windows keeps about
               itself (registry CurrentVersion, OEMInformation) and whether core services still exist (their keys under
               Services - there even when a service is disabled; gone only when the component was removed)
      DeadEnd  the component store dead end: Windows Update installs that failed with a "no repair source" code
               (WindowsUpdateClient 20, Select-FailedUpdates in Updates.Collect.ps1) and DISM's own log naming such a
               code, within -DeadEndDays: dism.log AND the archives Windows rotates it into (dism_<time>.log, same
               folder) - a rotation must not make the signs disappear
#>

function Get-WindowsBuildSigns {
    param([string[]]$CoreServices = @())
    $signs = [pscustomobject]@{
        ProductName = $null; EditionID = $null; Owner = $null; Organization = $null
        OemManufacturer = $null; OemModel = $null; OemSupportUrl = $null
        MissingServices = @(); Error = $null
    }
    try {
        $nt = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        $signs.ProductName = Get-ValueOrNull $nt.ProductName
        $signs.EditionID = Get-ValueOrNull $nt.EditionID
        $signs.Owner = Get-ValueOrNull $nt.RegisteredOwner
        $signs.Organization = Get-ValueOrNull $nt.RegisteredOrganization
        $oem = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\OEMInformation' -ErrorAction SilentlyContinue
        if ($oem) {
            $signs.OemManufacturer = Get-ValueOrNull $oem.Manufacturer
            $signs.OemModel = Get-ValueOrNull $oem.Model
            $signs.OemSupportUrl = Get-ValueOrNull $oem.SupportURL
        }
        $signs.MissingServices = @($CoreServices | Where-Object { $_ -and -not (Test-Path -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$_") })
    }
    catch { $signs.Error = $_.Exception.Message }
    $signs
}

# The newest part of a log file (shared read: Windows may be writing it), as lines.
function Read-LogTail {
    param([Parameter(Mandatory)][string]$Path, [long]$MaxBytes = 4MB)
    $stream = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
    try {
        $start = [math]::Max([long]0, $stream.Length - $MaxBytes)
        [void]$stream.Seek($start, 'Begin')
        $reader = New-Object IO.StreamReader($stream)
        $text = $reader.ReadToEnd()
    }
    finally { $stream.Dispose() }
    @($text -split "`r?`n")
}

<#
    dism.log lines that name one of -Codes, written at -Since or later. Pure. A line starts with its time:
    "2026-11-20 10:11:12, Error  DISM  ... (hr:0x800f0915)". A line without a readable time is not counted.
#>
function Select-DismLogHits {
    param([string[]]$Lines, [string[]]$Codes, [datetime]$Since)
    $known = @($Codes | Where-Object { $_ -match '^0x[0-9A-Fa-f]{8}$' })
    if (-not $known.Count) { return }
    $pattern = '(?i)(' + (@($known | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')'
    foreach ($line in @($Lines)) {
        if (-not $line -or $line -notmatch $pattern) { continue }
        $code = '0x' + $Matches[1].Substring(2).ToUpperInvariant()
        if ($line -notmatch '^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})') { continue }
        $time = [datetime]::ParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
        if ($time -lt $Since) { continue }
        [pscustomobject]@{ Time = $time; Code = $code }
    }
}

<#
    The archives Windows rotates dism.log into (dism_<time>.log, in the same folder) that were written at -Since or later:
    only those can still hold a line of the period. Newest first, at most -Max. None (or no folder) = an empty list.
#>
function Get-DismArchives {
    param([Parameter(Mandatory)][string]$Folder, [Parameter(Mandatory)][datetime]$Since, [int]$Max = 10)
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { return @() }
    @(Get-ChildItem -LiteralPath $Folder -Filter 'dism_*.log' -File -ErrorAction Stop | Where-Object { $_.LastWriteTime -ge $Since } |
            Sort-Object LastWriteTime -Descending | Select-Object -First $Max | ForEach-Object { $_.FullName })
}

# The lines of an archived DISM log that name one of -Codes: the whole file, streamed (an archive can be tens of MB).
function Read-DismArchiveLines {
    param([Parameter(Mandatory)][string]$Path, [string[]]$Codes)
    $known = @($Codes | Where-Object { $_ })
    if (-not $known.Count) { return @() }
    @(Select-String -LiteralPath $Path -Pattern $known -SimpleMatch -ErrorAction Stop | ForEach-Object { $_.Line })
}

function Get-StoreDeadEndSigns {
    param([int]$Days = 30, [string[]]$Codes = @('0x800F0915'), [string]$DismFolder = (Join-Path $env:SystemRoot 'Logs\DISM'), [datetime]$Now = (Get-Date))
    $since = $Now.AddDays(-$Days)
    $signs = [pscustomobject]@{ Days = $Days; Updates = @(); UpdatesError = $null; DismCount = 0; DismLast = $null; DismError = $null; DismLogs = 0 }
    try {
        $failed = @(Select-FailedUpdates -Events @(Read-SystemEvents -Filter @{ ProviderName = 'Microsoft-Windows-WindowsUpdateClient'; Id = 19, 20; StartTime = $since } -MaxEvents 1000))
        $signs.Updates = @($failed | Where-Object { $_ -and $Codes -contains [string]$_.Code } | ForEach-Object {
                [pscustomobject]@{ Title = [string]$_.Title; Code = [string]$_.Code; Time = $_.Time; Resolved = [bool]$_.Resolved }
            })
    }
    catch { $signs.UpdatesError = $_.Exception.Message }
    # dism.log (its tail) and its archives of the period; one that cannot be read keeps its error, the others still count
    $hits = New-Object Collections.ArrayList
    $errors = New-Object Collections.ArrayList
    $log = Join-Path $DismFolder 'dism.log'
    try {
        if (Test-Path -LiteralPath $log -PathType Leaf) {
            foreach ($hit in @(Select-DismLogHits -Lines (Read-LogTail -Path $log) -Codes $Codes -Since $since)) { [void]$hits.Add($hit) }
            $signs.DismLogs++
        }
    }
    catch { [void]$errors.Add($_.Exception.Message) }
    $archives = @()
    try { $archives = @(Get-DismArchives -Folder $DismFolder -Since $since) } catch { [void]$errors.Add($_.Exception.Message) }
    foreach ($archive in $archives) {
        try {
            foreach ($hit in @(Select-DismLogHits -Lines (Read-DismArchiveLines -Path $archive -Codes $Codes) -Codes $Codes -Since $since)) { [void]$hits.Add($hit) }
            $signs.DismLogs++
        }
        catch { [void]$errors.Add("$(Split-Path -Leaf $archive): $($_.Exception.Message)") }
    }
    $signs.DismCount = $hits.Count
    if ($hits.Count) { $signs.DismLast = @($hits | Sort-Object Time -Descending)[0].Time }
    if ($errors.Count) { $signs.DismError = $errors -join '; ' }
    $signs
}

function Get-IntegrityFacts {
    param([int]$DeadEndDays = 30, [string[]]$DeadEndCodes = @('0x800F0915'), [string[]]$CoreServices = @())
    $facts = [pscustomobject]@{ State = $null; RestartNeeded = $false; Error = $null; Build = $null; DeadEnd = $null }
    try {
        $result = Repair-WindowsImage -Online -CheckHealth -ErrorAction Stop
        $facts.State = [string]$result.ImageHealthState          # Healthy / Repairable / NonRepairable
        $facts.RestartNeeded = [bool]$result.RestartNeeded
    }
    catch { $facts.Error = $_.Exception.Message }
    $facts.Build = Get-WindowsBuildSigns -CoreServices $CoreServices
    $facts.DeadEnd = Get-StoreDeadEndSigns -Days $DeadEndDays -Codes $DeadEndCodes
    return $facts
}
