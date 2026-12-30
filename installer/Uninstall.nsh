; Preserve the existing registry key, including the spelling used for association backups.
!define DEVCPP_UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\Embarcadero Dev-Cpp"

!macro RegisterDevCpp
  ; Only retire launchers from a registered installation in this directory.
  ReadRegStr $0 HKLM "${DEVCPP_UNINSTALL_KEY}" "UninstallString"
  StrCmp $0 '"$INSTDIR\uninstall.exe"' 0 done_legacy_launchers
  IfFileExists "$INSTDIR\devcpp.exe" 0 done_legacy_launchers
    Delete "$INSTDIR\ConsolePauser.exe"
    Delete "$INSTDIR\devcppPortable.exe"
  done_legacy_launchers:
  ClearErrors
  WriteUninstaller "$INSTDIR\uninstall.exe"
  WriteRegStr HKLM "${DEVCPP_UNINSTALL_KEY}" "DisplayName" "${DEVCPP_NAME}"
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
