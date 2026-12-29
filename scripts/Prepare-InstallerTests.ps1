#requires -Version 7.0
<#
.SYNOPSIS
Build the Win32 helpers and stage one bundled NSIS kit in parallel.
.PARAMETER Offline
Require cached archives and disable downloads in both processes.
.PARAMETER PassThru
Return the verified staging manifest to the calling test after both tasks succeed.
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
    [switch]$PassThru,
    [hashtable]$Metrics = @{}
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or ![Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell 7 on Windows.' }

$timer = [Diagnostics.Stopwatch]::StartNew()
$helpers = $null
try {
    . "$PSScriptRoot/Import-BuildModules.ps1"
    $release = Get-ReleaseMetadata
    $layout = Get-InstallerLayout $release -Variant $Variant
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
    $helpers = Start-Job -Name helpers -ArgumentList $PSScriptRoot, $localOnly -ScriptBlock {
        param($scripts, $localOnly)
        $ErrorActionPreference = 'Stop'
        & "$scripts/Install-Toolchains.ps1" -Toolchain w64devkit -Offline:$localOnly
        if ($LASTEXITCODE) { throw "w64devkit installation failed with exit code $LASTEXITCODE." }
        & "$scripts/Build-Helpers.ps1"
        if ($LASTEXITCODE) { throw "Helper build failed with exit code $LASTEXITCODE." }
    }

    # Keep the inventory in this process. Sending tens of thousands of file
    # records through a PowerShell job would serialize the entire manifest.
    $stageTimer = [Diagnostics.Stopwatch]::StartNew()
    try {
        $manifest = Invoke-ToolchainStaging -Release $release -Variant $Variant -Offline:$localOnly -PassThru
    } finally {
        $Metrics.staging = $stageTimer.Elapsed.ToString('hh\:mm\:ss\.f')
        # Wait for cleanup even when staging fails. Keep helper output out of the manifest.
        Receive-Job -Job $helpers -Wait -ErrorAction Continue | Out-Host
        $Metrics.helpers = ($helpers.PSEndTime - $helpers.PSBeginTime).ToString('hh\:mm\:ss\.f')
        Write-Host "Helpers $($helpers.State) in $($Metrics.helpers). Staging time: $($Metrics.staging)"
    }
    if ($helpers.State -ne 'Completed') { throw "Helper preparation failed for $Variant." }
    if ($PassThru) { return $manifest }
} finally {
    if ($helpers) { Remove-Job -Job $helpers -Force }
    $Metrics.duration = $timer.Elapsed.ToString('hh\:mm\:ss\.f')
    Write-Host "Installer preparation time: $($Metrics.duration)"
}
