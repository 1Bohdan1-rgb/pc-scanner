<#
    Windows version check at start. PC Scanner needs Windows 10 or newer (Windows 11, Windows Server 2016 and later).
    On Windows 7 / 8 / 8.1 (or Vista) it shows a clear message in English and Ukrainian and stops (exit code 3),
    instead of failing silently somewhere later. On Windows 10 / 11 nothing is shown and nothing changes.

    Who runs it:
      - "PC Scanner.exe" reads the version from the registry and Start.bat with "ver" first (no PowerShell needed) and,
        on an older Windows, run this file with -Check: it shows the message. That way it also works on Windows 7 with
        its PowerShell 2.0, where PCScanner.ps1 itself could not even be loaded.
      - PCScanner.ps1 dot-sources it and calls Assert-WindowsSupported first, for a start without the launchers.

    Written for PowerShell 2.0 too: no [ordered], no -in / -notin, no ::new(), no .Where() / .ForEach(),
    no ConvertFrom-Json, no Mandatory without "= $true". The texts are here, not in src\lang: the language files are
    read with ConvertFrom-Json (PowerShell 3.0 and later).
#>
param([switch]$Check)

$script:MinWindowsMajor = 10

# Major version number and "major.minor" of this Windows. CurrentMajorVersionNumber exists from Windows 10 on;
# older Windows have only CurrentVersion ("6.3" = 8.1). [Environment]::OSVersion is the last resort: it reports
# 6.2 on Windows 8.1 to programs without a newer manifest, which still counts as "older than 10".
function Get-WindowsVersionInfo {
    $major = $null
    $text = $null
    try {
        $cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        if ($cv.CurrentMajorVersionNumber) {
            $major = [int]$cv.CurrentMajorVersionNumber
            $text = '{0}.{1}' -f $major, [int]$cv.CurrentMinorVersionNumber
        }
        elseif ($cv.CurrentVersion) { $text = [string]$cv.CurrentVersion }
    }
    catch { }
    if (-not $text) {
        $v = [Environment]::OSVersion.Version
        $text = '{0}.{1}' -f $v.Major, $v.Minor
    }
    if ($null -eq $major) { $major = [int]($text.Split('.')[0]) }
    New-Object PSObject -Property @{ Major = $major; Version = $text }
}

function Test-WindowsSupported {
    param([int]$Major)
    $Major -ge $script:MinWindowsMajor
}

# "6.1" -> "Windows 7"; an unknown number is shown as it is.
function Get-OldWindowsName {
    param([string]$Version)
    switch ($Version) {
        '6.0' { 'Windows Vista' }
        '6.1' { 'Windows 7' }
        '6.2' { 'Windows 8' }
        '6.3' { 'Windows 8.1' }
        default { 'Windows ' + $Version }
    }
}

# The message, English first, then Ukrainian (the app's language setting cannot be read on an old Windows).
function Get-WindowsRequirementText {
    param([string]$Version)
    $name = Get-OldWindowsName -Version $Version
    $nl = [Environment]::NewLine
    ('Windows 10 or newer is required.' + $nl + $nl +
        'This PC runs ' + $name + '. PC Scanner works on Windows 10 and Windows 11 only. Nothing was changed on this PC.' + $nl + $nl +
        '----------' + $nl + $nl +
        'Потрібна Windows 10 або новіша.' + $nl + $nl +
        'На цьому ПК встановлено ' + $name + '. PC Scanner працює лише на Windows 10 і Windows 11. На цьому ПК нічого не змінено.')
}

# A message box (the launchers start PowerShell without a visible console), and the same text in the console for
# "Start.bat /debug". No window possible (no desktop): the console line is enough.
function Show-WindowsRequirementMessage {
    param([string]$Text)
    Write-Host $Text
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show($Text, 'PC Scanner', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
    }
    catch { }
}

# $true on Windows 10 or newer. Otherwise the message is shown and $false comes back: the caller stops.
function Assert-WindowsSupported {
    $info = Get-WindowsVersionInfo
    if (Test-WindowsSupported -Major $info.Major) { return $true }
    Show-WindowsRequirementMessage -Text (Get-WindowsRequirementText -Version $info.Version)
    $false
}

if ($Check) {
    if (Assert-WindowsSupported) { exit 0 }
    exit 3
}
