#requires -Version 7.0
# Exercise the manual workflow offline. No installed Delphi tools are used.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$scripts = Split-Path -Parent $PSScriptRoot
Import-Module "$scripts/DistributionYaml.psm1" -Scope Local
$workflow = Read-DistributionYaml -Path "$scripts/../.github/workflows/release-readiness.yml" -Offline
$job = $workflow.jobs.readiness
$gate = "github.event_name == 'workflow_dispatch' && github.repository == 'matei-dragu/Dev-Cpp' && " +
    "github.ref == 'refs/heads/master' && github.ref_protected && vars.DEVCPP_RELEASE_READINESS == 'true'"
if ($workflow.on.Count -ne 1 -or !$workflow.on.Contains('workflow_dispatch') -or
    $null -ne $workflow.on.workflow_dispatch -or $workflow.jobs.Count -ne 1 -or
    $workflow.permissions.Count -ne 1 -or $workflow.permissions.contents -cne 'read' -or
    $job.if -cne $gate -or $job.environment -cne 'delphi-release' -or
    ($job.'runs-on' -join ',') -cne 'self-hosted,Windows,X64,devcpp-delphi' -or
    $job['permissions'] -or $job['continue-on-error'] -or $job.'timeout-minutes' -ne 5) {
    throw 'Release readiness must be opt-in, manual and restricted to the protected release branch and runner.'
}
$checkout, $check = $job.steps
if ($job.steps.Count -ne 2 -or $checkout.uses -cne 'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1' -or
    $checkout.with.Count -ne 2 -or $checkout.with.ref -cne '${{ github.sha }}' -or
    $checkout.with['persist-credentials'] -isnot [bool] -or $checkout.with['persist-credentials'] -or
    $check.shell -cne 'pwsh' -or $check.run -cne './scripts/Test-ReleaseReadiness.ps1' -or
    $check['if'] -or $check['continue-on-error']) {
    throw 'Only check out the dispatched commit and run the read-only preflight.'
}
Write-Host '[OK] Manual release workflow, protected ref, dedicated runner and read-only checkout.'

if (!$IsWindows) { return }
$temp = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())
$name = 'DevCpp preflight ' + [guid]::NewGuid().ToString('N')
$root = (New-Item -ItemType Directory -Path (Join-Path $temp $name)).FullName
$tools = @{ BdsRoot = "$root/RAD Studio"; BdsCommonDir = "$root/Shared" }
$preflight = "$root/scripts/Test-ReleaseReadiness.ps1"
$dependencies = "$root/scripts/Install-Dependencies.ps1"

function Set-Fixture([string]$Relative, [string]$Value) {
    $path = Join-Path $root $Relative
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllText($path, $Value)
}

function Get-FixtureState {
    Get-ChildItem -LiteralPath $root -File -Recurse -Force | Sort-Object FullName | ForEach-Object {
        "$($_.FullName) $($_.LastWriteTimeUtc.Ticks) $((Get-FileHash -LiteralPath $_.FullName).Hash)"
    }
}

function Assert-Readiness([string]$Expected, [switch]$Failure) {
    $before = Get-FixtureState
    $messages = [Collections.Generic.List[string]]::new()
    $failed = $false
    try {
        & $preflight @tools 3>&1 6>&1 | ForEach-Object { $messages.Add([string]$_) }
    } catch {
        $failed = $true
        $messages.Add($_.Exception.Message)
    }
    if ($failed -ne $Failure.IsPresent -or !($messages -join ' ').Contains($Expected)) {
        throw "Unexpected preflight result for '$Expected'. $messages"
    }
    if (Compare-Object $before (Get-FixtureState)) { throw "Preflight changed files for '$Expected'." }
}

