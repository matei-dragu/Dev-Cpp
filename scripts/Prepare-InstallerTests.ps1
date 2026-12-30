#requires -Version 7.0
<#
.SYNOPSIS
Stage the selected NSIS kit's compiler without installing it on the build host.
.PARAMETER Offline
Require cached archives and disable downloads.
.PARAMETER PassThru
Return the verified staging manifest to the calling test.
.PARAMETER Metrics
Record staging time for the workflow summary.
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
try {
    . "$PSScriptRoot/Import-BuildModules.ps1"
    $release = Get-ReleaseMetadata
    $layout = Get-InstallerLayout $release -Variant $Variant
    if ($layout.Kit.Toolchains.Count -ne 1) { throw "Expected a single bundled compiler for '$Variant'." }

    $manifest = Invoke-ToolchainStaging -Release $release -Variant $Variant -Offline:$Offline -PassThru
    if ($PassThru) { return $manifest }
} finally {
    $Metrics.duration = $timer.Elapsed.ToString('hh\:mm\:ss\.f')
    Write-Host "Installer preparation time: $($Metrics.duration)"
}
