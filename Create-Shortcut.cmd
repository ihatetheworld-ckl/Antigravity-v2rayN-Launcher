@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0Create-Shortcut.ps1" %*
if errorlevel 1 (
    echo Shortcut creation failed. See the error message above.
    pause
    exit /b 1
)
exit /b 0
