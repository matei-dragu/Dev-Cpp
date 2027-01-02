#requires -Version 7.0
# Offline checks for the manual build. Only the disposable fixture contains
# the entry point together with stand-ins for Git, the parser and AutoBuild.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$scripts = Split-Path -Parent $PSScriptRoot
. "$scripts/Import-BuildModules.ps1"
$workflow = Read-DistributionYaml -Path "$scripts/../.github/workflows/release-delphi.yml" -Offline
$job = $workflow.jobs.compile
$installers = $workflow.jobs.installers
$verify = $workflow.jobs.verify
$draft = $workflow.jobs.draft
$inputs = $workflow.on.workflow_dispatch.inputs
$gate = "github.event_name == 'workflow_dispatch' && github.repository == 'matei-dragu/Dev-Cpp' && " +
    "github.ref == 'refs/heads/master' && github.ref_protected && vars.DEVCPP_RELEASE_DELPHI == 'true' && " +
    '(!inputs.create_draft || inputs.build_installers)'
if ($workflow.on.Count -ne 1 -or !$workflow.on.Contains('workflow_dispatch') -or
    $inputs.Count -ne 2 -or $inputs.build_installers.type -cne 'boolean' -or
    $inputs.build_installers.default -isnot [bool] -or $inputs.build_installers.default -or
    $inputs.create_draft.type -cne 'boolean' -or $inputs.create_draft.default -isnot [bool] -or $inputs.create_draft.default -or
    $workflow.jobs.Count -ne 4 -or
    $workflow.permissions.Count -ne 1 -or $workflow.permissions.contents -cne 'read' -or
    $workflow.concurrency.group -cne 'devcpp-delphi-release' -or $workflow.concurrency.'cancel-in-progress' -ne $false -or
    $job.if -cne $gate -or $job.environment -cne 'delphi-release' -or
    ($job.'runs-on' -join ',') -cne 'self-hosted,Windows,X64,devcpp-delphi' -or
    $job['permissions'] -or $job['continue-on-error'] -or $job.'timeout-minutes' -ne 25) {
    throw 'Expected manual, protected and independently opted-in Delphi compilation.'
}
$checkout, $compile, $share = $job.steps
$hostedCheckout, $download, $dependencies, $package, $uploadKit = $installers.steps
$verifyCheckout, $parser, $collect, $report, $uploadReport = $verify.steps
foreach ($step in $checkout, $hostedCheckout) {
    if ($step.uses -cne 'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1' -or
        $step.with.Count -ne 2 -or $step.with.ref -cne '${{ github.sha }}' -or
        $step.with['persist-credentials'] -isnot [bool] -or $step.with['persist-credentials']) {
        throw 'Expected full checkouts of the dispatched commit without persisted credentials.'
    }
}
$reportInputs = '/scripts/', '/installer/release.yaml', '/installer/toolchains.yaml'
if ($verifyCheckout.uses -cne $checkout.uses -or $verifyCheckout.with.Count -ne 4 -or
    $verifyCheckout.with.ref -cne '${{ github.sha }}' -or $verifyCheckout.with.'persist-credentials' -ne $false -or
    $verifyCheckout.with.'sparse-checkout-cone-mode' -ne $false -or
    (Compare-Object $reportInputs ($verifyCheckout.with.'sparse-checkout'.TrimEnd() -split '\r?\n') -CaseSensitive)) {
    throw 'Expected a pinned checkout of only the release scripts and metadata for verification.'
}
foreach ($step in $job.steps + $installers.steps + $verify.steps + $draft.steps) {
    if ($step['continue-on-error'] -or ($step -ne $share -and $step['if'])) {
        throw "Unexpected optional release step $($step.name)."
    }
}
if ($workflow.env.DEVCPP_BUILD_SHA -cne '${{ github.sha }}' -or
    $workflow.env.GIT_CONFIG_COUNT -cne '1' -or $workflow.env.GIT_CONFIG_KEY_0 -cne 'core.autocrlf' -or
    $workflow.env.GIT_CONFIG_VALUE_0 -cne 'true' -or $job.steps.Count -ne 3 -or
    $compile.shell -cne 'pwsh' -or $compile.run -cne './scripts/Invoke-DelphiRelease.ps1') {
    throw 'Expected one Delphi build and consistent source bytes and versions on both runners.'
}

