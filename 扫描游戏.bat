@echo off
cd /d "%~dp0"
title 游戏模式 - 扫描本机游戏
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Scan-Games.ps1"
echo.
pause
