@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\setup_windows.ps1" %*
set "trainer_setup_result=%errorlevel%"
echo.
if not "%trainer_setup_result%"=="0" echo Setup did not complete. See the message above.
pause
exit /b %trainer_setup_result%