$releasePath = 'build/delphi/Win32/Release'
$files = foreach ($app in 'devcpp', 'Packman') {
    foreach ($ext in 'exe', 'map', 'build.json') { "$releasePath/$app.$ext" }
}
$paths = $share.with.path.TrimEnd() -split '\r?\n'
if ($share.if -cne 'inputs.build_installers' -or $share.id -cne 'share' -or
    $share.uses -cne 'actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9' -or
    $share.with.Count -ne 4 -or $share.with.name -cne 'delphi-win32-${{ github.sha }}-${{ github.run_attempt }}' -or
    $share.with.'retention-days' -ne 1 -or $share.with.'if-no-files-found' -cne 'error' -or
    (Compare-Object $files $paths -CaseSensitive) -or
    $job.outputs.artifact_id -cne '${{ steps.share.outputs.artifact-id }}') {
    throw 'Only the six Delphi files may be shared for one day when packaging is enabled.'
}
if ($download.uses -cne 'actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333' -or
    $download.with.Count -ne 4 -or $download.with.path -cne $releasePath -or
    $download.with.'artifact-ids' -cne '${{ needs.compile.outputs.artifact_id || ''missing'' }}' -or
    $download.with.'merge-multiple' -ne $true -or $download.with.'digest-mismatch' -cne 'error') {
    throw 'Expected a digest-checked download by artifact ID from this run into the release directory.'
}

