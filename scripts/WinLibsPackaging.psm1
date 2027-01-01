#requires -Version 7.0
# Each trial uses a freshly generated include and a private copy of the staged script.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

function Get-WinLibsPackagingTrials([ValidateSet(1, 3)][int]$Rounds, [string[]]$Variant = @('winlibs-no-fonts'),
    [switch]$CompareUninstall, [switch]$CompareBuffers, [switch]$CompareVersionReaders, [switch]$RepeatVersionReads,
    [switch]$CompareVersionResource) {
    if ($CompareVersionReaders -and $RepeatVersionReads) { throw 'Choose either single or repeated version reads.' }
    if ($CompareVersionResource -and ($CompareVersionReaders -or $RepeatVersionReads)) {
        throw 'The resource comparison cannot be combined with other version comparisons.'
    }
    $fontPair = $Variant.Count -eq 2 -and $Variant[0] -ceq 'winlibs-no-fonts' -and $Variant[1] -ceq 'winlibs-fonts'
    if ($CompareVersionReaders -or $RepeatVersionReads -or $CompareVersionResource) {
        if ($CompareUninstall -or $CompareBuffers) {
            throw 'The version reader comparison cannot be combined with uninstall or buffer comparisons.'
        }
        $plainOnly = $Variant.Count -eq 1 -and $Variant[0] -ceq 'winlibs-no-fonts'
        if (!$plainOnly -and !($CompareVersionResource -and $fontPair)) {
            throw 'This comparison requires only winlibs-no-fonts unless comparing PE resources on the WinLibs font pair.'
        }
        # Keep each reader pair adjacent. Reverse both orders without changing the caller's baseline kit.
        $kits = $Variant.Clone()
        $readers = if ($CompareVersionResource) { 'PowerShell', 'Resource' } else { 'PowerShell', 'Direct' }
        for ($round = 1; $round -le $Rounds; $round++) {
            foreach ($kit in $kits) {
                foreach ($reader in $readers) {
                    [pscustomobject]@{
                        Iteration = $round
                        Variant = $kit
                        Strategy = 'DirectInclude'
                        InlineUninstall = $false
                        BufferMiB = 32
                        VersionReader = $reader
                    }
                }
            }
            [array]::Reverse($kits)
            [array]::Reverse($readers)
        }
        return
    }
    if ($CompareBuffers) {
        if ($CompareUninstall -or $Variant.Count -ne 1 -or $Variant[0] -cne 'winlibs-no-fonts') {
            throw 'The buffer comparison requires only winlibs-no-fonts and cannot be combined with other comparisons.'
        }
        # Each size occupies three different positions. Every candidate runs
        # both before and after the 32 MiB baseline across the three rounds.
        $orders = (32,4,64,16), (4,16,32,64), (16,64,4,32)
        for ($round = 1; $round -le $Rounds; $round++) {
            foreach ($size in $orders[$round - 1]) {
                [pscustomobject]@{
                    Iteration = $round
                    Variant = $Variant[0]
                    Strategy = 'DirectInclude'
                    InlineUninstall = $false
                    BufferMiB = $size
                }
            }
        }
        return
    }
    if ($CompareUninstall -and ($Variant.Count -ne 1 -or $Variant[0] -cne 'winlibs-no-fonts')) {
        throw 'The uninstall comparison requires only winlibs-no-fonts.'
    }
    if ($Variant.Count -eq 1 -and $Variant[0] -cin 'winlibs-no-fonts','winlibs-fonts') {
        $candidate = if ($CompareUninstall) { 'DirectInclude' } else { 'Recursive' }
        $pair = @(
            @{ Variant = $Variant[0]; Strategy = 'Grouped' }
            @{ Variant = $Variant[0]; Strategy = $candidate }
        )
    } elseif ($fontPair) {
        $pair = @(
            @{ Variant = $Variant[0]; Strategy = 'Grouped' }
            @{ Variant = $Variant[1]; Strategy = 'Grouped' }
        )
    } else {
        throw 'Choose one WinLibs variant or the pair winlibs-no-fonts,winlibs-fonts.'
    }
    for ($round = 1; $round -le $Rounds; $round++) {
        foreach ($entry in $pair) {
            [pscustomobject]@{
                Iteration = $round
                Variant = $entry.Variant
                Strategy = $entry.Strategy
                InlineUninstall = $CompareUninstall -and $entry.Strategy -ceq 'Grouped'
            }
        }
        [array]::Reverse($pair)
    }
}

