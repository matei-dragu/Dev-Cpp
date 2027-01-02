#requires -Version 7.0
# Offline workflow and GitHub job-response fixtures. No runner or installer.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$scripts = Split-Path -Parent $PSScriptRoot
Import-Module "$scripts/DistributionYaml.psm1" -Scope Local
$module = Import-Module "$scripts/WinLibsInputBenchmark.psm1" -PassThru -Scope Local

function Assert-Rejected([scriptblock]$Test, [string]$Reason) {
    try { $null = & $Test }
    catch { if (!$_.Exception.Message.Contains($Reason)) { throw }; return }
    throw "Expected rejection for '$Reason'."
}

$workflow = Read-DistributionYaml -Path "$scripts/../.github/workflows/benchmark-winlibs.yml" -Offline
$inputFlags = $workflow.on.workflow_dispatch.inputs
$selector = $inputFlags.compare_prepared_inputs
$probe = $workflow.jobs.benchmark
$producer = $workflow.jobs.prepare
$trials = $workflow.jobs.trials
$report = $workflow.jobs.compare
$cache = $producer.steps[-1]
$restore = $trials.steps[2]
$pin = '55cc8345863c7cc4c66a329aec7e433d2d1c52a9'
if ($selector.default -isnot [bool] -or $selector.default -or $selector.type -cne 'boolean' -or
    $probe.if -cne '${{ !inputs.compare_prepared_inputs }}' -or $producer.if -cne 'inputs.compare_prepared_inputs' -or
    $producer.'runs-on' -cne 'windows-2022' -or $trials.'runs-on' -cne 'windows-2022' -or
    $producer.steps[1].uses -cne $probe.steps[0].uses -or $trials.steps[0].uses -cne $probe.steps[0].uses -or
    $producer.steps[1].with.'persist-credentials' -ne $false -or $trials.steps[0].with.'persist-credentials' -ne $false -or
    $trials.needs -cne 'prepare' -or $trials.strategy.matrix -cne '${{ fromJSON(needs.prepare.outputs.matrix) }}' -or
    $trials.name -cne '${{ matrix.variant }} / ${{ matrix.scenario }} / ${{ matrix.mode }} / ${{ matrix.round }}' -or
    $cache.uses -cne "actions/cache/save@$pin" -or $restore.uses -cne "actions/cache/restore@$pin" -or
    $restore.if -cne "matrix.mode == 'reuse'" -or $restore.with.Count -ne 2 -or
    $cache.with.key -cne 'winlibs-inputs-v1-${{ github.run_id }}-${{ github.run_attempt }}-${{ github.sha }}' -or
    $cache.with.path -cne 'build/winlibs-inputs.zip' -or $cache.with.key -cne $restore.with.key -or
    $cache.with.path -cne $restore.with.path -or $producer.outputs.sha256 -cne '${{ steps.prepare.outputs.sha256 }}' -or
    $trials.steps[-2].env.INPUT_SHA256 -cne '${{ needs.prepare.outputs.sha256 }}' -or
    $trials.steps[-2].if -cne "steps.prepared.outputs.cache-hit == 'true'" -or
    $trials.steps[-1].if -cne "steps.prepared.outputs.cache-hit != 'true'" -or
    $trials.steps[3].if -cne $trials.steps[-1].if -or $trials.steps[-1].run -cne $trials.steps[-2].run -or
    !$trials.steps[-1].run.Contains('-PrepareBundle -RunInstaller -BundleOnly') -or
    $report.permissions.Count -ne 2 -or $report.permissions.actions -cne 'read' -or $report.permissions.contents -cne 'read' -or
    ($report.needs -join ',') -cne 'prepare,trials' -or !$report.steps[-1].run.Contains('/attempts/$env:GITHUB_RUN_ATTEMPT/jobs')) {
    throw 'Expected isolated, manual, digest-pinned WinLibs staging and reuse jobs.'
}
foreach ($key in $inputFlags.Keys) {
    if ($key -cnotin 'rounds','compare_prepared_inputs' -and "inputs.$key" -cnotin ($producer.steps[0].if -split ' \|\| ')) {
        throw "Missing comparison conflict for '$key'."
    }
}
foreach ($job in $producer,$trials,$report) {
    foreach ($step in $job.steps) {
        if ($step['run']) { $null = [scriptblock]::Create($step.run) }
    }
}
Assert-Rejected { & "$scripts/Test-Installer.ps1" -BenchmarkInputsSha256 ('0' * 64) } 'manual split WinLibs'
Write-Host '[OK] Opt-in WinLibs workflow, attempt-scoped cache, separate digest, full staging fallback and read-only report.'

function New-TestJob($Name, $Seconds, $StepName) {
    $start = [datetimeoffset]'2027-01-01T12:00:00Z'
    [pscustomobject]@{
        name = $Name; status = 'completed'; conclusion = 'success'
        started_at = $start.ToString('o'); completed_at = $start.AddSeconds($Seconds).ToString('o')
        steps = @(@{ name = $StepName; conclusion = 'success' })
    }
}
function New-TestJobs($Rounds) {
    New-TestJob 'Prepare verified WinLibs inputs' 33 'Prepare'
    $matrix = & $module { param($n) Get-WinLibsInputTrials $n } $Rounds
    foreach ($trial in $matrix) {
        $name = "$($trial.variant) / $($trial.scenario) / $($trial.mode) / $($trial.round)"
        $index = $trial.round - 1
        $mode = if ($trial.mode -ceq 'reuse') { -2 } else { -1 }
        # Median of paired differences (-25) differs from subtracting medians (-24).
        $seconds = if ($mode -eq -2) { @(56,59,51)[$index] } else { @(80,100,76)[$index] }
        if ($trial.variant -ceq 'winlibs-fonts') { $seconds += 2 }
        New-TestJob $name $seconds $trials.steps[$mode].name
    }
}
$smoke = @(New-TestJobs 1)
$jobs = @(New-TestJobs 3)
if ($smoke.Count -ne 7 -or $jobs.Count -ne 15 -or $jobs[5].name -cne 'winlibs-fonts / CleanInstall / reuse / 2' -or
    (Format-WinLibsInputReport $smoke 1) -cnotcontains 'One-round smoke test only. No performance verdict.') {
    throw 'Wrong WinLibs trial count, alternating order or smoke report.'
}
$format = { Format-WinLibsInputReport $jobs 3 }
$lines = & $format
if ($lines -cnotcontains '| winlibs-no-fonts | **Median** | 80 | 56 | -25 |' -or
    $lines -cnotcontains '| winlibs-fonts | **Median** | 82 | 58 | -25 |' -or
    !$lines[-1].StartsWith('Both kits improved')) { throw 'Wrong paired WinLibs input medians.' }
Assert-Rejected { Format-WinLibsInputReport $jobs[0..13] 3 } 'Missing or repeated'
Assert-Rejected { Format-WinLibsInputReport ($jobs + $jobs[1]) 3 } 'Missing or repeated'
$jobs[-1].conclusion = 'failure'
Assert-Rejected $format 'unsuccessful job'
$jobs[-1].conclusion = 'success'
$jobs[4].completed_at = '2027-01-01T12:01:00Z'
if (!(& $format)[-1].StartsWith('The two kits')) { throw '60 seconds must miss the strict target.' }
$jobs[2].steps[0].name = $trials.steps[-1].name
$miss = & $format
if (!($miss -match 'Full staging fallback') -or ($miss -match 'Median|improved')) { throw 'Cache miss scored as reuse.' }
Write-Host '[OK] WinLibs smoke and paired job reports, 60-second boundary, cache misses, failed and incomplete trials.'
