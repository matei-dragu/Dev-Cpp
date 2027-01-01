#requires -Version 7.0
# Exercise schedules and reports in memory. Never invoke setup or touch the registry.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$module = Import-Module "$PSScriptRoot/../WinLibsLifecycle.psm1" -Scope Local -PassThru
& $module {
    function Assert-Rejected([scriptblock]$Action, [string]$Reason) {
        try { & $Action }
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
        [pscustomobject]@{ Operation = $step; Result = 'success'; Duration = '00:00:00.10' }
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
    $live = $live[0..3]
    Assert-Rejected $sample 'successful full'
}
Write-Host '[OK] WinLibs release compression, full lifecycle checks and paired reader reports for both kits.'
