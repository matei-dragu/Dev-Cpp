; Private application data only. Never write to Windows Fonts or register
; system fonts. Keep the original location across upgrades and repairs.
!define BUNDLED_FONTS_DIR "$INSTDIR\BundledFonts"

!macro CheckFontDestination
  ReadRegStr $3 HKLM "${DEVCPP_UNINSTALL_KEY}" "BundledFonts"
  StrCmp $3 "" font_unowned
  StrCmp $3 "${BUNDLED_FONTS_DIR}" 0 font_conflict
  System::Call 'kernel32::GetFileAttributesW(w r3) i.r0'
  IntCmp $0 -1 font_ready
  IntOp $0 $0 & 0x410 ; Directory, not a junction
  IntCmp $0 0x10 font_ready font_conflict font_conflict
font_unowned:
!ifdef DEVCPP_FONTS
  IfFileExists "${BUNDLED_FONTS_DIR}" font_conflict
!endif
  Goto font_ready
font_conflict:
  MessageBox MB_ICONSTOP|MB_OK "Cannot replace or remove an unmanaged font directory. Check the installation location." /SD IDOK
  Abort
font_ready:
  ClearErrors
!macroend

!macro RemoveBundledFonts
  ReadRegStr $3 HKLM "${DEVCPP_UNINSTALL_KEY}" "BundledFonts"
  StrCmp $3 "${BUNDLED_FONTS_DIR}" 0 fonts_removed
  ClearErrors
  Delete "$3\Heebo-Regular.ttf"
  Delete "$3\SourceCodePro-Regular.ttf"
  Delete "$3\Heebo-OFL.txt"
  Delete "$3\SourceCodePro-OFL.txt"
  IfErrors 0 +2
  Abort "Close the IDE before removing the bundled fonts."
  RMDir "$3"
  DeleteRegValue HKLM "${DEVCPP_UNINSTALL_KEY}" "BundledFonts"
fonts_removed:
  ClearErrors
!macroend

!macro InstallBundledFonts
!ifdef DEVCPP_FONTS
  ClearErrors
  WriteRegStr HKLM "${DEVCPP_UNINSTALL_KEY}" "BundledFonts" "${BUNDLED_FONTS_DIR}"
  IfErrors 0 +2
  Abort "Cannot register the font directory."
  SetOutPath "${BUNDLED_FONTS_DIR}"
  SetOverwrite on
  File "BundledFonts\Heebo-Regular.ttf"
  File "BundledFonts\SourceCodePro-Regular.ttf"
  File "BundledFonts\Heebo-OFL.txt"
  File "BundledFonts\SourceCodePro-OFL.txt"
  SetOverwrite try
  SetOutPath "$INSTDIR"
!else
  ; Switching to a font-free kit must not orphan our files.
  !insertmacro RemoveBundledFonts
!endif
!macroend
