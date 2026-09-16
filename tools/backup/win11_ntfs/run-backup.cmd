@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0backup.ps1" %*
set "BACKUP_EXIT_CODE=%ERRORLEVEL%"
echo.
echo Backup script exit code: %BACKUP_EXIT_CODE%
pause
exit /b %BACKUP_EXIT_CODE%
