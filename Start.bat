@echo off
rem ==========================================================================
rem  PC Scanner launcher
rem   - Elevates to Administrator (UAC prompt) if not already elevated
rem   - Starts the WPF UI with its PowerShell console hidden
rem   - Works from any drive letter (USB) and from paths with spaces
rem
rem  Usage:  Start.bat           normal start (console hidden)
rem          Start.bat /debug    run in this console window and keep it open
rem          Start.bat /demo     sample data for screenshots (nothing is read from this PC)
rem ==========================================================================
setlocal
set "PCS_SCRIPT=%~dp0src\PCScanner.ps1"
rem Full paths: a fltmc / powershell file planted next to Start.bat (current folder) must never run.
set "PCS_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "PCS_FLTMC=%SystemRoot%\System32\fltmc.exe"
set "PCS_EXTRA="
if /i "%~1"=="/demo" set "PCS_EXTRA= -Demo"

if not exist "%PCS_SCRIPT%" (
    echo [PC Scanner] Cannot find "%PCS_SCRIPT%".
    pause
    exit /b 1
)

rem --- Windows 10 or newer ---
rem "ver" needs no PowerShell, so this also works on Windows 7 with PowerShell 2.0, where PC Scanner itself cannot
rem even be loaded. An older Windows gets a clear message (src\setup\Requirements.ps1) and exit code 3 instead of
rem a silent failure. A version that cannot be read is left to PCScanner.ps1, which checks again.
set "PCS_WINVER="
set "PCS_WINMAJOR="
for /f "tokens=2 delims=[]" %%v in ('ver') do for %%w in (%%v) do set "PCS_WINVER=%%w"
if defined PCS_WINVER for /f "tokens=1 delims=." %%m in ("%PCS_WINVER%") do set "PCS_WINMAJOR=%%m"
if defined PCS_WINMAJOR echo %PCS_WINMAJOR%| findstr /r /x "[0-9]*" >nul || set "PCS_WINMAJOR="
rem not read: 99 = "not older", the number must exist before the IF line below is read
if not defined PCS_WINMAJOR set "PCS_WINMAJOR=99"
if %PCS_WINMAJOR% LSS 10 (
    "%PCS_PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0src\setup\Requirements.ps1" -Check
    exit /b 3
)
rem --- end of the Windows version check ---

if /i "%~1"=="/debug" goto :debug

rem fltmc only succeeds in an elevated prompt.
"%PCS_FLTMC%" >nul 2>&1
if errorlevel 1 (set "PCS_VERB=RunAs") else (set "PCS_VERB=Open")

rem The script path is passed through an environment variable so quotes,
rem spaces and apostrophes in the folder name cannot break the command line.
rem Equivalent to: powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0src\PCScanner.ps1"
rem No -WorkingDirectory: it fails for folders with [ ] in the name (the script uses its own path anyway).
"%PCS_PS%" -NoProfile -ExecutionPolicy Bypass -Command "try { Start-Process -FilePath $env:PCS_PS -Verb $env:PCS_VERB -WindowStyle Hidden -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -STA -File ' + [char]34 + $env:PCS_SCRIPT + [char]34 + ' -HideConsole' + $env:PCS_EXTRA) -ErrorAction Stop } catch { Write-Host ('[PC Scanner] ' + $_.Exception.Message); exit 1 }"
if errorlevel 1 (
    echo [PC Scanner] PC Scanner could not be started ^(reason above^).
    echo It needs Administrator rights: accept the UAC prompt.
    pause
    exit /b 1
)
exit /b 0

:debug
"%PCS_FLTMC%" >nul 2>&1
if errorlevel 1 echo [PC Scanner] Not elevated - for full results run this from an Administrator prompt.
"%PCS_PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%PCS_SCRIPT%"
echo.
echo [PC Scanner] Exited with code %errorlevel%.
pause
exit /b
