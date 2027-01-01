#requires -Version 7.0
<#
.SYNOPSIS
Verify the separate NSIS artifacts from one Delphi build and write the release inventory.
Requires the local YAML parser. Never executes or extracts an installer.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('\A[1-9][0-9]*\z')][string]$DelphiArtifactId,
    [string]$Commit = $env:DEVCPP_BUILD_SHA,
    [string]$ArtifactRoot = "$PSScriptRoot/../build/nsis-artifacts",
    [string]$OutputDirectory = "$PSScriptRoot/../build/release-report",
    [string]$SummaryPath
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Import-BuildModules.ps1"
if ($Commit -cnotmatch '\A[0-9a-f]{40}\z') { throw 'Expected the full release commit SHA.' }

# Inspect one level at a time so a link or nested directory cannot add files.
function Get-ReleaseEntries([string]$Directory, [string[]]$Expected, [switch]$Directories) {
    $root = Get-Item -LiteralPath $Directory -Force
    if (!$root.PSIsContainer -or ($root.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Expected a plain directory at $Directory."
    }
    $entries = @{}
    foreach ($item in Get-ChildItem -LiteralPath $Directory -Force) {
        if ($item.PSIsContainer -ne $Directories.IsPresent -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            [array]::IndexOf($Expected, $item.Name) -lt 0) {
            throw "Unexpected release entry '$($item.Name)' in $Directory."
        }
        $entries.Add($item.Name, $item)
    }
    foreach ($name in $Expected) {
        if (!$entries.ContainsKey($name)) { throw "Missing release entry '$name' in $Directory." }
    }
    return $entries
}

$release = Get-ReleaseMetadata -Commit $Commit
$kits = @(Get-InstallerOptions $release | Where-Object { $_.Format -eq 'nsis' -and $_.Status -eq 'Available' } |
    Sort-Object Variant)
if ($kits.Count -ne 6) { throw 'Expected six available NSIS variants.' }
$expected = foreach ($kit in $kits) { "nsis-$DelphiArtifactId-$($kit.Variant)" }
$folders = Get-ReleaseEntries $ArtifactRoot $expected -Directories
$seen = @{}
$installers = foreach ($kit in $kits) {
    $artifact = "nsis-$DelphiArtifactId-$($kit.Variant)"
    $name = $kit.FileName
    $files = Get-ReleaseEntries $folders[$artifact].FullName @($name, "$name.sha256")
    $installer = $files[$name]
    $checksum = $files["$name.sha256"]
    if (!$installer.Length) { throw "Empty installer '$name'." }

    # Use only the filename derived from release metadata. The sidecar must
    # contain exactly one record in the format written by Build-Installer.
    $hash = (Get-FileHash -LiteralPath $installer.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    $record = '\A' + [regex]::Escape("$hash  $name") + '(?:\r?\n)?\z'
    if ($checksum.Length -gt 512 -or [IO.File]::ReadAllText($checksum.FullName) -cnotmatch $record) {
        throw "Invalid SHA-256 record for '$name'."
    }
    if ($seen.ContainsKey($hash)) { throw "Duplicate installer contents in '$name' and '$($seen[$hash])'." }
    $seen[$hash] = $name
    [ordered]@{
        variant = $kit.Variant
        artifact = $artifact
        fileName = $name
        bytes = $installer.Length
        sha256 = $hash
    }
}

# Write only after every kit passes. Keep the report separate from the downloads.
$manifest = [ordered]@{
    schemaVersion = 1
    product = $release.Name
    version = $release.Version
    packmanVersion = $release.PackmanVersion
    commit = $Commit
    delphiArtifactId = $DelphiArtifactId
    installers = $installers
}
$lines = foreach ($item in $installers) { "$($item.sha256)  $($item.fileName)" }
$json = ($manifest | ConvertTo-Json -Depth 4) -replace "`r`n", "`n"
$output = New-Item -ItemType Directory -Path $OutputDirectory
[IO.File]::WriteAllText("$($output.FullName)/SHA256SUMS.txt", ($lines -join "`n") + "`n")
[IO.File]::WriteAllText("$($output.FullName)/release-manifest.json", $json + "`n")
if ($SummaryPath) {
    @(
        "## Verified $($release.Name) $($release.Version) installers"
        ''
        ('Commit `{0}` · Packman {1} · Delphi artifact `{2}`' -f $Commit, $release.PackmanVersion, $DelphiArtifactId)
        ''
        '| Installer | Bytes | SHA-256 |'
        '| --- | ---: | --- |'
        foreach ($item in $installers) {
            ('| `{0}` | {1} | `{2}` |' -f $item.fileName, $item.bytes, $item.sha256)
        }
    ) | Add-Content -LiteralPath $SummaryPath -Encoding utf8
}
Write-Host "[OK] Verified $($installers.Count) installers for $Commit. Wrote SHA256SUMS.txt and release-manifest.json."
