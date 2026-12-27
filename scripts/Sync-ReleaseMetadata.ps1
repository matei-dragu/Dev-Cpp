#requires -Version 7.0
<#
.SYNOPSIS
Refresh the checked-in defaults for manual Delphi and NSIS builds after a
release.yaml edit. Automated builds write only to their staging directories.
#>
[CmdletBinding()]
param([switch]$CheckOnly)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local
Import-Module "$PSScriptRoot/DelphiBuild.psm1" -Scope Local
Import-Module "$PSScriptRoot/WindowsBuild.psm1" -Scope Local
$root = Split-Path -Parent $PSScriptRoot
# Never put a CI commit ID in the manual defaults.
$metadata = Get-ReleaseMetadata -Commit ''
Set-DelphiRelease $root $metadata -CheckOnly:$CheckOnly
Set-InstallerRelease $root $metadata -CheckOnly:$CheckOnly
Write-Host "[OK] Manual build defaults match $($metadata.Version) and Packman $($metadata.PackmanVersion)."