try {
    $null = New-Item -ItemType Directory -Path "$root/scripts"
    Copy-Item -LiteralPath "$scripts/Test-ReleaseReadiness.ps1", "$scripts/Install-Dependencies.ps1" -Destination "$root/scripts"
    # Text placeholders only. The preflight must never try to execute a tool.
    foreach ($tool in 'bds.exe', 'dcc32.exe', 'brcc32.exe') {
        Set-Fixture "RAD Studio/bin/$tool" 'inert fixture'
    }
    $project = '<Project><Custom_Styles>Style|VCLSTYLE|$(BDSCOMMONDIR)\Styles\{0}.vsf</Custom_Styles></Project>'
    foreach ($app in 'devcpp', 'Tools/Packman/Packman') {
        $style = if ($app -eq 'devcpp') { 'Light' } else { 'Calypso' }
        Set-Fixture "Source/$app.dproj" ($project -f $style)
        Set-Fixture "Source/$app.dpr" 'fixture'
        Set-Fixture "Shared/Styles/$style.vsf" 'VCL_STYLE fixture'
    }
    foreach ($rc in 'DefaultFiles', 'DevCppVersion', 'VCL/vcl-styles-utils/Common/AwesomeFont',
        'Tools/Packman/PackmanVersion', 'Tools/Packman/PackmanIcons') {
        Set-Fixture "Source/$rc.rc" '1 VERSIONINFO'
    }
    Set-Fixture 'Source/Icons.rc' '1 ICON "test icon.ico"'
    Set-Fixture 'Source/test icon.ico' 'fixture'
    Assert-Readiness '2 VCL styles and 6 resource scripts'
    $account = @{}
    foreach ($key in 'BDS','BDSCOMMONDIR','APPDATA','LOCALAPPDATA','TEMP') {
        $account[$key] = [Environment]::GetEnvironmentVariable($key)
    }
    & "$PSScriptRoot/Test-DelphiRunnerFixtures.ps1" -FixtureRoot $root @tools
    foreach ($key in $account.Keys) {
        if ($account[$key] -cne [Environment]::GetEnvironmentVariable($key)) { throw "Runner fixtures changed $key." }
    }
    & $dependencies @tools -Project All -CheckOnly 3>$null 6>$null
    if ($LASTEXITCODE -ne 1) { throw 'The normal resource check must still require compiled resources.' }
    foreach ($option in 'CheckOnly', 'AcceptLicenses') {
        $conflict = @{ $option = $true }
        try {
            & $dependencies @tools -CheckInputsOnly @conflict
            throw "Allowed conflicting switch $option."
        } catch {
            if (!$_.Exception.Message.Contains('Use -CheckInputsOnly separately')) { throw }
        }
    }
    foreach ($tool in 'bds.exe', 'dcc32.exe', 'brcc32.exe') {
        Set-Fixture "RAD Studio/bin/$tool" ''
        Assert-Readiness "Missing or empty build input $tool" -Failure
        Set-Fixture "RAD Studio/bin/$tool" 'inert fixture'
    }
    Set-Fixture 'Shared/Styles/Calypso.vsf' 'invalid style header'
    Assert-Readiness 'Missing or invalid Calypso.vsf' -Failure
    Set-Fixture 'Shared/Styles/Calypso.vsf' 'VCL_STYLE fixture'
    Set-Fixture 'Source/Tools/Packman/Packman.dproj' '<Project><Custom_Styles/></Project>'
    Assert-Readiness 'Empty Custom_Styles' -Failure
    Set-Fixture 'Source/Tools/Packman/Packman.dproj' ($project -f 'Calypso')
    Set-Fixture 'Source/Tools/Packman/Packman.dpr' ''
    Assert-Readiness 'Packman.dpr' -Failure
    Set-Fixture 'Source/Tools/Packman/Packman.dpr' 'fixture'
    Set-Fixture 'Source/Icons.rc' '1 ICON "missing.ico"'
    Assert-Readiness 'missing.ico' -Failure
    Set-Fixture 'Source/Icons.rc' ''
    Assert-Readiness 'Icons.rc' -Failure
    Set-Fixture 'Source/Icons.rc' '1 ICON "test icon.ico"'

    # Exercise the workflow's argument-free invocation using only the fixture SDK.
    $previousRoot, $previousCommon = $env:BDS, $env:BDSCOMMONDIR
    try {
        $env:BDS = (Get-Item -LiteralPath $tools.BdsRoot).FullName
        $env:BDSCOMMONDIR = $tools.BdsCommonDir
        $tools = @{}
        Assert-Readiness '2 VCL styles and 6 resource scripts'
        $env:BDSCOMMONDIR = $null
        Set-Fixture 'RAD Studio/bin/rsvars.bat' "SET BDSCOMMONDIR=$root/Shared"
        Assert-Readiness 'Dev-C++ and Packman inputs are ready'
    } finally {
        $env:BDS = $previousRoot
        $env:BDSCOMMONDIR = $previousCommon
    }
    Write-Host '[OK] Fresh checkout, Delphi tools, both project styles, resource inputs and read-only failures.'
} finally {
    $folder = Get-Item -LiteralPath $root
    if ($folder.Parent.FullName -ne $temp -or $folder.Name -cne $name -or $folder.LinkType) {
        throw "Unexpected fixture directory $root."
    }
    Remove-Item -LiteralPath $folder.FullName -Recurse -Force
}
