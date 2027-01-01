#requires -Version 7.0
<#
.SYNOPSIS
Create an unpublished GitHub Release from the preceding verification step.
Only the manual draft job should call this script.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$repo = 'matei-dragu/Dev-Cpp'
$commit = $env:GITHUB_SHA
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
    $env:GITHUB_REPOSITORY -cne $repo -or $env:GITHUB_JOB -cne 'draft' -or
    $env:GITHUB_WORKFLOW_REF -cne "$repo/.github/workflows/release-delphi.yml@refs/heads/master" -or
    $env:GITHUB_REF -cne 'refs/heads/master' -or $env:GITHUB_REF_PROTECTED -ne 'true' -or
    $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or !$env:GITHUB_STEP_SUMMARY -or !$env:GH_TOKEN) {
    throw 'Expected the manual draft job on protected master and a GitHub-hosted runner.'
}
if ($commit -cnotmatch '\A[0-9a-f]{40}\z' -or $env:DEVCPP_BUILD_SHA -cne $commit -or
    $env:DELPHI_ARTIFACT_ID -cnotmatch '\A[1-9][0-9]*\z') {
    throw 'Missing or inconsistent release identity.'
}

$build = Join-Path (Split-Path -Parent $PSScriptRoot) 'build'
$report = Join-Path $build 'release-report'
$manifestPath = Join-Path $report 'release-manifest.json'
$digest = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash
if ($digest -ne $env:MANIFEST_SHA256) { throw 'The verified release manifest has changed.' }
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
if ($manifest.schemaVersion -ne 1 -or $manifest.commit -cne $commit -or
    $manifest.version -cnotmatch '\A[0-9]+\.[0-9]+\.[0-9]+(-dev\+g[0-9a-f]{7}|-(alpha|beta|rc)\.[0-9]+)?\z' -or
    $manifest.delphiArtifactId -cne $env:DELPHI_ARTIFACT_ID -or $manifest.installers.Count -ne 6) {
    throw 'The verified manifest does not match this build.'
}

# Use the hashes computed by New-ReleaseManifest in this job. Check them
# against GitHub's uploaded bytes without reading each large installer twice.
$assets = [ordered]@{}
function Add-DraftAsset([string]$Path, [string]$Hash, [long]$Bytes) {
    $file = Get-Item -LiteralPath $Path -Force
    if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or !$file.Length) {
        throw "Invalid release asset '$Path'."
    }
    if ($Hash) {
        if ($file.Length -ne $Bytes) { throw "Size changed for '$Path'." }
    } else {
        $Hash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    $assets.Add($file.Name, @{ path = $file.FullName; bytes = $file.Length; digest = "sha256:$Hash" })
}

$lines = foreach ($item in $manifest.installers) {
    if ($item.variant -cnotmatch '\A[a-z0-9-]+\z' -or $item.artifact -cne "nsis-$env:DELPHI_ARTIFACT_ID-$($item.variant)" -or
        $item.fileName -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._+-]*-Setup\.exe\z' -or
        $item.sha256 -cnotmatch '\A[0-9a-f]{64}\z') {
        throw 'Invalid installer identity in the release manifest.'
    }
    $path = Join-Path $build "nsis-artifacts/$($item.artifact)/$($item.fileName)"
    Add-DraftAsset $path $item.sha256 $item.bytes
    Add-DraftAsset "$path.sha256"
    $line = "$($item.sha256)  $($item.fileName)"
    if ([IO.File]::ReadAllText("$path.sha256") -cnotmatch ('\A' + [regex]::Escape($line) + '(?:\r?\n)?\z')) {
        throw "Checksum changed for '$($item.fileName)'."
    }
    $line
}
$sums = Join-Path $report 'SHA256SUMS.txt'
Add-DraftAsset $sums
Add-DraftAsset $manifestPath $digest.ToLowerInvariant() (Get-Item -LiteralPath $manifestPath).Length
if ($assets.Count -ne 14 -or [IO.File]::ReadAllText($sums) -cne (($lines -join "`n") + "`n")) {
    throw 'Expected all 14 verified assets and matching SHA256SUMS.txt.'
}

$tag = "v$($manifest.version)"
$prerelease = $manifest.version.Contains('-')
# Include unpublished drafts, which a lookup of published releases by tag can miss.
$releases = @(gh api --paginate "repos/$repo/releases?per_page=100" --jq '.[].tag_name')
if ($LASTEXITCODE -ne 0) { throw 'Could not check existing releases and drafts.' }
if ($tag -in $releases) { throw "A release or draft already exists for $tag." }
$tags = @(gh api --paginate "repos/$repo/tags?per_page=100" --jq '.[].name')
if ($LASTEXITCODE -ne 0) { throw 'Could not check existing tags.' }
if ($tag -in $tags) { throw "Tag $tag already exists." }

$arguments = @('release', 'create', $tag, '--repo', $repo, '--draft', '--generate-notes',
    '--target', $commit, '--title', "$($manifest.product) $($manifest.version)")
if ($prerelease) { $arguments += '--prerelease' }
$arguments += @($assets.Values | ForEach-Object { $_.path })
$url = gh @arguments
if ($LASTEXITCODE -ne 0) { throw "Draft creation or upload failed. Inspect $tag for a partial draft before retrying." }

$result = gh release view $tag --repo $repo --json 'url,tagName,targetCommitish,isDraft,isPrerelease,assets'
if ($LASTEXITCODE -ne 0) { throw "Could not verify the new draft for $tag." }
$draft = $result | ConvertFrom-Json
if (!$draft.isDraft -or $draft.isPrerelease -ne $prerelease -or $draft.tagName -cne $tag -or
    $draft.targetCommitish -cne $commit -or $draft.url -cne $url -or $draft.assets.Count -ne $assets.Count) {
    throw "Unexpected draft or incomplete asset list for $tag."
}
foreach ($asset in $draft.assets) {
    $expected = $assets[$asset.name]
    if (!$expected -or $asset.name -cne [IO.Path]::GetFileName($expected.path) -or
        $asset.state -cne 'uploaded' -or $asset.size -ne $expected.bytes -or $asset.digest -cne $expected.digest) {
        throw "Unverified draft asset '$($asset.name)'. Do not publish this draft."
    }
    $assets.Remove($asset.name)
}
('[Review draft {0}]({1}) — verified 14 assets for `{2}`. Publication is manual.' -f $tag, $url, $commit) |
    Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8
Write-Host "[OK] Verified draft $tag with 14 assets. $url"
