@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0Launch-Antigravity.ps1" %*
if errorlevel 1 (
    echo Antigravity launch failed. See the error message above.
    pause
    exit /b 1
)
exit /b 0
