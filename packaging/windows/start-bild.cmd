@echo off
rem Bildausgabe auf einem weiteren Rechner; findet den Server im Netz. Alle Angaben: stagevideo --help
"%~dp0stagectl.exe" bild %*
if errorlevel 1 pause
