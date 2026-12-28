#requires -Version 7.0
<#
.SYNOPSIS
Verify the Win32 applications, build and test the helpers, and package the no-compiler, no-fonts installer.
.PARAMETER List
List available and planned Windows installer outputs using only local YAML metadata.
.PARAMETER CheckOnly
Validate existing inputs without compiling, downloading, or writing files.
.PARAMETER Offline
Use the cached, pinned archive reader for installer verification.
#>
[CmdletBinding(DefaultParameterSetName='Build')]
param(
    [Parameter(ParameterSetName='List', Mandatory)][switch]$List,
    [Parameter(ParameterSetName='Build')][switch]$CheckOnly,
    [switch]$Offline
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local
Import-Module "$PSScriptRoot/WindowsBuild.psm1" -Scope Local -Force
$metadata = Get-ReleaseMetadata
if ($List) {
    Get-InstallerOptions $metadata
    return
}
if (!$IsWindows -or ![Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell 7 on Windows.' }
$repo = Split-Path -Parent $PSScriptRoot
$build = Join-Path $repo 'build'
$output = Join-Path $build 'installers'
& "$PSScriptRoot\Install-DistributionDependencies.ps1" -CheckOnly
if ($LASTEXITCODE) { throw 'Run scripts\Install-DistributionDependencies.ps1 first.' }
Import-Module "$PSScriptRoot\DelphiBuild.psm1" -Scope Local -Force
Import-Module "$PSScriptRoot\DistributionYaml.psm1" -Scope Local -Force
Import-Module "$PSScriptRoot\ToolchainArchives.psm1" -Scope Local -Force

$tools = Read-DistributionYaml -Path "$repo\installer\toolchains.yaml" -Offline
$distribution = Read-DistributionYaml -Path "$repo\installer\dependencies.yaml" -Offline
$nsis = $distribution.dependencies.nsis
$compiler = Join-Path $build "dependencies\nsis\$($nsis.version)\$($nsis.executable)"
$layout = Get-InstallerLayout $metadata
$applications = Get-ApplicationRelease $metadata
foreach ($file in @($layout.Script) + $layout.Includes + $layout.Files) {
    if (!(Get-Item -LiteralPath "$repo\$file").Length) { throw "Empty installer input $file." }
}
$payload = @(Get-InstallerPayload $repo $layout)
if ($CheckOnly) {
    & "$PSScriptRoot\Install-Toolchains.ps1" -Toolchain w64devkit -CheckOnly
    if ($LASTEXITCODE) { throw 'Run scripts\Install-Toolchains.ps1 -Toolchain w64devkit first.' }
    & "$PSScriptRoot\Test-Helpers.ps1" -StaticOnly
    $null = Get-ReleaseArchive $tools.sevenZip.packages.'windows-x64' "$build\downloads\7zip" -Offline
    Write-Host '[OK] All installer inputs are ready.'
    return
}

& "$PSScriptRoot\Build-Helpers.ps1"
& "$PSScriptRoot\Test-Helpers.ps1"
$stage = Join-Path $build ('.package-' + [IO.Path]::GetRandomFileName())
$null = New-Item -ItemType Directory -Path $stage
try {
    Copy-InstallerInputs $stage $layout
    foreach ($file in $layout.Applications) {
        Copy-Item -LiteralPath "$applications\$file" -Destination $stage
    }
    $installer = Invoke-InstallerCompiler $stage $layout $compiler

    # Inspect the archive without executing setup or changing the registry.
    $reader = Get-ArchiveReader $tools.sevenZip "$build\downloads" $stage -Offline:$Offline
    $extracted = Join-Path $stage 'extracted'
    & $reader x -tNsis -y -bso0 "-o$extracted" -- $installer
    if ($LASTEXITCODE) { throw "Cannot inspect $installer." }
    foreach ($file in $payload) {
        $expected = (Get-FileHash -LiteralPath "$stage\$file").Hash
        if ((Get-FileHash -LiteralPath "$extracted\$file").Hash -ne $expected) {
            throw "Installer payload mismatch for $file."
        }
    }
    if (!(Get-Item -LiteralPath "$extracted\uninstall.exe").Length) { throw 'Empty uninstaller.' }
    Write-Host "[OK] Verified $($payload.Count) packaged files and the presence of the uninstaller."

    $name = Split-Path -Leaf $installer
    $hash = (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $name" | Set-Content -LiteralPath "$installer.sha256" -Encoding utf8
    $null = [IO.Directory]::CreateDirectory($output)
    Move-Item -LiteralPath $installer, "$installer.sha256" -Destination $output -Force
    foreach ($helper in $layout.Helpers) {
        Copy-Item -LiteralPath "$stage\$helper" -Destination $applications -Force
    }
    Write-Host "[OK] $output\$name"
    Write-Host "[OK] $output\$name.sha256"
} finally {
    Remove-BuildStage $stage $build
}
