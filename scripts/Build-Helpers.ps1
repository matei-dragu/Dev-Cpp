#requires -Version 5.1
<#
.SYNOPSIS
Build the Win32 console pauser and portable launcher with the local w64devkit.
.EXAMPLE
.\scripts\Install-Toolchains.ps1 -Toolchain w64devkit
.\scripts\Build-Helpers.ps1
#>
[CmdletBinding()]
param()

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot

if ($env:OS -ne 'Windows_NT') { throw 'Building the Windows helpers requires Windows.' }
& (Join-Path $PSScriptRoot 'Install-Toolchains.ps1') -Toolchain w64devkit -CheckOnly
if ($LASTEXITCODE) { throw 'Run scripts\Install-Toolchains.ps1 -Toolchain w64devkit before building.' }

Import-Module (Join-Path $PSScriptRoot 'DistributionYaml.psm1') -Scope Local -Force
$config = Read-DistributionYaml -Path (Join-Path $repo 'installer/toolchains.yaml') -Offline
$kit = $config.toolchains.w64devkit
$package = $kit.packages | Where-Object { $_.host -eq 'x64' }
if (!$package -or 'x86' -notin $package.targets) {
    throw 'The x64 w64devkit package must support the x86 target.'
}

$bin = Join-Path $repo "build/toolchains/w64devkit/$($kit.version)/x64/bin"
$compiler = Join-Path $bin 'g++.exe'
$windres = Join-Path $bin 'windres.exe'
$sources = Join-Path $repo 'Source/Tools'
$output = Join-Path $repo 'build/helpers/Win32'
$stage = Join-Path $output ('.stage-' + [IO.Path]::GetRandomFileName())
$pauser = Join-Path $stage 'ConsolePauser.exe'
$launcher = Join-Path $stage 'devcppPortable.exe'
$icon = Join-Path $stage 'resource.o'

# Match the Win32 projects and keep the helpers usable without MinGW runtime DLLs.
$flags = @('-m32', '-std=c++17', '-O2', '-Wall', '-Wextra', '-static', '-s', '-Wl,--no-insert-timestamp')
$savedPath = $env:Path
[IO.Directory]::CreateDirectory($stage) | Out-Null
try {
    # The compiler and resource compiler also launch tools by name.
    $env:Path = "$bin;$savedPath"
    Write-Host 'Building ConsolePauser.exe'
    & $compiler @flags -mconsole (Join-Path $sources 'ConsolePauser/main.cpp') -o $pauser
    if ($LASTEXITCODE) { throw "ConsolePauser compilation failed with exit code $LASTEXITCODE." }

    Write-Host 'Building devcppPortable.exe'
    # resource.rc references devcpp.ico relative to the launcher source directory.
    Push-Location -LiteralPath (Join-Path $sources 'DevCppPortable')
    try {
        & $windres --use-temp-file -F pe-i386 --preprocessor-arg=-m32 -i resource.rc -O coff -o $icon
        if ($LASTEXITCODE) { throw "Launcher resource compilation failed with exit code $LASTEXITCODE." }
        & $compiler @flags -mwindows main.cpp $icon -lshlwapi -lshell32 -o $launcher
        if ($LASTEXITCODE) { throw "Launcher compilation failed with exit code $LASTEXITCODE." }
    } finally {
        Pop-Location
    }

    # Only replace previous outputs once both compilers have produced fresh files.
    foreach ($file in $pauser, $launcher) {
        if ((Get-Item -LiteralPath $file).Length -eq 0) { throw "Empty build output at $file." }
    }
    Move-Item -LiteralPath $pauser, $launcher -Destination $output -Force
    Write-Host "[OK] Win32 helpers in $output"
} finally {
    $env:Path = $savedPath
    foreach ($file in $icon, $pauser, $launcher) { [IO.File]::Delete($file) }
    [IO.Directory]::Delete($stage)
}
