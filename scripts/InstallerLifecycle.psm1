#requires -Version 7.0
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/WinLibsPackaging.psm1" -Scope Local
Import-Module "$PSScriptRoot/ArchiveBenchmark.psm1" -Scope Local

function Get-LifecycleSchedule([ValidateSet(1,3)][int]$Rounds, [switch]$CompareNativeArchive, [string]$W64devkitVariant,
    [switch]$CompareParallelRestore) {
    if ($CompareParallelRestore -and ($CompareNativeArchive -or $W64devkitVariant)) {
        throw 'Select the parallel WinLibs comparison alone.'
    }
    if ($CompareNativeArchive -or $W64devkitVariant -or $CompareParallelRestore) {
        # Reuse the alternating order, never the packaging-only probe or its extraction code.
        $toolchain = if ($W64devkitVariant) { 'w64devkit' } else { 'WinLibs' }
        $baseline = if ($CompareParallelRestore) { 'winlibs-zip' } else { 'zlib' }
        $nativeMode = if ($W64devkitVariant) { 'w64devkit-7z' }
                      elseif ($CompareParallelRestore) { 'winlibs-zip-parallel' }
                      else { 'winlibs-zip' }
        foreach ($trial in Get-ArchiveBenchmarkTrials $Rounds $toolchain) {
            if ($W64devkitVariant -and $trial.Variant -cne $W64devkitVariant) { continue }
            [pscustomobject]@{
                Iteration = $trial.Iteration
                Variant = $trial.Variant
                VersionReader = 'Default'
                Mode = switch -CaseSensitive ($trial.Mode) {
                    'reuse' { $nativeMode }
                    'zlib' { $baseline }
                    'solid-lzma' { 'solid-lzma' }
                    default { throw "Unknown archive trial '$($trial.Mode)'." }
                }
            }
        }
        return
    }
    # Keep the original grouped zlib baseline for the reader comparison.
    Get-WinLibsPackagingTrials $Rounds winlibs-no-fonts,winlibs-fonts -CompareVersionResource |
        Select-Object Iteration, Variant, VersionReader, @{ Name = 'Mode'; Expression = { $null } }
}

function Get-LifecycleInstallerOptions($Trial) {
    $options = @{ RunInstaller = $true; BundleOnly = $true; BundleScenario = 'Full'; Variant = $Trial.Variant }
    # Explicitly pin both arms even if an archive becomes the release default.
    if ($Trial.Variant -cin 'w64devkit-no-fonts','w64devkit-fonts') {
        $options.W64devkitArchive = $Trial.Mode -ceq 'w64devkit-7z'
        $options.CheckRepairRollback = $true
    } else {
        $options.WinLibsArchive = $Trial.Mode -cin 'winlibs-zip','winlibs-zip-parallel'
        # Keep the original native ZIP baseline sequential in both comparisons.
        if ($options.WinLibsArchive) { $options.WinLibsParallelRestore = $Trial.Mode -ceq 'winlibs-zip-parallel' }
    }
    if ($Trial.VersionReader -cne 'Default') { $options.BenchmarkVersionReader = $Trial.VersionReader }
    return $options
}