$release = Get-ReleaseMetadata
$available = Get-InstallerOptions $release | Where-Object { $_.Format -eq 'nsis' -and $_.Status -eq 'Available' }
$matrix = $installers.strategy.matrix
$packageCommand = @'
./scripts/Build-Installer.ps1 -Variant $env:VARIANT
if ($LASTEXITCODE) { throw 'Installer build failed.' }
. ./scripts/Import-BuildModules.ps1
$layout = Get-InstallerLayout (Get-ReleaseMetadata) -Variant $env:VARIANT
"installer=build/installers/$($layout.FileName)" >> $env:GITHUB_OUTPUT
'@
if ($installers.needs -cne 'compile' -or $installers.if -cne "inputs.build_installers && needs.compile.result == 'success'" -or
    $installers.'runs-on' -cne 'windows-2022' -or $installers['permissions'] -or $installers['environment'] -or
    $installers['continue-on-error'] -or $installers.strategy.'fail-fast' -ne $false -or
    $matrix.Count -ne 1 -or $matrix.variant.Count -ne 6 -or (Compare-Object $available.Variant $matrix.variant -CaseSensitive) -or
    $installers.steps.Count -ne 5 -or $dependencies.shell -cne 'pwsh' -or
    $dependencies.run -cne './scripts/Install-DistributionDependencies.ps1 -UseParserArchive' -or
    $package.shell -cne 'pwsh' -or $package.env.VARIANT -cne '${{ matrix.variant }}' -or
    $package.id -cne 'package' -or ($package.run.Trim() -replace '\r') -cne ($packageCommand -replace '\r')) {
    throw 'Expected one hosted release packaging job per available NSIS kit after successful opt-in compilation.'
}
foreach ($step in $uploadKit, $uploadReport) {
    if ($step.uses -cne $share.uses -or $step.with.'retention-days' -ne 1 -or $step.with.'if-no-files-found' -cne 'error') {
        throw 'Expected pinned one-day release artifacts with required files.'
    }
}
$kitPath = '${{ steps.package.outputs.installer }}'
if ($uploadKit.with.Count -ne 5 -or $uploadKit.with.'compression-level' -ne 0 -or
    $uploadKit.with.name -cne 'nsis-${{ needs.compile.outputs.artifact_id }}-${{ matrix.variant }}' -or
    ($uploadKit.with.path.TrimEnd() -replace '\r') -cne "$kitPath`n$kitPath.sha256") {
    throw 'Expected only the selected installer and checksum in each artifact.'
}
$success = "needs.compile.result == 'success' && needs.installers.result == 'success'"
if (($verify.needs -join ',') -cne 'compile,installers' -or
    $verify.if -cne "inputs.build_installers && !inputs.create_draft && $success" -or
    $verify.'runs-on' -cne 'ubuntu-24.04' -or $verify['permissions'] -or $verify['environment'] -or
    $verify['continue-on-error'] -or $verify.steps.Count -ne 5 -or
    $parser.shell -cne 'pwsh' -or $parser.run -cne $dependencies.run -or
    $collect.uses -cne $download.uses -or $collect.with.Count -ne 4 -or
    $collect.with.pattern -cne 'nsis-${{ needs.compile.outputs.artifact_id }}-*' -or
    $collect.with.path -cne 'build/nsis-artifacts' -or $collect.with.'merge-multiple' -ne $false -or
    $collect.with.'digest-mismatch' -cne 'error') {
    throw 'Expected separate, digest-checked kits from one successful, opt-in Delphi build.'
}
$reportCommand = @'
./scripts/New-ReleaseManifest.ps1 -DelphiArtifactId $env:DELPHI_ARTIFACT_ID -SummaryPath $env:GITHUB_STEP_SUMMARY
$digest = (Get-FileHash -LiteralPath ./build/release-report/release-manifest.json -Algorithm SHA256).Hash
"manifest_sha256=$digest" >> $env:GITHUB_OUTPUT
'@
if ($report.shell -cne 'pwsh' -or $report.env.DELPHI_ARTIFACT_ID -cne '${{ needs.compile.outputs.artifact_id }}' -or
    $report.id -cne 'report' -or ($report.run.Trim() -replace '\r') -cne ($reportCommand -replace '\r') -or
    $uploadReport.with.Count -ne 4 -or $uploadReport.with.name -cne 'release-manifest-${{ github.sha }}-${{ github.run_attempt }}' -or
    ($uploadReport.with.path.TrimEnd() -replace '\r') -cne "build/release-report/release-manifest.json`nbuild/release-report/SHA256SUMS.txt") {
    throw 'Expected only the verified inventory and checksums in the final report artifact.'
}
Write-Host '[OK] Protected Delphi build, six hosted NSIS kits, separate one-day artifacts and gated release report.'
$create = $draft.steps[-1]
if (($draft.needs -join ',') -cne 'compile,installers' -or
    $draft.if -cne "inputs.build_installers && inputs.create_draft && $success" -or
    $draft.'runs-on' -cne 'ubuntu-24.04' -or $draft['continue-on-error'] -or
    $draft.permissions.Count -ne 1 -or $draft.permissions.contents -cne 'write' -or
    $draft.steps.Count -ne 6 -or $create.shell -cne 'pwsh' -or
    $create.env.GH_TOKEN -cne '${{ github.token }}' -or $create.env.DELPHI_ARTIFACT_ID -cne $report.env.DELPHI_ARTIFACT_ID -or
    $create.env.MANIFEST_SHA256 -cne '${{ steps.report.outputs.manifest_sha256 }}' -or
    $create.run -cne './scripts/Invoke-DraftRelease.ps1') {
    throw 'Only the opt-in draft job may write a GitHub Release after successful packaging.'
}
# Changing either path must not bypass verification or collect the kits twice.
for ($i = 0; $i -lt $verify.steps.Count; $i++) {
    if ((ConvertTo-Json $draft.steps[$i] -Depth 8) -cne (ConvertTo-Json $verify.steps[$i] -Depth 8)) {
        throw "Draft verification differs from the read-only workflow at step $i."
    }
}
Write-Host '[OK] Mutually exclusive verification and draft jobs use identical checks and a single kit download.'
if (!$IsWindows) { return }

$temp = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())
$name = 'DevCpp workflow ' + [guid]::NewGuid().ToString('N')
$root = (New-Item -ItemType Directory -Path (Join-Path $temp $name)).FullName
$context = @{
    GITHUB_ACTIONS = 'true'
    GITHUB_EVENT_NAME = 'workflow_dispatch'
    GITHUB_WORKFLOW_REF = 'matei-dragu/Dev-Cpp/.github/workflows/release-delphi.yml@refs/heads/master'
    GITHUB_REF = 'refs/heads/master'
    GITHUB_REF_PROTECTED = 'true'
    RUNNER_ENVIRONMENT = 'self-hosted'
    GITHUB_SHA = '0123456789abcdef0123456789abcdef01234567'
    DEVCPP_BUILD_SHA = '0123456789abcdef0123456789abcdef01234567'
    GITHUB_STEP_SUMMARY = "$root/summary.md"
}
$previous = @{}
$previousExit = Get-Variable -Name LASTEXITCODE -Scope Global -ErrorAction Ignore -ValueOnly

