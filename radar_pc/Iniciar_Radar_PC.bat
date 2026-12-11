@echo off
title Radar Alimentar PC
cd /d "%~dp0"

where py >nul 2>nul
if %errorlevel%==0 (
    start "" pyw app.py
    exit /b 0
)

where pythonw >nul 2>nul
if %errorlevel%==0 (
    start "" pythonw app.py
    exit /b 0
)

python app.py
if %errorlevel% neq 0 (
    echo.
    echo Python 3 nao encontrado. Instale Python 3.10+ em https://www.python.org/downloads/
    pause
)
