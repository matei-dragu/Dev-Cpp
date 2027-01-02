#requires -Version 7.0
<#
.SYNOPSIS
Verify a downloaded Delphi export offline and install its six inputs for Build-Installer.ps1.
.PARAMETER ExpectedCommit
Reviewed Dev-Cpp source commit. The private workflow has its own, unrelated GITHUB_SHA.
.PARAMETER ExpectedSha256
ZIP digest recorded independently on the development PC.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InputDirectory,
    [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{40}\z')][string]$ExpectedCommit,
    [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$ExpectedSha256
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or ![Environment]::Is64BitProcess) { throw 'Use x64 PowerShell 7 on Windows.' }
$repo = Split-Path -Parent $PSScriptRoot
$commit = $ExpectedCommit.ToLowerInvariant()
if ($env:DEVCPP_BUILD_SHA -cne $commit) { throw 'Set DEVCPP_BUILD_SHA to the approved public source commit.' }

function Assert-ImportCheckout {
    $head = git --no-optional-locks -C $repo rev-parse --verify HEAD
    if ($LASTEXITCODE -or $head -cne $commit) { throw 'Checkout differs from the approved source commit.' }
    $changes = git --no-optional-locks -C $repo status --porcelain=v1 --untracked-files=all
    if ($LASTEXITCODE -or $changes) { throw 'Expected a clean Dev-Cpp source checkout.' }
}

Assert-ImportCheckout
$inputFolder = Get-Item -LiteralPath $InputDirectory -Force
if (!$inputFolder.PSIsContainer -or $inputFolder.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint) -or
    $inputFolder.GetFileSystemInfos().Count -ne 2) {
    throw 'Expected a directory containing only the Delphi ZIP and checksum.'
}
$archive = Join-Path $inputFolder.FullName "delphi-win32-$commit.zip"
$build = Join-Path $repo 'build'
$parent = Join-Path $build 'delphi/Win32'
$destination = Join-Path $parent 'Release'
foreach ($path in $build, (Join-Path $build 'delphi'), $parent) {
    if (Test-Path -LiteralPath $path) {
        $item = Get-Item -LiteralPath $path -Force
        if (!$item.PSIsContainer -or $item.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
            throw "Expected a plain build directory at $path."
        }
    }
}
if (Test-Path -LiteralPath $destination) { throw 'Refusing to replace an existing Delphi release directory.' }

Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local
Import-Module "$PSScriptRoot/DelphiBuild.psm1" -Scope Local
Import-Module "$PSScriptRoot/WindowsBuild.psm1" -Scope Local
$metadata = Get-ReleaseMetadata -Commit $commit
$null = [IO.Directory]::CreateDirectory($parent)
$stage = (New-Item -ItemType Directory -Path (Join-Path $build ('.import-' + [IO.Path]::GetRandomFileName()))).FullName
try {
    $digest = Expand-DelphiReleaseArchive -Path $archive -Directory "$stage/verified" -Metadata $metadata `
        -Commit $commit -ExpectedSha256 $ExpectedSha256
    Assert-ImportCheckout
    # Publish only after all receipts pass. Directory.Move also refuses a concurrent import.
    [IO.Directory]::Move("$stage/verified", $destination)
    Write-Host "[OK] Verified Delphi $($metadata.Version) inputs for $commit (ZIP SHA-256 $digest)."
} finally {
    Remove-BuildStage $stage $build
}