function Assert-WinLibsUninstallCommands([string[]]$Commands, $Manifest) {
    # Only benchmark exact parent assignments and deletions from the verified manifest.
    $parent = $null
    $index = 0
    foreach ($line in $Commands) {
        if ($line -cmatch '^  StrCpy \$BundleParent "\$INSTDIR\\(toolchains\\winlibs(?:\\[^"]+)?)"$') {
            $parent = $Matches[1].Replace('\', '/')
        } elseif ($parent -and $line -cmatch '^  Delete "\$BundleParent\\([^"\\/]+)"$' -and
            $index -lt $Manifest.fileCount -and $Manifest.files[$index].path -ceq ($parent + '/' + $Matches[1])) {
            $index++
        } else {
            throw "Unexpected WinLibs uninstall instruction at file $index."
        }
    }
    if ($index -ne $Manifest.fileCount) { throw 'Incomplete WinLibs uninstall list.' }
}

function Set-WinLibsPackagingProbe([string]$Stage, $Manifest, $Trial, [string]$Source) {
    if ($Manifest.variant -cne 'winlibs-no-fonts' -or $Trial.Strategy -cnotin 'Grouped', 'Recursive', 'DirectInclude') {
        throw 'Expected a verified WinLibs stage and a known benchmark strategy.'
    }
    $bufferDirective = ''
    if ($Trial.PSObject.Properties['BufferMiB']) {
        $fontReader = $Trial.Variant -ceq 'winlibs-fonts' -and $Trial.BufferMiB -eq 32 -and
            $Trial.PSObject.Properties['VersionReader'] -and $Trial.VersionReader -cin 'PowerShell','Resource'
        if ($Trial.BufferMiB -isnot [int] -or $Trial.BufferMiB -notin 4,16,32,64 -or
            ($Trial.Variant -cne 'winlibs-no-fonts' -and !$fontReader) -or $Trial.Strategy -cne 'DirectInclude' -or $Trial.InlineUninstall) {
            throw 'Invalid WinLibs output buffer trial.'
        }
        # Set the buffer only after all File commands, just before the script-end marker.
        $bufferDirective = "FileBufSize $($Trial.BufferMiB)`r`n"
    }
    $group = Get-WinLibsProbeInclude $Stage $Manifest
    $include = $group.Path
    $lines = $group.Lines
    $files = $group.Start
    $endFiles = $group.End
    $remove = $group.RemoveStart
    $endRemove = $group.RemoveEnd
    $commands = $group.Commands
    if ($Trial.InlineUninstall) {
        # Recreate the old macro only for the uninstall comparison's baseline.
        # The other trials measure the same direct include as normal builds.
        $lines.RemoveAt($remove)
        $lines.InsertRange($remove, $commands)
        $endRemove = $remove + $commands.Length
    }
    # The NSIS preprocessor writes these during macro expansion. Distinct files
    # avoid stdout buffering and let us detect missing or repeated expansions.
    $prefix = [IO.Path]::GetRandomFileName()
    $lines.Insert($endRemove, '!appendfile "' + $prefix + '.delete-end" "1"')
    $lines.Insert($remove, '!appendfile "' + $prefix + '.delete-start" "1"')
    $lines.Insert($endFiles, '!appendfile "' + $prefix + '.files-end" "1"')
    if ($Trial.Strategy -eq 'Recursive') {
        # Change only how NSIS reads the verified tree. The uninstaller still
        # has one exact Delete per file and never removes a directory recursively.
        $lines.RemoveRange($files, $endFiles - $files)
        $lines.Insert($files, '  File /r "${DEVCPP_PAYLOAD}\toolchains\winlibs\*"')
        $lines.Insert($files, '  SetOutPath "$INSTDIR\toolchains\winlibs"')
    }
    $lines.Insert($files, '!appendfile "' + $prefix + '.files-start" "1"')
    [IO.File]::WriteAllLines($include, $lines, [Text.Encoding]::UTF8)

    # Put the last marker after the entire script, including the uninstall section.
    # Copy the original bytes each time so markers cannot accumulate across trials.
    $path = Join-Path $Stage $prefix
    [IO.File]::Copy($Source, "$path.nsi")
    $end = '!appendfile "' + $prefix + '.script-end" "1"'
    [IO.File]::AppendAllText("$path.nsi", "`r`n$bufferDirective$end`r`n", [Text.Encoding]::ASCII)
    return $path
}

function Get-WinLibsProbeInclude([string]$Stage, $Manifest) {
    $include = Join-Path $Stage 'installer/ToolchainFiles.nsh'
    $lines = [Collections.Generic.List[string]]::new([IO.File]::ReadAllLines($include))
    $files = $lines.IndexOf('!macro InstallBundledFiles') + 1
    $endFiles = $lines.IndexOf('!macroend', $files)
    $remove = $lines.IndexOf('!macro RemoveBundledFiles') + 1
    $endRemove = $lines.IndexOf('  IfErrors bundle_locked', $remove)
    if (!$files -or $endFiles -le $files -or $remove -ne $endFiles + 2 -or $endRemove -ne $remove + 1 -or
        $lines[0] -cne '!define BUNDLE_DIR "toolchains\winlibs"' -or
        ($endFiles - $files) % 2 -or $lines[$remove] -cne '!include "installer\WinLibsUninstall.nsh"') {
        throw 'Unexpected WinLibs include. Review the packaging benchmark boundaries.'
    }
    # Never replace a new instruction or a safety check added to this macro.
    for ($i = $files; $i -lt $endFiles; $i += 2) {
        if ($lines[$i] -cnotmatch '^  SetOutPath "\$INSTDIR\\(toolchains\\winlibs(?:\\[^"]+)?)"$' -or
            $lines[$i + 1] -cne ('  File "${DEVCPP_PAYLOAD}\' + $Matches[1] + '\*"')) {
            throw "Unexpected WinLibs file group at line $($i + 1)."
        }
    }

    $commands = [IO.File]::ReadAllLines((Join-Path $Stage 'installer/WinLibsUninstall.nsh'))
    Assert-WinLibsUninstallCommands $commands $Manifest
    @{
        Path = $include; Lines = $lines; Start = $files; End = $endFiles
        RemoveStart = $remove; RemoveEnd = $endRemove; Commands = $commands
    }
}

function Read-WinLibsPackagingProbe([string]$Prefix, $Compilation) {
    $previous = $Compilation.StartedUtc
    $times = foreach ($suffix in 'files-start', 'files-end', 'delete-start', 'delete-end', 'script-end') {
        $path = "$Prefix.$suffix"
        if (![IO.File]::Exists($path) -or [IO.File]::ReadAllText($path).Trim() -cne '1') {
            throw "Missing or repeated NSIS timing marker '$suffix'."
        }
        $timestamp = [IO.File]::GetLastWriteTimeUtc($path)
        if ($timestamp -lt $previous -or $timestamp -gt $Compilation.ExitedUtc) {
            throw "NSIS timing marker '$suffix' is out of order or outside the compiler process."
        }
        $previous = $timestamp
        $timestamp
    }
    $file = ($times[1] - $times[0]).TotalSeconds
    $delete = ($times[3] - $times[2]).TotalSeconds
    $after = ($Compilation.ExitedUtc - $times[4]).TotalSeconds
    # Keep the stopwatch as the compile total. Calculate the remainder before
    # rounding each sample, since the medians can come from different rounds.
    $other = $Compilation.Seconds - $file - $delete - $after
    if ($other -lt 0) {
        throw 'NSIS timing intervals exceed the measured compilation time.'
    }
    [pscustomobject]@{
        ScriptEndUtc = $times[4]
        FileSeconds = [math]::Round($file, 3)
        DeleteSeconds = [math]::Round($delete, 3)
        AfterScriptSeconds = [math]::Round($after, 3)
        OtherCompileSeconds = [math]::Round($other, 3)
    }
}

function Get-WinLibsOutputProfile($Compilation, [datetime]$ScriptEndUtc, $Installer) {
    $exitUtc = $Compilation.ExitedUtc
    $metrics = [ordered]@{
        OutputFirstSeenSeconds = $null
        OutputGrowthSeconds = $null
        OutputFinalSizeToExitSeconds = $null
        OutputLastWriteToExitSeconds = $null
        OutputFirstBytes = $null
        OutputLastBytes = $null
        OutputIncreases = $null
        GrowthCpuSeconds = $null
        GrowthCpuPercent = $null
        GrowthMiBPerSecond = $null
    }
    # The file can be preallocated or rewritten without changing its length.
    # Keep the filesystem's last write separate from the sampled size changes.
    $writeUtc = $Installer.LastWriteTimeUtc
    if ($writeUtc -ge $ScriptEndUtc -and $writeUtc -le $exitUtc) {
        $metrics.OutputLastWriteToExitSeconds = [math]::Round(($exitUtc - $writeUtc).TotalSeconds, 3)
    }

    # NSIS may exit between WaitForExit and Refresh. Never use a post-exit
    # observation (including the final binary check) to fill in a missed poll.
    $previous = $null
    $lastIncrease = $null
    foreach ($point in $Compilation.OutputSizes) {
        if ($point.Utc -gt $exitUtc) { continue }
        if ($point.Utc -lt $Compilation.StartedUtc -or ($previous -and $point.Utc -lt $previous.Utc)) {
            throw 'NSIS output samples are out of order or precede compiler startup.'
        }
        if (!$previous) {
            $first = $point
            $metrics.OutputFirstBytes = $first.Bytes
            $metrics.OutputIncreases = 0
            if ($first.Utc -ge $ScriptEndUtc) {
                $metrics.OutputFirstSeenSeconds = [math]::Round(($first.Utc - $ScriptEndUtc).TotalSeconds, 3)
            }
        } elseif ($point.Bytes -gt $previous.Bytes) {
            $metrics.OutputIncreases++
            $lastIncrease = $point
        }
        $previous = $point
    }
    # Use the same two observations for elapsed time, net growth and process CPU.
    # A later truncation or a post-exit size check must not extend this interval.
    if ($lastIncrease) {
        $seconds = ($lastIncrease.Utc - $first.Utc).TotalSeconds
        $metrics.OutputGrowthSeconds = [math]::Round($seconds, 3)
        $bytes = $lastIncrease.Bytes - $first.Bytes
        if ($seconds -gt 0 -and $bytes -gt 0) {
            $metrics.GrowthMiBPerSecond = [math]::Round($bytes / 1MB / $seconds, 2)
        }
        if ($seconds -gt 0 -and $null -ne $first['CpuSeconds'] -and $null -ne $lastIncrease['CpuSeconds']) {
            $cpu = $lastIncrease.CpuSeconds - $first.CpuSeconds
            if ($cpu -lt 0) { throw 'NSIS cumulative CPU time went backwards.' }
            $metrics.GrowthCpuSeconds = [math]::Round($cpu, 3)
            $metrics.GrowthCpuPercent = [math]::Round(100 * $cpu / $seconds, 1)
        }
    }
    if ($previous) {
        $metrics.OutputLastBytes = $previous.Bytes
        # The sampler retains only changes, so this is the start of the final
        # observed plateau, even if the file reached this size once before.
        if ($previous.Bytes -eq $Installer.Length -and $previous.Utc -ge $ScriptEndUtc) {
            $metrics.OutputFinalSizeToExitSeconds = [math]::Round(($exitUtc - $previous.Utc).TotalSeconds, 3)
        }
    }
    return $metrics
}

function Get-WinLibsPreExtractionProfile([timespan]$Total, [timespan]$Markers, [timespan]$SizeCheck,
    [timespan]$BinaryCheck, [timespan]$OutputProfile, [timespan]$RepeatChecks = [timespan]::Zero) {
    # The existing binary check includes both size and version. Split it before
    # rounding, and count it only once in the time between compilation and extraction.
    $version = $BinaryCheck - $SizeCheck
    $other = $Total - $Markers - $BinaryCheck - $RepeatChecks - $OutputProfile
    foreach ($duration in $Markers, $SizeCheck, $version, $RepeatChecks, $OutputProfile, $other) {
        if ($duration.Ticks -lt 0) { throw 'Inconsistent NSIS pre-extraction timings.' }
    }
    [ordered]@{
        MarkerReadSeconds = [math]::Round($Markers.TotalSeconds, 3)
        SizeCheckSeconds = [math]::Round($SizeCheck.TotalSeconds, 3)
        VersionCheckSeconds = [math]::Round($version.TotalSeconds, 3)
        OutputProfileSeconds = [math]::Round($OutputProfile.TotalSeconds, 3)
        OtherPreExtractionSeconds = [math]::Round($other.TotalSeconds, 3)
        ExitToExtractionSeconds = [math]::Round($Total.TotalSeconds, 3)
    }
}

function Measure-WinLibsSequentialWrite([string]$Stage, [ValidateRange('Positive')][long]$Bytes, [int]$Iteration) {
    # Prepare a nonzero block once, outside the timed loop. Only the new file is
    # deleted on close, including when a write, flush or length check fails.
    $block = [byte[]]::new(1MB)
    [Random]::new(42).NextBytes($block)
    $path = Join-Path $Stage ([IO.Path]::GetRandomFileName() + '.dat')
    $options = [IO.FileOptions]::SequentialScan -bor [IO.FileOptions]::DeleteOnClose
    $stream = [IO.FileStream]::new($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write,
        [IO.FileShare]::None, 4096, $options)
    try {
        $left = $Bytes
        $timer = [Diagnostics.Stopwatch]::StartNew()
        while ($left -gt 0) {
            $count = [int][math]::Min([long]$block.Length, $left)
            $stream.Write($block, 0, $count)
            $left -= $count
        }
        $stream.Flush()
        $buffered = $timer.Elapsed.TotalSeconds
        $stream.Flush($true)
        $timer.Stop()
        $total = $timer.Elapsed.TotalSeconds
        if ($stream.Length -ne $Bytes -or $buffered -le 0) { throw 'Invalid sequential write measurement.' }
        [pscustomobject]@{
            Iteration = $Iteration
            Bytes = $stream.Length
            WriteSeconds = [math]::Round($buffered, 6)
            FlushSeconds = [math]::Round($total - $buffered, 6)
            BufferedMiBPerSecond = [math]::Round($Bytes / 1MB / $buffered, 2)
            FlushedMiBPerSecond = [math]::Round($Bytes / 1MB / $total, 2)
        }
    } finally {
        $stream.Dispose()
    }
}

function Format-WinLibsSeconds($Value) {
    if ($null -eq $Value) { return '—' }
    # Keep short metadata operations readable without scientific notation.
    ([double]$Value).ToString('0.######', [cultureinfo]::InvariantCulture)
}

function Format-WinLibsPairedDifferences([object[]]$Samples, [int]$Rounds, [string]$Column, $Baseline, $Candidate) {
    if ($Column -ceq 'BufferMiB') {
        "### $Candidate MiB minus $Baseline MiB in seconds"
    } else {
        '### Paired differences in seconds'
        ''
        "Each difference is $Candidate minus $Baseline in the same round. A positive value means more time for $Candidate. The median uses the paired differences."
    }
    ''
    $columns = [ordered]@{
        'File' = 'FileSeconds'
        'Delete' = 'DeleteSeconds'
        'After script' = 'AfterScriptSeconds'
        'Growth' = 'OutputGrowthSeconds'
        'Other' = 'OtherCompileSeconds'
        'Compile' = 'CompileSeconds'
        'Verified iteration' = 'IterationSeconds'
    }
    if ($Column -ceq 'VersionReader') {
        $columns = [ordered]@{
            'Lookup' = 'VersionLookupSeconds'
            'Read' = 'VersionReadSeconds'
            'Compare' = 'VersionCompareSeconds'
            'Version check' = 'VersionCheckSeconds'
            'Exit to extraction' = 'ExitToExtractionSeconds'
        }
        if ($Candidate -ceq 'Resource') {
            $columns['Extract'] = 'ExtractSeconds'
            $columns['Exit through extraction'] = 'ExitThroughExtractionSeconds'
        }
        $columns['Compile'] = 'CompileSeconds'
        $columns['Verified iteration'] = 'IterationSeconds'
    }
    if ($Column -ceq 'Strategy') { $columns['Prepare inputs'] = 'PlanSeconds' }
    if ($Column -ceq 'BufferMiB') {
        $columns['Size check'] = 'SizeCheckSeconds'
        $columns['Version check'] = 'VersionCheckSeconds'
        $columns['Exit to extraction'] = 'ExitToExtractionSeconds'
    }
    "| Round | $($columns.Keys -join ' | ') |"
    '| --- |' + (' ---: |' * $columns.Count)
    $keys = $columns.Values
    $digits = if ($Column -ceq 'VersionReader') { 6 } else { 3 }
    $differences = foreach ($round in 1..$Rounds) {
        $pair = $Samples | Where-Object Iteration -eq $round
        $before = $pair | Where-Object $Column -CEQ $Baseline
        $after = $pair | Where-Object $Column -CEQ $Candidate
        $row = [ordered]@{ Round = $round }
        foreach ($key in $keys) {
            # Keep a null cell even if every round missed growth. An empty
            # pipeline would drop the entire column during member enumeration.
            $row[$key] = if ($null -ne $after.$key -and $null -ne $before.$key) {
                [math]::Round($after.$key - $before.$key, $digits)
            } else { $null }
        }
        [pscustomobject]$row
    }
    $median = [ordered]@{ Round = 'Median' }
    foreach ($key in $keys) {
        $values = @($differences.$key)
        # Only one or three rounds are supported. Keep missed growth observations unavailable.
        $median[$key] = if ($values.Count -eq $Rounds -and $values -notcontains $null) {
            [array]::Sort($values)
            $values[$Rounds -shr 1]
        }
    }
    foreach ($row in @($differences) + [pscustomobject]$median) {
        $cells = foreach ($key in $keys) { Format-WinLibsSeconds $row.$key }
        "| $($row.Round) | $($cells -join ' | ') |"
    }
    if ($Column -ceq 'BufferMiB' -and $Rounds -gt 1) {
        ''
        if ($null -ne $median.CompileSeconds -and $null -ne $median.IterationSeconds -and
            $median.CompileSeconds -le -0.5 -and $median.IterationSeconds -le 0) {
            "$Candidate MiB qualifies for confirmation on both WinLibs kits."
        } else {
            "$Candidate MiB missed the paired timing criteria."
        }
    }
}

function Format-WinLibsPackagingReport([object[]]$Samples, [object[]]$Medians, [int]$Rounds,
    [object[]]$Writes, $WriteMedian, [switch]$CompareFonts, [switch]$CompareUninstall, [switch]$CompareBuffers,
    [switch]$CompareVersionReaders, [switch]$RepeatVersionReads, [switch]$CompareVersionResource) {
    $profileReaders = $CompareVersionReaders -or $RepeatVersionReads -or $CompareVersionResource
    $perRound = if ($CompareBuffers -or ($CompareFonts -and $CompareVersionResource)) { 4 } else { 2 }
    if ($Samples.Count -ne $perRound * $Rounds -or $Medians.Count -ne $perRound -or $Writes.Count -ne $Rounds) {
        throw 'Incomplete packaging comparison.'
    }
    $variants = if ($CompareFonts) { 'winlibs-no-fonts', 'winlibs-fonts' } else { $Samples[0].Variant }
    $options = @{
        CompareUninstall = $CompareUninstall
        CompareBuffers = $CompareBuffers
        CompareVersionReaders = $CompareVersionReaders
        RepeatVersionReads = $RepeatVersionReads
        CompareVersionResource = $CompareVersionResource
    }
    $expected = @(Get-WinLibsPackagingTrials $Rounds $variants @options)
    if ($CompareBuffers -and (Compare-Object @(4,16,32,64) $Medians.BufferMiB)) {
        throw 'Expected one median per NSIS buffer size.'
    }
    $inputBytes = @{}
    $installerBytes = @{}
    for ($i = 0; $i -lt $Samples.Count; $i++) {
        $row = $Samples[$i]
        $inputBytes[$row.Variant] ??= $row.InputBytes
        $installerBytes[$row.Variant] ??= $row.InstallerBytes
        if ($row.Iteration -ne $expected[$i].Iteration -or $row.Strategy -cne $expected[$i].Strategy -or
            $row.Mode -cne 'store' -or $row.Variant -cne $expected[$i].Variant -or
            $row.CompilerFiles -ne $Samples[0].CompilerFiles -or $row.InputBytes -ne $inputBytes[$row.Variant]) {
            throw 'Mismatched WinLibs packaging samples.'
        }
        if ($CompareBuffers -and ($row.BufferMiB -ne $expected[$i].BufferMiB -or
            $row.InstallerBytes -ne $Samples[0].InstallerBytes)) {
            throw 'Mismatched NSIS buffer order or installer size.'
        }
        if ($profileReaders -and ($row.VersionReader -cne $expected[$i].VersionReader -or
            $row.BufferMiB -ne 32 -or $row.InstallerBytes -ne $installerBytes[$row.Variant])) {
            throw 'Mismatched version reader order, buffer or installer size.'
        }
        if ($CompareVersionResource) {
            foreach ($key in 'VersionReadSeconds','ExitToExtractionSeconds','ExtractSeconds','ExitThroughExtractionSeconds') {
                if ($null -eq $row.$key -or $row.$key -lt 0) { throw "Invalid resource comparison timing: $key." }
            }
        }
        if ($RepeatVersionReads) {
            foreach ($key in 'VersionReadSeconds','SecondReadSeconds','ThirdReadSeconds','RepeatChecksSeconds') {
                if ($null -eq $row.$key -or $row.$key -lt 0) { throw "Invalid repeated read timing: $key." }
            }
            if ($row.SecondMinusFirstSeconds -ne [math]::Round($row.SecondReadSeconds - $row.VersionReadSeconds, 6) -or
                $row.ThirdMinusFirstSeconds -ne [math]::Round($row.ThirdReadSeconds - $row.VersionReadSeconds, 6)) {
                throw 'Mismatched same-file read differences.'
            }
        }
        if ($row.Variant -cne $expected[0].Variant) { continue }
        if (($CompareBuffers -and $row.BufferMiB -eq 32) -or
            ($profileReaders -and $row.VersionReader -ceq 'PowerShell') -or
            $row.Strategy -ceq 'Grouped') {
            $reference = $Writes[$row.Iteration - 1]
            if ($reference.Iteration -ne $row.Iteration -or $reference.Bytes -ne $row.InstallerBytes) {
                throw 'Mismatched WinLibs sequential write reference.'
            }
        }
    }
    if ($profileReaders) {
        # Validate the interleaved order above, then pair readers only within each kit.
        foreach ($kit in $variants) {
            $kitSamples = @($Samples | Where-Object Variant -CEQ $kit)
            $kitMedians = @($Medians | Where-Object Variant -CEQ $kit)
            if ($kitMedians.Count -ne 2 -or (Compare-Object $kitSamples[0,1].VersionReader $kitMedians.VersionReader -CaseSensitive)) {
                throw "Expected one median per version reader for $kit."
            }
            Format-WinLibsPackagingTables $kitSamples $kitMedians $Rounds @options
        }
    } else {
        Format-WinLibsPackagingTables $Samples $Medians $Rounds -CompareFonts:$CompareFonts @options
    }
    '### Sequential write reference'
    ''
    $referenceKit = if ($CompareBuffers) { '32 MiB baseline installer' }
                    elseif ($profileReaders) { 'PowerShell reader installer without fonts' }
                    elseif ($CompareFonts) { 'Grouped installer without fonts' }
                    else { 'Grouped installer' }
    "One file per round, sized to the $referenceKit, written on the same runner after all builds. Flushed throughput includes the extra OS flush."
    ''
    '| Round | Bytes | Buffered write (s) | Extra flush (s) | Buffered (MiB/s) | Flushed (MiB/s) |'
    '| --- | ---: | ---: | ---: | ---: | ---: |'
    foreach ($row in $Writes + $WriteMedian) {
        $round = if ($row.PSObject.Properties['Iteration']) { $row.Iteration } else { 'Median' }
        "| $round | $($row.Bytes) | $($row.WriteSeconds) | $($row.FlushSeconds) | $($row.BufferedMiBPerSecond) | $($row.FlushedMiBPerSecond) |"
    }
}

function Format-WinLibsPackagingTables([object[]]$Samples, [object[]]$Medians, [int]$Rounds,
    [switch]$CompareFonts, [switch]$CompareUninstall, [switch]$CompareBuffers,
    [switch]$CompareVersionReaders, [switch]$RepeatVersionReads, [switch]$CompareVersionResource) {
    $profileReaders = $CompareVersionReaders -or $RepeatVersionReads -or $CompareVersionResource
    if ($profileReaders) {
        $column = 'VersionReader'
        "## WinLibs packaging — executable version readers ($($Samples[0].Variant))"
        ''
        "Each reader checks one fresh DirectInclude build per round with a 32 MiB buffer and the same $($Samples[0].CompilerFiles) uncompressed compiler files."
        if ($RepeatVersionReads) {
            'Each reader validates its file three times before extraction. Lookup, Read, Compare and Version check describe the first validation only.'
            'Exit to extraction and Verified iteration include both extra checks. Compilation time excludes all three checks.'
        }
    } elseif ($CompareBuffers) {
        $column = 'BufferMiB'
        '## WinLibs packaging — NSIS output buffers'
        ''
        "Each build uses DirectInclude and the same $($Samples[0].CompilerFiles) uncompressed compiler files without fonts. FileBufSize is set after all input files."
    } elseif ($CompareFonts) {
        $column = 'Variant'
        '## WinLibs packaging — paired fonts on one runner'
        ''
        "Both variants use Grouped packaging and the same $($Samples[0].CompilerFiles) compiler files without compression."
    } else {
        $column = 'Strategy'
        "## WinLibs packaging — $($Samples[0].Variant)"
        ''
        "Each strategy packages $($Samples[0].CompilerFiles) compiler files without compression."
    }
    if ($CompareUninstall) {
        'Grouped restores the old inline uninstall macro. DirectInclude uses the production uninstall list. Both group installation by directory.'
        'Delete includes reading the separate file in DirectInclude. Other includes the initial macro definition. Prepare inputs includes checking the list and restoring the baseline before compilation.'
    }
    'File and Delete estimate command processing time. After script runs from the last script marker to compiler exit, including output generation and shutdown. Other is the remaining compile time.'
    'Each column has its own median, so the median intervals may not add up to the median compile time.'
    ''
    $heading = if ($CompareBuffers) { 'Buffer (MiB)' } elseif ($profileReaders) { 'Reader' } else { $column }
    "| Round | $heading | File (s) | Delete (s) | After script (s) | Other (s) | Compile (s) | Verified iteration (s) | Installer bytes |"
    '| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |'
    foreach ($row in $Samples + $Medians) {
        $round = if ($row.PSObject.Properties['Iteration']) { $row.Iteration } else { 'Median' }
        "| $round | $($row.$column) | $($row.FileSeconds) | $($row.DeleteSeconds) | $($row.AfterScriptSeconds) | $($row.OtherCompileSeconds) | $($row.CompileSeconds) | $($row.IterationSeconds) | $($row.InstallerBytes) |"
    }
    ''
    if ($profileReaders) {
        '### Executable version validation (seconds)'
        ''
        if ($CompareVersionResource) {
            'PowerShell repeats Get-Item and reads VersionInfo. Resource uses the path from the size check to read the PE version resource directly.'
            'Each fresh file gets one validation. Resource module loading counts toward Version check, outside Read.'
        } else {
            'PowerShell repeats Get-Item and reads VersionInfo. Direct reuses the size check path and calls FileVersionInfo.GetVersionInfo, so its additional lookup time is zero.'
        }
        'Both perform the same comparisons. Version check includes call overhead and is already part of the exit-to-extraction time.'
        ''
        '| Round | Reader | Lookup | Read | Compare | Version check |'
        '| --- | --- | ---: | ---: | ---: | ---: |'
        foreach ($row in $Samples + $Medians) {
            $round = if ($row.PSObject.Properties['Iteration']) { $row.Iteration } else { 'Median' }
            $cells = foreach ($value in $row.VersionLookupSeconds, $row.VersionReadSeconds, $row.VersionCompareSeconds, $row.VersionCheckSeconds) {
                Format-WinLibsSeconds $value
            }
            "| $round | $($row.VersionReader) | $($cells -join ' | ') |"
        }
        ''
        if ($CompareVersionResource) {
            '### Version validation and extraction (seconds)'
            ''
            'Exit through extraction covers the time from compiler exit through 7-Zip completion. Check whether a faster version read shifts time to extraction.'
            ''
            '| Round | Reader | Exit to extraction | Extract | Exit through extraction | Verified iteration |'
            '| --- | --- | ---: | ---: | ---: | ---: |'
            foreach ($row in $Samples + $Medians) {
                $round = if ($row.PSObject.Properties['Iteration']) { $row.Iteration } else { 'Median' }
                "| $round | $($row.VersionReader) | $($row.ExitToExtractionSeconds) | $($row.ExtractSeconds) | $($row.ExitThroughExtractionSeconds) | $($row.IterationSeconds) |"
            }
            ''
        }
        if ($RepeatVersionReads) {
            '### Same-file version reads (seconds)'
            ''
            'Read times exclude lookup and comparison. Negative differences mean faster repeats. Each median difference uses pairs from the same file.'
            ''
            '| Round | Reader | First read | Second read | Third read | Second minus first | Third minus first |'
            '| --- | --- | ---: | ---: | ---: | ---: | ---: |'
            foreach ($row in $Samples + $Medians) {
                $round = if ($row.PSObject.Properties['Iteration']) { $row.Iteration } else { 'Median' }
                $cells = foreach ($value in $row.VersionReadSeconds, $row.SecondReadSeconds, $row.ThirdReadSeconds,
                    $row.SecondMinusFirstSeconds, $row.ThirdMinusFirstSeconds) {
                    Format-WinLibsSeconds $value
                }
                "| $round | $($row.VersionReader) | $($cells -join ' | ') |"
            }
            ''
        }
    }
    if ($CompareBuffers) {
        'Each difference compares against 32 MiB in the same round. Negative values mean less time. The median uses the paired differences.'
        if ($Rounds -gt 1) { 'Confirmation requires at least 0.5 s saved in compilation and no increase in verified iteration time.' }
        ''
        foreach ($candidate in 4,16,64) {
            Format-WinLibsPairedDifferences $Samples $Rounds $column 32 $candidate
            ''
        }
    } elseif ($CompareFonts -or $CompareUninstall -or $profileReaders) {
        Format-WinLibsPairedDifferences $Samples $Rounds $column $Samples[0].$column $Samples[1].$column
        ''
    } else {
        $grouped = $Medians | Where-Object Strategy -eq Grouped
        $recursive = $Medians | Where-Object Strategy -eq Recursive
        $saved = [math]::Round($grouped.CompileSeconds - $recursive.CompileSeconds, 3)
        if ($saved -gt 0) { "Recursive packaging reduced median compilation time by $saved s." }
        elseif ($saved -lt 0) { "Recursive packaging increased median compilation time by $(-$saved) s." }
        else { 'Median compilation time was the same for both strategies.' }
    }
    if ($Rounds -eq 1) { 'This single round is a smoke test.' }
    elseif ($CompareFonts -or $CompareUninstall -or $CompareBuffers -or $profileReaders) {
        foreach ($row in $Medians) {
            $target = if ($row.CompileSeconds -lt 15) { 'met' } else { 'missed' }
            $label = if ($CompareBuffers) { "$($row.BufferMiB) MiB" } else { $row.$column }
            "$label $target the target of compiling in under 15 seconds."
        }
    } else {
        $target = if ($recursive.CompileSeconds -lt 15) { 'met' } else { 'missed' }
        "Recursive packaging $target the target of compiling in under 15 seconds."
    }
    ''
    '### From NSIS exit to extraction (seconds)'
    ''
    'Total runs from observed compiler exit until the 7-Zip extraction timer starts. Size + version is the existing binary check subtotal.'
    'Other includes collecting process details, disposing the process and logging. These times are part of the verified iteration, outside compilation.'
    ''
    $metrics = 'Read markers', 'Size check', 'Version check', 'Size + version'
    if ($RepeatVersionReads) {
        $metrics += 'Repeat checks'
        'The Repeat checks column covers both extra validations, including lookups, comparisons and call overhead.'
        ''
    }
    $metrics += 'Output analysis', 'Other', 'Total'
    "| Round | $heading | $($metrics -join ' | ') |"
    '| --- | --- |' + (' ---: |' * $metrics.Count)
    foreach ($row in $Samples + $Medians) {
        $round = if ($row.PSObject.Properties['Iteration']) { $row.Iteration } else { 'Median' }
        $cells = $row.MarkerReadSeconds, $row.SizeCheckSeconds, $row.VersionCheckSeconds, $row.BinaryCheckSeconds
        if ($RepeatVersionReads) { $cells += Format-WinLibsSeconds $row.RepeatChecksSeconds }
        $cells += $row.OutputProfileSeconds, $row.OtherPreExtractionSeconds, $row.ExitToExtractionSeconds
        "| $round | $($row.$column) | $($cells -join ' | ') |"
    }
    ''
    '### NSIS output observations'
    ''
    'NSIS output size is sampled about every 50 ms. First seen is relative to script end. Growth spans the first sighting to the last observed increase.'
    'Final size and last write are separate estimates of time remaining until compiler exit. These times overlap. A dash means the observation was unavailable in one or more rounds.'
    ''
    "| Round | $heading | First seen (s) | Growth (s) | Final size to exit (s) | Last write to exit (s) | First bytes | Last bytes | Increases |"
    '| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |'
    foreach ($row in $Samples + $Medians) {
        $round = if ($row.PSObject.Properties['Iteration']) { $row.Iteration } else { 'Median' }
        $cells = $row.OutputFirstSeenSeconds, $row.OutputGrowthSeconds, $row.OutputFinalSizeToExitSeconds,
            $row.OutputLastWriteToExitSeconds, $row.OutputFirstBytes, $row.OutputLastBytes, $row.OutputIncreases
        $values = foreach ($cell in $cells) { $cell ?? '—' }
        "| $round | $($row.$column) | $($values -join ' | ') |"
    }
    ''
    '### CPU and throughput during observed output growth'
    ''
    'CPU is makensis process time. 100% means one logical processor. Growth rate uses the observed change in length.'
    if ($CompareBuffers) { 'Peak working set covers the entire compiler process.' }
    ''
    $metrics = 'Growth (s)', 'CPU (s)', 'CPU (%)', 'Growth (MiB/s)'
    if ($CompareBuffers) { $metrics += 'Peak working set (MiB)' }
    "| Round | $heading | $($metrics -join ' | ') |"
    '| --- | --- |' + (' ---: |' * $metrics.Count)
    foreach ($row in $Samples + $Medians) {
        $round = if ($row.PSObject.Properties['Iteration']) { $row.Iteration } else { 'Median' }
        $cells = $row.OutputGrowthSeconds, $row.GrowthCpuSeconds, $row.GrowthCpuPercent, $row.GrowthMiBPerSecond
        if ($CompareBuffers) { $cells += [math]::Round($row.PeakWorkingSetBytes / 1MB, 2) }
        $values = foreach ($cell in $cells) { $cell ?? '—' }
        "| $round | $($row.$column) | $($values -join ' | ') |"
    }
    ''
}

Export-ModuleMember -Function Get-WinLibsPackagingTrials, Get-WinLibsProbeInclude, Set-WinLibsPackagingProbe, Read-WinLibsPackagingProbe,
    Get-WinLibsOutputProfile, Get-WinLibsPreExtractionProfile, Measure-WinLibsSequentialWrite, Format-WinLibsPackagingReport
