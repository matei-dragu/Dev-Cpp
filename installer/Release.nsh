!include "installer\ReleaseVersion.nsh"

Name "${DEVCPP_NAME} ${DEVCPP_VERSION}"
Caption "${DEVCPP_NAME} ${DEVCPP_VERSION}"
OutFile "${DEVCPP_SLUG}-${DEVCPP_VERSION}-${DEVCPP_VARIANT}-Setup.exe"

VIProductVersion "${DEVCPP_FILE_VERSION}"
VIAddVersionKey /LANG=1033 "ProductName" "${DEVCPP_NAME}"
VIAddVersionKey /LANG=1033 "ProductVersion" "${DEVCPP_VERSION}"
VIAddVersionKey /LANG=1033 "FileDescription" "${DEVCPP_NAME} Setup"
VIAddVersionKey /LANG=1033 "FileVersion" "${DEVCPP_FILE_VERSION}"
VIAddVersionKey /LANG=1033 "LegalCopyright" "Dev-C++ contributors"
