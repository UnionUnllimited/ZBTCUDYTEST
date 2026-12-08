@echo off
rem Prints the label of the Titan router connected to this PC by cable.
rem See label.ps1; label.html and qrcode.js must lie next to it.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0label.ps1"
if errorlevel 1 (
  pause
) else (
  timeout /t 5 >nul
)
