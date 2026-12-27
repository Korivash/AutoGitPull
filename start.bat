@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0fetch.ps1" %*
set "result=%errorlevel%"
if "%~1"=="" timeout /t 10 2>nul
exit /b %result%
