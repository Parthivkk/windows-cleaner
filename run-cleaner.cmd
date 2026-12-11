@echo off
rem Double-click to SCAN (nothing is deleted). Add "clean" to delete: run-cleaner.cmd clean
if /I "%~1"=="clean" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Clean-CDrive.ps1" -Clean
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Clean-CDrive.ps1"
)
pause
