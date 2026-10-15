@echo off
setlocal
cd /d "%~dp0desktop"
set ELECTRON_RUN_AS_NODE=
if not exist "node_modules\electron\dist\electron.exe" (
  echo Installing desktop dependencies...
  call npm install
  if errorlevel 1 goto failure
  call npx install-electron --no
  if errorlevel 1 goto failure
)
if not exist "dist\index.html" (
  call npm run build
  if errorlevel 1 goto failure
)
start "BISU Document Management" "node_modules\electron\dist\electron.exe" .
exit /b 0
:failure
echo The desktop app could not start. Check the message above.
pause
exit /b 1
