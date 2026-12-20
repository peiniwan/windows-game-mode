@echo off
cd /d "%~dp0"
title 游戏模式 - 安装自动切换
net session >nul 2>&1
if %errorlevel% neq 0 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-Auto.ps1"
pause
