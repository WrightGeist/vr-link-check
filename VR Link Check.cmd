@echo off
setlocal
title VR Link Check
where pwsh.exe >nul 2>nul
if errorlevel 1 (
  echo VR Link Check needs PowerShell 7. Install it from the Microsoft Store, then open this file again.
  pause
  exit /b 1
)
pwsh.exe -NoLogo -NoProfile -File "%~dp0vr-link-check.ps1" ui
if errorlevel 1 pause
