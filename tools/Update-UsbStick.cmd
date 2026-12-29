@echo off
rem Copies the current build to the USB stick (the partition labelled PublishUsbLabel).
rem Plug the stick in and double-click this (or a shortcut to it); it asks for admin rights.
rem The monthly task (Invoke-MonthlyBuild.ps1) updates the NAS and network install, not the stick.
net session >nul 2>&1 || (powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs" & exit /b)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Publish-Build.ps1" -Target Usb
echo.
pause
