@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\setup_windows.ps1" -ConnectionOnly -Ping %*
set "trainer_check_result=%errorlevel%"
echo.
echo Diagnostic only; no gameplay changes.
pause
exit /b %trainer_check_result%
