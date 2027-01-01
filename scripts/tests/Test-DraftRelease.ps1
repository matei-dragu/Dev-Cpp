#requires -Version 7.0
# Called by Test-ReleaseManifest.ps1 with its temporary, verified text samples.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$FixtureRoot)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$root = (New-Item -ItemType Directory -Path "$FixtureRoot/draft").FullName
$null = [IO.Directory]::CreateDirectory("$root/build")
$null = [IO.Directory]::CreateDirectory("$root/scripts")
Copy-Item -LiteralPath "$PSScriptRoot/../Invoke-DraftRelease.ps1" -Destination "$root/scripts"
Copy-Item -LiteralPath "$FixtureRoot/samples" -Destination "$root/build/nsis-artifacts" -Recurse
Copy-Item -LiteralPath "$FixtureRoot/report" -Destination "$root/build/release-report" -Recurse
$inventory = "$root/build/release-report/release-manifest.json"
$fixture = Get-Content -LiteralPath $inventory -Raw | ConvertFrom-Json
$context = @{
    GITHUB_ACTIONS = 'true'
    GITHUB_EVENT_NAME = 'workflow_dispatch'
    GITHUB_REPOSITORY = 'matei-dragu/Dev-Cpp'
    GITHUB_REF = 'refs/heads/master'
    GITHUB_REF_PROTECTED = 'true'
    GITHUB_WORKFLOW_REF = 'matei-dragu/Dev-Cpp/.github/workflows/release-delphi.yml@refs/heads/master'
    GITHUB_JOB = 'draft'
    RUNNER_ENVIRONMENT = 'github-hosted'
    GITHUB_SHA = $fixture.commit
    DEVCPP_BUILD_SHA = $fixture.commit
    DELPHI_ARTIFACT_ID = $fixture.delphiArtifactId
    MANIFEST_SHA256 = (Get-FileHash -LiteralPath $inventory).Hash
    GH_TOKEN = 'fixture-only'
}
$previous = @{}
$previousExit = Get-Variable -Name LASTEXITCODE -Scope Global -ErrorAction Ignore -ValueOnly
$summaryBefore = [Environment]::GetEnvironmentVariable('GITHUB_STEP_SUMMARY')
$expectedPaths = @(
    foreach ($item in $fixture.installers) {
        $path = "$root/build/nsis-artifacts/$($item.artifact)/$($item.fileName)"
        [IO.Path]::GetFullPath($path)
        [IO.Path]::GetFullPath("$path.sha256")
    }
    [IO.Path]::GetFullPath("$root/build/release-report/SHA256SUMS.txt")
    [IO.Path]::GetFullPath($inventory)
)

