#requires -Version 7.0
<#
.SYNOPSIS
Measure local NSIS compilation, extraction, verification and cleanup with installer test inputs.
Requires NSIS, staged compiler bundles and the cached 7-Zip reader.
No downloads or live installation. Reports go to build/benchmarks/nsis/.
.PARAMETER Variant
Available NSIS kit IDs. Defaults to the two compiler bundles without fonts.
.PARAMETER Iterations
Number of measured builds per kit and compression mode, including the first build.
.PARAMETER FastPackaging
Use the existing pull request packaging policy, including its size fallback.
This benchmark uses grouped files for both the WinLibs zlib and w64devkit solid LZMA baselines.
.PARAMETER Compare
Compare eligible compression settings against each kit's grouped-file baseline.
Writes separate reports in build/benchmarks/nsis/comparison/.
.PARAMETER WinLibsPackaging
Manual GitHub Actions only. By default one WinLibs variant compares Grouped and
Recursive, and winlibs-no-fonts,winlibs-fonts compares fonts using Grouped.
All trials use uncompressed PR packaging, CPU and output sampling, and sequential writes.
.PARAMETER CompareUninstall
With -WinLibsPackaging and winlibs-no-fonts, compare the generated uninstall
macro with a direct include of the same commands. Both use Grouped installation.
.PARAMETER CompareBuffers
With -WinLibsPackaging and winlibs-no-fonts, compare 4, 16, 32 and 64 MiB
FileBufSize settings at the end of the script using DirectInclude.
.PARAMETER CompareVersionReaders
Compare PowerShell VersionInfo and direct .NET metadata reads on separate
winlibs-no-fonts builds with the same 32 MiB NSIS output buffer.
.PARAMETER RepeatVersionReads
Use the same alternating reader schedule, validating each fresh output three
times with its assigned reader before extraction. Select only one comparison.
.PARAMETER CompareVersionResource
Compare PowerShell VersionInfo and targeted reads of the PE version resource
on fresh builds of winlibs-no-fonts or the pair winlibs-no-fonts,winlibs-fonts.
Report paired validation and extraction timings separately for each variant.
.PARAMETER CompareArchiveReuse
Manual GitHub Actions only. Compare release zlib and deduplicated WinLibs ZIP
payloads for both font variants. Extract and verify each disposable output.
.PARAMETER CompareW64devkitArchive
Manual GitHub Actions only. Compare solid LZMA against storing the verified
w64devkit 7z archive unchanged for both font variants. Never run either output.
#>
[CmdletBinding(DefaultParameterSetName = 'Policy')]
param(
    [ValidateNotNullOrEmpty()][string[]]$Variant = @('w64devkit-no-fonts', 'winlibs-no-fonts'),
    [ValidateRange('Positive')][int]$Iterations = 3,
    [Parameter(ParameterSetName = 'Policy')][switch]$FastPackaging,
    [Parameter(ParameterSetName = 'Comparison', Mandatory)][switch]$Compare,
    [Parameter(ParameterSetName = 'Archive', Mandatory)][switch]$CompareArchiveReuse,
    [Parameter(ParameterSetName = 'W64devkitArchive', Mandatory)][switch]$CompareW64devkitArchive,
    [Parameter(ParameterSetName = 'WinLibs', Mandatory)][switch]$WinLibsPackaging,
    [Parameter(ParameterSetName = 'WinLibs')][switch]$CompareUninstall,
    [Parameter(ParameterSetName = 'WinLibs')][switch]$CompareBuffers,
    [Parameter(ParameterSetName = 'WinLibs')][switch]$CompareVersionReaders,
    [Parameter(ParameterSetName = 'WinLibs')][switch]$RepeatVersionReads,
    [Parameter(ParameterSetName = 'WinLibs')][switch]$CompareVersionResource
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$profileReaders = $CompareVersionReaders -or $RepeatVersionReads -or $CompareVersionResource
if (($CompareUninstall -or $CompareBuffers -or $profileReaders) -and !$WinLibsPackaging) {
    throw 'WinLibs comparisons require -WinLibsPackaging.'
}
$archiveComparison = $CompareArchiveReuse -or $CompareW64devkitArchive
$paired = $WinLibsPackaging -or $archiveComparison
if ($paired) {
    if ($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
        $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:RUNNER_OS -cne 'Windows' -or !$env:GITHUB_STEP_SUMMARY) {
        throw 'Packaging comparisons require a manual GitHub-hosted Windows run.'
    }
}
if ($CompareW64devkitArchive) {
    if ($PSBoundParameters.ContainsKey('Variant')) { throw 'Archive reuse always compares both w64devkit variants.' }
    $Variant = 'w64devkit-no-fonts','w64devkit-fonts'
    Import-Module "$PSScriptRoot/ArchiveBenchmark.psm1" -Scope Local
    Import-Module "$PSScriptRoot/W64devkitArchiveBenchmark.psm1" -Scope Local
    $packagingTrials = @(Get-ArchiveBenchmarkTrials $Iterations w64devkit)
} elseif ($CompareArchiveReuse) {
    if ($PSBoundParameters.ContainsKey('Variant')) { throw 'Archive reuse always compares both WinLibs variants.' }
    $Variant = 'winlibs-no-fonts','winlibs-fonts'
    Import-Module "$PSScriptRoot/WinLibsArchiveBenchmark.psm1" -Scope Local
    $packagingTrials = @(Get-WinLibsArchiveTrials $Iterations)
} elseif ($WinLibsPackaging) {
    Import-Module "$PSScriptRoot/WinLibsPackaging.psm1" -Scope Local
    $packagingTrials = @(Get-WinLibsPackagingTrials $Iterations $Variant -CompareUninstall:$CompareUninstall `
        -CompareBuffers:$CompareBuffers -CompareVersionReaders:$CompareVersionReaders -RepeatVersionReads:$RepeatVersionReads `
        -CompareVersionResource:$CompareVersionResource)
    $FastPackaging = $true
}
if (!$IsWindows -or ![Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell 7 on Windows.' }
if (@($Variant | Sort-Object -Unique).Count -ne $Variant.Count) { throw 'Specify each variant once.' }

$repo = Split-Path -Parent $PSScriptRoot
$build = Join-Path $repo 'build'
& "$PSScriptRoot/Install-DistributionDependencies.ps1" -CheckOnly
if ($LASTEXITCODE) { throw 'Run scripts/Install-DistributionDependencies.ps1 first.' }
. "$PSScriptRoot/Import-BuildModules.ps1"
$release = Get-ReleaseMetadata
$layouts = foreach ($id in $Variant) { Get-InstallerLayout $release -Variant $id }
$tools = Get-ToolchainMetadata -Offline
$nsis = (Read-DistributionYaml -Path "$repo/installer/dependencies.yaml" -Offline).dependencies.nsis
$nsisRoot = Join-Path $build "dependencies/nsis/$($nsis.version)"

# Catch a missing second stage before spending minutes compiling the first kit.
$pairedStage = if ($CompareW64devkitArchive) { 'w64devkit-no-fonts' } else { 'winlibs-no-fonts' }
foreach ($layout in $layouts) {
    if ($paired -and $layout.Kit.StageId -cne $pairedStage) {
        throw "Paired measurements require the shared $pairedStage compiler stage."
    }
    if ($layout.Kit.Toolchains.Count -and
        !(Test-Path -LiteralPath "$build/staging/$($layout.Kit.StageId)/manifest.json" -PathType Leaf)) {
        throw "Stage $($layout.Kit.Id) first with scripts/Stage-Toolchains.ps1 -Variant $($layout.Kit.Id)."
    }
}

function Measure-Compiler([string]$Stage, [string[]]$Arguments, [string]$OutputPath) {
    # The root makensis.exe is a launcher. Measure the actual compiler process.
    $start = [Diagnostics.ProcessStartInfo]::new((Join-Path $nsisRoot 'Bin/makensis.exe'))
    $start.WorkingDirectory = $Stage
    $start.Environment['NSISDIR'] = $nsisRoot
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($arg in $Arguments) { $start.ArgumentList.Add($arg) }

    if ($WinLibsPackaging) {
        $outputFile = [IO.FileInfo]::new($OutputPath)
        if ($outputFile.Exists) { throw "Unexpected output before NSIS compilation: $OutputPath" }
        $sizes = [Collections.Generic.List[object]]::new()
    }
    $peak = 0L
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        while (!$process.WaitForExit(50)) {
            $process.Refresh()
            if ($WinLibsPackaging) {
                # Sample metadata on the existing polling cycle without opening the file.
                # Keep the first observation and each change, including zero-length files.
                $outputFile.Refresh()
                if ($outputFile.Exists -and (!$sizes.Count -or $outputFile.Length -ne $sizes[-1].Bytes)) {
                    $point = @{ Utc = [datetime]::UtcNow; Bytes = $outputFile.Length; CpuSeconds = $null }
                    # Keep the size observation even if NSIS exits during the counter read.
                    try { $point.CpuSeconds = $process.TotalProcessorTime.TotalSeconds }
                    catch { if (!$process.HasExited) { throw } }
                    $sizes.Add($point)
                }
            }
            # The process can exit between the wait and the counter read.
            try { $peak = [math]::Max($peak, $process.PeakWorkingSet64) }
            catch { if (!$process.HasExited) { throw } }
        }
        $timer.Stop()
        # Start at observed exit, before collecting process details and disposing it.
        if ($WinLibsPackaging) { $exitTimer = [Diagnostics.Stopwatch]::StartNew() }
        if ($process.ExitCode -ne 0) {
            throw "NSIS exited with code $($process.ExitCode). $($stdout.Result) $($stderr.Result)"
        }
        if (!$peak) { throw 'Unable to measure the NSIS compiler working set.' }
        $measurement = @{ Seconds = $timer.Elapsed.TotalSeconds; PeakBytes = $peak }
        if ($WinLibsPackaging) {
            # Match the marker files' UTC timestamps to the actual compiler process.
            $measurement.StartedUtc = $process.StartTime.ToUniversalTime()
            $measurement.ExitedUtc = $process.ExitTime.ToUniversalTime()
            $measurement.OutputSizes = $sizes
            $measurement.ExitTimer = $exitTimer
        }
        [pscustomobject]$measurement
    } finally {
        if (!$process.HasExited) {
            $process.Kill($true)
            $process.WaitForExit()
        }
        $process.Dispose()
    }
}

function Get-ComparisonModes([string]$Id, [long]$ToolchainBytes, [long]$OtherBytes) {
    # Run the grouped-file baseline first. Never label a fallback as a measurement.
    $baseline = Get-InstallerCompression $ToolchainBytes $OtherBytes
    $releaseModes[$Id] = $baseline
    $fast = Get-InstallerCompression $ToolchainBytes $OtherBytes -FastPackaging
    $baseline
    foreach ($mode in $profiles.Keys) {
        if ($mode -eq $baseline) { continue }
        if ($mode -like 'solid-*' -and $baseline -ne 'solid-lzma') {
            $reason = 'Compiler bundle exceeds the NSIS solid stream budget.'
        } elseif ($mode -eq 'store' -and $fast -ne 'store') {
            $reason = 'Combined inputs exceed the NSIS uncompressed payload budget.'
        } else {
            $mode
            continue
        }
        $skipped.Add([pscustomobject]@{ Variant = $Id; Mode = $mode; Reason = $reason })
        Write-Host "[SKIP] $Id with $mode. $reason"
    }
}

function New-ComparisonScript([string]$Stage, [string]$Source, [string]$Mode) {
    # Only change compression directives in a disposable copy. Preserve all other
    # bytes, including the original encoding, and keep the compiler's payload flags.
    $encoding = [Text.Encoding]::GetEncoding(28591)
    $script = [IO.File]::ReadAllText($Source, $encoding)
    $compressor = [regex]'(?m)^SetCompressor /(?:SOLID /)?FINAL (?:zlib|lzma)(?=\r?$)'
    $optimize = [regex]'(?m)^SetDatablockOptimize on(?=\r?$)'
    if ($compressor.Matches($script).Count -ne 3 -or $optimize.Matches($script).Count -ne 1) {
        throw 'Unexpected NSIS compression directives. Review the benchmark profiles.'
    }
    $script = $compressor.Replace($script, $profiles[$Mode])
    if ($Mode -eq 'zlib-no-dedup') { $script = $optimize.Replace($script, 'SetDatablockOptimize off') }
    $copy = Join-Path $Stage "benchmark-$Mode.nsi"
    [IO.File]::WriteAllText($copy, $script, $encoding)
    return $copy
}

function New-BenchmarkKit($Layout, [string]$Stage) {
    $kit = $Layout.Kit
    $manifest = $null
    $bytes = 0L
    $files = 0
    if ($kit.Toolchains.Count) {
        $stageCheck = [Diagnostics.Stopwatch]::StartNew()
        $manifest = Invoke-ToolchainStaging -Release $release -Variant $kit.Id -CheckOnly -PassThru
        $stageCheck.Stop()
        $stageCheckSeconds[$kit.Id] = [math]::Round($stageCheck.Elapsed.TotalSeconds, 3)
        Write-Host "  Initial stage verification took $($stageCheckSeconds[$kit.Id])s."
        $files = $manifest.fileCount
    }
    # All iterations use the same probe binaries, asset hashes and compiler manifest.
    New-InstallerTestInputs $Stage $Layout (Join-Path $nsisRoot $nsis.executable)
    $hashes = @{}
    foreach ($path in Get-InstallerPayload $Stage $Layout) {
        $inputFile = Get-Item -LiteralPath (Join-Path $Stage $path)
        $bytes += $inputFile.Length
        $hashes[$path] = (Get-FileHash -LiteralPath $inputFile.FullName -Algorithm SHA256).Hash
    }
    [pscustomobject]@{
        Layout = $Layout
        Stage = $Stage
        Manifest = $manifest
        Hashes = $hashes
        Files = $files + $hashes.Count
        AssetBytes = $bytes
    }
}

function Measure-InstallerKit($Prepared, [string]$Reader, $PackagingTrial) {
    $layout = $Prepared.Layout
    $kit = $layout.Kit
    $stage = $Prepared.Stage
    $manifest = $Prepared.Manifest
    $hashes = $Prepared.Hashes
    $files = $Prepared.Files
    $bytes = $Prepared.AssetBytes
    $setup = Join-Path $Stage $Layout.FileName
    $extracted = Join-Path $Stage 'Extracted kit'
    # Use the first measured plan to include the index and scanner in the
    # NSIS size budget without building the scanner an extra time.
    $iteration = [Diagnostics.Stopwatch]::StartNew()
    # Both archive probes replace grouped commands themselves. Keep this
    # baseline independent of the native archive defaults on every iteration.
    $grouped = @{ WinLibsArchive = $false; W64devkitArchive = $false }
    $plan = Get-InstallerCompilerPlan $Stage $Layout $manifest -FastPackaging:$FastPackaging @grouped
    if ($WinLibsPackaging -and $plan.Mode -ne 'store') {
        throw 'WinLibs exceeds the uncompressed size budget. Cannot compare store builds.'
    }
    if ($CompareArchiveReuse -and $plan.Mode -cne 'zlib') {
        throw 'Archive comparison requires the grouped WinLibs zlib baseline.'
    }
    if ($CompareW64devkitArchive -and $plan.Mode -cne 'solid-lzma') {
        throw 'Archive comparison requires the w64devkit solid LZMA baseline.'
    }
    $modes = if ($Compare) { Get-ComparisonModes $kit.Id $plan.ToolchainBytes $bytes }
             else { $plan.Mode }
    $bytes += $plan.ToolchainBytes
    $trials = if ($paired) { $PackagingTrial } else { 1..$Iterations }
    foreach ($mode in $modes) {
        foreach ($trial in $trials) {
            $i = if ($paired) { $trial.Iteration } else { $trial }
            # Recheck files covered by NSIS wildcards for each subsequent build.
            if (!$plan) {
                $iteration = [Diagnostics.Stopwatch]::StartNew()
                $plan = Get-InstallerCompilerPlan $Stage $Layout $manifest @grouped `
                    -FastPackaging:($FastPackaging -or $mode -eq 'store')
            }
            if ($plan.Mode -ne $mode) {
                if (!$Compare -or $mode -eq 'store') { throw "Unexpected fallback from $mode to $($plan.Mode)." }
                $plan.Arguments[-1] = New-ComparisonScript $Stage $plan.Arguments[-1] $mode
            }
            $label = $mode
            $archives = $null
            if ($archiveComparison -and $trial.Mode -ceq 'reuse') {
                $archives = if ($CompareW64devkitArchive) {
                    New-W64devkitArchiveProbe $stage $manifest $kit.Toolchains.w64devkit.packages "$build/downloads/w64devkit" $plan
                } else {
                    New-WinLibsArchiveProbe $stage $manifest $kit.Toolchains.winlibs.packages "$build/downloads/winlibs"
                }
                $label = 'reuse'
            }
            if ($WinLibsPackaging) {
                $probe = Set-WinLibsPackagingProbe $Stage $manifest $trial $plan.Arguments[-1]
                $plan.Arguments[-1] = "$probe.nsi"
                $label = "$mode / $($trial.Strategy)"
                if ($CompareBuffers -or $profileReaders) { $label += " / $($trial.BufferMiB) MiB" }
                if ($profileReaders) { $label += " / $($trial.VersionReader)" }
                if ($RepeatVersionReads) { $label += ' / three reads' }
            }
            $planSeconds = [math]::Round($iteration.Elapsed.TotalSeconds, 3)
            Write-Host "[$i/$Iterations] $($kit.Id) with $label, $files input files."
            $compilation = Measure-Compiler $Stage $plan.Arguments $setup
            if ($WinLibsPackaging) {
                $exitTimer = $compilation.ExitTimer
                $markerStart = $exitTimer.Elapsed
                $timings = Read-WinLibsPackagingProbe $probe $compilation
                $markerTime = $exitTimer.Elapsed - $markerStart
            }
            $plan = $null
            $binaryCheck = [Diagnostics.Stopwatch]::StartNew()
            $installer = Get-Item -LiteralPath $setup
            $size = $installer.Length
            if (!$size) { throw "Empty installer $setup." }
            if ($WinLibsPackaging) { $sizeTime = $binaryCheck.Elapsed }
            if ($profileReaders) {
                $versionProfile = Measure-ReleaseBinaryVersion $installer $release -Reader $trial.VersionReader
            } else {
                Assert-ReleaseBinary $setup $release.Name $release.FileVersion $release.Version
            }
            $binaryCheck.Stop()
            if ($archiveComparison) { $packagingSeconds = $iteration.Elapsed.TotalSeconds }
            if ($WinLibsPackaging) {
                # Keep the original size and version timers comparable to single-read trials.
                $repeatTime = [timespan]::Zero
                if ($RepeatVersionReads) {
                    $repeatStart = $exitTimer.Elapsed
                    $second = Measure-ReleaseBinaryVersion $installer $release -Reader $trial.VersionReader
                    $third = Measure-ReleaseBinaryVersion $installer $release -Reader $trial.VersionReader
                    $repeatTime = $exitTimer.Elapsed - $repeatStart
                }
                $profileStart = $exitTimer.Elapsed
                $outputProfile = Get-WinLibsOutputProfile $compilation $timings.ScriptEndUtc $installer
                $profileTime = $exitTimer.Elapsed - $profileStart
            }
            Write-Host "  NSIS finished in $([math]::Round($compilation.Seconds, 3))s. Extracting $size bytes."

            if ($WinLibsPackaging) { $exitTimer.Stop() }
            $extraction = [Diagnostics.Stopwatch]::StartNew()
            & $Reader x -tNsis -y -bso0 "-o$extracted" -- $setup | Out-Host
            if ($LASTEXITCODE) { throw "7-Zip extraction failed with exit code $LASTEXITCODE." }
            if ($archives) {
                if ($CompareW64devkitArchive) { Expand-W64devkitArchiveProbe $extracted $archives $Reader }
                else { Expand-WinLibsArchiveProbe $extracted $archives }
            }
            $extraction.Stop()
            Write-Host "  Extraction finished in $([math]::Round($extraction.Elapsed.TotalSeconds, 3))s. Verifying SHA-256 hashes."

            $verification = [Diagnostics.Stopwatch]::StartNew()
            foreach ($path in $hashes.Keys) {
                if ((Get-FileHash -LiteralPath (Join-Path $extracted $path) -Algorithm SHA256).Hash -cne $hashes[$path]) {
                    throw "Extracted file differs from its input: $path."
                }
            }
            Assert-NoLegacyLaunchers $extracted
            if (!(Get-Item -LiteralPath "$extracted/uninstall.exe").Length) { throw 'Empty uninstaller.' }
            if (!$kit.Fonts -and (Test-Path -LiteralPath "$extracted/BundledFonts")) { throw 'Unexpected private fonts.' }
            if ($manifest) { Assert-PackagedToolchains $release $kit.Id $extracted }
            elseif (Test-Path -LiteralPath "$extracted/toolchains") { throw 'Unexpected compiler payload.' }
            $verification.Stop()

            $cleanup = [Diagnostics.Stopwatch]::StartNew()
            if ($archives) { Remove-BuildStage $archives.Directory $stage }
            Remove-BuildStage $extracted $Stage
            [IO.File]::Delete($setup)
            $cleanup.Stop()
            $iteration.Stop()
            $verifySeconds = [math]::Round($verification.Elapsed.TotalSeconds, 3)
            $cleanupSeconds = [math]::Round($cleanup.Elapsed.TotalSeconds, 3)
            Write-Host "[OK] Verified $files files and the uninstaller in ${verifySeconds}s. Cleanup took ${cleanupSeconds}s."
            $sample = [ordered]@{
                Variant = $kit.Id
                Mode = $mode
                Iteration = $i
                VerifiedFiles = $files
                InputBytes = $bytes
                InstallerBytes = $size
                SizePercent = [math]::Round(100.0 * $size / $bytes, 3)
                PlanSeconds = $planSeconds
                CompileSeconds = [math]::Round($compilation.Seconds, 3)
                BinaryCheckSeconds = [math]::Round($binaryCheck.Elapsed.TotalSeconds, 3)
                ExtractSeconds = [math]::Round($extraction.Elapsed.TotalSeconds, 3)
                VerifySeconds = $verifySeconds
                CleanupSeconds = $cleanupSeconds
                IterationSeconds = [math]::Round($iteration.Elapsed.TotalSeconds, 3)
                PeakWorkingSetBytes = $compilation.PeakBytes
            }
            if ($archiveComparison) {
                $sample.Mode = $label
                $sample.PackagingSeconds = $packagingSeconds
                if ($CompareArchiveReuse) {
                    $sample.UniqueFiles = if ($archives) { $archives.UniqueFiles } else { $null }
                    $sample.CopiedFiles = if ($archives) { $archives.CopiedFiles } else { $null }
                }
                Write-Host "[OK] $($sample | ConvertTo-Json -Compress)"
            }
            if ($WinLibsPackaging) {
                $sample.Strategy = $trial.Strategy
                if ($CompareBuffers -or $profileReaders) { $sample.BufferMiB = $trial.BufferMiB }
                if ($profileReaders) {
                    $sample.VersionReader = $trial.VersionReader
                    $sample += $versionProfile
                }
                if ($CompareVersionResource) {
                    # A faster first read can shift work to the next access by 7-Zip.
                    $sample.ExitThroughExtractionSeconds = [math]::Round(($exitTimer.Elapsed + $extraction.Elapsed).TotalSeconds, 3)
                }
                if ($RepeatVersionReads) {
                    # Pair each repeat with the first read of this file before taking medians.
                    $sample.SecondReadSeconds = $second.VersionReadSeconds
                    $sample.ThirdReadSeconds = $third.VersionReadSeconds
                    $sample.SecondMinusFirstSeconds = [math]::Round($sample.SecondReadSeconds - $sample.VersionReadSeconds, 6)
                    $sample.ThirdMinusFirstSeconds = [math]::Round($sample.ThirdReadSeconds - $sample.VersionReadSeconds, 6)
                    $sample.RepeatChecksSeconds = [math]::Round($repeatTime.TotalSeconds, 6)
                }
                $sample.FileSeconds = $timings.FileSeconds
                $sample.DeleteSeconds = $timings.DeleteSeconds
                $sample.AfterScriptSeconds = $timings.AfterScriptSeconds
                $sample.OtherCompileSeconds = $timings.OtherCompileSeconds
                $sample.CompilerFiles = $manifest.fileCount
                $sample += $outputProfile
                $sample += Get-WinLibsPreExtractionProfile -Total $exitTimer.Elapsed -Markers $markerTime `
                    -SizeCheck $sizeTime -BinaryCheck $binaryCheck.Elapsed -OutputProfile $profileTime -RepeatChecks $repeatTime
            }
            [pscustomobject]$sample
        }
    }
}

function Get-Median([double[]]$Values) {
    [array]::Sort($Values)
    $middle = $Values.Count -shr 1
    if ($Values.Count % 2) { return $Values[$middle] }
    return ($Values[$middle - 1] + $Values[$middle]) / 2
}

function Write-BenchmarkReports([object[]]$Samples, [switch]$Partial, [object[]]$Writes) {
    $keys = 'Variant', 'Mode'
    if ($WinLibsPackaging) { $keys += 'Strategy' }
    if ($CompareBuffers) { $keys += 'BufferMiB' }
    if ($profileReaders) { $keys += 'VersionReader' }
    $medians = @(foreach ($group in $Samples | Group-Object -Property $keys) {
        $rows = $group.Group
        $median = [ordered]@{
            Variant = $rows[0].Variant
            Mode = $rows[0].Mode
            PlanSeconds = Get-Median $rows.PlanSeconds
            CompileSeconds = Get-Median $rows.CompileSeconds
            BinaryCheckSeconds = Get-Median $rows.BinaryCheckSeconds
            ExtractSeconds = Get-Median $rows.ExtractSeconds
            VerifySeconds = Get-Median $rows.VerifySeconds
            CleanupSeconds = Get-Median $rows.CleanupSeconds
            IterationSeconds = Get-Median $rows.IterationSeconds
            PeakWorkingSetBytes = Get-Median $rows.PeakWorkingSetBytes
            InstallerBytes = Get-Median $rows.InstallerBytes
            SizePercent = Get-Median $rows.SizePercent
        }
        if ($archiveComparison) { $median.PackagingSeconds = Get-Median $rows.PackagingSeconds }
        if ($WinLibsPackaging) {
            $median.Strategy = $rows[0].Strategy
            if ($CompareBuffers -or $profileReaders) { $median.BufferMiB = $rows[0].BufferMiB }
            if ($profileReaders) {
                $median.VersionReader = $rows[0].VersionReader
                $versionKeys = 'VersionLookupSeconds', 'VersionReadSeconds', 'VersionCompareSeconds'
                if ($CompareVersionResource) { $versionKeys += 'ExitThroughExtractionSeconds' }
                if ($RepeatVersionReads) {
                    $versionKeys += 'SecondReadSeconds', 'ThirdReadSeconds', 'SecondMinusFirstSeconds',
                        'ThirdMinusFirstSeconds', 'RepeatChecksSeconds'
                }
                foreach ($key in $versionKeys) {
                    $values = @($rows.$key)
                    if ($values.Count -ne $rows.Count -or $values -contains $null) { throw "Missing version timing: $key." }
                    $median[$key] = Get-Median $values
                }
            }
            $median.FileSeconds = Get-Median $rows.FileSeconds
            $median.DeleteSeconds = Get-Median $rows.DeleteSeconds
            $median.AfterScriptSeconds = Get-Median $rows.AfterScriptSeconds
            $median.OtherCompileSeconds = Get-Median $rows.OtherCompileSeconds
            foreach ($key in 'MarkerReadSeconds', 'SizeCheckSeconds', 'VersionCheckSeconds',
                'OutputProfileSeconds', 'OtherPreExtractionSeconds', 'ExitToExtractionSeconds') {
                $median[$key] = Get-Median $rows.$key
            }
            # Avoid converting a missed observation to zero or mixing sample counts.
            foreach ($key in 'OutputFirstSeenSeconds', 'OutputGrowthSeconds', 'OutputFinalSizeToExitSeconds',
                'OutputLastWriteToExitSeconds', 'OutputFirstBytes', 'OutputLastBytes', 'OutputIncreases',
                'GrowthCpuSeconds', 'GrowthCpuPercent', 'GrowthMiBPerSecond') {
                $values = @($rows.$key)
                $median[$key] = if ($values.Count -eq $rows.Count -and $values -notcontains $null) {
                    Get-Median $values
                }
            }
        }
        [pscustomobject]$median
    })
    $report = [ordered]@{
        StartedUtc = $started
        ProductVersion = $release.Version
        NsisVersion = $nsis.version
        SevenZipVersion = $tools.sevenZip.version
        PowerShellVersion = $PSVersionTable.PSVersion.ToString()
        OS = $PSVersionTable.OS
        FastPackaging = $FastPackaging.IsPresent
        Iterations = $Iterations
        StageCheckSeconds = $stageCheckSeconds
        Samples = $Samples
        Medians = $medians
    }
    if ($Compare) {
        $report.Complete = !$Partial
        $report.Skipped = $skipped
        foreach ($row in $medians) {
            $baseline = $medians | Where-Object { $_.Variant -eq $row.Variant -and $_.Mode -eq $releaseModes[$row.Variant] }
            $row | Add-Member ReleaseMode $baseline.Mode
            $row | Add-Member SizeChangePercent ([math]::Round(100 * ($row.InstallerBytes / $baseline.InstallerBytes - 1), 2))
            $row | Add-Member CompileChangePercent ([math]::Round(100 * ($row.CompileSeconds / $baseline.CompileSeconds - 1), 2))
        }
    }
    $summary = if ($CompareW64devkitArchive) {
        Format-ArchiveBenchmarkReport $Samples $Iterations w64devkit
    } elseif ($CompareArchiveReuse) {
        Format-WinLibsArchiveReport $Samples $Iterations
        # ZIP pruning runs in this shared host. Its high-water mark is cumulative.
        $report.PowerShellPeakBytes = (Get-Process -Id $PID).PeakWorkingSet64
        ''
        "PowerShell peak working set across all trials was $([math]::Round($report.PowerShellPeakBytes / 1MB, 2)) MiB."
    } elseif ($WinLibsPackaging) {
        $report.SequentialWrites = $Writes
        $report.SequentialWriteMedian = [pscustomobject]@{
            Bytes = Get-Median $Writes.Bytes
            WriteSeconds = Get-Median $Writes.WriteSeconds
            FlushSeconds = Get-Median $Writes.FlushSeconds
            BufferedMiBPerSecond = Get-Median $Writes.BufferedMiBPerSecond
            FlushedMiBPerSecond = Get-Median $Writes.FlushedMiBPerSecond
        }
        Format-WinLibsPackagingReport $Samples $medians $Iterations $Writes $report.SequentialWriteMedian `
            -CompareFonts:($Variant.Count -eq 2) -CompareUninstall:$CompareUninstall -CompareBuffers:$CompareBuffers `
            -CompareVersionReaders:$CompareVersionReaders -RepeatVersionReads:$RepeatVersionReads `
            -CompareVersionResource:$CompareVersionResource
    } else {
        '# NSIS installer benchmark'
        ''
        "NSIS $($nsis.version), 7-Zip $($tools.sevenZip.version)."
        if ($Partial) { 'Comparison in progress. Only verified samples are shown.' }
        else { "Each median uses $Iterations verified sample$(if ($Iterations -ne 1) { 's' }) per kit and mode." }
        'Size is the installer as a percentage of uncompressed input bytes. Peak is the compiler working set.'
        ''
        '| Kit | Mode | Compile (s) | Extract (s) | Peak (MiB) | Installer (MiB) | Size (%) |'
        '| --- | --- | ---: | ---: | ---: | ---: | ---: |'
        foreach ($row in $medians) {
            $peakMiB = [math]::Round($row.PeakWorkingSetBytes / 1MB, 2)
            $sizeMiB = [math]::Round($row.InstallerBytes / 1MB, 2)
            "| $($row.Variant) | $($row.Mode) | $($row.CompileSeconds) | $($row.ExtractSeconds) | $peakMiB | $sizeMiB | $($row.SizePercent) |"
        }
        ''
        '## Local timings in seconds'
        ''
        'Each iteration includes compilation and extraction. Initial stage checks and test input preparation run once per kit and are excluded.'
        foreach ($kit in $stageCheckSeconds.Keys) {
            "- Initial stage verification for $kit took $($stageCheckSeconds[$kit])s."
        }
        ''
        '| Kit | Mode | Plan | Compile | Check installer | Extract | Verify files | Cleanup | Iteration |'
        '| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |'
        foreach ($row in $medians) {
            "| $($row.Variant) | $($row.Mode) | $($row.PlanSeconds) | $($row.CompileSeconds) | $($row.BinaryCheckSeconds) | $($row.ExtractSeconds) | $($row.VerifySeconds) | $($row.CleanupSeconds) | $($row.IterationSeconds) |"
        }
        if ($Compare) {
            ''
            '## Changes from grouped-file compression'
            ''
            '| Kit | Mode | Baseline mode | Compile time (%) | Installer size (%) |'
            '| --- | --- | --- | ---: | ---: |'
            foreach ($row in $medians) {
                "| $($row.Variant) | $($row.Mode) | $($row.ReleaseMode) | $($row.CompileChangePercent) | $($row.SizeChangePercent) |"
            }
            if ($skipped.Count) {
                ''
                '## Skipped configurations'
                ''
                foreach ($skip in $skipped) { "- $($skip.Variant) / $($skip.Mode). $($skip.Reason)" }
            }
        }
    }
    $output = Join-Path $build 'benchmarks/nsis'
    if ($Compare) { $output = Join-Path $output 'comparison' }
    if ($CompareArchiveReuse) { $output = Join-Path $output 'winlibs-archive-reuse' }
    if ($CompareW64devkitArchive) { $output = Join-Path $output 'w64devkit-archive-reuse' }
    if ($WinLibsPackaging) { $output = Join-Path $output 'winlibs-packaging' }
    $null = [IO.Directory]::CreateDirectory($output)
    $report | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath "$output/results.json" -Encoding utf8
    $Samples | Export-Csv -LiteralPath "$output/results.csv" -Encoding utf8
    $summary | Set-Content -LiteralPath "$output/summary.md" -Encoding utf8
    if ($WinLibsPackaging) {
        $Writes | Export-Csv -LiteralPath "$output/sequential-writes.csv" -Encoding utf8
    }
    if ($paired) {
        $summary | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8
        $summary | Write-Host
        return
    }
    if ($Partial) { return }
    $medians | Format-Table Variant, Mode, CompileSeconds, ExtractSeconds, VerifySeconds, CleanupSeconds, IterationSeconds -AutoSize
    Write-Host "[OK] Benchmark reports in $output"
}

$profiles = [ordered]@{
    'store' = $null # Always use the existing fast packaging policy.
    'zlib' = 'SetCompressor /FINAL zlib'
    'zlib-no-dedup' = 'SetCompressor /FINAL zlib'
    'solid-zlib' = 'SetCompressor /SOLID /FINAL zlib'
    'lzma' = 'SetCompressor /FINAL lzma'
    'solid-lzma' = 'SetCompressor /SOLID /FINAL lzma'
    'solid-lzma-1m' = "SetCompressor /SOLID /FINAL lzma`r`nSetCompressorDictSize 1"
    'solid-lzma-4m' = "SetCompressor /SOLID /FINAL lzma`r`nSetCompressorDictSize 4"
}
$releaseModes = @{}
$stageCheckSeconds = [ordered]@{}
$skipped = [Collections.Generic.List[object]]::new()
$samples = [Collections.Generic.List[object]]::new()
$started = [DateTime]::UtcNow.ToString('o')
$work = Join-Path $build ('.nsis-benchmark-' + [IO.Path]::GetRandomFileName())
$null = New-Item -ItemType Directory -Path $work
try {
    $reader = Get-ArchiveReader $tools.sevenZip "$build/downloads" $work -Offline
    $kits = @{}
    foreach ($layout in $layouts) {
        $stage = Join-Path $work $layout.Kit.Id
        $null = New-Item -ItemType Directory -Path $stage
        $prepared = New-BenchmarkKit $layout $stage
        if ($paired) {
            # Prepare both kits before timing either. Each keeps its own assets and probe files.
            $kits[$layout.Kit.Id] = $prepared
            continue
        }
        Measure-InstallerKit $prepared $reader | ForEach-Object {
            $samples.Add($_)
            if ($Compare) { Write-BenchmarkReports $samples -Partial }
        }
    }
    $writes = @()
    if ($paired) {
        foreach ($trial in $packagingTrials) {
            $samples.Add((Measure-InstallerKit $kits[$trial.Variant] $reader $trial))
        }
    }
    if ($WinLibsPackaging) {
        # Both font variants share one write reference per round, sized to the first kit.
        $baseline = $kits[$Variant[0]]
        $writes = @(foreach ($sample in $samples) {
            if ($sample.Variant -cne $Variant[0]) { continue }
            if (($CompareBuffers -and $sample.BufferMiB -eq 32) -or
                ($profileReaders -and $sample.VersionReader -ceq 'PowerShell') -or
                $sample.Strategy -eq 'Grouped') {
                Write-Host "Sequential write for round $($sample.Iteration) ($($sample.InstallerBytes) bytes)."
                Measure-WinLibsSequentialWrite $baseline.Stage $sample.InstallerBytes $sample.Iteration
            }
        })
    }
    Write-BenchmarkReports $samples -Writes $writes
} finally {
    Remove-BuildStage $work $build
}
