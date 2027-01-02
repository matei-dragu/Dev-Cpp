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
$draftJob = $workflow.jobs.fetch
$job = $workflow.jobs.package
$verify = $workflow.jobs.verify
$gate = "github.event_name == 'workflow_dispatch' && github.repository == 'matei-dragu/Dev-Cpp-Build' && " +
    "github.event.repository.private == true && github.ref == format('refs/heads/{0}', github.event.repository.default_branch)"
if ($workflow.on.Count -ne 1 -or $inputs.Count -ne 6 -or $workflow.jobs.Count -ne 8 -or $workflow['env'] -or
    $workflow.permissions.Count -ne 1 -or $workflow.permissions.contents -cne 'read' -or
    $draftJob.if -cne $gate -or $draftJob.'runs-on' -cne 'ubuntu-24.04' -or $draftJob.steps.Count -ne 2 -or
    $draftJob.env.Count -ne 2 -or $draftJob.outputs.Count -ne 1 -or $job.env.Count -ne 5 -or $verify.env.Count -ne 1 -or
    $draftJob.permissions.contents -cne 'write' -or $job.permissions.contents -cne 'read' -or $verify.permissions.contents -cne 'read') {
    throw 'Only the private draft job may have write access.'
}
foreach ($key in 'source_sha','archive_sha256','release_id','archive_asset_id','checksum_asset_id') {
    if ($inputs[$key].type -cne 'string' -or $inputs[$key].required -ne $true) { throw "Missing required $key." }
}
foreach ($stage in $draftJob, $job, $verify) {
    if ($stage.permissions.Count -ne 1 -or $stage['continue-on-error'] -or $stage['environment'] -or
        $stage.env.DEVCPP_BUILD_SHA -cne '${{ inputs.source_sha }}') { throw "Invalid release job $($stage.name)." }
}
foreach ($stage in $draftJob, $job) {
    if ($stage.env.ARCHIVE_SHA256 -cne '${{ inputs.archive_sha256 }}') { throw 'Expected the independent ZIP pin.' }
}
$matrix = $job.strategy.matrix.include
$metadata = Get-ReleaseMetadata -Commit $ApprovedCommit
$kits = @(Get-InstallerOptions $metadata | Where-Object { $_.Format -eq 'nsis' -and $_.Status -eq 'Available' })
if ($job.needs -cne 'fetch' -or $job.if -cne "inputs.winlibs_rounds == '0' && needs.fetch.result == 'success' && needs.fetch.outputs.artifact_id != ''" -or
    $job.'runs-on' -cne 'windows-2022' -or $job.steps.Count -ne 11 -or $job.strategy.Count -ne 2 -or
    $job.strategy.'fail-fast' -isnot [bool] -or $job.strategy.'fail-fast' -or $job.strategy.matrix.Count -ne 1 -or
    $matrix.Count -ne 6 -or (Compare-Object $kits.Variant $matrix.variant -CaseSensitive) -or
    $job.env.GIT_CONFIG_COUNT -ne 1 -or $job.env.GIT_CONFIG_KEY_0 -cne 'core.autocrlf' -or $job.env.GIT_CONFIG_VALUE_0 -ne 'true') {
    throw 'Expected six independent Windows builds from one verified export.'
}
foreach ($row in $matrix) {
    $tools = (Get-InstallerLayout $metadata -Variant $row.variant).Kit.Toolchains
    $expectedTool = if ($tools.Count) { $tools.Keys -join ',' } else { 'none' }
    if ($row.Count -ne 2 -or $row.toolchain -cne $expectedTool) { throw "Wrong compiler cache for $($row.variant)." }
}
if (($verify.needs -join ',') -cne 'fetch,package' -or $verify.'runs-on' -cne 'ubuntu-24.04' -or
    $verify.if -cne "needs.fetch.result == 'success' && needs.package.result == 'success'" -or $verify.steps.Count -ne 6) {
    throw 'The manifest must depend on all six successful builds.'
}

