#requires -Version 7.0
<#
.SYNOPSIS
Verify the Win32 applications, build and test the helpers, and package a Windows NSIS installer.
.PARAMETER Variant
Select an available NSIS kit. Defaults to installers.default from release.yaml.
.PARAMETER List
List available and planned Windows installer outputs using only local YAML metadata.
.PARAMETER CheckOnly
Validate existing inputs without compiling, downloading, or writing files.
.PARAMETER Offline
Use only cached compiler archives and the pinned archive reader.
#>
[CmdletBinding(DefaultParameterSetName='Build')]
param(
    [Parameter(ParameterSetName='List', Mandatory)][switch]$List,
    [Parameter(ParameterSetName='Build')][string]$Variant,
    [Parameter(ParameterSetName='Build')][switch]$CheckOnly,
    [switch]$Offline
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Import-BuildModules.ps1"
$metadata = Get-ReleaseMetadata
if ($List) {
    Get-InstallerOptions $metadata
    return
}
if (!$IsWindows -or ![Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell 7 on Windows.' }
$layout = Get-InstallerLayout $metadata -Variant $Variant
$repo = Split-Path -Parent $PSScriptRoot
$build = Join-Path $repo 'build'
$output = Join-Path $build 'installers'
& "$PSScriptRoot\Install-DistributionDependencies.ps1" -CheckOnly
if ($LASTEXITCODE) { throw 'Run scripts\Install-DistributionDependencies.ps1 first.' }
Import-Module "$PSScriptRoot\DelphiBuild.psm1" -Scope Local -Force
# The dependency check refreshes the YAML parser in its own scope.
Import-Module "$PSScriptRoot\DistributionYaml.psm1" -Scope Local

$tools = Read-DistributionYaml -Path "$repo\installer\toolchains.yaml" -Offline
$distribution = Read-DistributionYaml -Path "$repo\installer\dependencies.yaml" -Offline
$nsis = $distribution.dependencies.nsis
$compiler = Join-Path $build "dependencies\nsis\$($nsis.version)\$($nsis.executable)"
$applications = Get-ApplicationRelease $metadata
foreach ($file in @($layout.Script) + $layout.Includes + $layout.Files) {
    if (!(Get-Item -LiteralPath "$repo\$file").Length) { throw "Empty installer input $file." }
}
$payload = @(Get-InstallerPayload $repo $layout)
$manifest = $null
if ($layout.Kit.Toolchains.Count) {
    $manifest = Invoke-ToolchainStaging -Release $metadata -Variant $layout.Kit.Id -Offline:$Offline -CheckOnly:$CheckOnly -PassThru
}
if ($CheckOnly) {
    & "$PSScriptRoot\Install-Toolchains.ps1" -Toolchain w64devkit -CheckOnly
    if ($LASTEXITCODE) { throw 'Run scripts\Install-Toolchains.ps1 -Toolchain w64devkit first.' }
    & "$PSScriptRoot\Test-Helpers.ps1" -StaticOnly
    $null = Get-ReleaseArchive $tools.sevenZip.packages.'windows-x64' "$build\downloads\7zip" -Offline
    Write-Host '[OK] All installer inputs are ready.'
    return
}

# Concurrent variants share the helper outputs. Serialize their build, tests
# and copy into each private stage, leaving NSIS and archive checks parallel.
function Invoke-WithHelperLock([scriptblock]$Action) {
    $mutex = [Threading.Mutex]::new($false, 'Local\DevCpp-Win32-InstallerHelpers')
    $owned = $false
    try {
        try { $owned = $mutex.WaitOne([TimeSpan]::FromMinutes(3)) }
        catch [Threading.AbandonedMutexException] { $owned = $true }
        if (!$owned) { throw 'Timed out waiting for another installer to finish with the Win32 helpers.' }
        & $Action
    } finally {
        if ($owned) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

$stage = Join-Path $build ('.package-' + [IO.Path]::GetRandomFileName())
$null = New-Item -ItemType Directory -Path $stage
try {
    Invoke-WithHelperLock {
        & "$PSScriptRoot\Build-Helpers.ps1"
        & "$PSScriptRoot\Test-Helpers.ps1"
        Copy-InstallerInputs $stage $layout
    }
    foreach ($file in $layout.Applications) {
        Copy-Item -LiteralPath "$applications\$file" -Destination $stage
    }
    $installer = Invoke-InstallerCompiler $stage $layout $compiler -Manifest $manifest

    # Inspect the archive without executing setup or changing the registry.
    $reader = Get-ArchiveReader $tools.sevenZip "$build\downloads" $stage -Offline:$Offline
    # Exercise the compiler under a real path with spaces, as in Program Files.
    $extracted = Join-Path $stage 'Installed Dev-Cpp'
    & $reader x -tNsis -y -bso0 "-o$extracted" -- $installer
    if ($LASTEXITCODE) { throw "Cannot inspect $installer." }
    if (!$layout.Kit.Fonts -and (Test-Path -LiteralPath "$extracted\BundledFonts")) {
        throw 'Unexpected fonts in the font-free installer.'
    }
    foreach ($file in $payload) {
        $expected = (Get-FileHash -LiteralPath "$stage\$file").Hash
        if ((Get-FileHash -LiteralPath "$extracted\$file").Hash -ne $expected) {
            throw "Installer payload mismatch for $file."
        }
    }
    if (!(Get-Item -LiteralPath "$extracted\uninstall.exe").Length) { throw 'Empty uninstaller.' }
    Write-Host "[OK] Verified $($payload.Count) packaged files and the presence of the uninstaller."
    if ($manifest) {
        & "$PSScriptRoot\Test-Toolchains.ps1" -StagedVariant $layout.Kit.Id -InstalledRoot $extracted
    } elseif (Test-Path -LiteralPath "$extracted\toolchains") {
        throw 'Unexpected compiler payload in the compiler-free installer.'
    }

    $name = Split-Path -Leaf $installer
    $hash = (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $name" | Set-Content -LiteralPath "$installer.sha256" -Encoding utf8
    $null = [IO.Directory]::CreateDirectory($output)
    Move-Item -LiteralPath $installer, "$installer.sha256" -Destination $output -Force
    Invoke-WithHelperLock {
        foreach ($helper in $layout.Helpers) {
            Copy-Item -LiteralPath "$stage\$helper" -Destination $applications -Force
        }
    }
    Write-Host "[OK] $output\$name"
    Write-Host "[OK] $output\$name.sha256"
} finally {
    Remove-BuildStage $stage $build
}
