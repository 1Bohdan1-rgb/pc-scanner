@echo off
rem ==========================================================================
rem  PC Scanner - USB launcher (no .exe: the scripts next to this file run as they are)
rem
rem   - Every path is taken from this file's own folder (%~dp0), so the folder works
rem     from any drive letter: copy it to a USB stick as it is and run this file.
rem   - Asks for Administrator rights (UAC). If the prompt is declined, PC Scanner
rem     still starts, in "view only" mode: it scans, but changes nothing on this PC.
rem   - Installs nothing. PC Scanner writes only into this folder (logs\, reports\,
rem     settings.json); fixes change the PC only after you confirm them. The one
rem     exception: run from this PC's own disk (never from a USB stick), the first
rem     start puts a "PC Scanner" shortcut on the desktop, once.
rem   - Start.bat (same folder) keeps working as before.
rem
rem  See README-USB.txt.
rem ==========================================================================
setlocal
set "PCS_SCRIPT=%~dp0src\PCScanner.ps1"
rem Full paths: a fltmc / powershell file planted next to this file (current folder) must never run.
set "PCS_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "PCS_FLTMC=%SystemRoot%\System32\fltmc.exe"

if not exist "%PCS_SCRIPT%" (
    echo [PC Scanner] Cannot find "%PCS_SCRIPT%".
    echo Copy the whole PC Scanner folder ^(with src\^), not only this file.
    pause
    exit /b 1
)

rem fltmc only succeeds in an elevated prompt: already Administrator = no UAC prompt needed.
"%PCS_FLTMC%" >nul 2>&1
if errorlevel 1 (set "PCS_VERB=RunAs") else (set "PCS_VERB=Open")

rem Paths go through environment variables so spaces, quotes and apostrophes in the
rem folder name cannot break the command line. What runs is:
rem   powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "<this folder>\src\PCScanner.ps1" -HideConsole
rem and, when the UAC prompt is declined, the same without elevation plus -ViewOnly.
rem Exit code: 0 = started as Administrator, 2 = started in view-only mode, 1 = not started.
"%PCS_PS%" -NoProfile -ExecutionPolicy Bypass -Command "$a = '-NoProfile -ExecutionPolicy Bypass -STA -File ' + [char]34 + $env:PCS_SCRIPT + [char]34 + ' -HideConsole'; try { Start-Process -FilePath $env:PCS_PS -Verb $env:PCS_VERB -WindowStyle Hidden -ArgumentList $a -ErrorAction Stop; exit 0 } catch { Write-Host ('[PC Scanner] No Administrator rights (' + $_.Exception.Message + ') - starting in view-only mode.') }; try { Start-Process -FilePath $env:PCS_PS -WindowStyle Hidden -ArgumentList ($a + ' -ViewOnly') -ErrorAction Stop; exit 2 } catch { Write-Host ('[PC Scanner] ' + $_.Exception.Message); exit 1 }"
if errorlevel 2 exit /b 0
if errorlevel 1 (
    echo [PC Scanner] PC Scanner could not be started ^(reason above^).
    pause
    exit /b 1
)
exit /b 0
