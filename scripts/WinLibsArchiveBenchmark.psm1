#requires -Version 7.0
# Disposable packaging experiment. No setup integration in the benchmark.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/WinLibsArchive.psm1" -Scope Local
Import-Module "$PSScriptRoot/WinLibsPackaging.psm1" -Scope Local

function Get-WinLibsArchiveTrials([ValidateSet(1,3)][int]$Rounds) {
    $variants = 'winlibs-no-fonts','winlibs-fonts'
    $modes = 'zlib','reuse'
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

function New-WinLibsArchiveProbe([string]$Stage, $Manifest, $Packages, [string]$Cache) {
    $group = Get-WinLibsProbeInclude $Stage $Manifest
    $archive = New-WinLibsArchiveInputs (Join-Path $Stage 'WinLibsProbe') $Manifest $Packages $Cache

    # Change only the generated file groups in the disposable include. The
    # application, fonts, index, scanner and uninstall list keep release zlib.
    $commands = [string[]]@(
        '  SetOutPath "$INSTDIR\WinLibsProbe"'
        '  SetCompress off'
        '  File "WinLibsProbe\x86.zip"'
        '  File "WinLibsProbe\x64.zip"'
        '  SetCompress auto'
        '  File "WinLibsProbe\copies.tsv"'
        foreach ($extra in $archive.Extras.Values) {
            $relative = $extra.Replace('/', '\')
            '  SetOutPath "$INSTDIR\' + $relative.Substring(0, $relative.LastIndexOf('\')) + '"'
            '  File "${DEVCPP_PAYLOAD}\' + $relative + '"'
        }
    )
    $group.Lines.RemoveRange($group.Start, $group.End - $group.Start)
    $group.Lines.InsertRange($group.Start, $commands)
    [IO.File]::WriteAllLines($group.Path, $group.Lines, [Text.Encoding]::UTF8)
    return $archive
}

function Expand-WinLibsArchiveProbe([string]$Root, $Probe) {
    Expand-WinLibsArchiveInputs $Root (Join-Path $Root 'WinLibsProbe') $Probe
}

function Format-WinLibsArchiveReport([object[]]$Samples, [ValidateSet(1,3)][int]$Rounds) {
    $expected = @(Get-WinLibsArchiveTrials $Rounds)
    if ($Samples.Count -ne $expected.Count) { throw 'Incomplete WinLibs archive comparison.' }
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
            $sample.Mode -cne $trial.Mode -or $sample.VerifiedFiles -le 0 -or
            $sample.InstallerBytes -le 0 -or $sample.PeakWorkingSetBytes -le 0) {
            throw 'Invalid WinLibs archive trial.'
        }
        foreach ($key in $columns.Keys) {
            if ($null -eq $sample.$key -or ![double]::IsFinite($sample.$key) -or $sample.$key -lt 0) {
                throw "Invalid WinLibs archive metric $key."
            }
        }
    }
    '## WinLibs release zlib vs compressed ZIP reuse'
    'One runner, disposable IDE fixtures. Outputs are inspected only. ZIP reuse includes preparation on every trial.'
    'Packaging excludes shared staging. Extraction includes ZIP verification, expansion and copies.'
    if ($Rounds -eq 1) { 'One round is a smoke test only.' }
    else { 'Columns show medians. Paired differences are reuse minus zlib within each round.' }
    $mid = $Rounds -shr 1
    foreach ($variant in 'winlibs-no-fonts','winlibs-fonts') {
        $kit = @($Samples | Where-Object Variant -CEQ $variant)
        $base = @($kit | Where-Object Mode -CEQ 'zlib')
        $reuse = @($kit | Where-Object Mode -CEQ 'reuse')
        $first = $reuse[0]
        foreach ($row in $kit) {
            if ($row.VerifiedFiles -ne $first.VerifiedFiles -or $row.InputBytes -ne $first.InputBytes -or
                ($row.Mode -ceq 'reuse' -and ($row.UniqueFiles -ne $first.UniqueFiles -or
                $row.CopiedFiles -ne $first.CopiedFiles -or $row.UniqueFiles -le 0 -or $row.CopiedFiles -lt 0))) {
                throw 'Inconsistent WinLibs archive coverage.'
            }
        }
        ''
        "### $variant"
        "Verified $($first.VerifiedFiles) files per trial. Reused $($first.UniqueFiles) ZIP entries and restored $($first.CopiedFiles) duplicate paths."
        ''
        if ($Rounds -eq 1) { '| Metric | zlib | Reuse | Difference |' }
        else { '| Metric | zlib | Reuse | Paired median |' }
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

Export-ModuleMember -Function Get-WinLibsArchiveTrials, New-WinLibsArchiveProbe, Expand-WinLibsArchiveProbe, Format-WinLibsArchiveReport
