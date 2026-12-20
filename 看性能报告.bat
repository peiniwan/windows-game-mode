@echo off
cd /d "%~dp0"
title 游戏模式 - 性能报告
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Report-Perf.ps1"
echo.
pause
