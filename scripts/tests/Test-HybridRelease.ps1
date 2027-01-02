#requires -Version 7.0
# Called with the verified, inert export from Test-DelphiExport.ps1.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$FixtureRoot,
    [Parameter(Mandatory)][string]$ApprovedCommit
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../DistributionYaml.psm1" -Scope Local
$workflow = Read-DistributionYaml -Path "$PSScriptRoot/../workflows/release-hybrid.yml" -Offline
$inputs = $workflow.on.workflow_dispatch.inputs
$job = $workflow.jobs.package
$gate = "github.event_name == 'workflow_dispatch' && github.repository == 'matei-dragu/Dev-Cpp-Build' && " +
    "github.event.repository.private == true && github.ref == format('refs/heads/{0}', github.event.repository.default_branch)"
if ($workflow.on.Count -ne 1 -or $workflow.jobs.Count -ne 1 -or $job.if -cne $gate -or
    $workflow.permissions.Count -ne 1 -or $workflow.permissions.contents -cne 'read' -or
    $job['permissions'] -or $job['continue-on-error'] -or $job.'runs-on' -cne 'windows-2022' -or
    $job.env.DEVCPP_BUILD_SHA -cne '${{ inputs.source_sha }}' -or $job.env.ARCHIVE_SHA256 -cne '${{ inputs.archive_sha256 }}' -or
    $job.env.GIT_CONFIG_COUNT -ne 1 -or $job.env.GIT_CONFIG_KEY_0 -cne 'core.autocrlf' -or $job.env.GIT_CONFIG_VALUE_0 -ne 'true' -or
    $job.steps.Count -ne 7 -or $inputs.Count -ne 5) { throw 'Expected a manual, private, read-only hybrid build.' }
foreach ($key in 'source_sha','archive_sha256','release_id','archive_asset_id','checksum_asset_id') {
    if ($inputs[$key].type -cne 'string' -or $inputs[$key].required -ne $true) { throw "Missing required $key." }
}
$download, $checkout, $confirm, $dependencies, $import, $package, $upload = $job.steps
foreach ($step in $job.steps) {
    if ($step['continue-on-error'] -or $step['if'] -or ($step -ne $download -and $step['env'])) {
        throw 'Unexpected credentials or optional step in the hybrid workflow.'
    }
    if ($step['run']) {
        $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseInput($step.run, [ref]$null, [ref]$errors)
        if ($errors.Count -or $step.shell -cne 'pwsh' -or $step.run.Contains('${{')) { throw "Unsafe or invalid step $($step.name)." }
    }
}
if ($download.env.GH_TOKEN -cne '${{ github.token }}' -or $download.env.DEFAULT_BRANCH -cne '${{ github.event.repository.default_branch }}' -or
    $download.env.RELEASE_ID -cne '${{ inputs.release_id }}' -or $download.env.ZIP_ID -cne '${{ inputs.archive_asset_id }}' -or
    $download.env.SUM_ID -cne '${{ inputs.checksum_asset_id }}' -or
    $checkout.uses -cne 'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1' -or
    $checkout.with.Count -ne 3 -or $checkout.with.repository -cne 'matei-dragu/Dev-Cpp' -or
    $checkout.with.ref -cne 'refs/heads/master' -or $checkout.with.'persist-credentials' -ne $false -or
    $dependencies.run -cne './scripts/Install-DistributionDependencies.ps1 -UseParserArchive' -or
    $import.run.Trim() -cne './scripts/Import-DelphiRelease.ps1 -InputDirectory "$env:RUNNER_TEMP/delphi-input" -ExpectedCommit $env:DEVCPP_BUILD_SHA -ExpectedSha256 $env:ARCHIVE_SHA256') {
    throw 'Expected private downloads followed by the approved public checkout and offline import.'
}
$paths = '${{ steps.package.outputs.installer }}'
$packageCommand = @'
./scripts/Build-Installer.ps1 -Variant no-compiler-no-fonts
if ($LASTEXITCODE) { throw 'Installer build failed.' }
. ./scripts/Import-BuildModules.ps1
$layout = Get-InstallerLayout (Get-ReleaseMetadata) -Variant no-compiler-no-fonts
"installer=build/installers/$($layout.FileName)" >> $env:GITHUB_OUTPUT
'@
if ($package.id -cne 'package' -or ($package.run.Trim() -replace '`r') -cne ($packageCommand -replace '`r') -or
    $upload.uses -cne 'actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9' -or
    $upload.with.Count -ne 5 -or $upload.with.'retention-days' -ne 1 -or $upload.with.'if-no-files-found' -cne 'error' -or
    $upload.with.'compression-level' -ne 0 -or ($upload.with.path.Trim() -replace '`r') -cne "$paths`n$paths.sha256") {
    throw 'Expected the compiler-free release build and only its installer and checksum for one day.'
}

