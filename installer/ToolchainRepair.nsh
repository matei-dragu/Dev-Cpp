; Scan only the installer-owned index. No repair data or executable code
; comes from the destination tree. NSIS owns backups and rollback.
Var RepairExisting
Var RepairPlan
Var RepairCount
Var RepairCorrupt
Var RepairBackup
Var RepairMoved
Var RepairPass
Var RepairRow

Function PrepareCompilerRepair
  ClearErrors
  InitPluginsDir
  IfErrors invalid
  SetOverwrite on
!ifdef DEVCPP_WINLIBS_ARCHIVE
  SetOutPath "$PLUGINSDIR\WinLibs"
  IfErrors invalid
  File "installer\ToolchainRepair.dat"
  StrCpy $1 "$PLUGINSDIR\WinLibs\ToolchainRepair.dat"
!else ifdef DEVCPP_W64DEVKIT_ARCHIVE
  SetOutPath "$PLUGINSDIR\W64devkit"
  IfErrors invalid
  File "installer\ToolchainRepair.dat"
  StrCpy $1 "$PLUGINSDIR\W64devkit\ToolchainRepair.dat"
!else
  File /oname=$PLUGINSDIR\ToolchainRepair.dat "installer\ToolchainRepair.dat"
  StrCpy $1 "$PLUGINSDIR\ToolchainRepair.dat"
!endif
  File /oname=$PLUGINSDIR\ToolchainScan.dll "installer\ToolchainScan.dll"
  SetOverwrite try
  IfErrors invalid
  StrCpy $RepairMoved 0
  StrCpy $RepairBackup ""
  StrCpy $0 "$INSTDIR\${BUNDLE_DIR}"
  StrCpy $2 "DevCppRepair$\t1$\t${REPAIR_STAGE}$\t${BUNDLE_SHA256}$\t${REPAIR_COUNT}$\t${REPAIR_BYTES}$\n"
  StrCpy $5 0
  DetailPrint "Checking compiler bundle..."
  System::Call '"$PLUGINSDIR\ToolchainScan.dll"::ScanBundle(w r0, w r1, m "${REPAIR_SHA256}", m r2, i ${REPAIR_COUNT}, i $RepairExisting, *i.r3, *i.r4) p.r5'
  StrCmp $5 0 0 ready
  System::Call '"$PLUGINSDIR\ToolchainScan.dll"::FreePlan(p 0) v ?u'
invalid:
  MessageBox MB_ICONSTOP|MB_OK "Cannot verify the compiler bundle. Close running tools and check the installation directory." /SD IDOK
  Abort
ready:
  StrCpy $RepairPlan $5
  StrCpy $RepairCount $3
  StrCpy $RepairCorrupt $4
FunctionEnd

; Only move damaged files. A partial backup must restore just the files
; already moved. Never recurse through or overwrite a user directory.
Function ProcessCompilerBackups
  ClearErrors
  StrCpy $RepairRow 0
next:
  StrCmp $RepairRow $RepairCorrupt done
  StrCmp $RepairPass "backup" +2
    StrCmp $RepairRow $RepairMoved done
  IntOp $RepairRow $RepairRow + 1
  StrCpy $2 0
  System::Call '"$PLUGINSDIR\ToolchainScan.dll"::DamagedPath(p $RepairPlan, i $RepairRow, w .r0) i.r2'
  StrCmp $2 1 0 failed
  StrCpy $1 "$RepairBackup\$RepairRow"
  StrCmp $RepairPass "backup" backup
  StrCmp $RepairPass "restore" restore
  System::Call 'kernel32::DeleteFileW(w r1) i.r2'
  StrCmp $2 0 failed next
backup:
  System::Call 'kernel32::MoveFileW(w r0, w r1) i.r2'
  StrCmp $2 0 failed
  StrCpy $RepairMoved $RepairRow
  Goto next
restore:
  ; Attempt every restore. RMDir below detects any remaining backups.
  System::Call 'kernel32::MoveFileExW(w r1, w r0, i 1) i.r2'
  Goto next
failed:
  SetErrors
done:
FunctionEnd

Function CloseCompilerRepair
  StrCmp $RepairPlan "" done
  System::Call '"$PLUGINSDIR\ToolchainScan.dll"::FreePlan(p $RepairPlan) v ?u'
  StrCpy $RepairPlan ""
done:
FunctionEnd