$download, $share = $draftJob.steps
$receive, $checkout, $confirm, $getTools, $getCompiler, $dependencies, $import, $package, $upload, $saveTools, $saveCompiler = $job.steps
$reportCheckout, $reportConfirm, $parser, $collect, $report, $uploadReport = $verify.steps
$cacheSteps = $getTools, $getCompiler, $saveTools, $saveCompiler
foreach ($step in $draftJob.steps + $job.steps + $verify.steps) {
    if ($step -notin $cacheSteps -and ($step['continue-on-error'] -or $step['if'])) {
        throw "Unexpected optional release step $($step.name)."
    }
    if ($step -notin @($download, $package, $report) -and $step['env']) { throw "Unexpected environment on $($step.name)." }
    if ($step['run']) {
        $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseInput($step.run, [ref]$null, [ref]$errors)
        if ($errors.Count -or $step.shell -cne 'pwsh' -or $step.run.Contains('${{')) { throw "Unsafe or invalid step $($step.name)." }
    }
}
if ($download.env.Count -ne 5 -or $download.env.GH_TOKEN -cne '${{ github.token }}' -or
    $download.env.DEFAULT_BRANCH -cne '${{ github.event.repository.default_branch }}' -or
    $download.env.RELEASE_ID -cne '${{ inputs.release_id }}' -or $download.env.ZIP_ID -cne '${{ inputs.archive_asset_id }}' -or
    $download.env.SUM_ID -cne '${{ inputs.checksum_asset_id }}' -or $download.run -match '(\./scripts/|git checkout)' -or
    $draftJob.outputs.artifact_id -cne '${{ steps.inputs_upload.outputs.artifact-id }}' -or $share.id -cne 'inputs_upload') {
    throw 'Expected an isolated private download without a source checkout.'
}
foreach ($step in $share, $upload, $uploadReport) {
    if ($step.uses -cne 'actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9' -or
        $step.with.'retention-days' -ne 1 -or $step.with.'if-no-files-found' -cne 'error') {
        throw 'Expected pinned one-day artifacts with required files.'
    }
}
$zipInput = '${{ runner.temp }}/delphi-input/delphi-win32-${{ inputs.source_sha }}.zip'
if ($share.with.Count -ne 5 -or $share.with.'compression-level' -ne 0 -or
    $share.with.name -cne 'delphi-input-${{ github.run_id }}-${{ github.run_attempt }}' -or
    ($share.with.path.Trim() -replace '\r') -cne "$zipInput`n$zipInput.sha256" -or
    $receive.uses -cne 'actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333' -or
    $receive.with.Count -ne 4 -or $receive.with.'artifact-ids' -cne '${{ needs.fetch.outputs.artifact_id || ''missing'' }}' -or
    $receive.with.'merge-multiple' -ne $true -or $receive.with.'digest-mismatch' -cne 'error' -or
    $receive.with.path -cne '${{ runner.temp }}/delphi-input') { throw 'Expected a single verified, same-run ZIP and checksum.' }

foreach ($step in $checkout, $reportCheckout) {
    if ($step.uses -cne 'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1' -or
        $step.with.repository -cne 'matei-dragu/Dev-Cpp' -or $step.with.ref -cne 'refs/heads/master' -or
        $step.with.'persist-credentials' -ne $false) { throw 'Expected Dev-Cpp master without persistent credentials.' }
}
$reportInputs = '/scripts/', '/installer/release.yaml', '/installer/toolchains.yaml'
if ($checkout.with.Count -ne 3 -or $reportCheckout.with.Count -ne 5 -or $reportCheckout.with.'sparse-checkout-cone-mode' -ne $false -or
    (Compare-Object $reportInputs ($reportCheckout.with.'sparse-checkout'.Trim() -split '\r?\n') -CaseSensitive) -or
    $reportConfirm.run -cne $confirm.run -or $parser.run -cne $dependencies.run -or
    $dependencies.run -cne './scripts/Install-DistributionDependencies.ps1 -UseParserArchive' -or
    $import.run.Trim() -cne './scripts/Import-DelphiRelease.ps1 -InputDirectory "$env:RUNNER_TEMP/delphi-input" -ExpectedCommit $env:DEVCPP_BUILD_SHA -ExpectedSha256 $env:ARCHIVE_SHA256') {
    throw 'Expected the same source gate in both read-only jobs and offline import before packaging.'
}

