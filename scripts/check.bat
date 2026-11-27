@echo off
setlocal
cd /d "%~dp0.."
call flutter pub get
if errorlevel 1 exit /b %errorlevel%
call flutter analyze
if errorlevel 1 exit /b %errorlevel%
call flutter test
if errorlevel 1 exit /b %errorlevel%