$tag = "delphi-win32-$ApprovedCommit"
$zipPath = Join-Path $FixtureRoot "build/delphi-exports/$ApprovedCommit/$tag.zip"
$pin = (Get-FileHash -LiteralPath $zipPath).Hash.ToLowerInvariant()
$apiRoot = 'https://api.github.com/repos/matei-dragu/Dev-Cpp-Build/releases'
$sample = @{
    GH_TOKEN = 'fixture-only'
    GITHUB_SHA = 'f' * 40
    GITHUB_OUTPUT = "$FixtureRoot/hybrid-output.txt"
    DEVCPP_BUILD_SHA = $ApprovedCommit
    ARCHIVE_SHA256 = $pin
    DEFAULT_BRANCH = 'main'
    RELEASE_ID = '21'
    ZIP_ID = '101'
    SUM_ID = '102'
    RUNNER_TEMP = $FixtureRoot
}
$previous = @{}
$previousExit = $global:LASTEXITCODE
$source = Join-Path $FixtureRoot 'hybrid-source'
$target = Join-Path $source 'build/delphi/Win32/Release'

function Get-FixtureDraft([string]$Uri, $Headers) {
    $requests.Add('draft')
    if ($Uri -cne "$apiRoot/21" -or $Headers.Authorization -cne 'Bearer fixture-only' -or
        $Headers.Accept -cne 'application/vnd.github+json') { throw 'Unexpected draft lookup.' }
    if ($case -eq 'denied') { throw 'Private draft unavailable.' }
    $items = foreach ($path in "$zipPath.sha256", $zipPath) {
        $file = Get-Item -LiteralPath $path
        $hash = (Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant()
        @{ id = if ($path -eq $zipPath) { 101 } else { 102 }
           name = $file.Name; digest = "sha256:$hash"; state = 'uploaded'; size = $file.Length }
    }
    $record = @{ draft = $true; id = 21; tag_name = $tag; name = $tag; target_commitish = 'main'; assets = $items }
    switch ($case) {
        'published' { $record.draft = $false }
        'wrong-draft' { $record.id++ }
        'wrong-tag' { $record.tag_name = 'delphi-win32-other' }
        'wrong-target' { $record.target_commitish = 'topic' }
        'extra' { $record.assets += $items[0] }
        'duplicate' { $items[0] = $items[1] }
        'wrong-id' { $items[1].id++ }
        'unexpected-path' { $items[1].name = '../outside.zip' }
        'unfinished' { $items[1].state = 'starter' }
        'wrong-zip' { $items[1].digest = 'sha256:' + ('0' * 64) }
        'wrong-sidecar' { $items[0].digest = $items[1].digest }
    }
    $record
}

function Save-FixtureAsset([string]$Uri, $Headers, [string]$OutFile) {
    $id = $Uri.Split('/')[-1]
    $requests.Add($id)
    $path = if ($id -ceq '101') { $zipPath } else { "$zipPath.sha256" }
    if ($id -notin '101','102' -or $Uri -cne "$apiRoot/assets/$id" -or $Headers.Authorization -cne 'Bearer fixture-only' -or
        $Headers.Accept -cne 'application/octet-stream' -or
        $OutFile -ne (Join-Path $env:RUNNER_TEMP "delphi-input/$([IO.Path]::GetFileName($path))")) {
        throw 'Unexpected asset request.'
    }
    if ($case -eq 'download-error') { throw 'Offline' }
    Copy-Item -LiteralPath $path -Destination $OutFile
    if ($case -eq 'truncated' -and $id -eq '101') { [IO.File]::WriteAllText($OutFile, 'partial') }
}

function Invoke-HybridFixtureGit {
    $global:LASTEXITCODE = 0
    $head = if ($case -eq 'wrong-head') { $env:GITHUB_SHA } else { $ApprovedCommit }
    if (($args -join ' ') -ceq 'rev-parse --verify HEAD') { return $head }
    if ($args[0] -cne '--no-optional-locks' -or $args[1] -cne '-C' -or $args[2] -ne $source) {
        throw 'Unexpected source checkout.'
    }
    switch ($args[3..($args.Count - 1)] -join ' ') {
        'rev-parse --verify HEAD' { $head }
        'status --porcelain=v1 --untracked-files=all' {
            if ($case -eq 'dirty' -or ($case -eq 'changed' -and (Get-ChildItem "$source/build" -Filter '.import-*'))) {
                ' M Source/main.pas'
            }
        }
        default { throw 'Unexpected Git command.' }
    }
}

# Intercept the template's HTTP and Git calls. Use a separate checkout and
# substitute the packaging command below. No dependency setup or artifact upload.
Set-Alias -Name Invoke-RestMethod -Value Get-FixtureDraft -Scope Local
Set-Alias -Name Invoke-WebRequest -Value Save-FixtureAsset -Scope Local
Set-Alias -Name git -Value Invoke-HybridFixtureGit -Scope Local
$fetch = [scriptblock]::Create($download.run)
$checkSource = [scriptblock]::Create($confirm.run)
$restore = [scriptblock]::Create($import.run)

function Test-Download([string]$Case, [string]$ErrorText, [string]$Calls = 'draft') {
    $requests = [Collections.Generic.List[string]]::new()
    $env:RUNNER_TEMP = (New-Item -ItemType Directory -Path "$FixtureRoot/runner-$Case").FullName
    $message = ''
    try { & $fetch }
    catch { $message = $_.Exception.Message }
    if (($requests -join ',') -cne $Calls -or ($ErrorText -and !$message.Contains($ErrorText)) -or (!$ErrorText -and $message)) {
        throw "Unexpected download result for $Case ($requests). $message"
    }
}

function Test-Import([string]$Case, [string]$ErrorText) {
    $message = ''
    try { & $restore 6>$null }
    catch { $message = $_.Exception.Message }
    if (($ErrorText -and !$message.Contains($ErrorText)) -or (!$ErrorText -and $message) -or
        ($ErrorText -and $Case -ne 'collision' -and (Test-Path -LiteralPath $target)) -or
        (Get-ChildItem -LiteralPath "$source/build" -Filter '.import-*')) {
        throw "Unexpected import result for $Case. $message"
    }
}

try {
    foreach ($key in $sample.Keys) {
        $previous[$key] = [Environment]::GetEnvironmentVariable($key)
        [Environment]::SetEnvironmentVariable($key, $sample[$key])
    }
    $env:ZIP_ID = '../other'
    Test-Download invalid 'numeric draft' ''
    $env:ZIP_ID = $sample.ZIP_ID
    $env:ARCHIVE_SHA256 = 'untrusted'
    Test-Download bad-pin 'Invalid transfer' ''
    $env:ARCHIVE_SHA256 = $pin
    Test-Download denied 'Cannot read'
    foreach ($case in 'published','wrong-draft','wrong-tag','wrong-target','extra') { Test-Download $case 'Unexpected staging draft' }
    foreach ($case in 'duplicate','wrong-id','unexpected-path','unfinished') { Test-Download $case 'Unexpected staging asset' }
    Test-Download wrong-zip 'approved ZIP digest'
    Test-Download download-error 'Cannot download' 'draft,102'
    Test-Download wrong-sidecar 'Checksum file digest' 'draft,102'
    Test-Download truncated 'Incomplete asset' 'draft,102,101'
    Test-Download success '' 'draft,102,101'
    $env:GH_TOKEN = $null
    Write-Host '[OK] Private workflow, exact draft and asset IDs, simulated downloads and restricted installer output.'

    $null = [IO.Directory]::CreateDirectory("$source/scripts")
    $null = [IO.Directory]::CreateDirectory("$source/build")
    foreach ($item in 'Source','Lang','installer','devcpp.ico','devcpp.exe.manifest') {
        Copy-Item -LiteralPath "$FixtureRoot/$item" -Destination $source -Recurse
    }
    foreach ($file in 'DelphiBuild.psm1','ReleaseMetadata.psm1','WindowsBuild.psm1','WinLibsArchive.psm1',
        'W64devkitArchive.psm1','ToolchainArchives.psm1','ToolchainMetadata.psm1','DistributionYaml.psm1') {
        Copy-Item -LiteralPath "$FixtureRoot/scripts/$file" -Destination "$source/scripts"
    }
    Copy-Item -LiteralPath "$PSScriptRoot/../Import-DelphiRelease.ps1" -Destination "$source/scripts"
    Push-Location -LiteralPath $source
    try {
        $case = 'wrong-head'
        $message = ''
        try { & $checkSource } catch { $message = $_.Exception.Message }
        if (!$message.Contains('master differs')) { throw 'Expected the source gate to reject the private workflow SHA.' }
        Test-Import wrong-head 'Checkout differs'
        $case = 'correct'
        & $checkSource
        Test-Import dirty 'clean Dev-Cpp'
        Test-Import changed 'clean Dev-Cpp'
        $env:ARCHIVE_SHA256 = '0' * 64
        Test-Import pin 'approved SHA-256'
        $env:ARCHIVE_SHA256 = $pin
        $main = "$source/Source/main.pas"
        [IO.File]::AppendAllText($main, 'stale')
        Test-Import stale 'Stale devcpp build'
        Copy-Item -LiteralPath "$FixtureRoot/Source/main.pas" -Destination $main -Force
        Test-Import success ''
        Test-Import collision 'Refusing to replace'
        $files = @(Get-ChildItem -LiteralPath $target -Force)
        if ($files.Count -ne 6) { throw 'Expected exactly six imported files.' }
        foreach ($file in $files) {
            $original = "$FixtureRoot/outputs-success/delphi/Win32/Release/$($file.Name)"
            if ((Get-FileHash -LiteralPath $file.FullName).Hash -ne (Get-FileHash -LiteralPath $original).Hash) {
                throw "Imported bytes differ for $($file.Name)."
            }
        }
        # Run the exact packaging step against a stand-in. Use the real layout
        # functions loaded by Test-DelphiRelease to predict the artifact path.
        $kit = Get-InstallerLayout (Get-ReleaseMetadata -Commit $ApprovedCommit) -Variant no-compiler-no-fonts
        '# Modules already loaded by the test harness.' | Set-Content -LiteralPath "$source/scripts/Import-BuildModules.ps1"
        @'
param([string]$Variant)
if ($Variant -cne 'no-compiler-no-fonts' -or $env:GH_TOKEN) { throw 'Unexpected variant or credentials.' }
if ($case -eq 'fail-build') { exit 1 }
exit 0
'@ | Set-Content -LiteralPath "$source/scripts/Build-Installer.ps1"
        $packageStep = [scriptblock]::Create($package.run)
        $case = 'fail-build'
        $message = ''
        try { & $packageStep } catch { $message = $_.Exception.Message }
        if ($message -cne 'Installer build failed.' -or (Test-Path -LiteralPath $env:GITHUB_OUTPUT)) {
            throw 'Failed packaging must not select an artifact.'
        }
        $case = 'success'
        & $packageStep
        if ((Get-Content -LiteralPath $env:GITHUB_OUTPUT -Raw).Trim() -cne "installer=build/installers/$($kit.FileName)") {
            throw 'Unexpected installer output path.'
        }
    } finally { Pop-Location }
    Write-Host '[OK] Exact public checkout, independent ZIP pin, clean atomic import, receipts and collision protection.'
} finally {
    $global:LASTEXITCODE = $previousExit
    foreach ($key in $previous.Keys) {
        if ($null -eq $previous[$key]) { Remove-Item -LiteralPath "Env:$key" -ErrorAction Ignore }
        else { [Environment]::SetEnvironmentVariable($key, $previous[$key]) }
    }
}
