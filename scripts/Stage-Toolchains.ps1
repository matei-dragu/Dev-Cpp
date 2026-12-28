#requires -Version 7.0
<#
.SYNOPSIS
Prepare compiler payloads under build/staging from the pinned release archives.
.EXAMPLE
./scripts/Stage-Toolchains.ps1 -Variant winlibs-no-fonts -Offline
.EXAMPLE
./scripts/Stage-Toolchains.ps1 -All -CheckOnly
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName='List')]
param(
    [Parameter(ParameterSetName='List')][switch]$List,
    [Parameter(Mandatory, ParameterSetName='Selected')][string]$Variant,
    [Parameter(Mandatory, ParameterSetName='All')][switch]$All,
    [Parameter(ParameterSetName='Selected')][Parameter(ParameterSetName='All')][switch]$CheckOnly,
    [Parameter(ParameterSetName='Selected')][Parameter(ParameterSetName='All')][switch]$Force,
    [switch]$Offline
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if ($CheckOnly -and $Force) { throw '-CheckOnly and -Force cannot be used together.' }

Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local
Import-Module "$PSScriptRoot/ToolchainStaging.psm1" -Scope Local
# Reading the local YAML parser sets module-private aliases, even for a preview.
$preview = $WhatIfPreference
try {
    $WhatIfPreference = $false
    $release = Get-ReleaseMetadata
} finally {
    $WhatIfPreference = $preview
}
if ($PSCmdlet.ParameterSetName -eq 'List') {
    foreach ($kit in $release.Installers.Values) {
        $variants = foreach ($id in $kit.Toolchains.Keys) {
            $runtimes = @($kit.Toolchains[$id].packages.runtime | Sort-Object -Unique)
            if ($runtimes.Count -gt 1) { "$id ($($runtimes -join '/'))" } else { $id }
        }
        [pscustomobject]@{ Variant = $kit.Id; Toolchains = $variants -join ', ' }
    }
    return
}

$ids = if ($All) { $release.Installers.Keys } else { $Variant }
foreach ($id in $ids) {
    if ($id -cnotin $release.Installers.Keys) { throw "Unknown installer variant '$id'. Use -List." }
    if ($CheckOnly -or $PSCmdlet.ShouldProcess("build/staging/$id", 'Stage compiler payload')) {
        Invoke-ToolchainStaging -Release $release -Variant $id -Offline:$Offline -CheckOnly:$CheckOnly -Force:$Force
    }
}