# Only caches may fail without failing the build. Never cache the export, extracted files or outputs.
foreach ($step in $cacheSteps) {
    if ($step.'continue-on-error' -ne $true -or $step.'timeout-minutes' -ne 2 -or $step.with.Count -ne 2) {
        throw 'Expected bounded, optional caches with exact keys.'
    }
}
$cachePin = '55cc8345863c7cc4c66a329aec7e433d2d1c52a9'
foreach ($pair in @(@($getTools, $saveTools), @($getCompiler, $saveCompiler))) {
    $read, $save = $pair
    if ($read.uses -cne "actions/cache/restore@$cachePin" -or $save.uses -cne "actions/cache/save@$cachePin" -or
        $read.with.key -cne $save.with.key -or $read.with.path -cne $save.with.path) { throw 'Cache restore and save differ.' }
}
$key = 'hybrid-v1-${{ runner.os }}-${{ runner.arch }}-'
if ($getTools.id -cne 'tools' -or $getTools['if'] -or $getCompiler.id -cne 'compiler' -or $getCompiler.if -cne "matrix.toolchain != 'none'" -or
    $getTools.with.key -cne ($key + 'tools-${{ hashFiles(''installer/dependencies.yaml'', ''installer/toolchains.yaml'', ''scripts/DistributionYaml.psm1'') }}') -or
    $getCompiler.with.key -cne ($key + '${{ matrix.toolchain }}-${{ hashFiles(''installer/toolchains.yaml'') }}') -or
    ($getTools.with.path.Trim() -replace '\r') -cne "build/downloads/nsis`nbuild/downloads/powershell-yaml`nbuild/downloads/7zip" -or
    $getCompiler.with.path -cne 'build/downloads/${{ matrix.toolchain }}' -or
    $saveTools.if -cne "matrix.variant == 'no-compiler-no-fonts' && steps.tools.outputs.cache-hit != 'true'" -or
    $saveCompiler.if -cne "matrix.toolchain != 'none' && endsWith(matrix.variant, '-no-fonts') && steps.compiler.outputs.cache-hit != 'true'") {
    throw 'Expected only verified archive caches and one writer per key.'
}
$paths = '${{ steps.package.outputs.installer }}'
$packageCommand = @'
./scripts/Build-Installer.ps1 -Variant $env:VARIANT
if ($LASTEXITCODE) { throw 'Installer build failed.' }
. ./scripts/Import-BuildModules.ps1
$layout = Get-InstallerLayout (Get-ReleaseMetadata) -Variant $env:VARIANT
"installer=build/installers/$($layout.FileName)" >> $env:GITHUB_OUTPUT
'@
if ($package.id -cne 'package' -or $package.env.Count -ne 1 -or $package.env.VARIANT -cne '${{ matrix.variant }}' -or
    ($package.run.Trim() -replace '\r') -cne ($packageCommand -replace '\r') -or $upload.with.Count -ne 5 -or
    $upload.with.name -cne 'nsis-${{ needs.fetch.outputs.artifact_id }}-${{ matrix.variant }}' -or
    $upload.with.'compression-level' -ne 0 -or ($upload.with.path.Trim() -replace '\r') -cne "$paths`n$paths.sha256") {
    throw 'Expected only the selected installer and checksum per kit.'
}
if ($collect.uses -cne $receive.uses -or $collect.with.Count -ne 4 -or $collect.with.'digest-mismatch' -cne 'error' -or
    $collect.with.'merge-multiple' -ne $false -or $collect.with.pattern -cne 'nsis-${{ needs.fetch.outputs.artifact_id }}-*' -or
    $collect.with.path -cne 'build/nsis-artifacts' -or $report.env.Count -ne 1 -or
    $report.env.DELPHI_ARTIFACT_ID -cne '${{ needs.fetch.outputs.artifact_id }}' -or
    $report.run -cne './scripts/New-ReleaseManifest.ps1 -DelphiArtifactId $env:DELPHI_ARTIFACT_ID -SummaryPath $env:GITHUB_STEP_SUMMARY' -or
    $uploadReport.with.Count -ne 4 -or $uploadReport.with.name -cne 'release-manifest-${{ needs.fetch.outputs.artifact_id }}-${{ github.run_attempt }}' -or
    ($uploadReport.with.path.Trim() -replace '\r') -cne "build/release-report/release-manifest.json`nbuild/release-report/SHA256SUMS.txt") {
    throw 'Expected separate kits for one export and a verified two-file report.'
}
Write-Host '[OK] Private draft isolation, six independent NSIS jobs, verified download caches and read-only manifest job.'
& "$PSScriptRoot/Test-WinLibsReleaseBenchmark.ps1"