; Also covers errors raised inside NSIS File (for example a full disk).
Function .onInstFailed
  StrCmp $RepairBackup "" close
  StrCpy $RepairPass "restore"
  Call ProcessCompilerBackups
  RMDir "$RepairBackup"
  IfErrors 0 close
  MessageBox MB_ICONSTOP|MB_OK "Compiler backup retained at $RepairBackup." /SD IDOK
close:
  Call CloseCompilerRepair
FunctionEnd

!ifdef DEVCPP_WINLIBS_ARCHIVE
; Expand only into private setup storage. The scanner checks the reader and
; its dependencies before loading them, then restores only requested paths.
!macro RestoreWinLibsArchive
  SetOutPath "$PLUGINSDIR\WinLibs"
  IfErrors compiler_failed
  SetOverwrite on
  SetCompress off
  File "WinLibs\x86.zip"
  File "WinLibs\x64.zip"
  SetCompress auto
  !include "installer\WinLibsFiles.nsh"
  IfErrors compiler_failed
  SetOutPath "$INSTDIR"
  CreateDirectory "$INSTDIR\toolchains"
  IfErrors compiler_failed
  DetailPrint "Restoring $RepairCount WinLibs files..."
  StrCpy $0 0
  System::Call '"$PLUGINSDIR\ToolchainScan.dll"::RestoreCompiler(p $RepairPlan, w "$PLUGINSDIR\WinLibs") i.r0'
  StrCmp $0 1 0 compiler_failed
!macroend
!endif

!ifdef DEVCPP_W64DEVKIT_ARCHIVE
; Never launch the SFX. Only the pinned reader sees these private data bytes.
!macro RestoreW64devkitArchive
  SetOutPath "$PLUGINSDIR\W64devkit"
  IfErrors compiler_failed
  SetOverwrite on
  SetCompress off
  File "7zip\w64devkit.7z"
  SetCompress auto
  File "7zip\7z.exe"
  File "7zip\7z.dll"
  IfErrors compiler_failed
  SetOutPath "$INSTDIR"
  CreateDirectory "$INSTDIR\toolchains"
  IfErrors compiler_failed
  DetailPrint "Restoring $RepairCount w64devkit files..."
  StrCpy $0 0
  System::Call '"$PLUGINSDIR\ToolchainScan.dll"::RestoreCompiler(p $RepairPlan, w "$PLUGINSDIR\W64devkit") i.r0'
  StrCmp $0 1 0 compiler_failed
!macroend
!endif

!macro ExtractCompilerBundle
  StrCmp $RepairCount 0 compiler_done
  StrCmp $RepairCorrupt 0 extract_compiler
  ClearErrors
  GetTempFileName $0 "$INSTDIR\${BUNDLE_DIR}"
  IfErrors compiler_failed
  Delete "$0"
  IfErrors compiler_failed
  System::Call 'kernel32::CreateDirectoryW(w r0, p 0) i.r1'
  StrCmp $1 0 compiler_failed
  StrCpy $RepairBackup $0
  StrCpy $RepairPass "backup"
  Call ProcessCompilerBackups
  IfErrors compiler_failed
extract_compiler:
  ; Both paths create only missing files after backup.
  ClearErrors
  SetOverwrite off
  !insertmacro InstallBundledFiles
  SetOverwrite try
  IfErrors compiler_failed
  SetOutPath "$INSTDIR"
  ; Verify every requested output before discarding the backups.
  StrCpy $0 0
  System::Call '"$PLUGINSDIR\ToolchainScan.dll"::VerifyBundle(p $RepairPlan) i.r0'
  StrCmp $0 1 0 compiler_failed
  StrCmp $RepairBackup "" compiler_done
  StrCpy $RepairPass "commit"
  Call ProcessCompilerBackups
  RMDir "$RepairBackup"
  ; Once verified, never replace good outputs with partially deleted backups.
  StrCpy $0 $RepairBackup
  StrCpy $RepairBackup ""
  IfErrors 0 compiler_done
  MessageBox MB_ICONSTOP|MB_OK "Compiler files verified but setup could not remove $0." /SD IDOK
  Abort
compiler_done:
  Call CloseCompilerRepair
  ClearErrors
  Goto compiler_end
compiler_failed:
  Abort "Cannot install or verify the compiler files. Close running tools and retry."
compiler_end:
!macroend
