#requires -Version 7.0
<#
.SYNOPSIS
Build both Win32 applications, the helpers, and the verified Windows installer.
.EXAMPLE
.\scripts\Build-All.ps1 -Offline
.EXAMPLE
.\scripts\Build-All.ps1 -Variant w64devkit-no-fonts -Offline
#>
[CmdletBinding()]
param([switch]$Offline, [string]$BdsRoot, [string]$Variant)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or ![Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell 7 on Windows.' }

& "$PSScriptRoot\Install-DistributionDependencies.ps1" -Offline:$Offline
if ($LASTEXITCODE) { throw 'Distribution dependency setup failed.' }
if ($Variant) {
    # Reject unsupported kits before launching Delphi.
    . "$PSScriptRoot/Import-BuildModules.ps1"
    $null = Get-InstallerLayout (Get-ReleaseMetadata) -Variant $Variant
}
& "$PSScriptRoot\Install-Toolchains.ps1" -Toolchain w64devkit -Offline:$Offline
if ($LASTEXITCODE) { throw 'Toolchain setup failed.' }
& "$PSScriptRoot\Build-Delphi.ps1" -BdsRoot $BdsRoot
& "$PSScriptRoot\Build-Installer.ps1" -Variant $Variant -Offline:$Offline
