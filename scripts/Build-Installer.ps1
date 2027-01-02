#requires -Version 7.0
<#
.SYNOPSIS
Verify the Win32 applications and package a Windows NSIS installer.
.PARAMETER Variant
Select an available NSIS kit. Defaults to installers.default from release.yaml.
.PARAMETER List
List available and planned Windows installer outputs using only local YAML metadata.
.PARAMETER CheckOnly
Validate existing inputs without compiling, downloading, or writing files.
.PARAMETER Offline
Use only cached compiler archives and the pinned archive reader.
.PARAMETER WinLibsArchive
Both WinLibs kits restore the two pinned ZIPs by default. Use -WinLibsArchive:$false
to package grouped files with zlib instead.
.PARAMETER WinLibsParallelRestore
Fresh WinLibs installations and compiler-free upgrades restore both ZIPs in parallel.
Use -WinLibsParallelRestore:$false to restore them sequentially. Repairs stay sequential.
.PARAMETER W64devkitArchive
Both w64devkit kits restore the pinned 7z archive by default.
Use -W64devkitArchive:$false to package grouped files with solid LZMA.
.PARAMETER BenchmarkParallelInspection
Private WinLibs comparison only. Inspect the two packaged ZIPs concurrently.
.PARAMETER BenchmarkInputsSha256
Independent digest from the same run's WinLibs preparation job.
.PARAMETER BenchmarkStream
Private WinLibs comparison only. Inventory pinned ZIP streams before packaging.
#>
[CmdletBinding(DefaultParameterSetName='Build')]
param(
    [Parameter(ParameterSetName='List', Mandatory)][switch]$List,
    [Parameter(ParameterSetName='Build')][string]$Variant,
    [Parameter(ParameterSetName='Build')][switch]$CheckOnly,
    [Parameter(ParameterSetName='Build')][switch]$WinLibsArchive,
    [Parameter(ParameterSetName='Build')][switch]$WinLibsParallelRestore,
    [Parameter(ParameterSetName='Build')][switch]$W64devkitArchive,
    [Parameter(ParameterSetName='Build')][switch]$BenchmarkParallelInspection,
    [Parameter(ParameterSetName='Build')][switch]$BenchmarkStream,
    [Parameter(ParameterSetName='Build')][ValidatePattern('\A[0-9a-f]{64}\z')][string]$BenchmarkInputsSha256,
    [switch]$Offline
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (($BenchmarkParallelInspection -or $BenchmarkInputsSha256 -or $BenchmarkStream) -and
    (($BenchmarkInputsSha256 -and !$BenchmarkParallelInspection) -or
     ($BenchmarkStream -and $BenchmarkParallelInspection) -or $CheckOnly -or $Offline -or
     $Variant -cnotin 'winlibs-no-fonts','winlibs-fonts' -or
     $env:GITHUB_REPOSITORY -cne 'matei-dragu/Dev-Cpp-Build' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
     $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:DEVCPP_BUILD_SHA -cnotmatch '\A[0-9a-f]{40}\z')) {
    throw 'Expected the private WinLibs release benchmark on a fresh hosted runner.'
}
. "$PSScriptRoot/Import-BuildModules.ps1"
$metadata = Get-ReleaseMetadata
if ($List) {
    Get-InstallerOptions $metadata
    return
}
if (!$IsWindows -or ![Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell 7 on Windows.' }
$layout = Get-InstallerLayout $metadata -Variant $Variant
$W64devkitArchive = Resolve-W64devkitArchive $layout.Kit.Id -Requested $PSBoundParameters['W64devkitArchive']
$WinLibsArchive = Resolve-WinLibsArchive $layout.Kit.Id -Requested $PSBoundParameters['WinLibsArchive']
$WinLibsParallelRestore = Resolve-WinLibsParallelRestore $WinLibsArchive -Requested $PSBoundParameters['WinLibsParallelRestore']
if (($BenchmarkParallelInspection -or $BenchmarkStream) -and !$WinLibsParallelRestore) {
    throw 'Benchmark requires parallel WinLibs ZIP packaging.'
}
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
$sources = @($layout.Script) + $layout.Includes + $layout.Files
if ($WinLibsArchive) { $sources += 'installer/WinLibsArchive.c','installer/WinLibsArchive.h' }
if ($W64devkitArchive) { $sources += 'installer/W64devkitArchive.h' }
foreach ($file in $sources) {
    if (!(Get-Item -LiteralPath "$repo\$file").Length) { throw "Empty installer input $file." }
}
$payload = @(Get-InstallerPayload $repo $layout)
$manifest = $null
$prepared = @{}
if ($BenchmarkInputsSha256) {
    $prepared.BenchmarkInputsSha256 = $BenchmarkInputsSha256
} elseif ($layout.Kit.Toolchains.Count -and !$BenchmarkStream) {
    $manifest = Invoke-ToolchainStaging -Release $metadata -Variant $layout.Kit.Id -Offline:$Offline -CheckOnly:$CheckOnly -PassThru
}
if (($WinLibsArchive -or $W64devkitArchive) -and !$BenchmarkInputsSha256 -and !$BenchmarkStream) {
    $id = if ($W64devkitArchive) { 'w64devkit' } else { 'winlibs' }
    foreach ($pkg in $layout.Kit.Toolchains[$id].packages) {
        # An existing stage can outlive the download cache. The packaging step
        # verifies each hash immediately before preparing private copies.
        $cache = "$build/downloads/$id"
        if ($CheckOnly -or ![IO.File]::Exists((Join-Path $cache $pkg.url.Split('/')[-1]))) {
            $null = Get-ReleaseArchive $pkg $cache -Offline:($CheckOnly -or $Offline)
        }
    }
}
if ($CheckOnly -or $W64devkitArchive) {
    $null = Get-ReleaseArchive $tools.sevenZip.packages.'windows-x64' "$build\downloads\7zip" -Offline:($CheckOnly -or $Offline)
}
if ($CheckOnly) {
    Write-Host '[OK] All installer inputs are ready.'
    return
}

$stage = Join-Path $build ('.package-' + [IO.Path]::GetRandomFileName())
$null = New-Item -ItemType Directory -Path $stage
try {
    Copy-InstallerInputs $stage $layout
    foreach ($file in $layout.Applications) {
        Copy-Item -LiteralPath "$applications\$file" -Destination $stage
    }
    $metrics = @{}
    if ($BenchmarkStream) {
        $reader = Get-ArchiveReader $tools.sevenZip "$build\downloads" $stage
        $prepared.BenchmarkStream = Measure-InstallerPackagingStep $metrics 'Inventory WinLibs ZIP streams' {
            New-WinLibsBenchmarkStage $metadata $build $stage $reader
        }
        $manifest = $prepared.BenchmarkStream.Manifest
        Write-Host "[OK] ZIP inventory and build inputs took $($metrics.Timings['Inventory WinLibs ZIP streams'].Duration.TotalMilliseconds) ms."
    }
    $installer = Invoke-InstallerCompiler $stage $layout $compiler -Manifest $manifest -Metrics $metrics `
        -WinLibsArchive:$WinLibsArchive -WinLibsParallelRestore:$WinLibsParallelRestore -W64devkitArchive:$W64devkitArchive @prepared
    if ($BenchmarkInputsSha256) { $manifest = $metrics.Archive.Manifest }

    # Inspect the archive without executing setup or changing the registry.
    if (!$BenchmarkStream) { $reader = Get-ArchiveReader $tools.sevenZip "$build\downloads" $stage -Offline:$Offline }
    # Exercise the compiler under a real path with spaces, as in Program Files.
    $extracted = Join-Path $stage 'Installed Dev-Cpp'
    & $reader x -tNsis -y -bso0 "-o$extracted" -- $installer
    if ($LASTEXITCODE) { throw "Cannot inspect $installer." }
    if ($WinLibsArchive) {
        $timer = [Diagnostics.Stopwatch]::StartNew()
        Expand-WinLibsInstaller $extracted $metrics.Archive -Parallel:$BenchmarkParallelInspection
        Write-Host "[OK] Inspected WinLibs ZIPs in $($timer.ElapsedMilliseconds) ms (parallel=$BenchmarkParallelInspection)."
    }
    if ($W64devkitArchive) { Expand-W64devkitInstaller $extracted $metrics.Archive $reader }
    if (!$layout.Kit.Fonts -and (Test-Path -LiteralPath "$extracted\BundledFonts")) {
        throw 'Unexpected fonts in the font-free installer.'
    }
    foreach ($file in $payload) {
        $expected = (Get-FileHash -LiteralPath "$stage\$file").Hash
        if ((Get-FileHash -LiteralPath "$extracted\$file").Hash -ne $expected) {
            throw "Installer payload mismatch for $file."
        }
    }
    Assert-NoLegacyLaunchers $extracted
    if (!(Get-Item -LiteralPath "$extracted\uninstall.exe").Length) { throw 'Empty uninstaller.' }
    Write-Host "[OK] Verified $($payload.Count) packaged files and the presence of the uninstaller."
    if ($layout.Kit.Toolchains.Count) {
        if (!$manifest) { throw 'Missing compiler inventory for release verification.' }
        & "$PSScriptRoot\Test-Toolchains.ps1" -StagedVariant $layout.Kit.Id -InstalledRoot $extracted
    } elseif (Test-Path -LiteralPath "$extracted\toolchains") {
        throw 'Unexpected compiler payload in the compiler-free installer.'
    }

    $name = Split-Path -Leaf $installer
    $hash = (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $name" | Set-Content -LiteralPath "$installer.sha256" -Encoding utf8
    $null = [IO.Directory]::CreateDirectory($output)
    Move-Item -LiteralPath $installer, "$installer.sha256" -Destination $output -Force
    Write-Host "[OK] $output\$name"
    Write-Host "[OK] $output\$name.sha256"
} finally {
    Remove-BuildStage $stage $build
}
