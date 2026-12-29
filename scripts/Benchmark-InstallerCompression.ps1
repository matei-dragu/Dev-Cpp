#requires -Version 7.0
<#
.SYNOPSIS
Measure local NSIS compilation and extraction using the Windows installer test inputs.
Requires built Win32 helpers, staged compiler bundles and the cached 7-Zip reader.
No downloads or live installation. Reports go to build/benchmarks/nsis/.
.PARAMETER Variant
Available NSIS kit IDs. Defaults to the two compiler bundles without fonts.
.PARAMETER Iterations
Number of measured builds per kit, including the first build.
.PARAMETER FastPackaging
Use the existing pull request packaging policy, including its size fallback.
By default the benchmark uses release compression.
#>
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()][string[]]$Variant = @('w64devkit-no-fonts', 'winlibs-no-fonts'),
    [ValidateRange('Positive')][int]$Iterations = 3,
    [switch]$FastPackaging
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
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
$bin = Join-Path $build "toolchains/w64devkit/$($tools.toolchains.w64devkit.version)/x64/bin"
$nsis = (Read-DistributionYaml -Path "$repo/installer/dependencies.yaml" -Offline).dependencies.nsis
$nsisRoot = Join-Path $build "dependencies/nsis/$($nsis.version)"

# Catch a missing second stage before spending minutes compiling the first kit.
foreach ($layout in $layouts) {
    if ($layout.Kit.Toolchains.Count -and
        !(Test-Path -LiteralPath "$build/staging/$($layout.Kit.StageId)/manifest.json" -PathType Leaf)) {
        throw "Stage $($layout.Kit.Id) first with scripts/Stage-Toolchains.ps1 -Variant $($layout.Kit.Id)."
    }
}

function Measure-Compiler([string]$Stage, [string[]]$Arguments) {
    # The root makensis.exe is a launcher. Measure the actual compiler process.
    $start = [Diagnostics.ProcessStartInfo]::new((Join-Path $nsisRoot 'Bin/makensis.exe'))
    $start.WorkingDirectory = $Stage
    $start.Environment['NSISDIR'] = $nsisRoot
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($arg in $Arguments) { $start.ArgumentList.Add($arg) }

    $peak = 0L
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        while (!$process.WaitForExit(50)) {
            $process.Refresh()
            # The process can exit between the wait and the counter read.
            try { $peak = [math]::Max($peak, $process.PeakWorkingSet64) }
            catch { if (!$process.HasExited) { throw } }
        }
        $timer.Stop()
        if ($process.ExitCode -ne 0) {
            throw "NSIS exited with code $($process.ExitCode). $($stdout.Result) $($stderr.Result)"
        }
        if (!$peak) { throw 'Unable to measure the NSIS compiler working set.' }
        [pscustomobject]@{ Seconds = $timer.Elapsed.TotalSeconds; PeakBytes = $peak }
    } finally {
        if (!$process.HasExited) {
            $process.Kill($true)
            $process.WaitForExit()
        }
        $process.Dispose()
    }
}

function Measure-InstallerKit($Layout, [string]$Stage, [string]$Reader) {
    $kit = $Layout.Kit
    $manifest = $null
    $bytes = 0L
    $files = 0
    if ($kit.Toolchains.Count) {
        $manifest = Invoke-ToolchainStaging -Release $release -Variant $kit.Id -CheckOnly -PassThru
        $bytes = $manifest.totalBytes
        $files = $manifest.fileCount
    }
    # All iterations use the same probe binaries, asset hashes and compiler manifest.
    New-InstallerTestInputs $Stage $Layout $bin
    $hashes = @{}
    foreach ($path in Get-InstallerPayload $Stage $Layout) {
        $inputFile = Get-Item -LiteralPath (Join-Path $Stage $path)
        $bytes += $inputFile.Length
        $hashes[$path] = (Get-FileHash -LiteralPath $inputFile.FullName -Algorithm SHA256).Hash
    }
    $files += $hashes.Count
    $setup = Join-Path $Stage $Layout.FileName
    $extracted = Join-Path $Stage 'Extracted kit'
    for ($i = 1; $i -le $Iterations; $i++) {
        # Recheck the files covered by NSIS wildcards before every compile.
        $plan = Get-InstallerCompilerPlan $Stage $Layout $manifest -FastPackaging:$FastPackaging
        Write-Host "[$i/$Iterations] $($kit.Id) with $($plan.Mode), $files input files."
        $compilation = Measure-Compiler $Stage $plan.Arguments
        $size = (Get-Item -LiteralPath $setup).Length
        if (!$size) { throw "Empty installer $setup." }
        Assert-ReleaseBinary $setup $release.Name $release.FileVersion $release.Version
        Write-Host "  NSIS finished in $([math]::Round($compilation.Seconds, 3))s. Extracting $size bytes."

        $timer = [Diagnostics.Stopwatch]::StartNew()
        & $Reader x -tNsis -y -bso0 "-o$extracted" -- $setup | Out-Host
        $timer.Stop()
        if ($LASTEXITCODE) { throw "7-Zip extraction failed with exit code $LASTEXITCODE." }
        Write-Host "  Extraction finished in $([math]::Round($timer.Elapsed.TotalSeconds, 3))s. Verifying SHA-256 hashes."

        foreach ($path in $hashes.Keys) {
            if ((Get-FileHash -LiteralPath (Join-Path $extracted $path) -Algorithm SHA256).Hash -cne $hashes[$path]) {
                throw "Extracted file differs from its input: $path."
            }
        }
        if (!(Get-Item -LiteralPath "$extracted/uninstall.exe").Length) { throw 'Empty uninstaller.' }
        if (!$kit.Fonts -and (Test-Path -LiteralPath "$extracted/BundledFonts")) { throw 'Unexpected private fonts.' }
        if ($manifest) { Assert-PackagedToolchains $release $kit.Id $extracted }
        elseif (Test-Path -LiteralPath "$extracted/toolchains") { throw 'Unexpected compiler payload.' }

        Remove-BuildStage $extracted $Stage
        [IO.File]::Delete($setup)
        Write-Host "[OK] Verified $files files and the uninstaller."
        [pscustomobject]@{
            Variant = $kit.Id
            Mode = $plan.Mode
            Iteration = $i
            VerifiedFiles = $files
            InputBytes = $bytes
            InstallerBytes = $size
            SizePercent = [math]::Round(100.0 * $size / $bytes, 3)
            CompileSeconds = [math]::Round($compilation.Seconds, 3)
            ExtractSeconds = [math]::Round($timer.Elapsed.TotalSeconds, 3)
            PeakWorkingSetBytes = $compilation.PeakBytes
        }
    }
}

