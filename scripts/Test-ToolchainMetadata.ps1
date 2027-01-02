#requires -Version 7.0
<#
.SYNOPSIS
Check installer plans offline with the cached YAML parser. No compiler or installer tools run.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Import-BuildModules.ps1"
$repo = Split-Path -Parent $PSScriptRoot
# Check both size boundaries without allocating multi-gigabyte fixtures.
if ((Get-InstallerCompression 0 0) -ne 'solid-lzma' -or
    (Get-InstallerCompression (2GB - 256MB) 0) -ne 'solid-lzma' -or
    (Get-InstallerCompression (2GB - 256MB + 1) 0) -ne 'zlib' -or
    (Get-InstallerCompression 0 0 -FastPackaging) -ne 'store' -or
    (Get-InstallerCompression (2GB - 132MB) 4MB -FastPackaging) -ne 'store' -or
    (Get-InstallerCompression (2GB - 132MB) (4MB + 1) -FastPackaging) -ne 'zlib') {
    throw 'Incorrect NSIS release compression or fast packaging size limit.'
}
Write-Host '[OK] NSIS compression defaults and fast packaging size fallback.'

$catalog = Get-ToolchainMetadata -Offline
$release = Get-ReleaseMetadata
$matrix = @($catalog.toolchains.Keys | Where-Object { $catalog.toolchains[$_].enabled -and
    $catalog.toolchains[$_].hostOS -eq 'windows' } | Sort-Object)
$combined = $release.Installers['all-compilers-no-fonts']
if ($combined.Fonts -or (Compare-Object $matrix @($combined.Toolchains.Keys))) {
    throw 'The combined kit must include every enabled Windows distribution.'
}
foreach ($id in $matrix) {
    $kit = $release.Installers["$id-no-fonts"]
    $spec = $catalog.toolchains[$id]
    $base = "$($release.Slug)-$($release.Version)-$id-$($spec.version)-no-fonts-Setup"
    if ($kit.Toolchains.Count -ne 1 -or !$kit.Toolchains.Contains($id) -or $kit.Fonts -or
        $kit.FileNames.nsis -cne "$base.exe" -or $kit.FileNames.msi -cne "$base.msi" -or
        !$combined.FileNames.msi.Contains("$id-$($spec.version)")) {
        throw "Incorrect installer metadata for '$id'."
    }
    foreach ($pkg in $kit.Toolchains[$id].packages) {
        $expected = "toolchains/$id"
        $local = $pkg.host
        if ($spec.Contains('runtimes')) {
            $expected += "/$($pkg.runtime)"
            $local = "$($pkg.runtime)/$local"
        }
        if ($spec.packages.Count -gt 1) { $expected += "/$($pkg.host)" }
        if ($pkg.localDirectory -cne $local -or $pkg.installDirectory -cne $expected) { throw "Invalid install layout for '$id'." }
    }
}
foreach ($id in 'winlibs','mingw-builds') {
    $spec = $combined.Toolchains[$id]
    $variants = @($spec.packages | ForEach-Object { "$($_.runtime)/$($_.host)/$($_.targets -join ',')" })
    if ($spec.defaultRuntime -cne 'ucrt' -or
        (Compare-Object @('ucrt/x86/x86','ucrt/x64/x64') $variants) -or
        @($spec.packages.sha256 | Sort-Object -Unique).Count -ne 2) {
        throw "Expected only distinct UCRT x86 and x64 packages in '$id'."
    }
}
Write-Host '[OK] WinLibs and MinGW-Builds include only UCRT for both architectures.'
$options = @(Get-InstallerOptions $release)
$available = @($options | Where-Object Status -EQ 'Available')
$expectedKits = foreach ($id in 'no-compiler','w64devkit','winlibs') { "$id-no-fonts"; "$id-fonts" }
if ($available.Count -ne $expectedKits.Count -or (Compare-Object $expectedKits $available.Variant) -or
    ($available.Format -cne 'nsis') -or $release.DefaultInstaller.Id -cne 'no-compiler-no-fonts' -or
    $release.Installers.Count -ne 2 * ($matrix.Count + 2) -or
    $release.DefaultInstaller.Toolchains.Count -or $options.Count -ne 2 * $release.Installers.Count -or
    @($options.FileName | Sort-Object -Unique).Count -ne $options.Count) {
    throw 'Incorrect availability, default installer or output filenames.'
}
foreach ($id in @('no-compiler','all-compilers') + $matrix) {
    $plain = $release.Installers["$id-no-fonts"]
    $fonts = $release.Installers["$id-fonts"]
    if ($plain.Fonts -or !$fonts.Fonts -or $fonts.StageId -cne $plain.Id -or
        $fonts.FileName -cne $plain.FileName.Replace('-no-fonts-Setup.exe','-fonts-Setup.exe') -or
        $fonts.FileNames.msi -cne $plain.FileNames.msi.Replace('-no-fonts-Setup.msi','-fonts-Setup.msi')) {
        throw "Expected matching font and font-free kits for $id with a shared compiler stage."
    }
}
foreach ($option in $available) {
    $layout = Get-InstallerLayout $release -Variant $option.Variant
    if ($layout.Kit.Id -cne $option.Variant -or $layout.FileName -cne $option.FileName -or
        $layout.FileName -cne "$($release.Slug)-$($release.Version)-$($layout.Kit.Tag)-Setup.exe") {
        throw "Mismatched NSIS layout for $($option.Variant)."
    }
    $id = $option.Variant
    $w64 = $id -cin 'w64devkit-no-fonts','w64devkit-fonts'
    if ((Resolve-W64devkitArchive $id) -ne $w64 -or (Resolve-W64devkitArchive $id -FastPackaging) -or
        (Resolve-W64devkitArchive $id -Requested $false) -or ($w64 -and !(Resolve-W64devkitArchive $id -Requested $true))) {
        throw "Incorrect w64devkit release, fast or fallback policy for $id."
    }
}
Write-Host '[OK] Only w64devkit release kits default to 7z. Fast packaging and explicit fallback keep grouped files.'
foreach ($id in 'mingw-builds-fonts', 'tdm-gcc-no-fonts', 'all-compilers-no-fonts', 'unknown') {
    try { $null = Get-InstallerLayout $release -Variant $id; throw "Unexpected layout for $id." }
    catch { if ($_.Exception.Message -notmatch 'planned only|Unknown installer variant') { throw } }
}
Write-Host "[OK] $($matrix.Count) Windows distributions, combined kit and compiler-free default. $($options.Count) distinct output names."

