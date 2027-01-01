#requires -Version 7.0
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/WinLibsPackaging.psm1" -Scope Local

function Get-LifecycleSchedule([int]$Rounds) {
    # Reuse the alternating order only. The live tests use the normal NSIS script and release policy.
    Get-WinLibsPackagingTrials $Rounds winlibs-no-fonts,winlibs-fonts -CompareVersionResource |
        Select-Object Iteration, Variant, VersionReader
}

function Get-LifecycleSample($Trial, [hashtable]$Packaging, [object[]]$Lifecycle, [timespan]$Elapsed) {
    if ($Packaging.Mode -cnotin 'zlib','solid-lzma' -or $Packaging.Bytes -le 0) {
        throw 'Expected a nonempty release-compressed installer.'
    }
    foreach ($key in 'Prepare test fixtures','Prepare NSIS inputs','Compile installer','Verify installer size and version') {
        $step = $Packaging.Timings[$key]
        if (!$step -or $step.Result -cne 'success' -or $step.Duration -isnot [timespan] -or $step.Duration.Ticks -lt 0) {
            throw "Missing or unsuccessful packaging step: $key."
        }
    }
    $operations = @(
        'Clean compiler bundle installation'
        'Compiler tests including pre- and post-test integrity checks'
        'Reject compiler-free downgrade'
        'Remove clean compiler bundle'
        'Install compiler-free baseline'
        'Upgrade to compiler bundle'
        'Check compiler integrity after upgrade'
        'Repair compiler bundle'
        'Check compiler integrity after repair'
        'Remove repaired bundle and preserve user files'
        'Reject unmanaged compiler directory'
        'Total lifecycle'
    )
    if ($Lifecycle.Count -ne $operations.Count -or ($Lifecycle.Result -cne 'success') -or
        ($Lifecycle.Operation -join '|') -cne ($operations -join '|')) {
        throw 'Expected a successful full WinLibs installer lifecycle.'
    }
    $compile = $Packaging.Timings['Compile installer'].Duration.TotalSeconds
    $check = $Packaging.Timings['Verify installer size and version'].Duration.TotalSeconds
    $install = ([timespan]$Lifecycle[0].Duration).TotalSeconds
    $live = ([timespan]$Lifecycle[-1].Duration).TotalSeconds
    $read = $Packaging.VersionProfile.VersionReadSeconds
    if ($null -eq $read -or $read -lt 0 -or $install -lt 0 -or $live -lt $install -or
        $Elapsed.TotalSeconds -lt ($compile + $check + $live)) {
        throw 'Inconsistent WinLibs lifecycle timings.'
    }
    [pscustomobject]@{
        Iteration = $Trial.Iteration
        Variant = $Trial.Variant
        Reader = $Trial.VersionReader
        Mode = $Packaging.Mode
        Bytes = $Packaging.Bytes
        Compile = $compile
        Read = $read
        Check = $check
        Install = $install
        CheckAndInstall = $check + $install
        Lifecycle = $live
        Total = $Elapsed.TotalSeconds
    }
}

