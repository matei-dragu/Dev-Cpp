#requires -Version 7.0
# Exercise schedules and reports in memory. Never invoke setup or touch the registry.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$entry = Import-Module "$PSScriptRoot/../WinLibsLifecycle.psm1" -Scope Local -PassThru
if (!$entry.ExportedFunctions.ContainsKey('Invoke-WinLibsLifecycleBenchmark')) {
    throw 'Missing WinLibs workflow entry point.'
}
$module = Import-Module "$PSScriptRoot/../InstallerLifecycle.psm1" -Scope Local -PassThru
& $module {
    function Assert-Rejected([scriptblock]$Action, [string]$Reason) {
        try { $null = & $Action }
        catch {
            if (!$_.Exception.Message.Contains($Reason)) { throw }
            return
        }
        throw "Expected rejection for '$Reason'."
    }

    $trials = @(Get-LifecycleSchedule 3)
    $order = $trials | ForEach-Object { "$($_.Variant)/$($_.VersionReader)" }
    $first = 'winlibs-no-fonts/PowerShell,winlibs-no-fonts/Resource,winlibs-fonts/PowerShell,winlibs-fonts/Resource'
    $second = 'winlibs-fonts/Resource,winlibs-fonts/PowerShell,winlibs-no-fonts/Resource,winlibs-no-fonts/PowerShell'
    if (($order -join ',') -cne "$first,$second,$first" -or
        ($trials.Iteration -join ',') -cne '1,1,1,1,2,2,2,2,3,3,3,3' -or
        @(Get-LifecycleSchedule 1).Count -ne 4) { throw 'Incorrect lifecycle trial order.' }

    $packaging = @{
        Bytes = 101; Mode = 'zlib'; Timings = @{}; VersionProfile = @{}
    }
    foreach ($key in 'Prepare test fixtures','Prepare NSIS inputs','Compile installer','Verify installer size and version') {
        $packaging.Timings[$key] = @{ Result = 'success'; Duration = [timespan]::FromSeconds(1) }
    }
    $live = @(foreach ($step in @(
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
    )) {
        [pscustomobject]@{ Operation = $step; Result = 'success'; Duration = '00:00:00.10'; Verification = '-' }
    })
    # A faster version check moves half a second into setup. Independent medians
    # would give a one-second difference on the first kit instead of two.
    $rows = @(foreach ($trial in $trials) {
        $i = $trial.Iteration - 1
        $candidate = $trial.VersionReader -ceq 'Resource'
        $packaging.VersionProfile.VersionReadSeconds = if ($candidate) { 0.000125 } else { 0.9 }
        $check = if ($candidate) { 0.25 } else { 1 }
        $packaging.Timings['Verify installer size and version'].Duration = [timespan]::FromSeconds($check)
        $live[0].Duration = if ($candidate) { '00:00:01.50' } else { '00:00:01.00' }
        $live[-1].Duration = if ($candidate) { '00:00:04.50' } else { '00:00:04.00' }
        $total = @(10,14,20)[$i]
        if ($candidate) {
            $total = if ($trial.Variant -ceq 'winlibs-fonts') { $total - 1 } else { @(15,13,22)[$i] }
        }
        Get-LifecycleSample $trial $packaging $live ([timespan]::FromSeconds($total))
    })
    $report = { Format-LifecycleReport $rows 3 }
    $summary = & $report
    $sections = ($summary -join "`n") -split '(?m)^### '
    if ($sections.Count -ne 3 -or !$sections[1].StartsWith('winlibs-no-fonts') -or !$sections[2].StartsWith('winlibs-fonts') -or
        !$sections[1].Contains('| Verified trial | 14 | 15 | 5 | -1 | 2 | 2 |') -or
        !$sections[2].Contains('| Verified trial | 14 | 13 | -1 | -1 | -1 | -1 |') -or
        $summary -cnotcontains '| Check + clean setup | 2 | 1.75 | -0.25 | -0.25 | -0.25 | -0.25 |' -or
        $summary -cnotcontains '| Version read | 0.9 | 0.000125 | -0.899875 | -0.899875 | -0.899875 | -0.899875 |') {
        throw 'Incorrect per-kit lifecycle medians, reader precision or paired differences.'
    }
    $smoke = Format-LifecycleReport $rows[0..3] 1
    if (!($smoke -match 'smoke test') -or ($smoke -match 'median') -or
        $smoke -cnotcontains '| Verified trial | 10 | 15 | 5 |') { throw 'Expected a one-round smoke test.' }

    Assert-Rejected { Format-LifecycleReport $rows[0..10] 3 } 'Incomplete'
    $rows[4].Mode = 'solid-lzma'
    Assert-Rejected $report 'Mismatched'
    $rows[4].Mode = 'zlib'
    $rows[2],$rows[3] = $rows[3],$rows[2]
    Assert-Rejected $report 'Mismatched'
    $sample = { Get-LifecycleSample $trials[0] $packaging $live ([timespan]::FromSeconds(10)) }
    $packaging.Mode = 'store'
    Assert-Rejected $sample 'release-compressed'
    $packaging.Mode = 'zlib'
    $packaging.Timings['Compile installer'].Result = 'failure'
    Assert-Rejected $sample 'unsuccessful packaging'
    $packaging.Timings['Compile installer'].Result = 'success'
    $live[7].Result = 'verification failed'
    Assert-Rejected $sample 'successful full'
    $live[7].Result = 'success'
    $live[-1].Duration = '00:00:00.02'
    Assert-Rejected $sample 'Inconsistent'
    Assert-Rejected { Get-LifecycleSample $trials[0] $packaging $live[0..3] ([timespan]::FromSeconds(10)) } 'successful full'
    $readerOptions = Get-LifecycleInstallerOptions $trials[1]
    if ($readerOptions.BenchmarkVersionReader -cne 'Resource' -or $readerOptions.WinLibsArchive -ne $false) {
        throw 'The version reader comparison changed packaging.'
    }
    Write-Host '[OK] WinLibs release compression, full lifecycle checks and paired reader reports for both kits.'

    $native = @(Get-LifecycleSchedule 3 -CompareNativeArchive)
    $order = $native | ForEach-Object { "$($_.Variant)/$($_.Mode)" }
    $first = 'winlibs-no-fonts/zlib,winlibs-no-fonts/winlibs-zip,winlibs-fonts/zlib,winlibs-fonts/winlibs-zip'
    $second = 'winlibs-fonts/winlibs-zip,winlibs-fonts/zlib,winlibs-no-fonts/winlibs-zip,winlibs-no-fonts/zlib'
    if (($order -join ',') -cne "$first,$second,$first" -or
        ($native.Iteration -join ',') -cne '1,1,1,1,2,2,2,2,3,3,3,3' -or
        @(Get-LifecycleSchedule 1 -CompareNativeArchive).Count -ne 4) { throw 'Incorrect native ZIP lifecycle order.' }

    # No version profiling or fast packaging in either arm. Fixture preparation
    # and the compiler-free companion belong to the whole trial only.
    $packaging.Remove('VersionProfile')
    $packaging.Timings['Prepare test fixtures'].Duration = [timespan]::FromSeconds(8)
    $packaging.Timings['Prepare NSIS inputs'].Duration = [timespan]::FromSeconds(3)
    $packaging.Timings['Verify installer size and version'].Duration = [timespan]::FromSeconds(2)
    $live[0].Duration = '00:00:01.00'
    $live[-1].Duration = '00:00:04.00'
    $samples = @(foreach ($trial in $native) {
        $options = Get-LifecycleInstallerOptions $trial
        $zip = $trial.Mode -ceq 'winlibs-zip'
        if (!$options.RunInstaller -or !$options.BundleOnly -or $options.BundleScenario -cne 'Full' -or
            $options.Variant -cne $trial.Variant -or $options.ContainsKey('FastPackaging') -or
            $options.ContainsKey('BenchmarkVersionReader') -or $trial.VersionReader -cne 'Default' -or
            $options.WinLibsArchive -ne $zip -or $options.ContainsKey('WinLibsParallelRestore') -ne $zip -or
            ($zip -and $options.WinLibsParallelRestore -ne $false)) {
            throw 'Wrong settings for the native ZIP lifecycle comparison.'
        }
        $i = $trial.Iteration - 1
        $fonts = $trial.Variant -ceq 'winlibs-fonts'
        $packaging.Mode = $trial.Mode
        $packaging.Bytes = if ($zip) { @(105MB,208MB,318MB)[$i] } else { @(100MB,200MB,300MB)[$i] }
        $compile = if (!$zip) { @(65,79,94)[$i] } elseif ($fonts) { 55 } else { @(54,51,55)[$i] }
        $packaging.Timings['Compile installer'].Duration = [timespan]::FromSeconds($compile)
        $live[7].Duration = if ($zip -and !$fonts) { '00:00:00.25' } else { '00:00:00.10' }
        Get-LifecycleSample $trial $packaging $live ([timespan]::FromSeconds(150))
    })
    $report = { Format-LifecycleReport $samples 3 -CompareNativeArchive }
    $summary = & $report
    $sections = ($summary -join "`n") -split '(?m)^### '
    # Difference of medians is -25. Paired median is -28. The three size
    # changes are 5%, 4% and 6%, independent of absolute package sizes.
    if ($sections.Count -ne 3 -or !$sections[1].StartsWith('winlibs-no-fonts') -or !$sections[2].StartsWith('winlibs-fonts') -or
        !$sections[1].Contains('| Packaging | 84 | 59 | -11 | -28 | -39 | -28 |') -or
        !$sections[1].Contains('size change 5%. Packaging and size targets met') -or
        !$sections[1].Contains('slower selective repair') -or $sections[2].Contains('slower') -or
        !$sections[2].Contains('| Packaging | 84 | 60 |') -or !$sections[2].Contains('targets missed') -or
        $summary -cnotcontains '| Installer size (MiB) | 200 | 208 | 5 | 8 | 18 | 8 |' -or
        $summary -cnotcontains '| Selective repair | 0.1 | 0.25 | 0.15 | 0.15 | 0.15 | 0.15 |' -or
        ($summary -match 'PowerShell|Resource')) { throw 'Incorrect native ZIP lifecycle medians or targets.' }
    $smoke = Format-LifecycleReport $samples[0..3] 1 -CompareNativeArchive
    if (!($smoke -match 'smoke test') -or ($smoke -match 'median|targets') -or
        $smoke -cnotcontains '| Packaging | 70 | 59 | -11 |') { throw 'Expected a native ZIP smoke test only.' }

    $samples[1].Bytes = 106MB
    if (@((& $report) -match 'targets missed').Count -ne 2) { throw 'Missed the 5% paired size limit.' }
    $samples[1].Bytes = 105MB
    Assert-Rejected { Format-LifecycleReport $samples[0..10] 3 -CompareNativeArchive } 'Incomplete'
    $samples[1].Mode = 'zlib'
    Assert-Rejected $report 'Mismatched'
    $samples[1].Mode = 'winlibs-zip'
    $samples[1].Repair = [double]::NaN
    Assert-Rejected $report 'Invalid WinLibs lifecycle metric'
    $sample = { Get-LifecycleSample $native[1] $packaging $live ([timespan]::FromSeconds(150)) }
    $packaging.Mode = 'zlib'
    Assert-Rejected $sample 'Expected winlibs-zip'
    $packaging.Mode = 'winlibs-zip'
    $packaging.VersionProfile = @{}
    Assert-Rejected $sample 'default version reader'
    $packaging.Remove('VersionProfile')
    $live[8].Result = 'failure'
    Assert-Rejected $sample 'successful full'
    $live[8].Result = 'success'
    $live[7].Duration = '-00:00:00.10'
    Assert-Rejected $sample 'Invalid lifecycle duration'

    $parallel = @(Get-LifecycleSchedule 3 -CompareParallelRestore)
    Assert-Rejected { Get-LifecycleSchedule 1 -CompareNativeArchive -CompareParallelRestore } 'alone'
    Assert-Rejected { Get-LifecycleSchedule 1 -W64devkitVariant w64devkit-fonts -CompareParallelRestore } 'alone'
    if ($parallel.Count -ne 12 -or @(Get-LifecycleSchedule 1 -CompareParallelRestore).Count -ne 4) {
        throw 'Incorrect parallel ZIP trial count.'
    }
    foreach ($step in $live[0,2,3]) { $step.Verification = '00:00:00.10' }
    $live[7].Duration = '00:00:00.10'
    $live[-1].Duration = '00:00:40.00'
    $packaging.Timings['Compile installer'].Duration = [timespan]::FromSeconds(10)
    $pairs = @(for ($n = 0; $n -lt $parallel.Count; $n++) {
        $trial = $parallel[$n]
        $candidate = $native[$n].Mode -ceq 'winlibs-zip'
        $expected = if ($candidate) { 'winlibs-zip-parallel' } else { 'winlibs-zip' }
        $options = Get-LifecycleInstallerOptions $trial
        if ($trial.Mode -cne $expected -or $trial.Variant -cne $native[$n].Variant -or
            $trial.Iteration -ne $native[$n].Iteration -or !$options.WinLibsArchive -or
            $options.BundleScenario -cne 'Full' -or !$options.RunInstaller -or !$options.BundleOnly -or
            $options.ContainsKey('FastPackaging') -or $options.ContainsKey('BenchmarkVersionReader') -or
            !$options.ContainsKey('WinLibsParallelRestore') -or $options.WinLibsParallelRestore -ne $candidate) {
            throw 'Expected alternating sequential and parallel native ZIP trials.'
        }
        $packaging.Mode = $trial.Mode
        $times = if (!$candidate) { 18,23,24 } elseif ($trial.Variant -ceq 'winlibs-fonts') { 19,24,25 } else { 12,22,10 }
        $live[0].Duration = [timespan]::FromSeconds($times[$trial.Iteration - 1]).ToString()
        Get-LifecycleSample $trial $packaging $live ([timespan]::FromSeconds(90)) -CompareParallelRestore
    })
    $report = { Format-LifecycleReport $pairs 3 -CompareParallelRestore }
    $summary = & $report
    $sections = ($summary -join "`n") -split '(?m)^### '
    if ($sections.Count -ne 3 -or !$sections[1].Contains('| Clean setup run | 23 | 12 | -6 | -1 | -14 | -6 |') -or
        !$sections[1].Contains('| Clean scenario including verification | 23.6 | 12.6 | -6 | -1 | -14 | -6 |') -or
        !$sections[1].Contains('Paired medians improved') -or !$sections[2].Contains('No consistent improvement') -or
        !$sections[2].Contains('| Clean setup run | 23 | 24 | 1 | 1 | 1 | 1 |') -or ($summary -match 'zlib|targets met')) {
        throw 'Parallel restoration must report paired medians separately for each kit.'
    }
    $smoke = Format-LifecycleReport $pairs[0..3] 1 -CompareParallelRestore
    if (!($smoke -match 'smoke test') -or ($smoke -match 'median|improvement') -or
        $smoke -cnotcontains '| Metric | Sequential ZIP | Parallel ZIP | Difference |') {
        throw 'A parallel restoration smoke test must not claim a speedup.'
    }
    Assert-Rejected { Format-LifecycleReport $pairs[0..10] 3 -CompareParallelRestore } 'Incomplete'
    $pairs[1].Mode = 'winlibs-zip'
    Assert-Rejected $report 'Mismatched'
    $sample = { Get-LifecycleSample $parallel[1] $packaging $live ([timespan]::FromSeconds(90)) -CompareParallelRestore }
    $packaging.Mode = 'winlibs-zip'
    Assert-Rejected $sample 'Expected winlibs-zip-parallel'
    $packaging.Mode = 'winlibs-zip-parallel'
    $live[0].Verification = '-'
    Assert-Rejected $sample 'Missing clean verification'
    $live[0].Verification = '00:00:42.00'
    Assert-Rejected $sample 'Inconsistent clean scenario'
}
Write-Host '[OK] Native ZIP and zlib full lifecycle options, alternating pairs, smoke report, timings and size limits for both kits.'
Write-Host '[OK] Explicit sequential and parallel ZIP readers, full lifecycle, reversal, clean verification, paired medians and missing trials.'