function Get-LifecycleSample($Trial, [hashtable]$Packaging, [object[]]$Lifecycle, [timespan]$Elapsed,
    [switch]$CompareParallelRestore) {
    if ($Trial.Mode -and ($Packaging.Mode -cne $Trial.Mode -or $Packaging.ContainsKey('VersionProfile'))) {
        throw "Expected $($Trial.Mode) packaging with the default version reader."
    }
    if ((!$Trial.Mode -and $Packaging.Mode -cnotin 'zlib','solid-lzma') -or
        ![double]::IsFinite($Packaging.Bytes) -or $Packaging.Bytes -le 0) {
        throw 'Expected a nonempty release-compressed installer.'
    }
    foreach ($key in 'Prepare test fixtures','Prepare NSIS inputs','Compile installer','Verify installer size and version') {
        $step = $Packaging.Timings[$key]
        if (!$step -or $step.Result -cne 'success' -or $step.Duration -isnot [timespan] -or $step.Duration.Ticks -lt 0) {
            throw "Missing or unsuccessful packaging step: $key."
        }
    }
    $w64 = $Trial.Variant -cin 'w64devkit-no-fonts','w64devkit-fonts'
    $operations = @(
        'Clean compiler bundle installation'
        'Compiler tests including pre- and post-test integrity checks'
        'Reject compiler-free downgrade'
        'Remove clean compiler bundle'
        'Install compiler-free baseline'
        'Upgrade to compiler bundle'
        'Check compiler integrity after upgrade'
        if ($w64) { 'Roll back interrupted repair' }
        'Repair compiler bundle'
        'Check compiler integrity after repair'
        'Remove repaired bundle and preserve user files'
        'Reject unmanaged compiler directory'
        'Total lifecycle'
    )
    if ($Lifecycle.Count -ne $operations.Count -or ($Lifecycle.Result -cne 'success') -or
        ($Lifecycle.Operation -join '|') -cne ($operations -join '|')) {
        throw "Expected a successful full installer lifecycle for $($Trial.Variant)."
    }
    $duration = @{}
    $operationTicks = 0L
    foreach ($step in $Lifecycle) {
        $time = [timespan]$step.Duration
        if (!$step.Duration -or $time.Ticks -lt 0) { throw 'Invalid lifecycle duration.' }
        if ($step.Operation -cne 'Total lifecycle') { $operationTicks += $time.Ticks }
        $duration[$step.Operation] = $time.TotalSeconds
    }
    $prepare = $Packaging.Timings['Prepare NSIS inputs'].Duration.TotalSeconds
    $compile = $Packaging.Timings['Compile installer'].Duration.TotalSeconds
    $check = $Packaging.Timings['Verify installer size and version'].Duration.TotalSeconds
    $install = $duration['Clean compiler bundle installation']
    $live = $duration['Total lifecycle']
    $pack = $prepare + $compile + $check
    if ($operationTicks -gt ([timespan]$Lifecycle[-1].Duration).Ticks -or $Elapsed.TotalSeconds -lt ($pack + $live)) {
        throw "Inconsistent lifecycle timings for $($Trial.Variant)."
    }
    $sample = [ordered]@{
        Iteration = $Trial.Iteration
        Variant = $Trial.Variant
        Reader = $Trial.VersionReader
        Mode = $Packaging.Mode
        Bytes = $Packaging.Bytes
        Compile = $compile
        Check = $check
        Install = $install
        Lifecycle = $live
        Total = $Elapsed.TotalSeconds
    }
    if ($Trial.Mode) {
        $sample.Prepare = $prepare
        $sample.Packaging = $pack
        $sample.Upgrade = $duration['Upgrade to compiler bundle']
        $sample.Repair = $duration['Repair compiler bundle']
        $sample.RemoveClean = $duration['Remove clean compiler bundle']
        $sample.RemoveRepaired = $duration['Remove repaired bundle and preserve user files']
        if ($CompareParallelRestore) {
            # The first four operations are the clean-install scenario. Three
            # time their verification separately, outside the operation timer.
            $clean = [timespan]::Zero
            foreach ($step in $Lifecycle[0..3]) {
                $clean += [timespan]$step.Duration
                if ($step.Operation -ceq $operations[1]) { continue }
                if (!$step.Verification -or $step.Verification -ceq '-') { throw 'Missing clean verification time.' }
                $verify = [timespan]$step.Verification
                if ($verify.Ticks -lt 0) { throw 'Invalid clean verification time.' }
                $clean += $verify
            }
            if ($clean.TotalSeconds -gt $live) { throw 'Inconsistent clean scenario timing.' }
            $sample.CleanScenario = $clean.TotalSeconds
        }
        if ($w64) { $sample.Rollback = $duration['Roll back interrupted repair'] }
        if ($w64 -or $CompareParallelRestore) {
            $sample.CompilerTests = $duration['Compiler tests including pre- and post-test integrity checks']
            $sample.VerifyUpgrade = $duration['Check compiler integrity after upgrade']
            $sample.VerifyRepair = $duration['Check compiler integrity after repair']
        }
    } else {
        $read = $Packaging.VersionProfile.VersionReadSeconds
        if ($null -eq $read -or $read -lt 0) { throw 'Inconsistent WinLibs lifecycle timings.' }
        $sample.Read = $read
        $sample.CheckAndInstall = $check + $install
    }
    [pscustomobject]$sample
}

