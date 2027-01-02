#requires -Version 7.0
# Offline workflow contract and simulated GitHub jobs. No runner or installer.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$scripts = Split-Path -Parent $PSScriptRoot
Import-Module "$scripts/DistributionYaml.psm1" -Scope Local
Import-Module "$scripts/WinLibsInputBenchmark.psm1" -Scope Local
$workflow = Read-DistributionYaml -Path "$scripts/workflows/release-hybrid.yml" -Offline
$selector = $workflow.on.workflow_dispatch.inputs.winlibs_rounds
$release = $workflow.jobs.package
$producer = $workflow.jobs.prepare
$trials = $workflow.jobs.trials
$compare = $workflow.jobs.compare
$matrix = $trials.strategy.matrix
$steps = $trials.steps

function Assert-Rejected([scriptblock]$Action, [string]$Reason) {
    try { $null = & $Action }
    catch { if (!$_.Exception.Message.Contains($Reason)) { throw }; return }
    throw "Expected failure for '$Reason'."
}

if ($selector.type -cne 'choice' -or $selector.default -cne '0' -or ($selector.options -join ',') -cne '0,1,3' -or
    $producer.needs -cne 'fetch' -or $producer.if -cne ("(inputs.winlibs_rounds == '1' || inputs.winlibs_rounds == '3') && " +
        "needs.fetch.result == 'success' && needs.fetch.outputs.artifact_id != ''") -or
    ($trials.needs -join ',') -cne 'fetch,prepare' -or ($compare.needs -join ',') -cne 'prepare,trials' -or
    $trials['if'] -or $compare['if'] -or $trials.strategy.'fail-fast' -ne $false -or $trials.strategy.'max-parallel' -ne 8 -or
    $matrix.Count -ne 4 -or ($matrix.variant -join ',') -cne 'winlibs-no-fonts,winlibs-fonts' -or
    ($matrix.mode -join ',') -cne 'baseline,direct,parallel,prepared' -or ($matrix.toolchain -join ',') -cne 'winlibs' -or
    $matrix.round -cne '${{ fromJSON(inputs.winlibs_rounds == ''3'' && ''[1,2,3]'' || ''[1]'') }}' -or
    $producer.steps.Count -ne 6 -or $steps.Count -ne 11 -or $compare.steps.Count -ne 3) {
    throw 'Expected only explicitly requested one- or three-round comparisons.'
}
foreach ($job in $producer,$trials,$compare) {
    if ($job.permissions.contents -cne 'read' -or $job['continue-on-error'] -or
        $job.env.DEVCPP_BUILD_SHA -cne '${{ inputs.source_sha }}') { throw 'Invalid private benchmark permissions or source.' }
    foreach ($step in $job.steps) {
        if ($step['run']) {
            $null = [scriptblock]::Create($step.run)
            if ($step.shell -cne 'pwsh' -or $step.run.Contains('${{')) { throw 'Unsafe benchmark command.' }
        }
        if ($step['uses'] -and $step.uses -cnotin @($release.steps[0].uses,$release.steps[1].uses,
            $release.steps[3].uses,$release.steps[8].uses)) { throw 'Unexpected benchmark action.' }
    }
}
foreach ($job in $producer,$trials) {
    if ($job.permissions.Count -ne 1 -or $job.'runs-on' -cne 'windows-2022' -or
        $job.steps[-1].with.'retention-days' -ne 1 -or $job.steps[-1].with.'compression-level' -ne 0 -or
        $job.steps[-1].with.'if-no-files-found' -cne 'error' -or $job.steps[-1].uses -cne $release.steps[8].uses) {
        throw 'Expected read-only Windows builds with one-day uploads.'
    }
}
if ($producer.steps[0].with.repository -cne 'matei-dragu/Dev-Cpp' -or $producer.steps[0].with.ref -cne 'refs/heads/master' -or
    $producer.steps[0].with.'persist-credentials' -ne $false -or $producer.steps[1].run -cne $release.steps[2].run -or
    $producer.steps[-1].with.path -cne 'build/winlibs-inputs.zip' -or
    $producer.outputs.artifact_id -cne '${{ steps.share.outputs.artifact-id }}' -or
    $producer.outputs.sha256 -cne '${{ steps.prepare.outputs.sha256 }}' -or
    $steps[5].with.'artifact-ids' -cne '${{ needs.prepare.outputs.artifact_id || ''missing'' }}' -or
    $steps[5].with.'digest-mismatch' -cne 'error' -or $steps[5].with.path -cne 'build' -or
    $steps[5].if -cne "matrix.mode == 'prepared'" -or $steps[4].if -cne "matrix.mode == 'baseline'" -or
    $steps[4].with.key -cne $release.steps[4].with.key -or $steps[4].with.path -cne $release.steps[4].with.path -or
    $steps[6].if -cne "matrix.mode == 'baseline' && steps.compiler.outputs.cache-hit == 'true'" -or
    $steps[7].if -cne "matrix.mode != 'baseline' || steps.compiler.outputs.cache-hit != 'true'" -or
    $steps[6].run -cne $release.steps[5].run -or $steps[7].run -cne $release.steps[5].run -or
    $steps[9].env.PREPARED_SHA256 -cne '${{ needs.prepare.outputs.sha256 }}' -or
    $steps[10].with.name -cne 'trial-${{ needs.fetch.outputs.artifact_id }}-${{ matrix.variant }}-${{ matrix.mode }}-${{ matrix.round }}' -or
    $steps[10].with.path -cne $release.steps[8].with.path -or $compare.permissions.Count -ne 2 -or
    $compare.permissions.actions -cne 'read' -or $compare.steps[1].run -cne $release.steps[2].run -or
    !$compare.steps[2].run.Contains('/attempts/$env:GITHUB_RUN_ATTEMPT/jobs?per_page=100')) {
    throw 'Invalid prepared artifact, compiler cache, export or timing source.'
}
foreach ($index in 0,1,2,3,8) {
    $original = if ($index -eq 8) { 6 } else { $index }
    if (($steps[$index] | ConvertTo-Json -Depth 6) -cne ($release.steps[$original] | ConvertTo-Json -Depth 6)) {
        throw 'Benchmark must share release checkout, tools and Delphi import.'
    }
}
Assert-Rejected { & "$scripts/Build-Installer.ps1" -BenchmarkInputsSha256 ('0' * 64) } 'private WinLibs'
Assert-Rejected { & "$scripts/Build-Installer.ps1" -Variant w64devkit-fonts -BenchmarkParallelInspection } 'private WinLibs'
Write-Host '[OK] Private comparison is opt-in, uses the release import and separates trials from release artifacts.'

