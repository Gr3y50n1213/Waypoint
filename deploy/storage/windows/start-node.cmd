@echo off
rem Runs a Waypoint storage node from this folder (see README.txt). Leave the window open.
setlocal
cd /d "%~dp0"
if not exist node.env (
  echo First open node.env.example in Notepad, fill in the three lines, and save it
  echo in this folder under the name node.env
  pause
  exit /b 1
)
rem The program reads node.env itself.
set "WAYPOINT_STORAGE_SETTINGS=%~dp0node.env"
set "WAYPOINT_STORAGE_DIR=%~dp0data"
echo Waypoint storage node. Leave this window open; you can minimise it.
:again
"%~dp0waypoint-server.exe" storage
echo The node stopped. It starts again in a minute. Close the window to stop for good.
rem A pause of a minute that works however this window was started.
"%SystemRoot%\System32\ping.exe" -n 61 127.0.0.1 >nul
goto again