function Format-LifecycleReport([object[]]$Samples, [ValidateSet(1,3)][int]$Rounds,
    [switch]$CompareNativeArchive, [string]$W64devkitVariant, [switch]$CompareParallelRestore) {
    $expected = @(Get-LifecycleSchedule $Rounds -CompareNativeArchive:$CompareNativeArchive `
        -W64devkitVariant $W64devkitVariant -CompareParallelRestore:$CompareParallelRestore)
    $toolchain = if ($W64devkitVariant) { 'w64devkit' } else { 'WinLibs' }
    if (!$expected.Count -or $Samples.Count -ne $expected.Count) { throw "Incomplete $toolchain lifecycle comparison." }
    for ($i = 0; $i -lt $expected.Count; $i++) {
        $row = $Samples[$i]
        if ($row.Variant -cne $expected[$i].Variant -or $row.Reader -cne $expected[$i].VersionReader -or
            $row.Iteration -ne $expected[$i].Iteration -or $row.Mode -cne ($expected[$i].Mode ?? $Samples[0].Mode)) {
            throw "Mismatched $toolchain lifecycle order or compression."
        }
    }
    $archive = $CompareNativeArchive -or $W64devkitVariant -or $CompareParallelRestore
    if ($archive) {
        $columns = [ordered]@{
            Prepare = 'Prepare NSIS inputs'
            Compile = 'NSIS compile'
            Check = 'Size and version check'
            Packaging = 'Packaging'
            Bytes = 'Installer size (MiB)'
            Install = 'Clean setup run'
            Upgrade = 'Upgrade'
            Repair = 'Selective repair'
            RemoveClean = 'Remove clean bundle'
            RemoveRepaired = 'Remove repaired bundle'
        }
        if ($W64devkitVariant) {
            $columns.RemoveClean = 'Uninstall after clean setup'
            $columns.RemoveRepaired = 'Uninstall after repair'
            $columns.Rollback = 'Interrupted repair rollback'
            $baseName = 'Solid LZMA'
            $candidateName = 'Native 7z'
            '## w64devkit solid LZMA vs native 7z restoration'
            ''
            'Both methods ran on the same Windows runner for this kit. Each font variant has its own runner.'
        } elseif ($CompareParallelRestore) {
            $baseName = 'Sequential ZIP'
            $candidateName = 'Parallel ZIP'
            $columns.CleanScenario = 'Clean scenario including verification'
            '## WinLibs sequential vs parallel ZIP restoration'
            ''
            'Both kits use one Windows runner. Fresh restores vary the reader count. Selective repair stays sequential.'
            'The clean scenario sums setup, compiler tests, downgrade rejection, removal and their checks. The 60 s goal covers the entire CI job, which this benchmark does not measure.'
        } else {
            $baseName = 'zlib'
            $candidateName = 'Native ZIP'
            '## WinLibs release zlib vs native ZIP restoration'
            ''
            'Both kits use one Windows runner.'
        }
        if ($W64devkitVariant -or $CompareParallelRestore) {
            $columns.CompilerTests = 'Compiler tests and integrity checks'
            $columns.VerifyUpgrade = 'Verify upgrade'
            $columns.VerifyRepair = 'Verify repair'
        }
        'Trials use disposable IDE fixtures and the default version reader. Times are in seconds.'
        'Packaging includes NSIS input preparation, compilation and the binary check. Setup, upgrade, repair and removal exclude their separate verification steps.'
    } else {
        $columns = [ordered]@{
            Compile = 'NSIS compile'
            Read = 'Version read'
            Check = 'Size and version check'
            Install = 'Clean setup run'
            CheckAndInstall = 'Check + clean setup'
        }
        $baseName = 'PowerShell'
        $candidateName = 'Resource'
        '## WinLibs installer lifecycle with release compression'
        ''
        "One Windows runner, $($Samples[0].Mode) compression and disposable IDE fixtures. Times are in seconds."
        'The check includes the read. Clean setup excludes verification.'
    }
    $columns.Lifecycle = 'Full lifecycle'
    $columns.Total = 'Verified trial'
    "Differences are $candidateName minus $baseName in the same round. Negative values favor $candidateName."
    'The full lifecycle includes all installation and verification steps.'
    'Verified trial includes the stage recheck, companion build, bundle packaging, lifecycle and cleanup. Shared preparation is excluded.'
    if ($Rounds -eq 1) { 'One round is a smoke test only.' }
    else { 'The first two columns show medians. The final column is the median of the three paired differences.' }

    foreach ($kit in ($expected.Variant | Select-Object -Unique)) {
        $rows = @($Samples | Where-Object Variant -CEQ $kit)
        # The validated schedule has one baseline and candidate per kit per
        # round. Filtering preserves round order even for the reversed pair.
        if ($archive) {
            # The first paired round always runs the release baseline first.
            $baseline = @($rows | Where-Object Mode -CEQ $expected[0].Mode)
            $candidate = @($rows | Where-Object Mode -CEQ $expected[1].Mode)
        } else {
            $baseline = @($rows | Where-Object Reader -CEQ PowerShell)
            $candidate = @($rows | Where-Object Reader -CEQ Resource)
        }
        ''
        "### $kit"
        ''
        if ($Rounds -eq 1) {
            "| Metric | $baseName | $candidateName | Difference |"
            '| --- | ---: | ---: | ---: |'
        } else {
            "| Metric | $baseName | $candidateName | Diff 1 | Diff 2 | Diff 3 | Paired median |"
            '| --- | ---: | ---: | ---: | ---: | ---: | ---: |'
        }
        $paired = @{}
        $mid = $Rounds -shr 1
        foreach ($key in $columns.Keys) {
            foreach ($row in $rows) {
                if ($null -eq $row.$key -or ![double]::IsFinite($row.$key) -or $row.$key -lt 0 -or
                    ($key -eq 'Bytes' -and !$row.Bytes)) {
                    throw "Invalid $toolchain lifecycle metric $key."
                }
            }
            $differences = @(for ($i = 0; $i -lt $Rounds; $i++) {
                $candidate[$i].$key - $baseline[$i].$key
            })
            $cells = @(@($baseline.$key | Sort-Object)[$mid], @($candidate.$key | Sort-Object)[$mid]) + $differences
            if ($Rounds -gt 1) {
                $paired[$key] = @($differences | Sort-Object)[$mid]
                $cells += $paired[$key]
            }
            $digits = if ($key -eq 'Read') { '0.######' } else { '0.###' }
            $scale = if ($key -eq 'Bytes') { 1MB } else { 1 }
            $values = foreach ($value in $cells) { ($value / $scale).ToString($digits, [cultureinfo]::InvariantCulture) }
            "| $($columns[$key]) | $($values -join ' | ') |"
        }
        if ($CompareParallelRestore -and $Rounds -eq 3) {
            ''
            if ($paired.Install -lt 0 -and $paired.CleanScenario -lt 0) {
                'Paired medians improved for both clean setup and the clean scenario.'
            } else { 'No consistent improvement across clean setup and the clean scenario.' }
            foreach ($key in 'Upgrade','Repair','Total') {
                if ($paired[$key] -gt 0) { "Review the slower $($columns[$key].ToLowerInvariant()) before rollout." }
            }
        } elseif ($archive -and $Rounds -eq 3) {
            $growth = for ($i = 0; $i -lt $Rounds; $i++) {
                100.0 * ($candidate[$i].Bytes - $baseline[$i].Bytes) / $baseline[$i].Bytes
            }
            $percent = @($growth | Sort-Object)[$mid]
            $seconds = @($candidate.Packaging | Sort-Object)[$mid]
            $target = if ($seconds -lt 60 -and $percent -le 5) { 'met' } else { 'missed' }
            ''
            "Median paired size change $($percent.ToString('0.###', [cultureinfo]::InvariantCulture))%. Packaging and size targets $target (under 60 s and at most 5% larger)."
            $review = @('Install','Upgrade','Repair')
            if ($W64devkitVariant) { $review += 'RemoveClean','RemoveRepaired' }
            foreach ($key in $review) {
                if ($paired[$key] -gt 0) { "Review the slower $($columns[$key].ToLowerInvariant()) before rollout." }
            }
        }
    }
}

function Invoke-LifecycleBenchmark([hashtable]$Comparison) {
    if (!$IsWindows -or $env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
        $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:RUNNER_OS -cne 'Windows' -or
        !$env:RUNNER_TEMP -or !$env:GITHUB_STEP_SUMMARY) {
        throw 'Installer lifecycle comparisons require a manual GitHub-hosted Windows run.'
    }
    $rounds = $Comparison.Rounds
    $samples = foreach ($trial in Get-LifecycleSchedule @Comparison) {
        $label = "[$($trial.Iteration)/$Rounds] $($trial.Variant) / $($trial.Mode ?? $trial.VersionReader)"
        Write-Host $label
        $options = Get-LifecycleInstallerOptions $trial
        $packaging = @{}
        $lifecycle = [Collections.Generic.List[object]]::new()
        $timer = [Diagnostics.Stopwatch]::StartNew()
        & "$PSScriptRoot/Test-Installer.ps1" @options -PackagingMetrics $packaging -LifecycleMetrics $lifecycle | Out-Host
        $timer.Stop()
        $sample = Get-LifecycleSample $trial $packaging $lifecycle $timer.Elapsed `
            -CompareParallelRestore:($Comparison['CompareParallelRestore'] -eq $true)
        Write-Host "[OK] $label $($sample | ConvertTo-Json -Compress)"
        $sample
    }
    $summary = Format-LifecycleReport -Samples $samples @Comparison
    $summary | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8
    $summary | Write-Host
}

function Invoke-WinLibsLifecycleBenchmark([ValidateSet(1,3)][int]$Rounds = 3, [switch]$CompareNativeArchive,
    [switch]$CompareParallelRestore) {
    Invoke-LifecycleBenchmark @{ Rounds = $Rounds; CompareNativeArchive = $CompareNativeArchive
        CompareParallelRestore = $CompareParallelRestore }
}

function Invoke-W64devkitLifecycleBenchmark {
    param(
        [Parameter(Mandatory)][ValidateSet('w64devkit-no-fonts','w64devkit-fonts', IgnoreCase=$false)][string]$Variant,
        [ValidateSet(1,3)][int]$Rounds = 1
    )
    Invoke-LifecycleBenchmark @{ Rounds = $Rounds; W64devkitVariant = $Variant }
}

Export-ModuleMember -Function Invoke-WinLibsLifecycleBenchmark, Invoke-W64devkitLifecycleBenchmark
