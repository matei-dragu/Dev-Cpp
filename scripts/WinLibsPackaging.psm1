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
        FileSeconds = [math]::Round($file, 3)
        DeleteSeconds = [math]::Round($delete, 3)
        AfterScriptSeconds = [math]::Round($after, 3)
        OtherCompileSeconds = [math]::Round($other, 3)
    }
}

function Format-WinLibsPackagingReport([object[]]$Samples, [object[]]$Medians, [int]$Rounds) {
    $expected = @(Get-WinLibsPackagingTrials $Rounds)
    if ($Samples.Count -ne $expected.Count -or $Medians.Count -ne 2) { throw 'Incomplete packaging comparison.' }
    for ($i = 0; $i -lt $Samples.Count; $i++) {
        $row = $Samples[$i]
        if ($row.Iteration -ne $expected[$i].Iteration -or $row.Strategy -cne $expected[$i].Strategy -or
            $row.Mode -cne 'store' -or $row.Variant -cne $Samples[0].Variant -or
            $row.CompilerFiles -ne $Samples[0].CompilerFiles -or $row.InputBytes -ne $Samples[0].InputBytes) {
            throw 'Mismatched WinLibs packaging samples.'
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
}

Export-ModuleMember -Function Get-WinLibsPackagingTrials, Set-WinLibsPackagingProbe, Read-WinLibsPackagingProbe, Format-WinLibsPackagingReport
