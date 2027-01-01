#requires -Version 7.0
<#
.SYNOPSIS
Check the Windows host and Delphi inputs for both Win32 projects without building.
.DESCRIPTION
Uses the same Delphi discovery as Build-Delphi.ps1. It does not launch the
IDE, check activation, accept licenses or depend on generated resources.
#>
[CmdletBinding()]
param([string]$BdsRoot, [string]$BdsCommonDir)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or [Environment]::OSVersion.Version.Major -lt 10 -or
    [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64' -or
    [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64') {
    throw 'Delphi release readiness requires Windows 10 or later on x64 and x64 PowerShell 7.'
}
Write-Host "[OK] $($PSVersionTable.OS) x64, PowerShell $($PSVersionTable.PSVersion) x64"

& "$PSScriptRoot/Install-Dependencies.ps1" -Project All -CheckInputsOnly -BdsRoot $BdsRoot -BdsCommonDir $BdsCommonDir
if ($LASTEXITCODE -ne 0) { throw 'Delphi release prerequisites failed. Check the warnings above.' }
Write-Host '[OK] Dev-C++ and Packman inputs are ready for Delphi AutoBuild.'
