#requires -Version 7.0
# Disposable packaging experiment. Only the benchmark reconstructs these files.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/ToolchainArchives.psm1" -Scope Local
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
    if ($Manifest.variant -cne 'winlibs-no-fonts' -or $Manifest.files.Count -ne $Manifest.fileCount -or
        $Packages.Count -ne 2 -or ($Packages.host | Sort-Object) -join ',' -cne 'x64,x86') {
        throw 'Expected the verified WinLibs stage and two UCRT archives.'
    }
    $group = Get-WinLibsProbeInclude $Stage $Manifest
    $directory = Join-Path $Stage 'WinLibsProbe'
    $null = New-Item -ItemType Directory -Path $directory
    # Only match exact, safe paths from the newly verified staging inventory.
    $remaining = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($file in $Manifest.files) {
        if ($file.path -cnotmatch '\Atoolchains/winlibs/[A-Za-z0-9._+@/ \[\]()-]+\z' -or
            $file.path -match '/(\.{0,2}/|[^/]*[. ](/|$))|/$' -or !$seen.Add($file.path) -or
            $file.sha256 -cnotmatch '\A[0-9a-f]{64}\z' -or $file.size -lt 0) {
            throw "Invalid WinLibs inventory entry '$($file.path)'."
        }
        $remaining.Add($file.path, $file)
    }

    $roots = @{ x86 = 'mingw32'; x64 = 'mingw64' }
    $unique = @{}
    $copies = [Collections.Generic.List[string]]::new()
    $digests = @{}
    $compressed = 0L
    foreach ($pkg in $Packages) {
        if ($pkg.format -cne 'zip' -or $pkg.runtime -cne 'ucrt' -or
            $pkg.installDirectory -cne "toolchains/winlibs/ucrt/$($pkg.host)" -or
            $pkg.root -cne $roots[$pkg.host]) {
            throw 'Unexpected WinLibs ZIP layout.'
        }
        $source = Get-ReleaseArchive $pkg $Cache -Offline
        $name = "$($pkg.host).zip"
        $path = Join-Path $directory $name
        [IO.File]::Copy($source, $path)
        # Never open retained entries for writing. Update copies their compressed
        # streams and rewrites the ZIP directory when duplicate entries are deleted.
        $zip = [IO.Compression.ZipFile]::Open($path, [IO.Compression.ZipArchiveMode]::Update)
        try {
            $prefix = "$($pkg.root)/"
            foreach ($entry in @($zip.Entries)) {
                if (!$entry.Name -and !$entry.Length) { $entry.Delete(); continue }
                if (!$entry.FullName.StartsWith($prefix, [StringComparison]::Ordinal)) {
                    throw "Unexpected ZIP root in '$($entry.FullName)'."
                }
                $relative = "$($pkg.installDirectory)/" + $entry.FullName.Substring($prefix.Length)
                if (!$remaining.ContainsKey($relative) -or $remaining[$relative].size -ne $entry.Length) {
                    throw "Unmatched, duplicate or wrong-sized ZIP entry '$relative'."
                }
                $file = $remaining[$relative]
                $null = $remaining.Remove($relative)
                if ($unique.ContainsKey($file.sha256)) {
                    $first = $unique[$file.sha256]
                    if ($first.size -ne $file.size) { throw 'Inconsistent duplicate size.' }
                    $copies.Add("$($first.path)`t$relative")
                    $entry.Delete()
                } else {
                    $unique[$file.sha256] = $file
                    $compressed += $entry.CompressedLength
                }
            }
        } finally { $zip.Dispose() }
        $digests[$name] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
    }

    # Fail on missing upstream files instead of silently packaging them from the stage.
    $extras = @('toolchains/winlibs/default-runtime.txt')
    foreach ($pkg in $Packages) {
        $specs = @($remaining.Keys | Where-Object {
            $_.StartsWith("$($pkg.installDirectory)/lib/gcc/", [StringComparison]::Ordinal) -and
                $_.EndsWith('/specs', [StringComparison]::Ordinal)
        })
        if ($specs.Count -ne 1) { throw 'Expected one generated specs file per WinLibs architecture.' }
        $extras += $specs[0]
    }
    if ($remaining.Count -ne 3 -or !$remaining.ContainsKey($extras[0])) { throw 'Incomplete WinLibs ZIP inventory.' }
    $index = Join-Path $directory 'copies.tsv'
    [IO.File]::WriteAllLines($index, $copies)
    $digests['copies.tsv'] = (Get-FileHash -LiteralPath $index -Algorithm SHA256).Hash

    # Change only the generated file groups in the disposable include. The
    # application, fonts, index, scanner and uninstall list keep release zlib.
    $commands = [string[]]@(
        '  SetOutPath "$INSTDIR\WinLibsProbe"'
        '  SetCompress off'
        '  File "WinLibsProbe\x86.zip"'
        '  File "WinLibsProbe\x64.zip"'
        '  SetCompress auto'
        '  File "WinLibsProbe\copies.tsv"'
        foreach ($extra in $extras) {
            $relative = $extra.Replace('/', '\')
            '  SetOutPath "$INSTDIR\' + $relative.Substring(0, $relative.LastIndexOf('\')) + '"'
            '  File "${DEVCPP_PAYLOAD}\' + $relative + '"'
        }
    )
    $group.Lines.RemoveRange($group.Start, $group.End - $group.Start)
    $group.Lines.InsertRange($group.Start, $commands)
    [IO.File]::WriteAllLines($group.Path, $group.Lines, [Text.Encoding]::UTF8)
    [pscustomobject]@{
        Directory = $directory
        Packages = $Packages
        Digests = $digests
        UniqueFiles = $unique.Count
        CopiedFiles = $copies.Count
        CompressedBytes = $compressed
    }
}

function Expand-WinLibsArchiveProbe([string]$Root, $Probe) {
    $directory = Join-Path $Root 'WinLibsProbe'
    # Bind every ZIP and the copy instructions to the files validated before
    # compilation. Never extract arbitrary archive names or overwrite an output.
    foreach ($name in $Probe.Digests.Keys) {
        if ((Get-FileHash -LiteralPath (Join-Path $directory $name) -Algorithm SHA256).Hash -cne $Probe.Digests[$name]) {
            throw "Changed WinLibs probe input '$name'."
        }
    }
    $count = 0
    $bytes = 0L
    foreach ($pkg in $Probe.Packages) {
        $zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $directory "$($pkg.host).zip"))
        try {
            foreach ($entry in $zip.Entries) {
                $relative = "$($pkg.installDirectory)/" + $entry.FullName.Substring($pkg.root.Length + 1)
                $destination = [IO.Path]::Combine($Root, $relative)
                $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $destination, $false)
                $count++
                $bytes += $entry.CompressedLength
            }
        } finally { $zip.Dispose() }
    }
    if ($count -ne $Probe.UniqueFiles -or $bytes -ne $Probe.CompressedBytes) {
        throw 'Unexpected retained WinLibs ZIP inventory.'
    }
    $copies = [IO.File]::ReadAllLines((Join-Path $directory 'copies.tsv'))
    if ($copies.Length -ne $Probe.CopiedFiles) { throw 'Incomplete WinLibs copy map.' }
    foreach ($copy in $copies) {
        $source, $target = $copy.Split("`t")
        $destination = [IO.Path]::Combine($Root, $target)
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
        [IO.File]::Copy([IO.Path]::Combine($Root, $source), $destination)
    }
    # The benchmark caller now performs the normal full staged tree comparison.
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
