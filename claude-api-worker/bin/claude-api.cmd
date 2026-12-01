@echo off
rem claude -p worker entry point (Max monthly API credits). Body: %USERPROFILE%\dotfiles\claude-api-worker\claude-api.ps1
rem Linked from %USERPROFILE%\.local\bin\claude-api.cmd (symlink).
pwsh -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\dotfiles\claude-api-worker\claude-api.ps1" %*
exit /b %ERRORLEVEL%