# Intercept only the two read-only checkout queries from the fixture script.
function Invoke-FixtureGit {
    $global:LASTEXITCODE = 0
    if ($args[0] -cne '-C' -or $args[1] -ne $root) { throw 'Unexpected checkout.' }
    switch ($args[2]) {
        'rev-parse' {
            if ($case -eq 'wrong-head') { return 'a' * 40 }
            return $context.GITHUB_SHA
        }
        'status' {
            if ($case -eq 'dirty' -or ($case -eq 'changed' -and (Test-Path -LiteralPath "$root/build"))) {
                ' M Source/main.pas'
            }
        }
        default { throw 'Unexpected Git command.' }
    }
}
Set-Alias -Name git -Value Invoke-FixtureGit -Scope Local

function Test-Run([string]$Case, [string]$Failure, [string]$Expected = 'ready,parser,All') {
    $trace = "$root/$Case.log"
    Set-Content -LiteralPath "$root/case.txt" -Value $Case
    $message = ''
    try { & "$root/scripts/Invoke-DelphiRelease.ps1" 6>$null }
    catch { $message = $_.Exception.Message }
    $calls = if (Test-Path -LiteralPath $trace) { (Get-Content -LiteralPath $trace) -join ',' } else { '' }
    if ($calls -cne $Expected -or ($Failure -and !$message.Contains($Failure)) -or (!$Failure -and $message)) {
        throw "Unexpected result for $Case ($calls). $message"
    }
    if ($Failure -and (Test-Path -LiteralPath $context.GITHUB_STEP_SUMMARY)) {
        throw "Failed case $Case wrote a success report."
    }
    if (Test-Path -LiteralPath "$root/build") {
        # Keep previous samples for diagnosis until the whole fixture is cleaned up.
        Rename-Item -LiteralPath "$root/build" -NewName "outputs-$Case"
    }
}

function Test-InstallerTransfer {
    # Model a full checkout at a different path. Only the six files selected
    # by the workflow travel from the completed build to the hosted runner.
    $hosted = "$root/hosted"
    $destination = "$hosted/$($download.with.path)"
    $null = [IO.Directory]::CreateDirectory($destination)
    foreach ($item in 'Source', 'Lang', 'installer', 'devcpp.ico', 'devcpp.exe.manifest') {
        Copy-Item -LiteralPath "$root/$item" -Destination $hosted -Recurse
    }
    $null = [IO.Directory]::CreateDirectory("$hosted/scripts")
    Copy-Item -LiteralPath "$root/scripts/DelphiBuild.psm1", "$root/scripts/ReleaseMetadata.psm1" -Destination "$hosted/scripts"
    $published = "$root/outputs-success/delphi/Win32/Release"
    foreach ($path in $paths) {
        Copy-Item -LiteralPath "$published/$(Split-Path -Leaf $path)" -Destination $destination
    }
    Import-Module "$hosted/scripts/DelphiBuild.psm1" -Scope Local
    Import-Module "$hosted/scripts/ReleaseMetadata.psm1" -Scope Local
    $metadata = Get-ReleaseMetadata -Commit $env:DEVCPP_BUILD_SHA
    $verified = Get-ApplicationRelease $metadata 6>$null
    if ($verified -cne [IO.Path]::GetFullPath($destination)) { throw 'Verified the wrong checkout.' }
    foreach ($variant in $matrix.variant) {
        $layout = Get-InstallerLayout $release -Variant $variant
        foreach ($file in $layout.Applications) {
            if (!(Test-Path -LiteralPath "$verified/$file" -PathType Leaf)) {
                throw "Missing $file for $variant."
            }
        }
    }

    # Exercise the same receipt check used by Build-Installer before NSIS.
    function Assert-TransferFailure([string]$Expected) {
        $message = ''
        try { $null = Get-ApplicationRelease $metadata 6>$null }
        catch { $message = $_.Exception.Message }
        if (!$message.Contains($Expected)) { throw "Expected '$Expected' after transfer. $message" }
    }
    Rename-Item -LiteralPath "$verified/Packman.build.json" -NewName 'withheld.json'
    Assert-TransferFailure 'Packman.build.json'
    Rename-Item -LiteralPath "$verified/withheld.json" -NewName 'Packman.build.json'

    Add-Content -LiteralPath "$verified/devcpp.exe" -Value 'changed after transfer'
    Assert-TransferFailure 'devcpp.exe has changed'
    Copy-Item -LiteralPath "$published/devcpp.exe" -Destination $verified -Force

    Add-Content -LiteralPath "$hosted/Source/main.pas" -Value 'different source'
    Assert-TransferFailure 'Stale devcpp build'
    Write-Host '[OK] Separate checkout accepted both applications for all six kits and rejected missing, altered and stale inputs.'
}

