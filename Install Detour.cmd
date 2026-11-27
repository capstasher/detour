@echo off
rem Installs Detour for this Windows user. No administrator rights needed.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup\detour-setup.ps1" -Install %*
