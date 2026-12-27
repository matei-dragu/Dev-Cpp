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

; $0 is the extension, including the dot. Only undo a default we still own.
Function un.RestoreAssoc
  ReadRegStr $1 HKCR "$0" ""
  StrCmp $1 "DevCpp$0" 0 done

  ReadRegStr $1 HKLM "${DEVCPP_UNINSTALL_KEY}\Backup" "$0"
  StrCmp $1 "" no_backup
    WriteRegStr HKCR "$0" "" "$1"
    Goto refresh
  no_backup:
    DeleteRegValue HKCR "$0" ""
    DeleteRegKey /ifempty HKCR "$0"
  refresh:
    Call un.RefreshShellIcons
  done:
FunctionEnd

; Call after restoring file associations and handling optional configuration removal.
!macro UnregisterDevCpp
  DeleteRegKey HKLM "${DEVCPP_UNINSTALL_KEY}"
  Delete "$INSTDIR\devcpp.ico"

  ; Leave the directory before removing it. Non-recursive RMDir preserves remaining files.
  SetOutPath "$TEMP"
  RMDir "$INSTDIR"
!macroend
