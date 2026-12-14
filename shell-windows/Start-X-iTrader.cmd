@echo off
chcp 65001 >nul
rem 用户入口：先跑 PowerShell 引导器检测/安装运行时，再由引导器以非管理员身份启动 X-iTrader.exe
rem -WindowStyle Hidden 隐藏控制台黑窗；缺运行时时 UAC 弹窗由 Windows 自己显示（预期行为）
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0bootstrap\bootstrap.ps1"
