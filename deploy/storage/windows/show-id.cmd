@echo off
rem Prints this node's id, which the server's owner needs to approve it.
setlocal
cd /d "%~dp0"
if not exist node.env (
  echo Make node.env first: see README.txt
  pause
  exit /b 1
)
set "WAYPOINT_STORAGE_SETTINGS=%~dp0node.env"
set "WAYPOINT_STORAGE_DIR=%~dp0data"
echo Your node's id:
"%~dp0waypoint-server.exe" storage id
pause
