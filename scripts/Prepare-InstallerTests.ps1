#requires -Version 7.0
<#
.SYNOPSIS
Build the Win32 helpers and stage one bundled NSIS kit in parallel.
.PARAMETER Offline
Require cached archives and disable downloads in both processes.
.PARAMETER Metrics
Record helper, staging and total preparation times for the workflow summary.
.EXAMPLE
./scripts/Install-DistributionDependencies.ps1
./scripts/Prepare-InstallerTests.ps1 -Variant winlibs-fonts -Offline
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Variant,
    [switch]$Offline,
    [hashtable]$Metrics = @{}
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or ![Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell 7 on Windows.' }

$timer = [Diagnostics.Stopwatch]::StartNew()
$workers = @()
try {
    . "$PSScriptRoot/Import-BuildModules.ps1"
    $layout = Get-InstallerLayout (Get-ReleaseMetadata) -Variant $Variant
    if ($layout.Kit.Toolchains.Count -ne 1) { throw "Expected a single bundled compiler for '$Variant'." }

    # Resolve shared cache entries once before either process can write them.
    # WinLibs and the helper compiler can download independently on a cache miss.
    $downloads = Join-Path $PSScriptRoot '../build/downloads'
    $catalog = Get-ToolchainMetadata -Offline
    $arch = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString().ToLowerInvariant()
    $null = Get-ReleaseArchive $catalog.sevenZip.packages["windows-$arch"] (Join-Path $downloads '7zip') -Offline:$Offline
    $sharedCompiler = $layout.Kit.Toolchains.Contains('w64devkit')
    if ($sharedCompiler) {
        foreach ($package in $catalog.toolchains.w64devkit.packages) {
            $null = Get-ReleaseArchive $package (Join-Path $downloads 'w64devkit') -Offline:$Offline
        }
    }
    $localOnly = $Offline -or $sharedCompiler

    # Start-Job isolates the helper build's PATH changes from archive extraction.
    Write-Host "Building helpers and staging $Variant in parallel."
    $workers += Start-Job -Name helpers -ArgumentList $PSScriptRoot, $localOnly -ScriptBlock {
        param($scripts, $localOnly)
        $ErrorActionPreference = 'Stop'
        & "$scripts/Install-Toolchains.ps1" -Toolchain w64devkit -Offline:$localOnly
        if ($LASTEXITCODE) { throw "w64devkit installation failed with exit code $LASTEXITCODE." }
        & "$scripts/Build-Helpers.ps1"
        if ($LASTEXITCODE) { throw "Helper build failed with exit code $LASTEXITCODE." }
    }
    $workers += Start-Job -Name staging -ArgumentList $PSScriptRoot, $Variant, $localOnly -ScriptBlock {
        param($scripts, $variant, $localOnly)
        $ErrorActionPreference = 'Stop'
        & "$scripts/Stage-Toolchains.ps1" -Variant $variant -Offline:$localOnly
        if ($LASTEXITCODE) { throw "Staging failed with exit code $LASTEXITCODE." }
    }

    # Drain both logs and let both scripts finish their own cleanup before failing.
    Receive-Job -Job $workers -Wait -ErrorAction Continue
    foreach ($worker in $workers) {
        $elapsed = ($worker.PSEndTime - $worker.PSBeginTime).ToString('hh\:mm\:ss\.f')
        $Metrics[$worker.Name] = $elapsed
        Write-Host "$($worker.Name) $($worker.State) in $elapsed"
    }
    $failed = $workers | Where-Object State -ne 'Completed'
    if ($failed) { throw "Installer preparation failed for $Variant ($($failed.Name -join ', '))." }
} finally {
    $workers | Remove-Job -Force
    $Metrics.duration = $timer.Elapsed.ToString('hh\:mm\:ss\.f')
    Write-Host "Installer preparation time: $($Metrics.duration)"
}
