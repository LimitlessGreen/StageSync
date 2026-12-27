@echo off
rem Startet den Show-Server und haelt ihn am Laufen. Browser-Pult: http://localhost:8080
rem Netz freigeben: start-show.cmd --host 0.0.0.0 --pin 1234     Alle Angaben: stageserver --help
rem Daten liegen in %LOCALAPPDATA%\StageSync\data
"%~dp0stagectl.exe" show %*
if errorlevel 1 pause
