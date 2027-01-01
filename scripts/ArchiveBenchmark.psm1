#requires -Version 7.0
# Paired packaging trials share the same order and acceptance criteria.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

function Get-ArchiveBenchmarkTrials([ValidateSet(1,3)][int]$Rounds, [ValidateSet('WinLibs','w64devkit')][string]$Toolchain) {
    $id = $Toolchain.ToLowerInvariant()
    $variants = "$id-no-fonts","$id-fonts"
    $baseline = if ($id -eq 'winlibs') { 'zlib' } else { 'solid-lzma' }
    $modes = $baseline,'reuse'
    for ($round = 1; $round -le $Rounds; $round++) {
        foreach ($variant in $variants) {
            foreach ($mode in $modes) {
                [pscustomobject]@{ Variant = $variant; Mode = $mode; Iteration = $round }
            }
        }
        [array]::Reverse($variants)
        [array]::Reverse($modes)
    }
}

function Format-ArchiveBenchmarkReport([object[]]$Samples, [ValidateSet(1,3)][int]$Rounds,
    [ValidateSet('WinLibs','w64devkit')][string]$Toolchain) {
    $expected = @(Get-ArchiveBenchmarkTrials $Rounds $Toolchain)
    $baseline = $expected[0].Mode
    $zip = $Toolchain -eq 'WinLibs'
    if ($Samples.Count -ne $expected.Count) { throw "Incomplete $Toolchain archive comparison." }
    $columns = [ordered]@{
        PlanSeconds = 'Prepare inputs (s)'
        CompileSeconds = 'NSIS (s)'
        BinaryCheckSeconds = 'Size and version (s)'
        PackagingSeconds = 'Packaging including preparation and checks (s)'
        ExtractSeconds = 'Extract and reconstruct (s)'
        VerifySeconds = 'Verify SHA-256 (s)'
        CleanupSeconds = 'Cleanup (s)'
        IterationSeconds = 'Verified trial (s)'
        InstallerBytes = 'Output (MiB)'
        PeakWorkingSetBytes = 'NSIS peak (MiB)'
    }
    for ($i = 0; $i -lt $Samples.Count; $i++) {
        $sample = $Samples[$i]
        $trial = $expected[$i]
        if ($sample.Variant -cne $trial.Variant -or $sample.Iteration -ne $trial.Iteration -or
            $sample.Mode -cne $trial.Mode -or $sample.VerifiedFiles -le 0 -or $sample.InputBytes -le 0 -or
            $sample.InstallerBytes -le 0 -or $sample.PeakWorkingSetBytes -le 0) {
            throw "Invalid $Toolchain archive trial."
        }
        foreach ($key in $columns.Keys) {
            if ($null -eq $sample.$key -or ![double]::IsFinite($sample.$key) -or $sample.$key -lt 0) {
                throw "Invalid $Toolchain archive metric $key."
            }
        }
    }
    if ($zip) {
        '## WinLibs release zlib vs compressed ZIP reuse'
        'Extraction includes ZIP verification, expansion and copies.'
    } else {
        '## w64devkit solid LZMA vs 7z reuse'
        'Extraction includes checking the embedded archive and expanding it with the pinned 7-Zip reader.'
    }
    'One runner, disposable IDE fixtures. Outputs are inspected only. Packaging includes per-trial preparation and excludes shared staging.'
    if ($Rounds -eq 1) { 'One round is a smoke test only.' }
    else { "Columns show medians. Paired differences are reuse minus $baseline within each round." }
    $mid = $Rounds -shr 1
    foreach ($variant in ($expected.Variant | Select-Object -Unique)) {
        $kit = @($Samples | Where-Object Variant -CEQ $variant)
        $base = @($kit | Where-Object Mode -CEQ $baseline)
        $reuse = @($kit | Where-Object Mode -CEQ 'reuse')
        $first = $reuse[0]
        foreach ($row in $kit) {
            if ($row.VerifiedFiles -ne $first.VerifiedFiles -or $row.InputBytes -ne $first.InputBytes -or
                ($zip -and $row.Mode -ceq 'reuse' -and ($row.UniqueFiles -ne $first.UniqueFiles -or
                $row.CopiedFiles -ne $first.CopiedFiles -or $row.UniqueFiles -le 0 -or $row.CopiedFiles -lt 0))) {
                throw "Inconsistent $Toolchain archive coverage."
            }
        }
        ''
        "### $variant"
        "Verified $($first.VerifiedFiles) files per trial."
        if ($zip) { "Reused $($first.UniqueFiles) ZIP entries and restored $($first.CopiedFiles) duplicate paths." }
        ''
        if ($Rounds -eq 1) { "| Metric | $baseline | Reuse | Difference |" }
        else { "| Metric | $baseline | Reuse | Paired median |" }
        '| --- | ---: | ---: | ---: |'
        foreach ($key in $columns.Keys) {
            $scale = if ($key.EndsWith('Bytes')) { 1MB } else { 1 }
            $diff = for ($i = 0; $i -lt $Rounds; $i++) { $reuse[$i].$key - $base[$i].$key }
            $values = foreach ($set in @($base.$key), @($reuse.$key), @($diff)) {
                (@($set | Sort-Object)[$mid] / $scale).ToString('0.###', [cultureinfo]::InvariantCulture)
            }
            "| $($columns[$key]) | $($values -join ' | ') |"
        }
        if ($Rounds -eq 3) {
            $seconds = @($reuse.PackagingSeconds | Sort-Object)[$mid]
            $growth = for ($i = 0; $i -lt $Rounds; $i++) {
                100.0 * ($reuse[$i].InstallerBytes - $base[$i].InstallerBytes) / $base[$i].InstallerBytes
            }
            $percent = @($growth | Sort-Object)[$mid]
            $target = if ($seconds -lt 60 -and $percent -le 5) { 'met' } else { 'missed' }
            ''
            "Paired size change $([math]::Round($percent, 2))%. Targets $target (under 60 s and at most 5% larger)."
        }
    }
}

Export-ModuleMember -Function Get-ArchiveBenchmarkTrials, Format-ArchiveBenchmarkReport
