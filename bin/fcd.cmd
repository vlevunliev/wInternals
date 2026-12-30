@echo off
rem NCD wrapper - fcd избира папка, ние правим cd към нея
fcd.exe %*
if errorlevel 1 goto :eof
set /p _d=<"%TEMP%\fcd.dir"
cd /d "%_d%"
set _d=