# Use JSON (a YAML subset) for temporary fixtures, avoiding edits to the pins.
$build = Join-Path $repo 'build'
$stage = Join-Path $build ('.metadata-' + [IO.Path]::GetRandomFileName())
$sample = Join-Path $stage 'release.yaml'
$manifest = Join-Path $stage 'toolchains.yaml'
function Read-Fixture {
    $plan | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $sample -Encoding utf8
    $config | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $manifest -Encoding utf8
    Get-ReleaseMetadata -Path $sample -ToolchainsPath $manifest -Commit ''
}

function Assert-Rejected([scriptblock]$Change, [string]$Reason) {
    $plan = Read-DistributionYaml -Path "$repo/installer/release.yaml" -Offline
    $config = Read-DistributionYaml -Path "$repo/installer/toolchains.yaml" -Offline
    & $Change
    try { $null = Read-Fixture }
    catch {
        if ($_.Exception.Message -notmatch $Reason) { throw }
        return
    }
    throw "Expected validation failure matching '$Reason'."
}

function Test-ModuleRefresh {
    # Simulate a branch switch at one path in one PowerShell session. Use
    # the real release reader and reuse the checkout's pinned YAML parser.
    $scripts = Join-Path $stage 'scripts'
    $installer = Join-Path $stage 'installer'
    $null = New-Item -ItemType Directory -Path $scripts, $installer
    Copy-Item "$repo/installer/release.yaml", "$repo/installer/toolchains.yaml" -Destination $installer
    Copy-Item "$PSScriptRoot/*.psm1", "$PSScriptRoot/Build-Installer.ps1", "$PSScriptRoot/Import-BuildModules.ps1" -Destination $scripts
    'Import-Module "$PSScriptRoot/../../../scripts/DistributionYaml.psm1" -Scope Local' |
        Set-Content -LiteralPath "$scripts/DistributionYaml.psm1"
    'function Get-ToolchainMetadata { throw "Previous toolchain schema" }' |
        Set-Content -LiteralPath "$scripts/ToolchainMetadata.psm1"
    try { $null = & "$scripts/Build-Installer.ps1" -List; throw 'Expected the previous reader.' }
    catch { if ($_.Exception.Message -ne 'Previous toolchain schema') { throw } }
    Copy-Item "$PSScriptRoot/ToolchainMetadata.psm1" -Destination $scripts -Force
    $updated = @(& "$scripts/Build-Installer.ps1" -List)
    if (Compare-Object $options $updated -Property Variant, Format, Status, FileName) {
        throw 'Installer options did not refresh after changing toolchain readers.'
    }
    Write-Host '[OK] Replaced a cached toolchain reader without restarting PowerShell.'
}

