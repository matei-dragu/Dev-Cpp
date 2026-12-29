#requires -Version 7.0
<#
.SYNOPSIS
Emit the installer matrix as one JSON line for GitHub Actions.
.PARAMETER SplitWinLibs
Benchmark independent WinLibs lifecycles on manual Full runs only.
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
$split = $SplitWinLibs -and $EventName -ceq 'workflow_dispatch' -and $Mode -ceq 'full'
$entries = foreach ($toolchain in 'w64devkit', 'winlibs') {
    $scenarios = if ($split -and $toolchain -eq 'winlibs') { 'CleanInstall', 'UpgradeRepair' } else { 'Full' }
    foreach ($fonts in 'no-fonts', 'fonts') {
        foreach ($scenario in $scenarios) {
            [ordered]@{ toolchain = $toolchain; variant = "$toolchain-$fonts"; scenario = $scenario }
        }
    }
}
@{ include = $entries } | ConvertTo-Json -Depth 3 -Compress
