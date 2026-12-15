@echo off
rem ClearC launcher: starts one PowerShell process that runs ClearC.ps1 in-process.
rem It does not invoke cmd/PowerShell again, and the cleaner itself starts no subprocesses.
rem Right-click "Run as administrator" for administrator-only rules.
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0ClearC.ps1" %*
set "CODE=%ERRORLEVEL%"
endlocal & exit /b %CODE%
