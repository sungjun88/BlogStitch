@echo off
cd /d "%~dp0"
start "" /B powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0ThumbnailApp.ps1" "%~1"