function Get-Median([double[]]$Values) {
    [array]::Sort($Values)
    $middle = $Values.Count -shr 1
    if ($Values.Count % 2) { return $Values[$middle] }
    return ($Values[$middle - 1] + $Values[$middle]) / 2
}

function Write-BenchmarkReports([object[]]$Samples) {
    $medians = @(foreach ($group in $Samples | Group-Object Variant) {
        $rows = $group.Group
        [pscustomobject]@{
            Variant = $group.Name
            Mode = $rows[0].Mode
            CompileSeconds = Get-Median $rows.CompileSeconds
            ExtractSeconds = Get-Median $rows.ExtractSeconds
            PeakWorkingSetBytes = Get-Median $rows.PeakWorkingSetBytes
            InstallerBytes = Get-Median $rows.InstallerBytes
            SizePercent = Get-Median $rows.SizePercent
        }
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
        Samples = $Samples
        Medians = $medians
    }
    $summary = @(
        '# NSIS installer benchmark'
        ''
        "NSIS $($nsis.version), 7-Zip $($tools.sevenZip.version). Each median uses $Iterations verified sample$(if ($Iterations -ne 1) { 's' }) per kit."
        'Size is the installer as a percentage of uncompressed input bytes. Peak is the compiler working set.'
        ''
        '| Kit | Mode | Compile (s) | Extract (s) | Peak (MiB) | Installer (MiB) | Size (%) |'
        '| --- | --- | ---: | ---: | ---: | ---: | ---: |'
        foreach ($row in $medians) {
            $peakMiB = [math]::Round($row.PeakWorkingSetBytes / 1MB, 2)
            $sizeMiB = [math]::Round($row.InstallerBytes / 1MB, 2)
            "| $($row.Variant) | $($row.Mode) | $($row.CompileSeconds) | $($row.ExtractSeconds) | $peakMiB | $sizeMiB | $($row.SizePercent) |"
        }
    )
    $output = Join-Path $build 'benchmarks/nsis'
    $null = [IO.Directory]::CreateDirectory($output)
    $report | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath "$output/results.json" -Encoding utf8
    $Samples | Export-Csv -LiteralPath "$output/results.csv" -NoTypeInformation -Encoding utf8
    $summary | Set-Content -LiteralPath "$output/summary.md" -Encoding utf8
    $medians | Format-Table -AutoSize
    Write-Host "[OK] Benchmark reports in $output"
}

$started = [DateTime]::UtcNow.ToString('o')
$work = Join-Path $build ('.nsis-benchmark-' + [IO.Path]::GetRandomFileName())
$null = New-Item -ItemType Directory -Path $work
try {
    $reader = Get-ArchiveReader $tools.sevenZip "$build/downloads" $work -Offline
    $samples = foreach ($layout in $layouts) {
        $stage = Join-Path $work $layout.Kit.Id
        $null = New-Item -ItemType Directory -Path $stage
        Measure-InstallerKit $layout $stage $reader
    }
    Write-BenchmarkReports $samples
} finally {
    Remove-BuildStage $work $build
}
