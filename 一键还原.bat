@echo off
chcp 65001 >nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0fix-mumu-chaoxing.ps1" -Restore
echo.
pause
