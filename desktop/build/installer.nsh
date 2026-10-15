; BISU Document Management - Windows installer additions (electron-builder NSIS).
; The main server hosts the office web portal on TCP 4377. Allow it through
; Windows Firewall from the local network only, for this program only, so
; office PCs can connect right after installation. Removed on uninstall.
; (A different port can still be allowed from the app: Office web portal >
; Allow office connections.)

!macro customInstall
  nsExec::ExecToLog 'netsh advfirewall firewall delete rule name="BISU DMS Office Portal"'
  nsExec::ExecToLog 'netsh advfirewall firewall add rule name="BISU DMS Office Portal" dir=in action=allow protocol=TCP localport=4377 program="$INSTDIR\${APP_EXECUTABLE_FILENAME}" remoteip=localsubnet profile=any enable=yes'
!macroend

!macro customUnInstall
  nsExec::ExecToLog 'netsh advfirewall firewall delete rule name="BISU DMS Office Portal"'
!macroend