$null = New-Item -ItemType Directory -Path $stage
try {
    Test-ModuleRefresh
    $config = Read-DistributionYaml -Path "$repo/installer/toolchains.yaml" -Offline
    $plan = Read-DistributionYaml -Path "$repo/installer/release.yaml" -Offline
    $baseline = Read-Fixture
    $config.toolchains.w64devkit.version = '999.1.2'
    $updated = Read-Fixture
    foreach ($kit in $baseline.Installers.Values) {
        $next = $updated.Installers[$kit.Id]
        foreach ($format in $kit.FileNames.Keys) {
            $expected = $kit.FileNames[$format].Replace("w64devkit-$($catalog.toolchains.w64devkit.version)", 'w64devkit-999.1.2')
            if ($next.FileNames[$format] -cne $expected) { throw "Unexpected upgrade result for $($kit.Id)." }
        }
    }
    Write-Host '[OK] Updating a distribution changes only filenames for kits containing it.'

    # Prove the same resolver can describe a non-GCC family and per-package
    # tool choices. This URL is intentionally unreachable.
    $config.toolchains['llvm-mingw'] = @{
        enabled = $true; name = 'LLVM-MinGW'; version = '1.2.3-r1'
        compiler = 'clang'; compilerVersion = '21.1.0'; multilib = $true
        hostOS = 'windows'; targetOS = 'windows'
        tools = @{ debugger = 'lldb'; resourceCompiler = 'llvm-rc'; buildTool = 'ninja' }
        packages = @(@{
            host = 'x64'; targets = @('x86','x64'); format = 'zip'; root = 'llvm'
            url = 'https://example.invalid/llvm.zip'; sha256 = 'a' * 64
            requiredFiles = @('include/windows.h')
        })
    }
    $plan.installers.variants['llvm-mingw-no-fonts'] = @{ toolchains = @('llvm-mingw'); fonts = $false }
    $plan.installers.default = 'llvm-mingw-no-fonts'
    $clang = Read-Fixture
    $tools = $clang.DefaultInstaller.Toolchains['llvm-mingw'].tools
    if ($tools.c -cne 'bin/clang.exe' -or $tools.cpp -cne 'bin/clang++.exe' -or
        $tools.preprocessor -cne $tools.c -or $tools.debugger -cne 'bin/lldb.exe' -or
        $tools.resourceCompiler -cne 'bin/llvm-rc.exe' -or $tools.buildTool -cne 'bin/ninja.exe' -or
        $tools.Contains('profiler') -or !$clang.DefaultInstaller.FileNames.msi.EndsWith('-llvm-mingw-1.2.3-r1-no-fonts-Setup.msi')) {
        throw 'Clang family or distribution-specific tools did not resolve.'
    }
    try { $null = Get-InstallerLayout $clang; throw 'Planned kit unexpectedly available.' }
    catch { if ($_.Exception.Message -notmatch 'planned only') { throw } }
    Write-Host '[OK] Synthetic Clang metadata resolves without enabling packaging.'

    Assert-Rejected { $config.toolchains.w64devkit.enabled = $false } 'Unknown or disabled'
    Assert-Rejected { $plan.installers.variants['w64devkit-no-fonts'].toolchains = @('unknown') } 'Unknown or disabled'
    Assert-Rejected { $plan.installers.variants['other'] = $plan.installers.variants['w64devkit-no-fonts'] } 'Duplicate installer filename'
    Assert-Rejected { $plan.installers.variants['other'] = @{toolchains = @('winlibs','winlibs'); fonts = $false} } 'Duplicate toolchain'
    Assert-Rejected { $config.toolchains.winlibs.runtimes.ucrt.packages[1].host = 'x86' } 'duplicate package'
    Assert-Rejected { $config.toolchains.winlibs.runtimes.ucrt.packages[0].targets = @('x86','x64') } 'target mapping'
    Assert-Rejected { $config.toolchains.winlibs.runtimes = @{} } 'Invalid runtime'
    Assert-Rejected { $config.toolchains.winlibs.defaultRuntime = 'unknown' } 'Invalid runtime'
    Assert-Rejected { $config.toolchains.winlibs.runtimes['../bad'] = @{} } 'Invalid runtime'
    Assert-Rejected { $config.toolchains.winlibs.runtimes.ucrt.packages = @() } 'Missing packages'
    Assert-Rejected {
        $config.toolchains.winlibs.runtimes['msvcrt'] = @{ packages = @($config.toolchains.winlibs.runtimes.ucrt.packages[0]) }
    } 'Inconsistent runtime architectures'
    Assert-Rejected { $config.toolchains.winlibs['packages'] = @() } 'Invalid runtime'
    Assert-Rejected { $config.toolchains.w64devkit.packages[0].targets = @('x86','bad') } 'Invalid target'
    Assert-Rejected { $config.toolchains.w64devkit.compilerVersion = '' } 'Invalid toolchain'
    Assert-Rejected { $config.toolchains.w64devkit.compiler = 'missing' } 'Unknown compiler family'
    Assert-Rejected { $config.compilerFamilies.gcc.tools.c = '../gcc' } 'Invalid tool'
    Assert-Rejected { $config.toolchains.w64devkit.packages[0].sha256 = 'bad' } 'SHA-256'
    Write-Host '[OK] Invalid references, duplicates, architectures, tools, versions and checksums rejected.'
} finally {
    Remove-BuildStage $stage $build
}
