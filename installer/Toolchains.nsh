; All kits share a Windows uninstall entry. Do not replace the only
; uninstaller that knows which compiler files belong to a previous kit.
!macro CheckToolchainDestination
  ReadRegStr $2 HKLM "${DEVCPP_UNINSTALL_KEY}" "BundledToolchain"
!ifdef DEVCPP_PAYLOAD
  StrCpy $RepairExisting 0
  !insertmacro CheckBundleDirectories ""
  StrCmp $2 "" 0 check_owner
  IfFileExists "$INSTDIR\${BUNDLE_DIR}" foreign_toolchain ready
check_owner:
  StrCpy $RepairExisting 1
  StrCmp $2 "$INSTDIR\${BUNDLE_DIR}|${BUNDLE_SHA256}" ready
!else
  StrCmp $2 "" ready
!endif
  MessageBox MB_ICONSTOP|MB_OK "Uninstall the existing compiler bundle before changing kits or installation directories." /SD IDOK
  Abort
!ifdef DEVCPP_PAYLOAD
foreign_toolchain:
  MessageBox MB_ICONSTOP|MB_OK "Setup cannot replace the existing $INSTDIR\${BUNDLE_DIR}. Choose another installation directory." /SD IDOK
  Abort
!endif
ready:
!ifdef DEVCPP_PAYLOAD
  Call PrepareCompilerRepair
!endif
  ClearErrors
!macroend

!ifdef DEVCPP_PAYLOAD
!include "x64.nsh"
AllowSkipFiles off
!include "installer\ToolchainRepair.nsh"

; A directory junction could redirect repair or removal outside the kit.
!macro DefineBundleCheck prefix
Function ${prefix}CheckBundleDirectory
  Pop $0
  System::Call 'kernel32::GetFileAttributesW(w r0) i.r1 ?e'
  Pop $3
  StrCmp $1 -1 0 inspect
  StrCmp $3 2 done
  StrCmp $3 3 done invalid
inspect:
  IntOp $1 $1 & 0x410 ; FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT
  IntCmp $1 0x10 done
invalid:
  MessageBox MB_ICONSTOP|MB_OK "Expected a regular compiler directory at $0." /SD IDOK
  Abort
done:
FunctionEnd
!macroend
!insertmacro DefineBundleCheck ""
!insertmacro DefineBundleCheck "un."

!macro InstallToolchain
  ; Recheck after installing the IDE, before changing any compiler files.
  !insertmacro CheckBundleDirectories ""
  ClearErrors
  WriteRegStr HKLM "${DEVCPP_UNINSTALL_KEY}" "BundledToolchain" "$INSTDIR\${BUNDLE_DIR}|${BUNDLE_SHA256}"
  IfErrors 0 +2
  Abort "Cannot register the compiler bundle."
  !insertmacro ExtractCompilerBundle
!macroend

!macro UninstallToolchain
  ReadRegStr $2 HKLM "${DEVCPP_UNINSTALL_KEY}" "BundledToolchain"
  StrCmp $2 "$INSTDIR\${BUNDLE_DIR}|${BUNDLE_SHA256}" 0 bundle_mismatch
  !insertmacro CheckBundleDirectories "un."
  ClearErrors
  !insertmacro RemoveBundledFiles
  ClearErrors
  Goto bundle_done
bundle_locked:
  MessageBox MB_ICONSTOP|MB_OK "Close any running compiler tools and retry removal." /SD IDOK
  Abort
bundle_mismatch:
  MessageBox MB_ICONSTOP|MB_OK "This uninstaller does not match the registered compiler bundle." /SD IDOK
  Abort
bundle_done:
!macroend
!endif
