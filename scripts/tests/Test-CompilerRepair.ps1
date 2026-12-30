#requires -Version 7.0
# Called by Test-ToolchainStaging.ps1 -NativeRepair with a synthetic compiler.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Stage,
    [Parameter(Mandatory)][string]$Payload,
    [Parameter(Mandatory)]$Manifest,
    [Parameter(Mandatory)][string]$Compiler
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$dest = Join-Path $Stage 'repair fixture'
$root = Join-Path $dest 'toolchains/winlibs'
$index = Join-Path $Stage 'installer/ToolchainRepair.dat'
$source = Join-Path $Stage 'repair.nsi'
$probe = Join-Path $Stage 'repair.exe'
if ((Split-Path -Parent $Stage) -ne (Join-Path $repo 'build') -or
    (Split-Path -Leaf $Stage) -notlike '.staging-test-*' -or
    [IO.Path]::GetFullPath($Payload) -ne (Join-Path $Stage 'staging/winlibs-no-fonts/payload') -or
    (Test-Path -LiteralPath $dest) -or $Manifest.variant -cne 'winlibs-no-fonts') {
    throw 'Expected a new disposable WinLibs repair fixture.'
}
foreach ($name in 'Toolchains.nsh', 'ToolchainRepair.nsh', 'ToolchainScan.c') {
    Copy-Item -LiteralPath "$repo/installer/$name" -Destination "$Stage/installer"
}
# Never execute the synthetic gcc.exe files in the fixture.
$tools = Invoke-ToolchainStaging -Release (Get-ReleaseMetadata) -Variant w64devkit-no-fonts -CheckOnly -Offline -PassThru
& (Get-Module WindowsBuild) { Build-ToolchainScanner @args } $Stage $tools
# Test the production scan and extraction macros. The probe never calls any
# registration, shortcut, uninstaller or file-association code.
@'
!include "installer\ToolchainFiles.nsh"
OutFile "repair.exe"
RequestExecutionLevel user
SilentInstall silent
!include "installer\Toolchains.nsh"
Section
  StrCpy $INSTDIR "$EXEDIR\repair fixture"
  StrCpy $RepairExisting 0
  IfFileExists "$INSTDIR\${BUNDLE_DIR}" 0 +2
    StrCpy $RepairExisting 1
  !insertmacro CheckBundleDirectories ""
  Call PrepareCompilerRepair
  !insertmacro ExtractCompilerBundle
  FileOpen $0 "$EXEDIR\counts.txt" w
  FileWrite $0 "$RepairCount $RepairCorrupt"
  FileClose $0
SectionEnd
'@ | Set-Content -LiteralPath $source -Encoding utf8

function Build-RepairProbe {
    & $Compiler /V1 "/DDEVCPP_PAYLOAD=$Payload" $source
    if ($LASTEXITCODE) { throw 'Cannot compile the native repair probe.' }
}

function Invoke-RepairProbe([string]$Expected) {
    $process = Start-Process -FilePath $probe -WorkingDirectory $Stage -PassThru -WindowStyle Hidden
    try {
        if (!$process.WaitForExit(30000)) { $process.Kill($true); throw 'Repair probe timed out.' }
        if ($Expected -eq 'reject') {
            if ($process.ExitCode -ne 2) { throw "Expected repair rejection, got $($process.ExitCode)." }
        } elseif ($process.ExitCode -or [IO.File]::ReadAllText("$Stage/counts.txt") -cne $Expected) {
            throw "Expected repair counts '$Expected', got exit code $($process.ExitCode)."
        }
    } finally { $process.Dispose() }
}

Build-RepairProbe
Invoke-RepairProbe "$($Manifest.fileCount) 0"
foreach ($privateFile in 'ToolchainScan.dll', 'ToolchainRepair.dat') {
    if (Get-ChildItem -LiteralPath $dest -Filter $privateFile -Recurse -Force) {
        throw "Setup left $privateFile in the installation."
    }
}
$bin = Join-Path $dest "$($Manifest.packages[0].installDirectory)/bin"
$marker = [datetime]::new(2011, 8, 2, 1, 1, 0, [DateTimeKind]::Utc)
[IO.File]::SetLastWriteTimeUtc("$bin/g++.exe", $marker)
[IO.File]::WriteAllText("$bin/user.txt", 'keep')
Invoke-RepairProbe '0 0'
$link = Join-Path $Stage 'alias.exe'
$null = New-Item -ItemType HardLink -Path $link -Target "$bin/g++.exe"
try { Invoke-RepairProbe 'reject' } finally { [IO.File]::Delete($link) }
[IO.File]::Delete("$bin/gcc.exe")
$runtime = "$root/default-runtime.txt"
$time = [IO.File]::GetLastWriteTimeUtc($runtime)
[IO.File]::WriteAllText($runtime, 'xxxx')
[IO.File]::SetLastWriteTimeUtc($runtime, $time)
$locked = [IO.File]::Open("$bin/g++.exe", 'Open', 'Read', 'None')
try { Invoke-RepairProbe 'reject' } finally { $locked.Dispose() }
if ([IO.File]::Exists("$bin/gcc.exe") -or [IO.File]::ReadAllText($runtime) -cne 'xxxx') {
    throw 'A locked file allowed partial repair.'
}
# Allow the scan but deny the second rename. The first backup must roll back.
$header = Join-Path $dest "$($Manifest.packages[0].installDirectory)/include/windows.h"
[IO.File]::WriteAllText($header, 'damaged')
$locked = [IO.File]::Open($header, 'Open', 'Read', 'Read')
try { Invoke-RepairProbe 'reject' } finally { $locked.Dispose() }
if ([IO.File]::Exists("$bin/gcc.exe") -or [IO.File]::ReadAllText($runtime) -cne 'xxxx' -or
    [IO.File]::ReadAllText($header) -cne 'damaged') {
    throw 'Partial backup failed to restore the original files.'
}
Invoke-RepairProbe '3 2'
if ([IO.File]::GetLastWriteTimeUtc("$bin/g++.exe") -ne $marker -or
    [IO.File]::ReadAllText("$bin/user.txt") -cne 'keep') {
    throw 'Repair changed healthy or user-owned files.'
}
foreach ($file in $Manifest.files) {
    if ((Get-FileHash -LiteralPath (Join-Path $dest $file.path)).Hash -ne $file.sha256) {
        throw "Incorrect repaired file $($file.path)."
    }
}
Write-Host '[OK] Native fresh, intact, missing and damaged files, link rejection, locking and partial rollback.'

# Inject a bad replacement after the build manifest was verified. The original
# damaged file must survive even if extraction succeeds and verification fails.
$inputFile = "$Payload/toolchains/winlibs/default-runtime.txt"
$original = [IO.File]::ReadAllBytes($inputFile)
try {
    [IO.File]::WriteAllText($inputFile, 'bad!')
    Build-RepairProbe
} finally { [IO.File]::WriteAllBytes($inputFile, $original) }
[IO.File]::WriteAllText($runtime, 'original damaged file')
Invoke-RepairProbe 'reject'
if ([IO.File]::ReadAllText($runtime) -cne 'original damaged file') { throw 'Repair failed to roll back.' }
$original = [IO.File]::ReadAllBytes($index)
try {
    [IO.File]::AppendAllText($index, 'untrusted')
    Build-RepairProbe
} finally { [IO.File]::WriteAllBytes($index, $original) }
Invoke-RepairProbe 'reject'
if ([IO.File]::ReadAllText($runtime) -cne 'original damaged file') { throw 'Invalid index changed the installation.' }
Write-Host '[OK] Native repair restores the original on verification failure and rejects a changed index.'
