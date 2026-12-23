!define CV_PROTOCOL_KEY "Software\Classes\cinevault"
!define CV_PROTOCOL_COMMAND "$\"$INSTDIR\${APP_EXECUTABLE_FILENAME}$\" -- $\"%1$\""

!macro customInstall
  WriteRegStr HKCU "${CV_PROTOCOL_KEY}" "" "URL:CineVault"
  WriteRegStr HKCU "${CV_PROTOCOL_KEY}" "URL Protocol" ""
  WriteRegStr HKCU "${CV_PROTOCOL_KEY}\shell\open\command" "" "${CV_PROTOCOL_COMMAND}"
!macroend

!macro customUnInstall
  Push $0
  ReadRegStr $0 HKCU "${CV_PROTOCOL_KEY}\shell\open\command" ""
  StrCmp $0 "${CV_PROTOCOL_COMMAND}" 0 +2
  DeleteRegKey HKCU "${CV_PROTOCOL_KEY}"
  Pop $0
!macroend