try {
    foreach ($key in $context.Keys) {
        $previous[$key] = [Environment]::GetEnvironmentVariable($key)
        [Environment]::SetEnvironmentVariable($key, $context[$key])
    }
    foreach ($dir in 'scripts', 'Source', 'Lang', 'installer') {
        $null = New-Item -ItemType Directory -Path "$root/$dir"
    }
    foreach ($file in 'devcpp.ico', 'devcpp.exe.manifest', 'Lang/English.lng', 'installer/release.yaml', 'Source/main.pas') {
        Set-Content -LiteralPath "$root/$file" -Value 'fixture'
    }
    Copy-Item -LiteralPath "$scripts/Invoke-DelphiRelease.ps1", "$scripts/DelphiBuild.psm1" -Destination "$root/scripts"
    @'
Add-Content -LiteralPath $trace -Value 'ready'
if ($case -eq 'not-ready') { exit 1 }
exit 0
'@ | Set-Content -LiteralPath "$root/scripts/Test-ReleaseReadiness.ps1"
    @'
function Import-DistributionYamlParser([switch]$UseArchive, [switch]$Offline) {
    if (!$UseArchive) { throw 'Expected the pinned archive.' }
    if (!$env:GITHUB_ACTIONS -and !$Offline) { throw 'Local export must use the cached parser.' }
    $case = Get-Content -LiteralPath "$PSScriptRoot/../case.txt"
    Add-Content -LiteralPath "$PSScriptRoot/../$case.log" -Value 'parser'
    if ($case -eq 'parser') { throw 'Parser failed.' }
}
'@ | Set-Content -LiteralPath "$root/scripts/DistributionYaml.psm1"
    @'
function Get-ReleaseMetadata([string]$Commit) {
    @{ Name='Example'; Version='7.0.0-dev+g' + $Commit.Substring(0,7); PackmanVersion='3.1.2'
       FileVersion='7.0.0.0'; PackmanFileVersion='3.1.2.0' }
}
# Read fixture version strings from the inert header instead of a PE resource.
function Assert-ReleaseBinary($Path, $Name, $FileVersion, $ProductVersion) {
    $version = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($Path), 0, 60).TrimEnd([char]0)
    if ($version -cne "$Name|$FileVersion|$ProductVersion") { throw 'Wrong fixture version.' }
}
'@ | Set-Content -LiteralPath "$root/scripts/ReleaseMetadata.psm1"
    @'
