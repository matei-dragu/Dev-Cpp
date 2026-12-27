#requires -Version 7.0
<#
.SYNOPSIS
Build both Win32 applications, the helpers, and the verified Windows installer.
.EXAMPLE
.\scripts\Build-All.ps1 -Offline
#>
[CmdletBinding()]
param([switch]$Offline, [string]$BdsRoot)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or ![Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell 7 on Windows.' }

& "$PSScriptRoot\Install-DistributionDependencies.ps1" -Offline:$Offline
if ($LASTEXITCODE) { throw 'Distribution dependency setup failed.' }
& "$PSScriptRoot\Install-Toolchains.ps1" -Toolchain w64devkit -Offline:$Offline
if ($LASTEXITCODE) { throw 'Toolchain setup failed.' }
& "$PSScriptRoot\Build-Delphi.ps1" -BdsRoot $BdsRoot
& "$PSScriptRoot\Build-Installer.ps1" -Offline:$Offline
