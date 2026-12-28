#requires -Version 7.0
<#
.SYNOPSIS
Check installer plans offline with the cached YAML parser. No compiler or installer tools run.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/DistributionYaml.psm1" -Scope Local
Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local
Import-Module "$PSScriptRoot/ToolchainMetadata.psm1" -Scope Local
Import-Module "$PSScriptRoot/WindowsBuild.psm1" -Scope Local
$repo = Split-Path -Parent $PSScriptRoot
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
        (Compare-Object @('ucrt/x86/x86','ucrt/x64/x64','msvcrt/x86/x86','msvcrt/x64/x64') $variants) -or
        @($spec.packages.sha256 | Sort-Object -Unique).Count -ne 4) {
        throw "Expected distinct x86 and x64 packages for both runtimes in '$id'."
    }
}
Write-Host '[OK] WinLibs and MinGW-Builds include UCRT and MSVCRT for both architectures.'
$options = @(Get-InstallerOptions $release)
$available = @($options | Where-Object Status -EQ 'Available')
if ($available.Count -ne 1 -or $available[0].Variant -cne 'no-compiler-no-fonts' -or
    $available[0].Format -cne 'nsis' -or $release.DefaultInstaller.Id -cne $available[0].Variant -or
    $release.DefaultInstaller.Toolchains.Count -or $options.Count -ne 2 * $release.Installers.Count -or
    @($options.FileName | Sort-Object -Unique).Count -ne $options.Count) {
    throw 'Incorrect availability, default installer or output filenames.'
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

$null = New-Item -ItemType Directory -Path $stage
try {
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
    Assert-Rejected { $config.toolchains.winlibs.runtimes.msvcrt.packages[0].targets = @('x86','x64') } 'target mapping'
    Assert-Rejected { $config.toolchains.winlibs.defaultRuntime = 'unknown' } 'Invalid runtime'
    Assert-Rejected { $config.toolchains.winlibs.runtimes['../bad'] = @{} } 'Invalid runtime'
    Assert-Rejected { $config.toolchains.winlibs.runtimes.ucrt.packages = @() } 'Missing packages'
    Assert-Rejected {
        $config.toolchains.winlibs.runtimes.ucrt.packages = @($config.toolchains.winlibs.runtimes.ucrt.packages[0])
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