param([string]$Project, [string]$TransferDirectory)
Add-Content -LiteralPath $trace -Value $Project
if ($case -eq 'compile') { exit 1 }
Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local
Import-Module "$PSScriptRoot/DelphiBuild.psm1" -Scope Local
$output = if ($TransferDirectory) { $TransferDirectory } else { "$PSScriptRoot/../build/delphi/Win32/Release" }
$null = [IO.Directory]::CreateDirectory($output)
$source = Get-DelphiSourceHash (Get-ReleaseMetadata -Commit $env:DEVCPP_BUILD_SHA)
foreach ($app in 'devcpp','Packman') {
    # Synthetic version text and the offsets inspected by Assert-DelphiOutput.
    # There is no runnable code.
    $header = [byte[]]::new(70)
    $version = if ($app -eq 'devcpp') { 'Example|7.0.0.0|7.0.0-dev+g0123456' } else { 'Packman|3.1.2.0|3.1.2' }
    if ($case -eq 'version' -and $app -eq 'Packman') { $version = 'old' }
    [Text.Encoding]::ASCII.GetBytes($version).CopyTo($header, 0)
    $header[60] = 64
    $header[64] = 0x50
    $header[65] = 0x45
    $header[68] = 0x4c
    $header[69] = 1
    if ($case -eq 'cpu' -and $app -eq 'Packman') { $header[68] = 0 }
    [IO.File]::WriteAllBytes("$output/$app.exe", $header)
    "$app.res", 'Program entry point at 0000' | Set-Content -LiteralPath "$output/$app.map"
    if ($case -eq 'missing' -and $app -eq 'Packman') { continue }
    if ($case -eq 'stale' -and $app -eq 'Packman') { $source = 'old' }
    @{
        source = $source
        exe = (Get-FileHash -LiteralPath "$output/$app.exe").Hash
        map = (Get-FileHash -LiteralPath "$output/$app.map").Hash
    } | ConvertTo-Json | Set-Content -LiteralPath "$output/$app.build.json"
}
if ($case -eq 'exe') { Add-Content -LiteralPath "$output/devcpp.exe" -Value 'modified' }
if ($case -eq 'map') { Add-Content -LiteralPath "$output/Packman.map" -Value 'modified' }
if ($case -eq 'extra') { Set-Content -LiteralPath "$output/unrelated.txt" -Value 'do not export' }
exit 0
'@ | Set-Content -LiteralPath "$root/scripts/Build-Delphi.ps1"

    $rejected = @{
        GITHUB_EVENT_NAME = 'pull_request'
        GITHUB_REF_PROTECTED = 'false'
        GITHUB_REF = 'refs/heads/other'
        GITHUB_WORKFLOW_REF = 'other/Dev-Cpp/.github/workflows/release-delphi.yml@refs/heads/master'
        RUNNER_ENVIRONMENT = 'github-hosted'
    }
    foreach ($key in $rejected.Keys) {
        [Environment]::SetEnvironmentVariable($key, $rejected[$key])
        Test-Run $key 'Expected the manual' ''
        [Environment]::SetEnvironmentVariable($key, $context[$key])
    }
    $env:DEVCPP_BUILD_SHA = 'bad'
    Test-Run 'wrong-sha' 'full dispatched commit' ''
    $env:DEVCPP_BUILD_SHA = $context.DEVCPP_BUILD_SHA
    Test-Run 'wrong-head' 'Checkout differs' ''
    Test-Run 'dirty' 'clean release checkout' ''
    $null = New-Item -ItemType Directory -Path "$root/build"
    Test-Run 'leftover' 'fresh workspace' ''
    Test-Run 'not-ready' 'readiness failed' 'ready'
    Test-Run 'parser' 'Parser failed.' 'ready,parser'
    Test-Run 'compile' 'release build failed'
    Test-Run 'changed' 'clean release checkout'
    Test-Run 'missing' 'Packman.build.json'
    Test-Run 'stale' 'Stale Packman build'
    Test-Run 'version' 'Wrong fixture version'
    Test-Run 'cpu' 'Win32 x86 executable'
    Test-Run 'exe' 'devcpp.exe has changed'
    Test-Run 'map' 'Packman.map has changed'
    Test-Run 'success' ''
    $report = Get-Content -LiteralPath $context.GITHUB_STEP_SUMMARY -Raw
    if (!$report.Contains($context.GITHUB_SHA) -or $report.Contains($root)) {
        throw 'Expected the full commit without local paths.'
    }
    foreach ($app in 'devcpp', 'Packman') {
        $expected = if ($app -eq 'devcpp') { '7.0.0-dev+g0123456' } else { '3.1.2' }
        $hash = (Get-FileHash -LiteralPath "$root/outputs-success/delphi/Win32/Release/$app.exe").Hash
        if (!$report.Contains("| $app.exe | $expected | 70 | $hash |")) { throw "Invalid summary for $app." }
    }
    Write-Host '[OK] One combined Delphi build, checkout and readiness gates, output integrity and success report.'
    Test-InstallerTransfer
    & "$PSScriptRoot/Test-DelphiExport.ps1" -FixtureRoot $root -ApprovedCommit $context.GITHUB_SHA
} finally {
    $global:LASTEXITCODE = $previousExit
    foreach ($key in $previous.Keys) {
        # SetEnvironmentVariable can coerce a missing value to an empty string.
        if ($null -eq $previous[$key]) { Remove-Item -LiteralPath "Env:$key" -ErrorAction Ignore }
        else { [Environment]::SetEnvironmentVariable($key, $previous[$key]) }
    }
    $folder = Get-Item -LiteralPath $root
    if ($folder.Parent.FullName -ne $temp -or $folder.Name -cne $name -or $folder.LinkType) {
        throw "Unexpected fixture directory $root."
    }
    Remove-Item -LiteralPath $folder.FullName -Recurse -Force
}
