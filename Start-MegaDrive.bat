@echo off
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Start-MegaDrive.ps1" %*
if errorlevel 1 (
    echo.
    echo S'ha produit un error en executar PSMD.
    pause
)
