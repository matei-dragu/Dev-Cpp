; Preserve the existing registry key, including the spelling used for association backups.
!define DEVCPP_UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\Embarcadero Dev-Cpp"

!macro RegisterDevCpp
  WriteUninstaller "$INSTDIR\uninstall.exe"
  WriteRegStr HKLM "${DEVCPP_UNINSTALL_KEY}" "DisplayName" "Embarcadero Dev-C++"
  WriteRegStr HKLM "${DEVCPP_UNINSTALL_KEY}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteRegStr HKLM "${DEVCPP_UNINSTALL_KEY}" "DisplayVersion" "${DEVCPP_VERSION}"
  WriteRegStr HKLM "${DEVCPP_UNINSTALL_KEY}" "DisplayIcon" "$INSTDIR\devcpp.exe"
  WriteRegStr HKLM "${DEVCPP_UNINSTALL_KEY}" "Publisher" "Embarcadero Technologies Inc."
!macroend

; Call after restoring file associations and handling optional configuration removal.
!macro UnregisterDevCpp
  DeleteRegKey HKLM "${DEVCPP_UNINSTALL_KEY}"
  Delete "$INSTDIR\devcpp.ico"

  ; Leave the directory before removing it. Non-recursive RMDir preserves remaining files.
  SetOutPath "$TEMP"
  RMDir "$INSTDIR"
!macroend
