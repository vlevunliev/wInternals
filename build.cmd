@echo off
rem  build            build everything into bin\
rem  build fdu mz     build only these
rem  FPC is taken from %FPC%, then PATH, then C:\lazarus
setlocal enabledelayedexpansion
cd /d "%~dp0"

if not defined FPC for %%P in (fpc.exe) do if not "%%~$PATH:P"=="" set "FPC=%%~$PATH:P"
if not defined FPC for /d %%D in (C:\lazarus\fpc\*) do if exist "%%D\bin\x86_64-win64\fpc.exe" set "FPC=%%D\bin\x86_64-win64\fpc.exe"
if not defined FPC (
  echo fpc.exe not found. Set it first, for example:
  echo   set FPC=C:\lazarus\fpc\3.2.2\bin\x86_64-win64\fpc.exe
  exit /b 1
)
echo FPC: %FPC%
set "WANT=%*"
set /a OK=0
set /a BAD=0
set "FAILED="

for %%F in (tools\*.pas) do call :one %%~nF "%%F" "-Fucommon"
call :one shilo         shilo\shilo.pas "-Fucommon"
call :one pult          pult\pult.pas   "-Fucommon"
call :one dismtui       dismtui\dismtui.pas "-Fucommon"
call :one fedit         fedit\fedit.pas "-Fucommon"
call :one trpad         trpad\trpad.pas
call :one tinyPDFViewer tinyPDFViewer\tinyPDFViewer.lpr
call :one mz            mz\mz.pas       "-Fucommon" -Xe

echo.
echo Done: %OK% ok, %BAD% failed.%FAILED%
if %BAD% gtr 0 exit /b 1
exit /b 0

:one
if not exist "%~2" exit /b 0
if "%WANT%"=="" goto build
for %%W in (%WANT%) do if /i "%%W"=="%~1" goto build
exit /b 0
:build
if not exist "build\%~1" mkdir "build\%~1"
"%FPC%" -Twin64 -MObjFPC -Sh -O2 -Xs -XX -CX -v0we %3 %4 "-FUbuild\%~1" -FEbin "%~2" > "build\%~1\log.txt" 2>&1
if errorlevel 1 (
  echo   FAILED  %~1   see build\%~1\log.txt
  set /a BAD+=1
  set "FAILED=!FAILED! %~1"
) else (
  echo   ok      %~1
  set /a OK+=1
)
exit /b 0
