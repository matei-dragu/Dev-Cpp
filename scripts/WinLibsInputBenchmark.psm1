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

function New-WinLibsPreparedBundle {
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
        Write-WinLibsPreparedInputs $stage $plan "$build/staging/winlibs-no-fonts/manifest.json" `
            "$build/winlibs-inputs.zip" $env:DEVCPP_BUILD_SHA
    } finally { Remove-BuildStage $stage $build }
}

function New-WinLibsInputBenchmark([ValidateSet(1,3)][int]$Rounds) {
    $digest = New-WinLibsPreparedBundle
    $matrix = @{ include = @(Get-WinLibsInputTrials $Rounds) } | ConvertTo-Json -Depth 4 -Compress
    "sha256=$digest", "matrix=$matrix" | Add-Content -LiteralPath $env:GITHUB_OUTPUT -Encoding utf8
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

function Format-WinLibsReleaseReport([object[]]$Jobs, [ValidateSet(1,3)][int]$Rounds, [switch]$Streaming) {
    $variants = 'winlibs-no-fonts','winlibs-fonts'
    $modes = if ($Streaming) { 'baseline','stream','combined' } else { 'baseline','direct','parallel','prepared' }
    $prefix = if ($Streaming) { 'WinLibs stream' } else { 'WinLibs' }
    $producer = @($Jobs | Where-Object name -CEQ 'Prepare shared WinLibs release inputs')
    $fetch = @($Jobs | Where-Object name -CEQ 'Verify private Delphi draft')
    $trials = @($Jobs | Where-Object name -CLike "$prefix / *")
    if ((!$Streaming -and $producer.Count -ne 1) -or $fetch.Count -ne 1 -or
        $trials.Count -ne $Rounds * $variants.Count * $modes.Count) {
        throw 'Incomplete WinLibs release comparison.'
    }
    $seed = if ($Streaming) { 0 } else { Get-JobSeconds $producer[0] }
    $transfer = Get-JobSeconds $fetch[0]
    $windows = $seed
    $end = [datetimeoffset]$fetch[0].completed_at
    $samples = @{}
    $states = @{}
    $breakdown = [Collections.Generic.List[string]]::new()
    foreach ($variant in $variants) {
        foreach ($round in 1..$Rounds) {
            foreach ($mode in $modes) {
                $name = "$prefix / $variant / $mode / $round"
                $trial = @($trials | Where-Object name -CEQ $name)
                if ($trial.Count -ne 1) { throw "Missing or repeated job '$name'." }
                $job = $trial[0]
                $seconds = Get-JobSeconds $job
                $windows += $seconds
                if ([datetimeoffset]$job.completed_at -gt $end) { $end = [datetimeoffset]$job.completed_at }
                $passed = @($job.steps | Where-Object conclusion -CEQ 'success' | ForEach-Object name)
                $hit = 'Install pinned dependencies after compiler cache hit' -cin $passed
                $miss = 'Install pinned dependencies without compiler cache hit' -cin $passed
                if ($hit -eq $miss -or ($hit -and $mode -cnotin 'baseline','stream') -or
                    ('Restore shared WinLibs inputs' -cin $passed) -ne ($mode -ceq 'prepared') -or
                    'Build and inspect the WinLibs release installer' -cnotin $passed -or
                    'Save the trial installer and checksum' -cnotin $passed) {
                    throw "Unexpected input path or missing verification/upload for '$name'."
                }
                if ($mode -ceq 'baseline') { $states["$variant/$round"] = if ($hit) { 'hit' } else { 'miss' } }
                if ($Streaming) {
                    $combined = $mode -ceq 'combined'
                    if (('Import Delphi applications while downloading both compilers' -cin $passed) -ne $combined -or
                        ('Check out release inputs and Delphi receipt sources' -cin $passed) -ne $combined -or
                        ('Check out Dev-Cpp master' -cin $passed) -eq $combined -or
                        ('Verify and import both Win32 applications' -cin $passed) -eq $combined -or
                        'Confirm the approved source before running its scripts' -cnotin $passed) {
                        throw "Incorrect checkout or Delphi import for '$name'."
                    }
                    $cache = if ($combined) { 'direct' } elseif ($hit) { 'hit' } else { 'miss' }
                    if ($mode -ceq 'stream') { $states["$variant/$round/stream"] = $cache }
                    $build = @($job.steps | Where-Object name -CEQ 'Build and inspect the WinLibs release installer')
                    if ($build.Count -ne 1 -or !$build[0].started_at -or !$build[0].completed_at) {
                        throw "Incomplete build timing for '$name'."
                    }
                    $setup = ([datetimeoffset]$build[0].started_at - [datetimeoffset]$job.started_at).TotalSeconds
                    $finish = ([datetimeoffset]$job.completed_at - [datetimeoffset]$build[0].completed_at).TotalSeconds
                    $inspect = $seconds - $setup - $finish
                    if ($setup -lt 0 -or $finish -lt 0 -or $inspect -le 0) { throw "Invalid build timing for '$name'." }
                    $breakdown.Add("| $variant | $round | $mode | $cache | $setup | $inspect | $finish | $seconds |")
                }
                $samples["$variant/$round/$mode"] = $seconds
            }
        }
    }
    $elapsed = ($end - [datetimeoffset]$fetch[0].started_at).TotalSeconds
    '## WinLibs release comparison'
    ''
    "Elapsed from private fetch through the last trial **$elapsed s**. Fetch took $transfer s. Aggregate Windows job time was $windows s."
    if ($Streaming) { 'Each trial prepares its own inputs. Combined trials download both ZIPs during Delphi import.' }
    else { "Shared preparation including upload took **$seed s** once. Each prepared path below includes the entire cost." }
    'All job times include checkout, inspection, compiler tests and upload. Queue time is excluded from pairs.'
    ''
    '| Kit | Round | Baseline cache | Mode | Baseline (s) | Job (s) | With prep (s) | Change (s) |'
    '| --- | --- | --- | --- | ---: | ---: | ---: | ---: |'
    $mixed = @($states.Values | Sort-Object -Unique).Count -gt 1
    foreach ($mode in $modes[1..($modes.Count - 1)]) {
        $qualifies = $true
        foreach ($variant in $variants) {
            $base, $worker, $path, $delta = @(), @(), @(), @()
            foreach ($round in 1..$Rounds) {
                $key = "$variant/$round"
                $a = $samples["$key/baseline"]
                $b = $samples["$key/$mode"]
                $total = if ($mode -ceq 'prepared') { $seed + $b } else { $b }
                $base += $a
                $worker += $b
                $path += $total
                $delta += ($total - $a)
                "| $variant | $round | $($states[$key]) | $mode | $a | $b | $total | $($total - $a) |"
            }
            if ($Rounds -eq 3 -and !$mixed) {
                $a = @($base | Sort-Object)[1]
                $b = @($worker | Sort-Object)[1]
                $total = @($path | Sort-Object)[1]
                $change = @($delta | Sort-Object)[1]
                "| $variant | **Median** | $($states[$key]) | $mode | $a | $b | $total | $change |"
                if ($total -ge 60 -or $change -ge 0 -or $total -ge $a) { $qualifies = $false }
            }
        }
        if ($Rounds -eq 3 -and !$mixed) {
            $verdict = if ($qualifies) { 'Both kits improved and had medians below 60 s.' }
                       else { 'At least one kit missed the improvement or time target.' }
            "| **$mode** | $verdict | | | | | | |"
        }
    }
    ''
    if ($Rounds -eq 1) { 'One-round smoke test only. No performance verdict.' }
    elseif ($mixed) { 'Compiler cache hits and misses were mixed. Repeat with consistent caches before scoring.' }
    'Confirm the full six-kit workflow separately before changing release defaults.'
    if ($Streaming) {
        ''
        '| Kit | Round | Mode | Compiler cache | Setup (s) | Build and inspect (s) | Upload and cleanup (s) | Total (s) |'
        '| --- | --- | --- | --- | ---: | ---: | ---: | ---: |'
        $breakdown
    }
}

Export-ModuleMember -Function New-WinLibsPreparedBundle, New-WinLibsInputBenchmark, Format-WinLibsInputReport, Format-WinLibsReleaseReport
