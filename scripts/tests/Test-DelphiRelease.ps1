#requires -Version 7.0
# Offline checks for the manual build. Only the disposable fixture contains
# the entry point together with stand-ins for Git, the parser and AutoBuild.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$scripts = Split-Path -Parent $PSScriptRoot
Import-Module "$scripts/DistributionYaml.psm1" -Scope Local
$workflow = Read-DistributionYaml -Path "$scripts/../.github/workflows/release-delphi.yml" -Offline
$job = $workflow.jobs.compile
$gate = "github.event_name == 'workflow_dispatch' && github.repository == 'matei-dragu/Dev-Cpp' && " +
    "github.ref == 'refs/heads/master' && github.ref_protected && vars.DEVCPP_RELEASE_DELPHI == 'true'"
if ($workflow.on.Count -ne 1 -or !$workflow.on.Contains('workflow_dispatch') -or
    $null -ne $workflow.on.workflow_dispatch -or $workflow.jobs.Count -ne 1 -or
    $workflow.permissions.Count -ne 1 -or $workflow.permissions.contents -cne 'read' -or
    $workflow.concurrency.group -cne 'devcpp-delphi-release' -or $workflow.concurrency.'cancel-in-progress' -ne $false -or
    $job.if -cne $gate -or $job.environment -cne 'delphi-release' -or
    ($job.'runs-on' -join ',') -cne 'self-hosted,Windows,X64,devcpp-delphi' -or
    $job['permissions'] -or $job['continue-on-error'] -or $job.'timeout-minutes' -ne 25) {
    throw 'Expected manual, protected and independently opted-in Delphi compilation.'
}
$checkout, $compile = $job.steps
if ($job.steps.Count -ne 2 -or $checkout.uses -cne 'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1' -or
    $checkout.with.Count -ne 2 -or $checkout.with.ref -cne '${{ github.sha }}' -or
    $checkout.with['persist-credentials'] -isnot [bool] -or $checkout.with['persist-credentials'] -or
    $compile.shell -cne 'pwsh' -or $compile.run -cne './scripts/Invoke-DelphiRelease.ps1' -or
    $compile.env.DEVCPP_BUILD_SHA -cne '${{ github.sha }}' -or $compile['if'] -or $compile['continue-on-error']) {
    throw 'Check out and build the same commit once, without additional steps or uploads.'
}
Write-Host '[OK] Manual Delphi build workflow, restricted runner, pinned checkout and build SHA.'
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
function Import-DistributionYamlParser([switch]$UseArchive) {
    if (!$UseArchive) { throw 'Expected the pinned archive.' }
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
param([string]$Project)
Add-Content -LiteralPath $trace -Value $Project
if ($case -eq 'compile') { exit 1 }
Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local
Import-Module "$PSScriptRoot/DelphiBuild.psm1" -Scope Local
$output = "$PSScriptRoot/../build/delphi/Win32/Release"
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
