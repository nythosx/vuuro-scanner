@echo off
python "%~dp0photo_model_app.py" %*
if errorlevel 1 pause
