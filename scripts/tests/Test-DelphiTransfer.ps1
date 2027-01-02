#requires -Version 7.0
# Test-DelphiExport supplies a real fixture ZIP, inert applications and simulated Git.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$FixtureRoot,
    [Parameter(Mandatory)][string]$ApprovedCommit
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$sender = "$FixtureRoot/scripts/Send-DelphiRelease.ps1"
Copy-Item -LiteralPath "$PSScriptRoot/../Send-DelphiRelease.ps1" -Destination $sender
$testRepo = 'matei-dragu/Dev-Cpp-Build'
$testTag = "delphi-win32-$ApprovedCommit"
$testFolder = [IO.Path]::GetFullPath("$FixtureRoot/build/delphi-exports/$ApprovedCommit")
$testZip = Join-Path $testFolder "$testTag.zip"
$testDigest = (Get-FileHash -LiteralPath $testZip).Hash.ToLowerInvariant()
$testUrl = "https://github.com/$testRepo/releases/tag/untagged-fixture"

function Invoke-TransferFixtureGitHub {
    $global:LASTEXITCODE = 0
    $command = $args -join ' '
    switch ($command) {
        "api --hostname github.com repos/$testRepo" {
            $requests.Add('repo')
            if ($case -eq 'repo-error') { $global:LASTEXITCODE = 1; return }
            $info = @{
                full_name = $testRepo
                private = $true
                visibility = 'private'
                permissions = @{ push = $true }
                archived = $false
                disabled = $false
                default_branch = 'main'
            }
            switch ($case) {
                'public' { $info.private = $false }
                'visibility' { $info.visibility = 'public' }
                'redirect' { $info.full_name = 'other/Dev-Cpp-Build' }
                'read-only' { $info.permissions.push = $false }
                'bad-permission' { $info.permissions.push = 'false' }
                'archived' { $info.archived = $true }
                'disabled' { $info.disabled = $true }
                'bad-flag' { $info.private = 'false' }
            }
            $info | ConvertTo-Json
        }
        "api --hostname github.com --paginate --slurp repos/$testRepo/releases?per_page=100" {
            if ('create' -notin $requests) {
                $requests.Add('releases')
                if ($case -eq 'release-error') { $global:LASTEXITCODE = 1; return }
                if ($case -eq 'empty-response') { return }
                if ($case -eq 'existing-draft') {
                    return '[[{"tag_name":"other"}],[{"draft":true,"tag_name":"' + $testTag + '"}]]'
                }
                return '[[]]'
            }
            $requests.Add('verify')
            if ($case -eq 'verify-error') { $global:LASTEXITCODE = 1; return }
            if ($case -eq 'missing-draft') { return '[[]]' }
            $assetId = 100
            $uploaded = foreach ($path in $testZip, "$testZip.sha256") {
                $item = Get-Item -LiteralPath $path
                $hash = (Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant()
                @{ id = ++$assetId; name = $item.Name; size = $item.Length; state = 'uploaded'; digest = "sha256:$hash" }
            }
            $record = @{
                id = 21
                draft = $true
                name = $testTag
                tag_name = $testTag
                target_commitish = 'main'
                html_url = $testUrl
                assets = $uploaded
            }
            switch ($case) {
                'published' { $record.draft = $false }
                'wrong-title' { $record.name = 'other' }
                'wrong-id' { $record.id = 0 }
                'wrong-target' { $record.target_commitish = 'other' }
                'wrong-url' { $record.html_url = 'https://github.com/other/repo/releases/tag/other' }
                'missing-asset' { $record.assets = @($uploaded[0]) }
                'extra-asset' { $record.assets += $uploaded[0] }
                'duplicate' { $uploaded[1] = $uploaded[0] }
                'duplicate-id' { $uploaded[1].id = $uploaded[0].id }
                'renamed' { $uploaded[0].name = 'unrelated.zip' }
                'partial' { $uploaded[1].state = 'starter' }
                'wrong-size' { $uploaded[0].size++ }
                'wrong-digest' { $uploaded[0].digest = 'sha256:' + ('0' * 64) }
                'missing-digest' { $uploaded[0].digest = $null }
                'wrong-sum' { $uploaded[1].digest = $uploaded[0].digest }
                'success' { [array]::Reverse($uploaded) }
            }
            $json = $record | ConvertTo-Json -Compress -Depth 5
            if ($case -eq 'duplicate-draft') { return "[[$json],[$json]]" }
            '[[{"tag_name":"other"}],[' + $json + ']]'
        }
        "api --hostname github.com --paginate --slurp repos/$testRepo/tags?per_page=100" {
            $requests.Add('tags')
            if ($case -eq 'tag-error') { $global:LASTEXITCODE = 1; return }
            if ($case -eq 'existing-tag') { return '[[{"name":"other"}],[{"name":"' + $testTag + '"}]]' }
            '[[{"name":"other"}]]'
        }
        { $command.StartsWith('release create ') } {
            $requests.Add('create')
            $expected = @('release','create',$testTag,'--repo',"github.com/$testRepo",'--draft','--target','main',
                '--title',$testTag,'--notes',"Private Delphi inputs for matei-dragu/Dev-Cpp@$ApprovedCommit",
                "$testTag.zip","$testTag.zip.sha256")
            if (($args -join '|') -cne ($expected -join '|') -or $PWD.Path -ne $testFolder) {
                throw 'Unexpected target, flags or assets in the upload.'
            }
            if ($case -eq 'upload-error') { $global:LASTEXITCODE = 1; return }
            foreach ($path in $testZip, "$testZip.sha256") {
                try { [IO.File]::OpenWrite($path).Dispose() }
                catch [IO.IOException] { continue }
                throw 'A verified input was writable during upload.'
            }
            $testUrl
        }
        default { throw 'Unexpected GitHub command in transfer fixture.' }
    }
}
Set-Alias -Name gh -Value Invoke-TransferFixtureGitHub -Scope Local

function Test-Send([string]$Case, [string]$Failure, [string]$Calls = 'repo,releases,tags,create,verify') {
    $requests = [Collections.Generic.List[string]]::new()
    $trace = "$FixtureRoot/send-$Case.log"
    Set-Content -LiteralPath "$FixtureRoot/case.txt" -Value "send-$Case"
    $params = @{ ExpectedCommit = $ApprovedCommit }
    if ($case -ne 'offline') { $params.Upload = $true; $params.ExpectedSha256 = $testDigest }
    if ($case -eq 'pin') { $params.ExpectedSha256 = 'a' * 64 }
    $start = $PWD.Path
    $message = ''
    $response = $null
    try { $response = & $sender @params 6>$null }
    catch { $message = $_.Exception.Message }
    if ($PWD.Path -cne $start -or ($requests -join ',') -cne $Calls -or
        ($Failure -and (!$message.Contains($Failure) -or $response)) -or (!$Failure -and $message)) {
        throw "Unexpected transfer result for $Case ($requests). $message"
    }
    if ($case -ne 'dirty' -and (Get-Content -LiteralPath $trace -Raw).Trim() -cne 'parser') {
        throw 'Expected a single offline verification without AutoBuild.'
    }
    if ($Failure) { return }
    if ($response.Repository -cne $testRepo -or $response.Tag -cne $testTag -or $response.Commit -cne $ApprovedCommit -or
        $response.Sha256 -cne $testDigest -or $response.Uploaded -ne ($case -ne 'offline')) {
        throw 'Incorrect transfer identity or upload status.'
    }
    if ($response.Uploaded -and ($response.Draft.Url -cne $testUrl -or $response.Draft.ReleaseId -ne 21 -or
        $response.Draft.ArchiveAssetId -ne 101 -or $response.Draft.ChecksumAssetId -ne 102)) {
        throw 'Wrong verified draft or asset IDs.'
    }
}

Test-Send offline '' ''
Test-Send dirty 'clean release checkout' ''
Test-Send pin 'differs from the expected' ''
$original = [IO.File]::ReadAllBytes("$testZip.sha256")
try {
    [IO.File]::AppendAllText("$testZip.sha256", 'changed')
    Test-Send changed-sum 'SHA-256 or filename mismatch' ''
} finally { [IO.File]::WriteAllBytes("$testZip.sha256", $original) }
Test-Send repo-error 'Could not inspect' 'repo'
foreach ($case in 'public','visibility','redirect','read-only','bad-permission','archived','disabled','bad-flag') {
    Test-Send $case 'writable private repository' 'repo'
}
Test-Send release-error 'Could not read' 'repo,releases'
Test-Send empty-response 'Invalid staging' 'repo,releases'
Test-Send existing-draft 'already exists' 'repo,releases'
Test-Send tag-error 'Could not read' 'repo,releases,tags'
Test-Send existing-tag 'already exists' 'repo,releases,tags'
Write-Host '[OK] Offline preview, local verification, private destination and paginated collision checks.'
Test-Send upload-error 'partial draft' 'repo,releases,tags,create'
Test-Send verify-error 'Could not read'
foreach ($case in 'missing-draft','duplicate-draft') { Test-Send $case 'unique staging draft' }
foreach ($case in 'published','wrong-title','wrong-id','wrong-target','wrong-url','missing-asset','extra-asset') {
    Test-Send $case 'Unexpected staging draft'
}
foreach ($case in 'duplicate','duplicate-id','renamed','partial','wrong-size','wrong-digest','missing-digest','wrong-sum') {
    Test-Send $case 'Unverified staging asset'
}
Test-Send success ''
if ((Get-FileHash -LiteralPath $testZip).Hash -ne $testDigest) { throw 'Local ZIP changed during transfer.' }
Write-Host '[OK] Simulated private draft with exactly two locked inputs, verified asset IDs, sizes and SHA-256 digests.'