function New-FixtureJob($Name, $Offset, $Seconds, $Success) {
    $start = ([datetimeoffset]'2027-01-01T10:00:00Z').AddSeconds($Offset)
    [pscustomobject]@{
        name = $Name; status = 'completed'; conclusion = 'success'
        started_at = $start; completed_at = $start.AddSeconds($Seconds)
        steps = @(foreach ($step in $Success) { @{name = $step; conclusion = 'success'} })
    }
}

function New-FixtureJobs($Rounds) {
    New-FixtureJob $workflow.jobs.fetch.name 0 5 @()
    New-FixtureJob $producer.name 5 20 @()
    $times = @{ baseline = 80,100,76; direct = 64,62,68; parallel = 56,59,51; prepared = 38,39,45 }
    foreach ($round in 1..$Rounds) {
        foreach ($variant in $matrix.variant) {
            foreach ($mode in $matrix.mode) {
                $name = $trials.name.Replace('${{ matrix.variant }}',$variant).Replace('${{ matrix.mode }}',$mode).Replace('${{ matrix.round }}',"$round")
                $passed = @($steps[9].name,$steps[10].name)
                if ($mode -eq 'prepared') { $passed += $steps[5].name }
                $passed += if ($mode -eq 'baseline') { $steps[6].name } else { $steps[7].name }
                $seconds = $times[$mode][$round-1]
                if ($variant -ceq 'winlibs-fonts') { $seconds++ }
                New-FixtureJob $name (25 + ($round-1)*110) $seconds $passed
            }
        }
    }
}
$smoke = @(New-FixtureJobs 1)
$jobs = @(New-FixtureJobs 3)
$format = { Format-WinLibsReleaseReport $jobs 3 }
$summary = & $format
if ($smoke.Count -ne 10 -or $jobs.Count -ne 26 -or
    (Format-WinLibsReleaseReport $smoke 1) -match 'Median|Both kits improved' -or
    $summary -cnotcontains '| winlibs-no-fonts | **Median** | hit | parallel | 80 | 56 | 56 | -25 |' -or
    $summary -cnotcontains '| winlibs-fonts | **Median** | hit | prepared | 81 | 40 | 60 | -22 |' -or
    @($summary -match 'Both kits improved').Count -ne 1 -or !($summary -match 'parallel.*Both kits improved')) {
    throw "Incorrect paired change, shared cost or strict 60-second target. $summary"
}
Assert-Rejected { Format-WinLibsReleaseReport $jobs[0..24] 3 } 'Incomplete'
Assert-Rejected { Format-WinLibsReleaseReport ($jobs[0..24] + $jobs[2]) 3 } 'Missing or repeated'
$jobs[1].conclusion = 'failure'
Assert-Rejected $format 'unsuccessful'
$jobs[1].conclusion = 'success'
$jobs[2].steps[-1].name = $steps[7].name
if ((& $format) -match 'Median|Both kits improved') { throw 'Mixed cache states must not qualify.' }
$jobs[-1].steps[1].conclusion = 'skipped'
Assert-Rejected $format 'missing verification/upload'
Write-Host '[OK] Smoke and paired reports, cache states, shared preparation, exact 60s boundary and incomplete runs.'
