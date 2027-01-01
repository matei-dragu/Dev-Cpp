#requires -Version 7.0
<#
.SYNOPSIS
Build and verify both Win32 applications for a manual GitHub release build.
For a local build use Build-Delphi.ps1 instead.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$commit = $env:GITHUB_SHA
if (!$IsWindows -or $env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
    $env:GITHUB_WORKFLOW_REF -cne 'matei-dragu/Dev-Cpp/.github/workflows/release-delphi.yml@refs/heads/master' -or
    $env:GITHUB_REF -cne 'refs/heads/master' -or $env:GITHUB_REF_PROTECTED -ne 'true' -or
    $env:RUNNER_ENVIRONMENT -cne 'self-hosted' -or !$env:GITHUB_STEP_SUMMARY) {
    throw 'Expected the manual Delphi release workflow on protected master and a dedicated Windows runner.'
}
if ($commit -cnotmatch '\A[0-9a-f]{40}\z' -or $env:DEVCPP_BUILD_SHA -cne $commit) {
    throw 'Expected the full dispatched commit as DEVCPP_BUILD_SHA.'
}

function Assert-ReleaseCheckout {
    $head = git -C $repo rev-parse --verify HEAD
    if ($LASTEXITCODE -ne 0 -or $head -cne $commit) { throw 'Checkout differs from the dispatched commit.' }
    $changes = git -C $repo status --porcelain=v1 --untracked-files=all
    if ($LASTEXITCODE -ne 0 -or $changes) { throw 'Expected a clean release checkout.' }
}

Assert-ReleaseCheckout
if (Test-Path -LiteralPath "$repo/build") {
    throw 'Expected a fresh workspace without a previous build directory.'
}
& "$PSScriptRoot/Test-ReleaseReadiness.ps1"
if ($LASTEXITCODE -ne 0) { throw 'Delphi release readiness failed.' }

# Bootstrap only the hash-pinned parser. Distribution setup also installs NSIS.
Import-Module "$PSScriptRoot/DistributionYaml.psm1" -Scope Local
$null = Import-DistributionYamlParser -UseArchive
& "$PSScriptRoot/Build-Delphi.ps1" -Project All
if ($LASTEXITCODE -ne 0) { throw 'Delphi release build failed.' }

# Recheck the published copies with the same verifier used before packaging.
Assert-ReleaseCheckout
Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local
Import-Module "$PSScriptRoot/DelphiBuild.psm1" -Scope Local
$metadata = Get-ReleaseMetadata -Commit $commit
$directory = Get-ApplicationRelease $metadata
$report = @(
    '## Verified Win32 Release applications'
    ''
    ('Commit `{0}`' -f $commit)
    ''
    '| Application | Version | Bytes | SHA-256 |'
    '| --- | --- | ---: | --- |'
    foreach ($name in 'devcpp', 'Packman') {
        $version = if ($name -eq 'devcpp') { $metadata.Version } else { $metadata.PackmanVersion }
        $file = Get-Item -LiteralPath "$directory/$name.exe"
        $digest = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        "| $name.exe | $version | $($file.Length) | $digest |"
    }
)
$report | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8
