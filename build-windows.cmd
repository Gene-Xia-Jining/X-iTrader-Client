@echo off
rem Local Windows build entry: runs build-windows.ps1 (Windows zip only).
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0build-windows.ps1" %*
