#requires -Version 7.0
<#
.SYNOPSIS
Verify installed Windows compiler packages, then build, run, debug and profile each target.
.EXAMPLE
.\scripts\Test-Toolchains.ps1 -Toolchain w64devkit,winlibs
.EXAMPLE
.\scripts\Test-Toolchains.ps1 -All
.EXAMPLE
.\scripts\Test-Toolchains.ps1 -StagedVariant all-compilers-no-fonts
.PARAMETER StageOffline
Create or verify the selected stage from cached archives before testing. Always recheck it after the probes.
.PARAMETER InstalledRoot
Test the extracted or installed kit against its staging manifest, using only the packaged tools.
.PARAMETER SequentialTargets
Run the WinLibs x86 and x64 probes one at a time for timing comparisons or diagnostics.
#>
[CmdletBinding(DefaultParameterSetName='Selected')]
param(
    [Parameter(ParameterSetName='Selected')][string[]]$Toolchain = @('w64devkit'),
    [Parameter(Mandatory, ParameterSetName='All')][switch]$All,
    [Parameter(Mandatory, ParameterSetName='Staged')]
    [Parameter(Mandatory, ParameterSetName='Prepare')][string]$StagedVariant,
    [Parameter(Mandatory, ParameterSetName='Prepare')][switch]$StageOffline,
    [Parameter(ParameterSetName='Staged')][ValidateNotNullOrEmpty()][string]$InstalledRoot,
    [switch]$SequentialTargets
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or ![Environment]::Is64BitProcess) {
    throw 'Use 64-bit PowerShell 7 on Windows to run the Windows compiler tests.'
}
$repo = Split-Path -Parent $PSScriptRoot
$build = Join-Path $repo 'build'
. "$PSScriptRoot/Import-BuildModules.ps1"

function Assert-TestPayload {
    if ($InstalledRoot) {
        Assert-PackagedToolchains $release $StagedVariant $root
    } else {
        Invoke-ToolchainStaging -Release $release -Variant $StagedVariant -CheckOnly
    }
}

if ($StagedVariant) {
    $release = Get-ReleaseMetadata
    if ($StagedVariant -cnotin $release.Installers.Keys) { throw "Unknown installer variant '$StagedVariant'." }
    $StagedVariant = $release.Installers[$StagedVariant].StageId
    $root = if ($InstalledRoot) { (Resolve-Path -LiteralPath $InstalledRoot).ProviderPath }
            else { Join-Path $build "staging/$StagedVariant/payload" }
    # Staging verifies both freshly extracted and existing payloads. Keep the
    # independent preflight for standalone tests and installed directories.
    if ($StageOffline) {
        Invoke-ToolchainStaging -Release $release -Variant $StagedVariant -Offline
    } else {
        Assert-TestPayload
    }
    $catalog = $release.Installers[$StagedVariant].Toolchains
} else {
    $catalog = (Get-ToolchainMetadata -Offline).toolchains
}
$enabled = @($catalog.Keys | Where-Object { $catalog[$_].enabled } | Sort-Object)
if ($All -or $StagedVariant) {
    $selected = $enabled
} else {
    $selected = @($Toolchain -split ',' | Sort-Object -Unique)
}
if (!$selected.Count) { throw 'No toolchains selected.' }
foreach ($id in $selected) {
    if ($id -notin $enabled) { throw "Unknown or disabled toolchain '$id'. See Install-Toolchains.ps1 -List." }
}

$passed = 0
$failures = @()
$worker = Join-Path $PSScriptRoot 'tests/Test-CompilerTarget.ps1'
foreach ($id in $selected) {
    if (!$StagedVariant) {
        & "$PSScriptRoot/Install-Toolchains.ps1" -Toolchain $id -CheckOnly
        if ($LASTEXITCODE) {
            $failures += "$id verification"
            continue
        }
    }
    $spec = $catalog[$id]
    if ($spec.compiler -ne 'gcc') { throw "No compiler probes for '$($spec.compiler)'." }
    $probes = @(foreach ($package in $spec.packages) {
        $bin = if ($StagedVariant) {
            Join-Path $root "$($package.installDirectory)/bin"
        } else {
            Join-Path $build "toolchains/$id/$($spec.version)/$($package.localDirectory)/bin"
        }
        foreach ($target in $package.targets) {
            [pscustomobject]@{
                Label = "$id $($spec.version) $($package.runtime) host $($package.host) -> $target"
                Parameters = @{
                    Bin = $bin
                    Target = $target
                    Runtime = $package.runtime
                    Inspector = Join-Path (Split-Path -Parent $bin) $spec.tools.objectInspector
                    CheckWinLibs = $StagedVariant -and $id -eq 'winlibs'
                }
                Messages = [Collections.Generic.List[string]]::new()
                Failure = 'Compiler probe did not complete.'
            }
        }
    })
    $parallel = $id -eq 'winlibs' -and !$SequentialTargets -and $probes.Count -gt 1
    $mode = if ($parallel) { 'parallel' } else { 'sequential' }
    Write-Host "Testing $id targets ($mode)"
    $timer = [Diagnostics.Stopwatch]::StartNew()
    if ($parallel) {
        # Each runspace updates only its own probe. Join both before reporting
        # in manifest order and independently checking the payload again.
        $probes | ForEach-Object -ThrottleLimit 2 -Parallel {
            $ErrorActionPreference = 'Stop'
            & $using:worker $_
        }
    } else {
        foreach ($probe in $probes) { & $worker $probe }
    }
    $timer.Stop()
    foreach ($probe in $probes) {
        Write-Host "Testing $($probe.Label)"
        foreach ($message in $probe.Messages) { Write-Host $message }
        if ($null -ne $probe.Failure) {
            Write-Warning "[$($probe.Label)] $($probe.Failure)"
            $failures += $probe.Label
        } else {
            $passed++
        }
    }
    Write-Host "$id target tests ($mode) took $($timer.Elapsed.ToString('hh\:mm\:ss\.fff'))."
}
if ($StagedVariant) {
    Assert-TestPayload
}
Write-Host "Compiler targets passed: $passed. Failed checks: $($failures.Count)."
if ($failures.Count) { throw "Failed checks: $($failures -join ', ')" }
