#requires -Version 7.0
<#
.SYNOPSIS
Verify a local Delphi export offline. Only -Upload stages it in a private draft.
.PARAMETER ExpectedCommit
Reviewed source commit from matei-dragu/Dev-Cpp, independent of the staging repo.
.PARAMETER ExpectedSha256
Optional ZIP digest kept separately when the export was created.
.PARAMETER Upload
Use GitHub CLI to create and verify one unpublished draft in Dev-Cpp-Build.
.EXAMPLE
./scripts/Send-DelphiRelease.ps1 -ExpectedCommit $approvedSha
.EXAMPLE
./scripts/Send-DelphiRelease.ps1 -ExpectedCommit $approvedSha -ExpectedSha256 $digest -Upload
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{40}\z')][string]$ExpectedCommit,
    [ValidatePattern('\A[0-9a-f]{64}\z')][string]$ExpectedSha256,
    [switch]$Upload
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$repository = 'matei-dragu/Dev-Cpp-Build'
$commit = $ExpectedCommit.ToLowerInvariant()
$tag = "delphi-win32-$commit"
$filename = "$tag.zip"
$directory = Join-Path (Split-Path -Parent $PSScriptRoot) "build/delphi-exports/$commit"
$archive = Join-Path $directory $filename

function Get-StagingMatches([string]$Collection, [string]$Field) {
    # Include drafts and all pages. An API failure must never mean "name available".
    $raw = gh api --hostname github.com --paginate --slurp "repos/$repository/$($Collection)?per_page=100"
    if ($LASTEXITCODE) { throw "Could not read staging $Collection." }
    $pages = $raw | ConvertFrom-Json -NoEnumerate
    if ($pages -isnot [array] -or !$pages.Count) { throw "Invalid staging $Collection response." }
    foreach ($page in $pages) {
        if ($page -isnot [array]) { throw "Invalid staging $Collection page." }
        foreach ($item in $page) {
            if ($item.$Field -eq $tag) { $item }
        }
    }
}

function Send-StagingDraft($Assets) {
    # Pin the host and repository on every command, independent of the checkout,
    # gh repo set-default, GH_HOST and GH_REPO.
    $raw = gh api --hostname github.com "repos/$repository"
    if ($LASTEXITCODE) { throw "Could not inspect the private staging repository $repository." }
    $remote = $raw | ConvertFrom-Json
    if ($remote.full_name -cne $repository -or $remote.private -isnot [bool] -or !$remote.private -or
        $remote.visibility -cne 'private' -or $remote.archived -or $remote.disabled -or
        $remote.permissions.push -isnot [bool] -or !$remote.permissions.push -or !$remote.default_branch) {
        throw "Expected the writable private repository $repository on github.com."
    }
    if (Get-StagingMatches 'releases' 'tag_name') { throw "A release or draft already exists for $tag." }
    if (Get-StagingMatches 'tags' 'name') { throw "Tag $tag already exists." }

    # Pass only literal basenames. gh treats patterns and '#' in paths specially.
    # The source commit is in the name. The draft targets the private repo's branch.
    Push-Location -LiteralPath $directory
    try {
        $url = gh release create $tag --repo "github.com/$repository" --draft --target $remote.default_branch `
            --title $tag --notes "Private Delphi inputs for matei-dragu/Dev-Cpp@$commit" $filename "$filename.sha256"
        if ($LASTEXITCODE -or !$url) { throw "Upload failed. Inspect $repository for a partial draft named $tag." }
    } finally { Pop-Location }

    $drafts = @(Get-StagingMatches 'releases' 'tag_name')
    if ($drafts.Count -ne 1) { throw "Could not identify a unique staging draft for $tag." }
    $draft = $drafts[0]
    if ($draft.draft -isnot [bool] -or !$draft.draft -or $draft.tag_name -cne $tag -or $draft.name -cne $tag -or
        $draft.target_commitish -cne $remote.default_branch -or $draft.html_url -cne $url -or
        !$url.StartsWith("https://github.com/$repository/releases/", [StringComparison]::Ordinal) -or
        $draft.id -cnotmatch '\A[1-9][0-9]*\z' -or $draft.assets.Count -ne 2) {
        throw "Unexpected staging draft or incomplete upload for $tag."
    }
    $ids = @{}
    foreach ($asset in $draft.assets) {
        $expected = $Assets[$asset.name]
        if (!$expected -or $asset.name -cne $expected.Name -or $ids.ContainsKey($asset.name) -or
            $asset.id -cnotmatch '\A[1-9][0-9]*\z' -or $asset.id -in $ids.Values -or
            $asset.state -cne 'uploaded' -or $asset.size -ne $expected.Bytes -or $asset.digest -cne $expected.Digest) {
            throw "Unverified staging asset for $tag. Inspect the private draft."
        }
        $ids[$asset.name] = $asset.id
    }
    [pscustomobject]@{
        Url = $url
        ReleaseId = $draft.id
        ArchiveAssetId = $ids[$filename]
        ChecksumAssetId = $ids["$filename.sha256"]
    }
}

$zipStream = $sumStream = $null
try {
    # Keep both files read-locked across verification and gh's separate reads.
    # Reuse the exporter's ZIP hash instead of reading the archive a second time.
    if ($Upload) {
        $zipStream = [IO.File]::OpenRead($archive)
        $sumStream = [IO.File]::OpenRead("$archive.sha256")
    }
    $verified = & "$PSScriptRoot/Export-DelphiRelease.ps1" -ExpectedCommit $commit -CheckOnly
    if ($verified.Commit -cne $commit -or $verified.Archive -cne $archive -or
        $verified.Sha256 -cnotmatch '\A[0-9a-f]{64}\z' -or ($ExpectedSha256 -and $ExpectedSha256 -ne $verified.Sha256)) {
        throw 'The verified export differs from the expected commit, path or SHA-256.'
    }
    $result = [ordered]@{
        Commit = $commit
        Version = $verified.Version
        Sha256 = $verified.Sha256
        Repository = $repository
        Tag = $tag
        Uploaded = $false
    }
    if ($Upload) {
        $sumDigest = (Get-FileHash -InputStream $sumStream -Algorithm SHA256).Hash.ToLowerInvariant()
        $assets = @{
            $filename = @{ Name = $filename; Bytes = $zipStream.Length; Digest = "sha256:$($verified.Sha256)" }
            "$filename.sha256" = @{ Name = "$filename.sha256"; Bytes = $sumStream.Length; Digest = "sha256:$sumDigest" }
        }
        $result.Draft = Send-StagingDraft $assets
        $result.Uploaded = $true
    }
    [pscustomobject]$result
} finally {
    if ($sumStream) { $sumStream.Dispose() }
    if ($zipStream) { $zipStream.Dispose() }
}
