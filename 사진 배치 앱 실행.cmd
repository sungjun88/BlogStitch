@echo off
cd /d "%~dp0"
start "" /min powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0BlogUploadApp.ps1"
