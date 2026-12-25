@echo off
rem Black Mesa co-op server for Windows. Double-click to start.
rem Everything it does is in windows\bmcoop.ps1.
setlocal
title Black Mesa co-op server
if not exist "%~dp0windows\bmcoop.ps1" (
    echo.
    echo The rest of the project is missing next to this file.
    echo If you opened it from inside the ZIP: right-click the ZIP, choose
    echo "Extract All", then start this file from the extracted folder.
    echo.
    pause
    exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows\bmcoop.ps1" %*
echo.
pause
