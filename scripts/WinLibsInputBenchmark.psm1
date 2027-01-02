#requires -Version 7.0
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

function Get-WinLibsInputTrials([ValidateSet(1,3)][int]$Rounds) {
    $variants = 'winlibs-no-fonts','winlibs-fonts'
    $modes = 'stage','reuse'
    for ($round = 1; $round -le $Rounds; $round++) {
        foreach ($variant in $variants) {
            foreach ($mode in $modes) {
                @{ variant = $variant; mode = $mode; scenario = 'CleanInstall'; round = $round }
            }
        }
        [array]::Reverse($variants)
        [array]::Reverse($modes)
    }
    # Validate the new input path on both upgrade jobs outside the measured pairs.
    foreach ($variant in $variants) {
        @{ variant = $variant; mode = 'reuse'; scenario = 'UpgradeRepair'; round = 1 }
    }
}

function New-WinLibsInputBenchmark([ValidateSet(1,3)][int]$Rounds) {
    if ($env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or
        !$IsWindows -or !$env:GITHUB_OUTPUT -or $env:DEVCPP_BUILD_SHA -cnotmatch '\A[0-9a-f]{40}\z') {
        throw 'Preparing WinLibs benchmark inputs requires a manual GitHub-hosted Windows run.'
    }
    . "$PSScriptRoot/Import-BuildModules.ps1"
    Import-Module "$PSScriptRoot/WinLibsPreparedInputs.psm1" -Scope Local
    $build = Join-Path (Split-Path -Parent $PSScriptRoot) 'build'
    $release = Get-ReleaseMetadata
    $layout = Get-InstallerLayout $release 'winlibs-no-fonts'
    $manifest = Invoke-ToolchainStaging -Release $release -Variant $layout.Kit.Id -PassThru
    $stage = (New-Item -ItemType Directory -Path (Join-Path $build ('.inputs-' + [IO.Path]::GetRandomFileName()))).FullName
    try {
        $null = [IO.Directory]::CreateDirectory("$stage/installer")
        [IO.File]::Copy("$PSScriptRoot/../installer/ToolchainScan.c", "$stage/installer/ToolchainScan.c")
        # Use the normal release path right up to the NSIS invocation. The
        # compiler files and generated includes are shared across font variants.
        $plan = Get-InstallerCompilerPlan $stage $layout $manifest
        $digest = Write-WinLibsPreparedInputs $stage $plan "$build/staging/winlibs-no-fonts/manifest.json" `
            "$build/winlibs-inputs.zip" $env:DEVCPP_BUILD_SHA
        $matrix = @{ include = @(Get-WinLibsInputTrials $Rounds) } | ConvertTo-Json -Depth 4 -Compress
        "sha256=$digest", "matrix=$matrix" | Add-Content -LiteralPath $env:GITHUB_OUTPUT -Encoding utf8
    } finally { Remove-BuildStage $stage $build }
}

function Get-JobSeconds($Job) {
    if ($Job.status -cne 'completed' -or $Job.conclusion -cne 'success' -or !$Job.started_at -or !$Job.completed_at) {
        throw "Missing or unsuccessful job '$($Job.name)'."
    }
    $duration = ([datetimeoffset]$Job.completed_at - [datetimeoffset]$Job.started_at).TotalSeconds
    if ($duration -le 0) { throw "Invalid duration for '$($Job.name)'." }
    $duration
}

function Format-WinLibsInputReport([object[]]$Jobs, [ValidateSet(1,3)][int]$Rounds) {
    $expected = @(Get-WinLibsInputTrials $Rounds)
    $samples = @{}
    $misses = @()
    foreach ($trial in $expected) {
        $name = "$($trial.variant) / $($trial.scenario) / $($trial.mode) / $($trial.round)"
        $matchesForTrial = @($Jobs | Where-Object name -CEQ $name)
        if ($matchesForTrial.Count -ne 1) { throw "Missing or repeated job '$name'." }
        $job = $matchesForTrial[0]
        $samples[$name] = Get-JobSeconds $job
        $checks = @($job.steps | Where-Object { $_.name -cin 'Test verified WinLibs inputs','Test fully staged WinLibs inputs' -and
            $_.conclusion -ceq 'success' })
        if ($checks.Count -ne 1) { throw "Missing or ambiguous input path for '$name'." }
        $hit = $checks[0].name -ceq 'Test verified WinLibs inputs'
        if ($trial.mode -ceq 'reuse' -and !$hit) { $misses += $name }
        if ($trial.mode -ceq 'stage' -and $hit) { throw "Baseline reused inputs for '$name'." }
    }
    $seed = @($Jobs | Where-Object name -CEQ 'Prepare verified WinLibs inputs')
    if ($seed.Count -ne 1) { throw 'Missing or repeated preparation job.' }
    $seedTime = Get-JobSeconds $seed[0]
    '## WinLibs clean install with prepared inputs'
    ''
    "Shared preparation and cache save took **$seedTime s** once, outside the timed jobs."
    'Each job includes runner setup, checkout, cache transfer, packaging, tests and cleanup. Queue time is excluded.'
    ''
    if ($misses.Count) {
        'Full staging fallback ran. No reuse comparison or target claim is valid.'
        foreach ($name in $misses) { "- $name" }
        return
    }
    'Both prepared-input upgrade and repair jobs passed.'
    ''
    '| Kit | Round | Full staging (s) | Reuse (s) | Reuse minus staging (s) |'
    '| --- | --- | ---: | ---: | ---: |'
    $qualifies = $true
    foreach ($variant in 'winlibs-no-fonts','winlibs-fonts') {
        $base, $reuse, $delta = @(), @(), @()
        foreach ($round in 1..$Rounds) {
            $a = $samples["$variant / CleanInstall / stage / $round"]
            $b = $samples["$variant / CleanInstall / reuse / $round"]
            $base += $a
            $reuse += $b
            $delta += ($b - $a)
            "| $variant | $round | $a | $b | $($b - $a) |"
        }
        if ($Rounds -eq 3) {
            $a = @($base | Sort-Object)[1]
            $b = @($reuse | Sort-Object)[1]
            $d = @($delta | Sort-Object)[1]
            "| $variant | **Median** | $a | $b | $d |"
            if ($b -ge 60 -or $d -ge 0) { $qualifies = $false }
        }
    }
    ''
    if ($Rounds -eq 1) { 'One-round smoke test only. No performance verdict.' }
    elseif ($qualifies) { 'Both kits improved on paired medians and had a median reuse job under 60 seconds.' }
    else { 'The two kits did not both meet the paired improvement and under-60-second targets.' }
}

Export-ModuleMember -Function New-WinLibsInputBenchmark, Format-WinLibsInputReport
