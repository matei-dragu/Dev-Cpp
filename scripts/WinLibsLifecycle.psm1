#requires -Version 7.0
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/WinLibsPackaging.psm1" -Scope Local
Import-Module "$PSScriptRoot/WinLibsArchiveBenchmark.psm1" -Scope Local

function Get-LifecycleSchedule([int]$Rounds, [switch]$CompareNativeArchive) {
    if ($CompareNativeArchive) {
        # Reuse the alternating order, never the packaging-only probe or its extraction code.
        foreach ($trial in Get-WinLibsArchiveTrials $Rounds) {
            [pscustomobject]@{
                Iteration = $trial.Iteration
                Variant = $trial.Variant
                VersionReader = 'Default'
                Mode = switch -CaseSensitive ($trial.Mode) {
                    'reuse' { 'winlibs-zip' }
                    'zlib' { 'zlib' }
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
    # Pin both arms so the zlib and reader trials never inherit the ZIP default.
    $options.WinLibsArchive = $Trial.Mode -ceq 'winlibs-zip'
    if ($Trial.VersionReader -cne 'Default') { $options.BenchmarkVersionReader = $Trial.VersionReader }
    return $options
}

function Get-LifecycleSample($Trial, [hashtable]$Packaging, [object[]]$Lifecycle, [timespan]$Elapsed) {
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
        throw 'Inconsistent WinLibs lifecycle timings.'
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
    } else {
        $read = $Packaging.VersionProfile.VersionReadSeconds
        if ($null -eq $read -or $read -lt 0) { throw 'Inconsistent WinLibs lifecycle timings.' }
        $sample.Read = $read
        $sample.CheckAndInstall = $check + $install
    }
    [pscustomobject]$sample
}

function Format-LifecycleReport([object[]]$Samples, [ValidateSet(1,3)][int]$Rounds, [switch]$CompareNativeArchive) {
    $expected = @(Get-LifecycleSchedule $Rounds -CompareNativeArchive:$CompareNativeArchive)
    if ($Samples.Count -ne $expected.Count) { throw 'Incomplete WinLibs lifecycle comparison.' }
    for ($i = 0; $i -lt $expected.Count; $i++) {
        $row = $Samples[$i]
        if ($row.Variant -cne $expected[$i].Variant -or $row.Reader -cne $expected[$i].VersionReader -or
            $row.Iteration -ne $expected[$i].Iteration -or $row.Mode -cne ($expected[$i].Mode ?? $Samples[0].Mode)) {
            throw 'Mismatched WinLibs lifecycle order or compression.'
        }
    }
    if ($CompareNativeArchive) {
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
        $baseName = 'zlib'
        $candidateName = 'Native ZIP'
        '## WinLibs release zlib vs native ZIP restoration'
        ''
        'Both kits use one Windows runner, disposable IDE fixtures and the default version reader. Times are in seconds.'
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

    foreach ($kit in 'winlibs-no-fonts','winlibs-fonts') {
        $rows = @($Samples | Where-Object Variant -CEQ $kit)
        # The validated schedule has one baseline and candidate per kit per
        # round. Filtering preserves round order even for the reversed pair.
        if ($CompareNativeArchive) {
            $baseline = @($rows | Where-Object Mode -CEQ 'zlib')
            $candidate = @($rows | Where-Object Mode -CEQ 'winlibs-zip')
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
                    throw "Invalid WinLibs lifecycle metric $key."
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
        if ($CompareNativeArchive -and $Rounds -eq 3) {
            $growth = for ($i = 0; $i -lt $Rounds; $i++) {
                100.0 * ($candidate[$i].Bytes - $baseline[$i].Bytes) / $baseline[$i].Bytes
            }
            $percent = @($growth | Sort-Object)[$mid]
            $seconds = @($candidate.Packaging | Sort-Object)[$mid]
            $target = if ($seconds -lt 60 -and $percent -le 5) { 'met' } else { 'missed' }
            ''
            "Median paired size change $($percent.ToString('0.###', [cultureinfo]::InvariantCulture))%. Packaging and size targets $target (under 60 s and at most 5% larger)."
            foreach ($key in 'Install','Upgrade','Repair') {
                if ($paired[$key] -gt 0) { "Review the slower $($columns[$key].ToLowerInvariant()) before rollout." }
            }
        }
    }
}

function Invoke-WinLibsLifecycleBenchmark([ValidateSet(1,3)][int]$Rounds = 3, [switch]$CompareNativeArchive) {
    if (!$IsWindows -or $env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
        $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:RUNNER_OS -cne 'Windows' -or
        !$env:RUNNER_TEMP -or !$env:GITHUB_STEP_SUMMARY) {
        throw 'WinLibs lifecycle comparisons require a manual GitHub-hosted Windows run.'
    }
    $samples = foreach ($trial in Get-LifecycleSchedule $Rounds -CompareNativeArchive:$CompareNativeArchive) {
        $label = "[$($trial.Iteration)/$Rounds] $($trial.Variant) / $($trial.Mode ?? $trial.VersionReader)"
        Write-Host $label
        $options = Get-LifecycleInstallerOptions $trial
        $packaging = @{}
        $lifecycle = [Collections.Generic.List[object]]::new()
        $timer = [Diagnostics.Stopwatch]::StartNew()
        & "$PSScriptRoot/Test-Installer.ps1" @options -PackagingMetrics $packaging -LifecycleMetrics $lifecycle | Out-Host
        $timer.Stop()
        $sample = Get-LifecycleSample $trial $packaging $lifecycle $timer.Elapsed
        Write-Host "[OK] $label $($sample | ConvertTo-Json -Compress)"
        $sample
    }
    $summary = Format-LifecycleReport $samples $Rounds -CompareNativeArchive:$CompareNativeArchive
    $summary | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8
    $summary | Write-Host
}

Export-ModuleMember -Function Invoke-WinLibsLifecycleBenchmark
