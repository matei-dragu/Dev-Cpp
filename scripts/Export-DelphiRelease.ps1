#requires -Version 7.0
<#
.SYNOPSIS
Build both Win32 applications locally and export verified inputs for packaging.
.PARAMETER ExpectedCommit
Full reviewed source SHA on master. Verify the same checkout before and after export.
.PARAMETER CheckOnly
Verify the existing ZIP and checksum against this checkout without starting Delphi.
.EXAMPLE
./scripts/Export-DelphiRelease.ps1 -ExpectedCommit $approvedSha
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{40}\z')][string]$ExpectedCommit,
    [switch]$CheckOnly
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or ![Environment]::Is64BitProcess -or $env:GITHUB_ACTIONS -eq 'true') {
    throw 'Run the local export in x64 PowerShell 7 on Windows outside GitHub Actions.'
}
$repo = Split-Path -Parent $PSScriptRoot
$commit = $ExpectedCommit.ToLowerInvariant()
$build = Join-Path $repo 'build'
$exports = Join-Path $build 'delphi-exports'
$destination = Join-Path $exports $commit
$filename = "delphi-win32-$commit.zip"

function Assert-ExportCheckout {
    $top = git --no-optional-locks -C $repo rev-parse --show-toplevel
    if ($LASTEXITCODE -or !$top -or [IO.Path]::GetFullPath($top) -ne $repo) {
        throw 'Expected the Dev-Cpp source at the root of its Git checkout.'
    }
    $branch = git --no-optional-locks -C $repo symbolic-ref --quiet HEAD
    if ($LASTEXITCODE -or $branch -cne 'refs/heads/master') { throw 'Export requires the master branch.' }
    $head = git --no-optional-locks -C $repo rev-parse --verify HEAD
    if ($LASTEXITCODE -or $head -cne $commit) { throw 'Checkout differs from the approved source commit.' }
    $changes = git --no-optional-locks -C $repo status --porcelain=v1 --untracked-files=all
    if ($LASTEXITCODE -or $changes) { throw 'Export requires a clean release checkout.' }
}

Assert-ExportCheckout
foreach ($path in $build,$exports,$destination) {
    if (Test-Path -LiteralPath $path) {
        $item = Get-Item -LiteralPath $path -Force
        if (!$item.PSIsContainer -or $item.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
            throw "Expected a plain directory at $path."
        }
    }
}
if (!$CheckOnly -and (Test-Path -LiteralPath $destination)) {
    throw 'An export already exists for this commit. Use -CheckOnly to verify it.'
}
if ($CheckOnly -and !(Test-Path -LiteralPath "$destination/$filename" -PathType Leaf)) {
    throw 'No Delphi export for the approved commit.'
}

$previous = $env:DEVCPP_BUILD_SHA
$stage = $null
try {
    $env:DEVCPP_BUILD_SHA = $commit
    if (!$CheckOnly) {
        & "$PSScriptRoot/Test-ReleaseReadiness.ps1"
        if ($LASTEXITCODE) { throw 'Delphi release readiness failed.' }
    }
    Import-Module "$PSScriptRoot/DistributionYaml.psm1" -Scope Local
    $null = Import-DistributionYamlParser -UseArchive -Offline
    $null = [IO.Directory]::CreateDirectory($exports)
    $stage = (New-Item -ItemType Directory -Path (Join-Path $exports ([IO.Path]::GetRandomFileName()))).FullName
    $package = $destination
    if (!$CheckOnly) {
        & "$PSScriptRoot/Build-Delphi.ps1" -Project All -TransferDirectory "$stage/inputs"
        if ($LASTEXITCODE) { throw 'Delphi release build failed.' }
    }
    Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local
    Import-Module "$PSScriptRoot/DelphiBuild.psm1" -Scope Local
    if (!$CheckOnly) {
        $package = (New-Item -ItemType Directory -Path "$stage/package").FullName
        New-DelphiReleaseArchive "$stage/inputs" "$package/$filename" $commit
        $hash = (Get-FileHash -LiteralPath "$package/$filename" -Algorithm SHA256).Hash.ToLowerInvariant()
        "$hash  $filename" | Set-Content -LiteralPath "$package/$filename.sha256" -Encoding utf8
    }
    $metadata = Get-ReleaseMetadata -Commit $commit
    $digest = Expand-DelphiReleaseArchive "$package/$filename" "$stage/verified" $metadata $commit
    Assert-ExportCheckout
    # Publish the ZIP and sidecar together. Never replace a previous export.
    if (!$CheckOnly) { [IO.Directory]::Move($package, $destination) }
    [pscustomobject]@{
        Commit = $commit
        Version = $metadata.Version
        Archive = Join-Path $destination $filename
        Sha256 = $digest
    }
} finally {
    $env:DEVCPP_BUILD_SHA = $previous
    if ($stage) {
        Import-Module "$PSScriptRoot/WindowsBuild.psm1" -Scope Local
        Remove-BuildStage $stage $exports
    }
}
