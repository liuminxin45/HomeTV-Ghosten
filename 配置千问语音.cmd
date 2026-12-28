@echo off
setlocal
"%LOCALAPPDATA%\GhostenTV\agent-venv\Scripts\python.exe" -B -X utf8 "%~dp0tools\living_agent\setup_qwen.py"
set "status=%errorlevel%"
pause
exit /b %status%
