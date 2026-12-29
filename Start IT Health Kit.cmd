@echo off
rem Double-click to open IT Health Kit on Windows.
rem Options are passed to the server, for example: --data \\fileserver\IT\health-data
title IT Health Kit
pushd "%~dp0"

set "PY=py -3"
%PY% -c "import sys; sys.exit(sys.version_info < (3, 8))" >nul 2>&1
if not errorlevel 1 goto run
set "PY=python"
%PY% -c "import sys; sys.exit(sys.version_info < (3, 8))" >nul 2>&1
if not errorlevel 1 goto run

echo IT Health Kit needs Python 3.8 or newer.
echo Install it from https://www.python.org/downloads/ and open this again.
pause
exit /b 1

:run
if not exist "%USERPROFILE%\IT Health Kit Data" mkdir "%USERPROFILE%\IT Health Kit Data"
%PY% server\server.py --data "%USERPROFILE%\IT Health Kit Data" --open %*
if errorlevel 1 pause
popd