$tag = "delphi-win32-$ApprovedCommit"
$zipPath = Join-Path $FixtureRoot "build/delphi-exports/$ApprovedCommit/$tag.zip"
$pin = (Get-FileHash -LiteralPath $zipPath).Hash.ToLowerInvariant()
$apiRoot = 'https://api.github.com/repos/matei-dragu/Dev-Cpp-Build/releases'
$sample = @{
    GH_TOKEN = 'fixture-only'
    GITHUB_SHA = 'f' * 40
    GITHUB_OUTPUT = "$FixtureRoot/hybrid-output.txt"
    VARIANT = $matrix[0].variant
    MODE = 'release'
    PREPARED_SHA256 = 'd' * 64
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
    if ($case -eq 'altered' -and $id -eq '101') {
        $bytes = [IO.File]::ReadAllBytes($OutFile)
        $bytes[0] = $bytes[0] -bxor 1
        [IO.File]::WriteAllBytes($OutFile, $bytes)
    }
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
    Test-Download wrong-sidecar 'asset digest mismatch' 'draft,102'
    Test-Download altered 'asset digest mismatch' 'draft,102,101'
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
        # Run the exact packaging command with a stand-in. No NSIS invocation.
        '# Modules already loaded by the test harness.' | Set-Content -LiteralPath "$source/scripts/Import-BuildModules.ps1"
        @'
param([string]$Variant, [switch]$BenchmarkParallelInspection, [string]$BenchmarkInputsSha256, [switch]$BenchmarkStream)
if ($Variant -cne $row.variant -or $env:GH_TOKEN) { throw 'Unexpected variant or credentials.' }
if ($BenchmarkParallelInspection.IsPresent -ne ($env:MODE -cin 'parallel','prepared') -or
    $BenchmarkStream.IsPresent -ne ($env:MODE -cin 'stream','combined') -or
    ($env:MODE -ceq 'prepared' -and $BenchmarkInputsSha256 -cne ('d' * 64)) -or
    ($env:MODE -cne 'prepared' -and $PSBoundParameters.ContainsKey('BenchmarkInputsSha256'))) {
    throw 'Wrong inspection mode or prepared input pin.'
}
if ($case -eq 'fail-build') { exit 1 }
exit 0
'@ | Set-Content -LiteralPath "$source/scripts/Build-Installer.ps1"
        $packageStep = [scriptblock]::Create($package.run)
        $row = $matrix[0]
        $case = 'fail-build'
        $message = ''
        try { & $packageStep } catch { $message = $_.Exception.Message }
        if ($message -cne 'Installer build failed.' -or (Test-Path -LiteralPath $env:GITHUB_OUTPUT)) {
            throw 'Failed packaging must not select an artifact.'
        }
        $case = 'success'
        # Model separate artifact directories using only text samples. Exercise
        # the actual manifest validator with the public SHA and a distinct input ID.
        $artifactId = '12345678901'
        $artifactRoot = Join-Path $source $collect.with.path
        foreach ($row in $matrix) {
            $env:VARIANT = $row.variant
            $env:GITHUB_OUTPUT = "$FixtureRoot/$env:VARIANT.txt"
            & $packageStep
            $kit = $kits | Where-Object { $_.Variant -ceq $env:VARIANT }
            if ((Get-Content -LiteralPath $env:GITHUB_OUTPUT -Raw).Trim() -cne "installer=build/installers/$($kit.FileName)") {
                throw "Unexpected installer output path for $env:VARIANT."
            }
            $folder = $upload.with.name.Replace('${{ needs.fetch.outputs.artifact_id }}', $artifactId).Replace('${{ matrix.variant }}', $env:VARIANT)
            $null = [IO.Directory]::CreateDirectory("$artifactRoot/$folder")
            $file = "$artifactRoot/$folder/$($kit.FileName)"
            [IO.File]::WriteAllText($file, "fixture for $env:VARIANT")
            $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
            [IO.File]::WriteAllText("$file.sha256", "$hash  $($kit.FileName)")
        }
        $output = "$source/build/release-report"
        & "$PSScriptRoot/../New-ReleaseManifest.ps1" -DelphiArtifactId $artifactId -ArtifactRoot $artifactRoot -OutputDirectory $output
        $manifest = Get-Content -LiteralPath "$output/release-manifest.json" -Raw | ConvertFrom-Json
        if ($manifest.commit -cne $ApprovedCommit -or $manifest.delphiArtifactId -cne $artifactId -or
            (Compare-Object $matrix.variant $manifest.installers.variant -CaseSensitive) -or
            @(Get-Content -LiteralPath "$output/SHA256SUMS.txt").Count -ne 6) {
            throw 'The hybrid report must identify all six kits, the public commit and the shared export.'
        }
        Write-Host '[OK] Six fixture packages and checksums collected from one export and verified together.'
        foreach ($trials in $workflow.jobs.stream_trials,$workflow.jobs.trials) {
            $trialStep = [scriptblock]::Create($trials.steps[-2].run)
            foreach ($row in $matrix | Where-Object toolchain -CEQ 'winlibs') {
                $env:VARIANT = $row.variant
                foreach ($mode in $trials.strategy.matrix.mode) {
                    $env:MODE = $mode
                    $env:GITHUB_OUTPUT = "$FixtureRoot/$env:VARIANT-$($trials.steps.Count)-$mode.txt"
                    & $trialStep
                    $expected = [IO.File]::ReadAllText("$FixtureRoot/$env:VARIANT.txt")
                    if ([IO.File]::ReadAllText($env:GITHUB_OUTPUT) -cne $expected) { throw 'Wrong benchmark installer path.' }
                }
            }
        }
        $env:MODE = 'prepared'
        $env:PREPARED_SHA256 = ''
        $message = ''
        try { & $trialStep } catch { $message = $_.Exception.Message }
        if ($message -cne 'Missing independent input digest.') { throw 'Prepared trial silently used ordinary staging.' }
        Write-Host '[OK] All fourteen WinLibs trial commands selected the correct installer, staging, inspection and pin.'
    } finally { Pop-Location }
    Write-Host '[OK] Exact public checkout, independent ZIP pin, clean atomic import, receipts and collision protection.'
} finally {
    $global:LASTEXITCODE = $previousExit
    foreach ($key in $previous.Keys) {
        if ($null -eq $previous[$key]) { Remove-Item -LiteralPath "Env:$key" -ErrorAction Ignore }
        else { [Environment]::SetEnvironmentVariable($key, $previous[$key]) }
    }
}
