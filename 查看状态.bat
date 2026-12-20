@echo off
cd /d "%~dp0"
title 游戏模式 - 查看状态
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0GameMode.ps1" -Status
echo.
pause
