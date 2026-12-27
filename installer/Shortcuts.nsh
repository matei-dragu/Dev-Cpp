; Use the configured display name for new links. The old folder and link names
; below identify shortcuts created by versions before the rename.
!include LogicLib.nsh
!include Win\COM.nsh
!define LEGACY_MENU "Embarcadero Dev-C++"
!if "${DEVCPP_NAME}" == "${LEGACY_MENU}"
  !define MENU_LINK "Dev-C++"
!else
  !define MENU_LINK "${DEVCPP_NAME}"
!endif

; Remove a link only if it points to our installation. Never follow a link
; to a different application or recursively delete a user's menu folder.
!macro DefineShortcutCleanup Prefix
Function ${Prefix}RemoveOwnedShortcut
  Pop $1 ; expected target
  Pop $0 ; shortcut
  IfFileExists "$0" 0 done
  !insertmacro ComHlpr_CreateInProcInstance ${CLSID_ShellLink} ${IID_IShellLink} r2 ""
  ${If} $2 P<> 0
    ${IUnknown::QueryInterface} $2 '("${IID_IPersistFile}",.r3)'
    ${If} $3 P<> 0
      ${IPersistFile::Load} $3 '(r0,0).r4'
      ${IUnknown::Release} $3 ""
      ${If} $4 = 0
        ${IShellLink::GetPath} $2 '(.r5,${NSIS_MAX_STRLEN},0,0).r4'
        ${If} $4 = 0
        ${AndIf} $5 == $1
          Delete "$0"
        ${EndIf}
      ${EndIf}
    ${EndIf}
    ${IUnknown::Release} $2 ""
  ${EndIf}
  done:
FunctionEnd
!macroend

!if "${DEVCPP_NAME}" != "${LEGACY_MENU}"
  !insertmacro DefineShortcutCleanup ""
!endif
!insertmacro DefineShortcutCleanup "un."

!macro RemoveShortcut Prefix Link Target
  Push "${Link}"
  Push "$INSTDIR\${Target}"
  Call ${Prefix}RemoveOwnedShortcut
!macroend

!macro RemoveMenuLinks Prefix Folder Name
  !insertmacro RemoveShortcut "${Prefix}" "$SMPROGRAMS\${Folder}\${Name}.lnk" "devcpp.exe"
  !insertmacro RemoveShortcut "${Prefix}" "$SMPROGRAMS\${Folder}\License.lnk" "copying.txt"
  !insertmacro RemoveShortcut "${Prefix}" "$SMPROGRAMS\${Folder}\Uninstall ${Name}.lnk" "uninstall.exe"
  RMDir "$SMPROGRAMS\${Folder}"
!macroend

SubSection "Shortcuts" SectionShortcuts

Section "Create Start Menu shortcuts" SectionMenuLaunch
  SectionIn 1 3
  SetShellVarContext all
  CreateDirectory "$SMPROGRAMS\${DEVCPP_NAME}"
  ; Preserve existing links, including user customizations on a reinstall.
  IfFileExists "$SMPROGRAMS\${DEVCPP_NAME}\${MENU_LINK}.lnk" +2 0
    CreateShortCut "$SMPROGRAMS\${DEVCPP_NAME}\${MENU_LINK}.lnk" "$INSTDIR\devcpp.exe"
  IfFileExists "$SMPROGRAMS\${DEVCPP_NAME}\License.lnk" +2 0
    CreateShortCut "$SMPROGRAMS\${DEVCPP_NAME}\License.lnk" "$INSTDIR\copying.txt"
  IfFileExists "$SMPROGRAMS\${DEVCPP_NAME}\Uninstall ${MENU_LINK}.lnk" +2 0
    CreateShortCut "$SMPROGRAMS\${DEVCPP_NAME}\Uninstall ${MENU_LINK}.lnk" "$INSTDIR\uninstall.exe" "" "$INSTDIR\devcpp.ico"
  !if "${DEVCPP_NAME}" != "${LEGACY_MENU}"
    !insertmacro RemoveMenuLinks "" "${LEGACY_MENU}" "Dev-C++"
  !endif
  SetShellVarContext current
SectionEnd

Section "Create Desktop shortcut" SectionDesktopLaunch
  SectionIn 1 3
  SetShellVarContext current
  IfFileExists "$DESKTOP\${DEVCPP_NAME}.lnk" +2 0
    CreateShortCut "$DESKTOP\${DEVCPP_NAME}.lnk" "$INSTDIR\devcpp.exe"
  !if "${DEVCPP_NAME}" != "${LEGACY_MENU}"
    !insertmacro RemoveShortcut "" "$DESKTOP\${LEGACY_MENU}.lnk" "devcpp.exe"
  !endif
SectionEnd

SubSectionEnd

!macro UninstallShortcuts
  SetShellVarContext all
  !insertmacro RemoveMenuLinks "un." "${DEVCPP_NAME}" "${MENU_LINK}"
  !insertmacro RemoveMenuLinks "un." "${LEGACY_MENU}" "Dev-C++"
  SetShellVarContext current
  !insertmacro RemoveShortcut "un." "$DESKTOP\${DEVCPP_NAME}.lnk" "devcpp.exe"
  !insertmacro RemoveShortcut "un." "$DESKTOP\${LEGACY_MENU}.lnk" "devcpp.exe"
  !insertmacro RemoveShortcut "un." "$QUICKLAUNCH\${LEGACY_MENU}.lnk" "devcpp.exe"
!macroend
