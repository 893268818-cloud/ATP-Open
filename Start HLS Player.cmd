@echo off
setlocal
cd /d "%~dp0"
if exist "%~dp0ATP.exe" (
    start "" "%~dp0ATP.exe"
    exit /b
)
if not exist "%~dp0data" mkdir "%~dp0data"
set "TEMP=%~dp0data"
set "TMP=%TEMP%"
set "PLAYER_PYTHONW=%~dp0.venv\Scripts\pythonw.exe"
if exist "%PLAYER_PYTHONW%" goto launch
set "PLAYER_PYTHONW=%LOCALAPPDATA%\Programs\Python\Python314\pythonw.exe"
if exist "%PLAYER_PYTHONW%" goto launch
where pythonw.exe >nul 2>&1
if not errorlevel 1 (
    set "PLAYER_PYTHONW=pythonw.exe"
    goto launch
)
echo Python with PySide6 is required. Run Setup HLS Player.ps1.
pause
exit /b 1

:launch
start "" "%PLAYER_PYTHONW%" -B "%~dp0desktop.py"

