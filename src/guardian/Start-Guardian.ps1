<#
    Starts the guardian: the tray, the living loop and its event subscriptions (stage 3a). Off by default: while
    thresholds.json "guardian".enabled is false it ends at once and nothing lives. It runs below normal priority, and only
    once per signed-in user (a second start ends at once).
      powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File src\guardian\Start-Guardian.ps1
    Start with Windows - only when the person asks for it (never by itself): at log on, and when the PC is idle and on
    mains power. Removing it again:
      powershell -NoProfile -ExecutionPolicy Bypass -File src\guardian\Start-Guardian.ps1 -Schedule on
      powershell -NoProfile -ExecutionPolicy Bypass -File src\guardian\Start-Guardian.ps1 -Schedule off
    It reads (Guardian.Collect.ps1), decides (Guardian.ps1), shows (Guardian.Tray.ps1) - and changes nothing on the PC.
#>
param([ValidateSet('on', 'off')][string]$Schedule)

if ($Schedule) {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'PCScanner.ps1')        # the functions only (no window)
    $result = if ($Schedule -eq 'off') { Register-GuardianSchedule -Disable } else { Register-GuardianSchedule }
    $result.Tasks + $result.Removed | ForEach-Object { Write-Host "  $Schedule : $_" }
    $result.Errors | ForEach-Object { Write-Host "  not done: $_" }
    exit ([int](@($result.Errors).Count -gt 0))
}

# Windows Forms needs a single-threaded apartment: start again with -STA when it is missing.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -WindowStyle Hidden -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -STA -File "{0}"' -f $PSCommandPath)
    return
}

. (Join-Path (Split-Path -Parent $PSScriptRoot) 'PCScanner.ps1')        # the functions only (no window)
$ErrorActionPreference = 'Stop'
if (-not (Get-GuardianConfig).enabled) { exit 0 }
if (-not (Enter-GuardianInstance)) { exit 0 }                          # one guardian per signed-in user
try {
    [void](Set-GuardianLowPriority)                                     # below normal: it never competes with the person's work
    Set-Language -Code (Get-Settings).language
    Write-Log 'Guardian: the tray started.'
    [void](Start-GuardianTray)
    Write-Log 'Guardian: the tray ended.'
}
finally {
    Stop-GuardianLoop                                                  # no subscription outlives the guardian
    Exit-GuardianInstance
}