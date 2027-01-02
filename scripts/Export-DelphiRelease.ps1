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
$files = foreach ($app in 'devcpp','Packman') {
    foreach ($ext in 'exe','map','build.json') { "$app.$ext" }
}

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

function Write-TransferZip([string]$Directory, [string]$Path) {
    $folder = Get-Item -LiteralPath $Directory -Force
    if (!$folder.PSIsContainer -or $folder.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint) -or
        $folder.GetFileSystemInfos().Count -ne $files.Count) {
        throw 'Expected exactly six fresh Delphi transfer files.'
    }
    $zip = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($name in $files) {
            $file = Get-Item -LiteralPath "$Directory/$name" -Force
            if ($file.PSIsContainer -or $file.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint) -or !$file.Length) {
                throw "Expected a nonempty, regular transfer file $name."
            }
            # Bind all 40 characters of the source SHA to the archive bytes.
            $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $zip, $file.FullName, "$commit/$name", [IO.Compression.CompressionLevel]::Fastest)
        }
    } finally { $zip.Dispose() }
}

function Test-TransferZip([string]$Path, [string]$Directory, $Metadata) {
    foreach ($file in $Path,"$Path.sha256") {
        $item = Get-Item -LiteralPath $file -Force -ErrorAction Ignore
        if (!$item -or $item.PSIsContainer -or $item.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint) -or !$item.Length) {
            throw 'Expected a regular Delphi ZIP and SHA-256 file.'
        }
    }
    $checksum = [IO.File]::ReadAllText("$Path.sha256").TrimEnd()
    $stream = [IO.File]::OpenRead($Path)
    try {
        $digest = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($checksum -cne "$digest  $filename") { throw 'Delphi transfer SHA-256 or filename mismatch.' }
        $stream.Position = 0
        $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Read)
        try {
            if ($zip.Entries.Count -ne $files.Count) { throw 'Unexpected Delphi ZIP entry count.' }
            $null = New-Item -ItemType Directory -Path $Directory
            # Only write known basenames. Never use a path supplied by the ZIP.
            foreach ($name in $files) {
                $entry = $zip.GetEntry("$commit/$name")
                if (!$entry -or !$entry.Length) { throw "Missing or empty Delphi ZIP entry for $commit/$name." }
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, "$Directory/$name", $false)
            }
        } finally { $zip.Dispose() }
    } finally { $stream.Dispose() }
    # Validate the bytes read back from the ZIP using the installer's verifier.
    $null = Get-ApplicationRelease $Metadata -Directory $Directory
    return $digest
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
        $package = (New-Item -ItemType Directory -Path "$stage/package").FullName
        Write-TransferZip "$stage/inputs" "$package/$filename"
        $hash = (Get-FileHash -LiteralPath "$package/$filename" -Algorithm SHA256).Hash.ToLowerInvariant()
        "$hash  $filename" | Set-Content -LiteralPath "$package/$filename.sha256" -Encoding utf8
    }
    Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local
    Import-Module "$PSScriptRoot/DelphiBuild.psm1" -Scope Local
    $metadata = Get-ReleaseMetadata -Commit $commit
    $digest = Test-TransferZip "$package/$filename" "$stage/verified" $metadata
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
