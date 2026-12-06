@echo off
rem Prints the label of the Titan router connected to this PC by cable.
rem The browser prints silently to the default printer (--kiosk-printing),
rem so the Xprinter must be the default printer with a 58 x 40 mm label.
rem A separate profile keeps this window apart from the everyday browser:
rem kiosk printing only works in a fresh browser process.

set "URL=http://192.168.14.1/label/?print=1"
set "PROFILE=%LOCALAPPDATA%\titan-label"

set "BROWSER=%ProgramFiles%\Google\Chrome\Application\chrome.exe"
if not exist "%BROWSER%" set "BROWSER=%ProgramFiles(x86)%\Google\Chrome\Application\chrome.exe"
if not exist "%BROWSER%" set "BROWSER=%LOCALAPPDATA%\Google\Chrome\Application\chrome.exe"
if not exist "%BROWSER%" set "BROWSER=%ProgramFiles(x86)%\Microsoft\Edge\Application\msedge.exe"
if not exist "%BROWSER%" set "BROWSER=%ProgramFiles%\Microsoft\Edge\Application\msedge.exe"
if not exist "%BROWSER%" (
  echo Chrome or Edge not found.
  pause
  exit /b 1
)

start "" "%BROWSER%" --kiosk-printing --user-data-dir="%PROFILE%" --no-first-run --new-window "%URL%"
