@echo off
cd /d "%~dp0"
title 游戏模式 - 开启
net session >nul 2>&1
if %errorlevel% neq 0 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0GameMode.ps1" -On
echo.
pause
