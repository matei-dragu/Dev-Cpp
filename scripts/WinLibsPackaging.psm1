#requires -Version 7.0
# Each trial uses a freshly generated include and a private copy of the staged script.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

function Get-WinLibsPackagingTrials([ValidateSet(1, 3)][int]$Rounds) {
    $strategies = 'Grouped', 'Recursive'
    for ($round = 1; $round -le $Rounds; $round++) {
        foreach ($strategy in $strategies) {
            [pscustomobject]@{ Iteration = $round; Strategy = $strategy }
        }
        [array]::Reverse($strategies)
    }
}

function Set-WinLibsPackagingProbe([string]$Stage, $Manifest, $Trial, [string]$Source) {
    if ($Manifest.variant -cne 'winlibs-no-fonts' -or $Trial.Strategy -cnotin 'Grouped', 'Recursive') {
        throw 'Expected a verified WinLibs stage and a known benchmark strategy.'
    }
    $include = Join-Path $Stage 'installer/ToolchainFiles.nsh'
    $lines = [Collections.Generic.List[string]]::new([IO.File]::ReadAllLines($include))
    $files = $lines.IndexOf('!macro InstallBundledFiles') + 1
    $endFiles = $lines.IndexOf('!macroend', $files)
    $remove = $lines.IndexOf('!macro RemoveBundledFiles') + 1
    $endRemove = $lines.IndexOf('  IfErrors bundle_locked', $remove)
    if (!$files -or $endFiles -le $files -or $remove -ne $endFiles + 2 -or $endRemove -le $remove -or
        $lines[0] -cne '!define BUNDLE_DIR "toolchains\winlibs"' -or
        ($endFiles - $files) % 2 -or
        @($lines.GetRange($remove, $endRemove - $remove) -clike '  Delete *').Count -ne $Manifest.fileCount) {
        throw 'Unexpected WinLibs include. Review the packaging benchmark boundaries.'
    }
    # Never replace a new instruction or a safety check added to this macro.
    for ($i = $files; $i -lt $endFiles; $i += 2) {
        if ($lines[$i] -cnotmatch '^  SetOutPath "\$INSTDIR\\(toolchains\\winlibs(?:\\[^"]+)?)"$' -or
            $lines[$i + 1] -cne ('  File "${DEVCPP_PAYLOAD}\' + $Matches[1] + '\*"')) {
            throw "Unexpected WinLibs file group at line $($i + 1)."
        }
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
    [IO.File]::AppendAllText("$path.nsi", "`r`n$end`r`n", [Text.Encoding]::ASCII)
    return $path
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

function Format-WinLibsPackagingReport([object[]]$Samples, [object[]]$Medians, [int]$Rounds,
    [object[]]$Writes, $WriteMedian) {
    $expected = @(Get-WinLibsPackagingTrials $Rounds)
    if ($Samples.Count -ne $expected.Count -or $Medians.Count -ne 2 -or $Writes.Count -ne $Rounds) {
        throw 'Incomplete packaging comparison.'
    }
    for ($i = 0; $i -lt $Samples.Count; $i++) {
        $row = $Samples[$i]
        if ($row.Iteration -ne $expected[$i].Iteration -or $row.Strategy -cne $expected[$i].Strategy -or
            $row.Mode -cne 'store' -or $row.Variant -cne $Samples[0].Variant -or
            $row.CompilerFiles -ne $Samples[0].CompilerFiles -or $row.InputBytes -ne $Samples[0].InputBytes) {
            throw 'Mismatched WinLibs packaging samples.'
        }
        if ($row.Strategy -ceq 'Grouped') {
            $reference = $Writes[$row.Iteration - 1]
            if ($reference.Iteration -ne $row.Iteration -or $reference.Bytes -ne $row.InstallerBytes) {
                throw 'Mismatched WinLibs sequential write reference.'
            }
        }
    }
    $grouped = $Medians | Where-Object Strategy -eq Grouped
    $recursive = $Medians | Where-Object Strategy -eq Recursive
    $saved = [math]::Round($grouped.CompileSeconds - $recursive.CompileSeconds, 3)
    "## WinLibs packaging — $($Samples[0].Variant)"
    ''
    "Each strategy packages $($Samples[0].CompilerFiles) compiler files without compression."
    'File and Delete estimate macro processing time. After script runs from the last script marker to compiler exit, including output generation and shutdown. Other is the remaining compile time.'
    'Each column has its own median, so the median intervals may not add up to the median compile time.'
    ''
    '| Round | Strategy | File (s) | Delete (s) | After script (s) | Other (s) | Compile (s) | Verified iteration (s) | Installer bytes |'
    '| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |'
    foreach ($row in $Samples + $Medians) {
        $round = if ($row.PSObject.Properties['Iteration']) { $row.Iteration } else { 'Median' }
        "| $round | $($row.Strategy) | $($row.FileSeconds) | $($row.DeleteSeconds) | $($row.AfterScriptSeconds) | $($row.OtherCompileSeconds) | $($row.CompileSeconds) | $($row.IterationSeconds) | $($row.InstallerBytes) |"
    }
    ''
    if ($saved -gt 0) { "Recursive packaging reduced median compilation time by $saved s." }
    elseif ($saved -lt 0) { "Recursive packaging increased median compilation time by $(-$saved) s." }
    else { 'Median compilation time was the same for both strategies.' }
    if ($Rounds -eq 1) { 'This single round is a smoke test.' }
    else {
        $target = if ($recursive.CompileSeconds -lt 15) { 'met' } else { 'missed' }
        "Recursive packaging $target the target of compiling in under 15 seconds."
    }
    ''
    '### NSIS output observations'
    ''
    'NSIS output size is sampled about every 50 ms. First seen is relative to script end. Growth spans the first sighting to the last observed increase.'
    'Final size and last write are separate estimates of time remaining until compiler exit. These times overlap. A dash means the observation was unavailable in one or more rounds.'
    ''
    '| Round | Strategy | First seen (s) | Growth (s) | Final size to exit (s) | Last write to exit (s) | First bytes | Last bytes | Increases |'
    '| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |'
    foreach ($row in $Samples + $Medians) {
        $round = if ($row.PSObject.Properties['Iteration']) { $row.Iteration } else { 'Median' }
        $cells = $row.OutputFirstSeenSeconds, $row.OutputGrowthSeconds, $row.OutputFinalSizeToExitSeconds,
            $row.OutputLastWriteToExitSeconds, $row.OutputFirstBytes, $row.OutputLastBytes, $row.OutputIncreases
        $values = foreach ($cell in $cells) { $cell ?? '—' }
        "| $round | $($row.Strategy) | $($values -join ' | ') |"
    }
    ''
    '### CPU and throughput during observed output growth'
    ''
    'CPU is makensis process time. 100% means one logical processor. Growth rate uses the observed change in length.'
    ''
    '| Round | Strategy | Growth (s) | CPU (s) | CPU (%) | Growth (MiB/s) |'
    '| --- | --- | ---: | ---: | ---: | ---: |'
    foreach ($row in $Samples + $Medians) {
        $round = if ($row.PSObject.Properties['Iteration']) { $row.Iteration } else { 'Median' }
        $cells = $row.OutputGrowthSeconds, $row.GrowthCpuSeconds, $row.GrowthCpuPercent, $row.GrowthMiBPerSecond
        $values = foreach ($cell in $cells) { $cell ?? '—' }
        "| $round | $($row.Strategy) | $($values -join ' | ') |"
    }
    ''
    '### Sequential write reference'
    ''
    'One file per round, sized to the Grouped installer, written on the same runner after all builds. Flushed throughput includes the extra OS flush.'
    ''
    '| Round | Bytes | Buffered write (s) | Extra flush (s) | Buffered (MiB/s) | Flushed (MiB/s) |'
    '| --- | ---: | ---: | ---: | ---: | ---: |'
    foreach ($row in $Writes + $WriteMedian) {
        $round = if ($row.PSObject.Properties['Iteration']) { $row.Iteration } else { 'Median' }
        "| $round | $($row.Bytes) | $($row.WriteSeconds) | $($row.FlushSeconds) | $($row.BufferedMiBPerSecond) | $($row.FlushedMiBPerSecond) |"
    }
}

Export-ModuleMember -Function Get-WinLibsPackagingTrials, Set-WinLibsPackagingProbe, Read-WinLibsPackagingProbe,
    Get-WinLibsOutputProfile, Measure-WinLibsSequentialWrite, Format-WinLibsPackagingReport
