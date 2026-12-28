@echo off
cd /d "%~dp0companion"
echo Legacy PC server ONLY for migrating assistants older than 1.1.0. Current updates use the NAS.
python -u serve.py %*
if errorlevel 1 pause