# Shadow the CLI for the entire test. Reject all commands other than the
# two read-only preflights, draft creation and the post-upload query.
function Invoke-FixtureGitHub {
    $global:LASTEXITCODE = 0
    $command = $args -join ' '
    $repoName = $context.GITHUB_REPOSITORY
    $targetTag = "v$($fixture.version)"
    $draftUrl = "https://github.com/$repoName/releases/tag/untagged-fixture"
    switch ($command) {
        "api --paginate repos/$repoName/releases?per_page=100 --jq .[].tag_name" {
            $trace.Add('releases')
            if ($case -eq 'release-error') { $global:LASTEXITCODE = 1 }
            'v0.0.1'
            if ($case -eq 'collision') { $targetTag }
        }
        "api --paginate repos/$repoName/tags?per_page=100 --jq .[].name" {
            $trace.Add('tags')
            if ($case -eq 'tag-error') { $global:LASTEXITCODE = 1 }
            'v0.0.2'
            if ($case -eq 'existing-tag') { $targetTag }
        }
        { $command.StartsWith('release create ') } {
            $trace.Add('create')
            $expected = @('release', 'create', $targetTag, '--repo', $repoName, '--draft', '--generate-notes',
                '--target', $fixture.commit, '--title', "$($fixture.product) $($fixture.version)")
            if ($fixture.version -match '-') { $expected += '--prerelease' }
            if (($args[0..($expected.Count - 1)] -join '|') -cne ($expected -join '|') -or
                (Compare-Object $expectedPaths $args[$expected.Count..($args.Count - 1)] -CaseSensitive)) {
                throw 'Unexpected draft options or assets.'
            }
            if ($case -eq 'upload-error') { $global:LASTEXITCODE = 1 }
            $draftUrl
        }
        "release view $targetTag --repo $repoName --json url,tagName,targetCommitish,isDraft,isPrerelease,assets" {
            $trace.Add('view')
            if ($case -eq 'view-error') { $global:LASTEXITCODE = 1; return }
            $remote = foreach ($path in $expectedPaths) {
                $file = Get-Item -LiteralPath $path
                $sha = (Microsoft.PowerShell.Utility\Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant()
                @{ name = $file.Name; size = $file.Length; state = 'uploaded'; digest = "sha256:$sha" }
            }
            switch ($case) {
                'missing' { $remote = $remote[0..12] }
                'duplicate' { $remote[0] = $remote[1] }
                'renamed' { $remote[0].name = 'other.exe' }
                'size' { $remote[0].size++ }
                'partial' { $remote[0].state = 'starter' }
                'digest' { $remote[0].digest = 'sha256:wrong' }
            }
            @{
                url = $draftUrl
                isDraft = $case -ne 'published'
                isPrerelease = $fixture.version -match '-'
                tagName = $targetTag
                targetCommitish = if ($case -eq 'wrong-target') { 'master' } else { $fixture.commit }
                assets = $remote
            } | ConvertTo-Json -Depth 5
        }
        default { throw 'Unexpected GitHub command.' }
    }
}
Set-Alias -Name gh -Value Invoke-FixtureGitHub -Scope Local

# Only the fake server above should hash the installer again after verification.
function Get-FixtureFileHash([string]$LiteralPath, [string]$Algorithm = 'SHA256') {
    if ($LiteralPath.EndsWith('.exe')) { throw 'Redundant installer hash in draft step.' }
    Microsoft.PowerShell.Utility\Get-FileHash -LiteralPath $LiteralPath -Algorithm $Algorithm
}
Set-Alias -Name Get-FileHash -Value Get-FixtureFileHash -Scope Local

function Test-DraftCase([string]$Case, [string]$Failure, [string]$Calls = 'releases,tags,create,view') {
    $trace = [Collections.Generic.List[string]]::new()
    $env:GITHUB_STEP_SUMMARY = "$root/$Case.md"
    $message = ''
    try { & "$root/scripts/Invoke-DraftRelease.ps1" 6>$null }
    catch { $message = $_.Exception.Message }
    if (($trace -join ',') -cne $Calls -or ($Failure -and !$message.Contains($Failure)) -or (!$Failure -and $message)) {
        throw "Unexpected result for $Case ($trace). $message"
    }
    if ($Failure) {
        if (Test-Path -LiteralPath $env:GITHUB_STEP_SUMMARY) { throw "Reported success for $Case." }
    } elseif ((Get-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Raw) -notmatch 'verified 14 assets') {
        throw 'Missing verified draft summary.'
    }
}

try {
    foreach ($key in $context.Keys) {
        $previous[$key] = [Environment]::GetEnvironmentVariable($key)
        [Environment]::SetEnvironmentVariable($key, $context[$key])
    }
    $rejected = @{
        GITHUB_JOB = 'verify'
        GITHUB_EVENT_NAME = 'pull_request'
        GITHUB_REF_PROTECTED = 'false'
        GITHUB_REPOSITORY = 'other/Dev-Cpp'
        GITHUB_REF = 'refs/heads/other'
        RUNNER_ENVIRONMENT = 'self-hosted'
    }
    foreach ($key in $rejected.Keys) {
        [Environment]::SetEnvironmentVariable($key, $rejected[$key])
        Test-DraftCase $key 'Expected the manual draft job' ''
        [Environment]::SetEnvironmentVariable($key, $context[$key])
    }
    $env:MANIFEST_SHA256 = 'bad'
    Test-DraftCase 'changed-report' 'manifest has changed' ''
    $env:MANIFEST_SHA256 = $context.MANIFEST_SHA256
    $env:DELPHI_ARTIFACT_ID = '1'
    Test-DraftCase 'wrong-build' 'does not match' ''
    $env:DELPHI_ARTIFACT_ID = $context.DELPHI_ARTIFACT_ID
    $env:DEVCPP_BUILD_SHA = 'f' * 40
    Test-DraftCase 'wrong-commit' 'inconsistent release identity' ''
    $env:DEVCPP_BUILD_SHA = $context.DEVCPP_BUILD_SHA
    function Test-ChangedAsset([string]$File, [string]$Failure) {
        $original = [IO.File]::ReadAllBytes($file)
        [IO.File]::AppendAllText($file, 'changed')
        Test-DraftCase 'changed-local-asset' $Failure ''
        [IO.File]::WriteAllBytes($file, $original)
    }
    Test-ChangedAsset $expectedPaths[0] 'Size changed'
    Test-ChangedAsset $expectedPaths[1] 'Checksum changed'
    Test-ChangedAsset "$root/build/release-report/SHA256SUMS.txt" 'matching SHA256SUMS.txt'
    Test-DraftCase 'release-error' 'Could not check' 'releases'
    Test-DraftCase 'collision' 'release or draft already exists' 'releases'
    Test-DraftCase 'tag-error' 'Could not check' 'releases,tags'
    Test-DraftCase 'existing-tag' 'already exists' 'releases,tags'
    Test-DraftCase 'upload-error' 'partial draft' 'releases,tags,create'
    Test-DraftCase 'view-error' 'Could not verify'
    foreach ($case in 'published', 'wrong-target', 'missing') { Test-DraftCase $case 'Unexpected draft' }
    foreach ($case in 'duplicate', 'renamed', 'size', 'partial', 'digest') { Test-DraftCase $case 'Unverified draft asset' }
    Test-DraftCase 'success' ''
    Write-Host '[OK] Draft-only creation, 14 exact assets, collision checks and remote validation without rehashing installers.'
} finally {
    $global:LASTEXITCODE = $previousExit
    $previous.GITHUB_STEP_SUMMARY = $summaryBefore
    foreach ($key in $previous.Keys) {
        if ($null -eq $previous[$key]) { Remove-Item -LiteralPath "Env:$key" -ErrorAction Ignore }
        else { [Environment]::SetEnvironmentVariable($key, $previous[$key]) }
    }
}