function Format-LifecycleReport([object[]]$Samples, [ValidateSet(1,3)][int]$Rounds) {
    $expected = @(Get-LifecycleSchedule $Rounds)
    if ($Samples.Count -ne $expected.Count) { throw 'Incomplete WinLibs lifecycle comparison.' }
    for ($i = 0; $i -lt $expected.Count; $i++) {
        $row = $Samples[$i]
        if ($row.Variant -cne $expected[$i].Variant -or $row.Reader -cne $expected[$i].VersionReader -or
            $row.Iteration -ne $expected[$i].Iteration -or $row.Mode -cne $Samples[0].Mode) {
            throw 'Mismatched WinLibs lifecycle order or compression.'
        }
    }
    $columns = [ordered]@{
        Compile = 'NSIS compile'
        Read = 'Version read'
        Check = 'Size and version check'
        Install = 'Clean setup run'
        CheckAndInstall = 'Check + clean setup'
        Lifecycle = 'Full lifecycle'
        Total = 'Verified trial'
    }
    '## WinLibs installer lifecycle with release compression'
    ''
    "One Windows runner, $($Samples[0].Mode) compression and disposable IDE fixtures. Times are in seconds."
    'Differences are Resource minus PowerShell in the same round. Negative values favor Resource.'
    'The check includes the read. Clean setup excludes verification. The full lifecycle includes all installation and verification steps.'
    'Verified trial includes the stage recheck, companion build, bundle packaging, lifecycle and cleanup. Shared preparation is excluded.'
    if ($Rounds -eq 1) { 'One round is a smoke test only.' }
    else { 'Reader columns show medians. The final column is the median of the three paired differences.' }

    foreach ($kit in 'winlibs-no-fonts','winlibs-fonts') {
        $rows = @($Samples | Where-Object Variant -CEQ $kit)
        # Both readers occur exactly once per round in validated order, including the reversed pair.
        $baseline = @($rows | Where-Object Reader -CEQ PowerShell)
        $candidate = @($rows | Where-Object Reader -CEQ Resource)
        ''
        "### $kit"
        ''
        if ($Rounds -eq 1) {
            '| Metric | PowerShell | Resource | Difference |'
            '| --- | ---: | ---: | ---: |'
        } else {
            '| Metric | PowerShell | Resource | Diff 1 | Diff 2 | Diff 3 | Paired median |'
            '| --- | ---: | ---: | ---: | ---: | ---: | ---: |'
        }
        foreach ($key in $columns.Keys) {
            $differences = @(for ($i = 0; $i -lt $Rounds; $i++) {
                $candidate[$i].$key - $baseline[$i].$key
            })
            $mid = $Rounds -shr 1
            $cells = @(@($baseline.$key | Sort-Object)[$mid], @($candidate.$key | Sort-Object)[$mid]) + $differences
            if ($Rounds -gt 1) { $cells += @($differences | Sort-Object)[$mid] }
            $digits = if ($key -eq 'Read') { '0.######' } else { '0.###' }
            $values = foreach ($value in $cells) { $value.ToString($digits, [cultureinfo]::InvariantCulture) }
            "| $($columns[$key]) | $($values -join ' | ') |"
        }
    }
}

function Invoke-WinLibsLifecycleBenchmark([ValidateSet(1,3)][int]$Rounds = 3) {
    if (!$IsWindows -or $env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
        $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:RUNNER_OS -cne 'Windows' -or
        !$env:RUNNER_TEMP -or !$env:GITHUB_STEP_SUMMARY) {
        throw 'WinLibs lifecycle comparisons require a manual GitHub-hosted Windows run.'
    }
    $samples = foreach ($trial in Get-LifecycleSchedule $Rounds) {
        $label = "[$($trial.Iteration)/$Rounds] $($trial.Variant) / $($trial.VersionReader)"
        Write-Host $label
        $packaging = @{}
        $lifecycle = [Collections.Generic.List[object]]::new()
        $timer = [Diagnostics.Stopwatch]::StartNew()
        & "$PSScriptRoot/Test-Installer.ps1" -RunInstaller -BundleOnly -BundleScenario Full -Variant $trial.Variant `
            -BenchmarkVersionReader $trial.VersionReader -PackagingMetrics $packaging -LifecycleMetrics $lifecycle | Out-Host
        $timer.Stop()
        $sample = Get-LifecycleSample $trial $packaging $lifecycle $timer.Elapsed
        Write-Host "[OK] $label $($sample | ConvertTo-Json -Compress)"
        $sample
    }
    $summary = Format-LifecycleReport $samples $Rounds
    $summary | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8
    $summary | Write-Host
}

Export-ModuleMember -Function Invoke-WinLibsLifecycleBenchmark
