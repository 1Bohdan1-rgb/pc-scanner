@echo off
rem Runs all automated tests (tests\*.Tests.ps1) and shows a PASS / FAIL summary.
rem Uses fake data only: nothing on this PC is read or changed, no administrator rights needed.
rem   RunTests.bat           run and wait for a key at the end
rem   RunTests.bat /nopause  run without waiting (for scripts); exit code = number of failed tests
setlocal
cd /d "%~dp0"
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0tests\Run-Tests.ps1"
set "RESULT=%ERRORLEVEL%"
if /i not "%~1"=="/nopause" pause
exit /b %RESULT%
