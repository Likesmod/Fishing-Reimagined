@echo off
rem Double-click to build the complete public release (developers only). Runs build_release.ps1 without changing your PowerShell execution policy.
rem Nothing needs to be copied by hand. The window stays open at the end and shows BUILD OK or BUILD FAILED.
cd /d "%~dp0.."
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0build_release.ps1" %*
set RC=%ERRORLEVEL%
echo.
if %RC%==0 (echo Result: BUILD OK) else (echo Result: BUILD FAILED - exit code %RC%. Read the red text above.)
pause
exit /b %RC%
