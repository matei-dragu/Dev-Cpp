!include "installer\ReleaseVersion.nsh"
!include "WinVer.nsh"

; WinVer needs a Windows 10-aware manifest for accurate version reporting.
ManifestSupportedOS Win10
!macro RequireSupportedWindows
  ${IfNot} ${AtLeastWin10}
    MessageBox MB_ICONSTOP|MB_OK "${DEVCPP_NAME} requires Windows 10 or later." /SD IDOK
    SetErrorLevel 1150 ; ERROR_OLD_WIN_VERSION
    Abort
  ${EndIf}
!macroend

Name "${DEVCPP_NAME} ${DEVCPP_VERSION}"
Caption "${DEVCPP_NAME} ${DEVCPP_VERSION}"
OutFile "${DEVCPP_SLUG}-${DEVCPP_VERSION}-${DEVCPP_VARIANT}-Setup.exe"

VIProductVersion "${DEVCPP_FILE_VERSION}"
VIAddVersionKey /LANG=1033 "ProductName" "${DEVCPP_NAME}"
VIAddVersionKey /LANG=1033 "ProductVersion" "${DEVCPP_VERSION}"
VIAddVersionKey /LANG=1033 "FileDescription" "${DEVCPP_NAME} Setup"
VIAddVersionKey /LANG=1033 "FileVersion" "${DEVCPP_FILE_VERSION}"
VIAddVersionKey /LANG=1033 "LegalCopyright" "Dev-C++ contributors"
