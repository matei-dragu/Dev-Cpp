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
$streamTrials = $workflow.jobs.stream_trials
$streamCompare = $workflow.jobs.stream_compare
$matrix = $trials.strategy.matrix
$steps = $trials.steps

function Assert-Rejected([scriptblock]$Action, [string]$Reason) {
    try { $null = & $Action }
    catch { if (!$_.Exception.Message.Contains($Reason)) { throw }; return }
    throw "Expected failure for '$Reason'."
}

if ($selector.type -cne 'choice' -or $selector.default -cne '0' -or ($selector.options -join ',') -cne '0,1,3,stream-1,stream-3' -or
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
foreach ($job in $producer,$trials,$compare,$streamTrials,$streamCompare) {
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
foreach ($job in $producer,$trials,$streamTrials) {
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
Assert-Rejected { & "$scripts/Build-Installer.ps1" -Variant w64devkit-fonts -BenchmarkStream } 'private WinLibs'
Assert-Rejected { & "$scripts/Build-Installer.ps1" -Variant winlibs-fonts -BenchmarkStream -CheckOnly } 'private WinLibs'
Assert-Rejected { & "$scripts/Build-Installer.ps1" -Variant winlibs-fonts -BenchmarkStream -BenchmarkParallelInspection } 'private WinLibs'
$streamSteps = $streamTrials.steps
$streamMatrix = $streamTrials.strategy.matrix
if ($streamTrials.needs -cne 'fetch' -or $streamTrials.if -cne
    ("(inputs.winlibs_rounds == 'stream-1' || inputs.winlibs_rounds == 'stream-3') && " +
     "needs.fetch.result == 'success' && needs.fetch.outputs.artifact_id != ''") -or
    $streamTrials.strategy.'fail-fast' -ne $false -or $streamTrials.strategy.'max-parallel' -ne 6 -or
    $streamMatrix.Count -ne 4 -or ($streamMatrix.mode -join ',') -cne 'baseline,stream,combined' -or
    ($streamMatrix.variant -join ',') -cne 'winlibs-no-fonts,winlibs-fonts' -or
    ($streamMatrix.toolchain -join ',') -cne 'winlibs' -or $streamSteps.Count -ne 12 -or
    $streamMatrix.round -cne '${{ fromJSON(inputs.winlibs_rounds == ''stream-3'' && ''[1,2,3]'' || ''[1]'') }}' -or
    $streamCompare.needs -cne 'stream_trials' -or $streamCompare['if'] -or
    $streamCompare.permissions.Count -ne 2 -or $streamCompare.permissions.actions -cne 'read' -or
    ($streamCompare.steps | ConvertTo-Json -Depth 6) -cne ($compare.steps | ConvertTo-Json -Depth 6) -or
    ($streamTrials.env | ConvertTo-Json) -cne ($release.env | ConvertTo-Json)) {
    throw 'Invalid streamed trials, dependencies, permissions or timing source.'
}
$sparse = $streamSteps[2].with
$patterns = $sparse.'sparse-checkout'.Trim() -split '\r?\n'
foreach ($path in '/.gitignore','/Source/','/Lang/','/installer/','/scripts/','/Templates/','/Help/','/Icons/','/AStyle/',
    '/devcppnocompilerNoFonts.nsi','/devcpp.ico','/devcpp.exe.manifest','/COPYING.txt','/NEWS.txt',
    '/Fonts/Heebo-Regular.ttf','/Fonts/SourceCodePro-Regular.ttf','/Fonts/Heebo/OFL.txt','/Fonts/Source_Code_Pro/OFL.txt') {
    if ($path -cnotin $patterns) { throw "Missing receipt or installer input $path." }
}
if ($streamSteps[0].with.'artifact-ids' -cne $steps[0].with.'artifact-ids' -or
    $streamSteps[0].with.'digest-mismatch' -cne 'error' -or $streamSteps[1].if -cne "matrix.mode != 'combined'" -or
    $streamSteps[2].if -cne "matrix.mode == 'combined'" -or $sparse.repository -cne 'matei-dragu/Dev-Cpp' -or
    $sparse.ref -cne 'refs/heads/master' -or $sparse.'persist-credentials' -ne $false -or
    $sparse.'sparse-checkout-cone-mode' -ne $false -or $streamSteps[3].run -cne $steps[2].run -or
    $streamSteps[4].with.key -cne $steps[3].with.key -or $streamSteps[5].with.key -cne $steps[4].with.key -or
    $streamSteps[5].if -cne $streamSteps[1].if -or $streamSteps[5].id -cne 'compiler' -or
    $streamSteps[6].if -cne "matrix.mode != 'combined' && steps.compiler.outputs.cache-hit == 'true'" -or
    $streamSteps[7].if -cne "matrix.mode == 'combined' || steps.compiler.outputs.cache-hit != 'true'" -or
    $streamSteps[6].run -cne $steps[6].run -or $streamSteps[7].run -cne $steps[7].run -or
    $streamSteps[8].if -cne $streamSteps[1].if -or $streamSteps[8].run -cne $steps[8].run -or
    $streamSteps[9].if -cne $streamSteps[2].if -or !$streamSteps[9].run.Contains($steps[8].run.Trim()) -or
    !$streamSteps[9].run.Contains('Invoke-WinLibsParallelSetup') -or $streamSteps[10].run -cne $steps[9].run -or
    $streamSteps[11].with.name -cne $steps[10].with.name -or $streamSteps[11].with.path -cne $steps[10].with.path) {
    throw 'Invalid streamed checkout, cache, Delphi import or artifact.'
}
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

function New-StreamJobs($Rounds) {
    New-FixtureJob $workflow.jobs.fetch.name 0 5 @()
    $times = @{ baseline = 80,100,76; stream = 58,59,70; combined = 53,55,57 }
    foreach ($round in 1..$Rounds) {
        foreach ($variant in $streamMatrix.variant) {
            foreach ($mode in $streamMatrix.mode) {
                $name = $streamTrials.name.Replace('${{ matrix.variant }}',$variant).Replace('${{ matrix.mode }}',$mode).Replace('${{ matrix.round }}',"$round")
                $path = if ($mode -eq 'combined') { 2,3,4,7,9,10,11 } else { 1,3,4,5,6,8,10,11 }
                $seconds = $times[$mode][$round-1]
                if ($variant -ceq 'winlibs-fonts') { $seconds++ }
                $job = New-FixtureJob $name (5 + ($round-1)*110) $seconds $streamSteps[$path].name
                $job.steps[-2].started_at = $job.started_at.AddSeconds(10)
                $job.steps[-2].completed_at = $job.completed_at.AddSeconds(-7)
                $job
            }
        }
    }
}
$smoke = @(New-StreamJobs 1)
$jobs = @(New-StreamJobs 3)
$format = { Format-WinLibsReleaseReport $jobs 3 -Streaming }
$summary = & $format
if ($smoke.Count -ne 7 -or $jobs.Count -ne 19 -or
    (Format-WinLibsReleaseReport $smoke 1 -Streaming) -match 'Median|Both kits improved' -or
    $summary -cnotcontains '| winlibs-no-fonts | **Median** | hit | combined | 80 | 55 | 55 | -27 |' -or
    $summary -cnotcontains '| winlibs-fonts | **Median** | hit | stream | 81 | 60 | 60 | -22 |' -or
    $summary -cnotcontains '| winlibs-no-fonts | 1 | combined | direct | 10 | 36 | 7 | 53 |' -or
    @($summary -match 'Both kits improved').Count -ne 1 -or !($summary -match 'combined.*Both kits improved') -or
    $summary -match 'Shared preparation') { throw "Incorrect streaming medians, smoke or 60s verdict. $summary" }
Assert-Rejected { Format-WinLibsReleaseReport $jobs[0..17] 3 -Streaming } 'Incomplete'
Assert-Rejected { Format-WinLibsReleaseReport ($jobs[0..17] + $jobs[1]) 3 -Streaming } 'Missing or repeated'
$jobs[2].steps[4].name = $streamSteps[7].name
if ((& $format) -match 'Median|Both kits improved') { throw 'Mixed streamed caches must not qualify.' }
$jobs[3].steps[4].conclusion = 'skipped'
Assert-Rejected $format 'Incorrect checkout or Delphi import'
$jobs[3].steps[4].conclusion = 'success'
$jobs[3].steps[-2].started_at = $jobs[3].started_at.AddSeconds(-1)
Assert-Rejected $format 'Invalid build timing'
$jobs[3].steps[-2].started_at = $jobs[3].started_at.AddSeconds(10)
$jobs[-1].conclusion = 'failure'
Assert-Rejected $format 'unsuccessful'
Write-Host '[OK] Streamed smoke and paired jobs, no producer, sparse checkout, cache matching, import and strict sub-60s gate.'
