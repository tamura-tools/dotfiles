@echo off
rem claude -p worker entry point (Max monthly API credits). Body: %USERPROFILE%\dotfiles\claude-api-worker\claude-api.ps1
rem Copied to %USERPROFILE%\.local\bin\claude-api.cmd (not a symlink; re-copy after editing, see README).
pwsh -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\dotfiles\claude-api-worker\claude-api.ps1" %*
exit /b %ERRORLEVEL%
