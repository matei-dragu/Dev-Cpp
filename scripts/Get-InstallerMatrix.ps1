#requires -Version 7.0
<#
.SYNOPSIS
Emit the installer matrix as one JSON line for GitHub Actions.
.DESCRIPTION
Full pull requests run each WinLibs kit's clean install and upgrade/repair
scenarios on separate Windows runners. Pushes keep the scenarios together.
.PARAMETER SplitWinLibs
Use the pull request layout on a manual Full run.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('quick', 'fast', 'full')][string]$Mode,
    [string]$EventName = $env:GITHUB_EVENT_NAME,
    [switch]$SplitWinLibs
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

# Quick and Fast skip the entire matrix job. Keep its definition valid in every mode.
$split = $Mode -ceq 'full' -and (
    $EventName -ceq 'pull_request' -or ($EventName -ceq 'workflow_dispatch' -and $SplitWinLibs)
)
$entries = foreach ($toolchain in 'w64devkit', 'winlibs') {
    $scenarios = if ($split -and $toolchain -eq 'winlibs') { 'CleanInstall', 'UpgradeRepair' } else { 'Full' }
    foreach ($fonts in 'no-fonts', 'fonts') {
        foreach ($scenario in $scenarios) {
            [ordered]@{ toolchain = $toolchain; variant = "$toolchain-$fonts"; scenario = $scenario }
        }
    }
}
@{ include = $entries } | ConvertTo-Json -Depth 3 -Compress
