#requires -Version 7.0
<#
.SYNOPSIS
Compare compiler repair strategies on disposable, offline copies of verified stages.
Measures local file operations. Never launches setup or touches an installed IDE.
.PARAMETER Variant
Compiler stages to test. Kits with fonts reuse these same stages.
.PARAMETER Scenario
MissingGcc reproduces the CI repair test. CorruptHeader changes a byte without
changing file size or modification time. Intact measures a no-op repair.
.PARAMETER Iterations
Rounds per scenario. Each round rotates the order of the three strategies.
#>
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()][ValidateSet('winlibs-no-fonts', 'w64devkit-no-fonts')]
    [string[]]$Variant = @('winlibs-no-fonts', 'w64devkit-no-fonts'),
    [ValidateNotNullOrEmpty()][ValidateSet('MissingGcc', 'CorruptHeader', 'Intact')]
    [string[]]$Scenario = @('MissingGcc'),
    [ValidateRange('Positive')][int]$Iterations = 3
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or ![Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell 7 on Windows.' }
if (@($Variant | Sort-Object -Unique).Count -ne $Variant.Count -or
    @($Scenario | Sort-Object -Unique).Count -ne $Scenario.Count) {
    throw 'Specify each stage and scenario only once.'
}
. "$PSScriptRoot/Import-BuildModules.ps1"
$release = Get-ReleaseMetadata
$build = Join-Path (Split-Path -Parent $PSScriptRoot) 'build'
$strategies = 'Full', 'Directory', 'File'
$samples = [Collections.Generic.List[object]]::new()

function Set-RepairScenario($Kit, [string]$Case) {
    # Only modify files in the copy. In particular, never hard-link it to staging.
    $damaged = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($Case -eq 'MissingGcc') {
        foreach ($package in $Kit.Manifest.packages) {
            $name = "$($package.installDirectory)/bin/gcc.exe"
            if (!$Kit.Index.ContainsKey($name)) { throw "Missing fixture input $name." }
            [IO.File]::Delete([IO.Path]::Combine($Kit.Root, $name))
            $null = $damaged.Add($name)
        }
    } elseif ($Case -eq 'CorruptHeader') {
        foreach ($name in $Kit.Index.Keys) {
            if (!$name.EndsWith('/include/windows.h', [StringComparison]::Ordinal)) { continue }
            $path = [IO.Path]::Combine($Kit.Root, $name)
            $stamp = [IO.File]::GetLastWriteTimeUtc($path)
            $bytes = [IO.File]::ReadAllBytes($path)
            $bytes[0] = $bytes[0] -bxor 1
            [IO.File]::WriteAllBytes($path, $bytes)
            [IO.File]::SetLastWriteTimeUtc($path, $stamp)
            $null = $damaged.Add($name)
        }
        if (!$damaged.Count) { throw 'No windows.h to corrupt.' }
    }
    return ,$damaged
}

function Get-RepairFiles($Kit, [string]$Strategy) {
    if ($Strategy -eq 'Full') { return ,$Kit.Manifest.files }

    # Use staging's link-safe enumeration and batched SHA-256 implementation.
    # Recompute the selection from disk, independently of the injected damage.
    $names = [string[]]((Get-PayloadFiles $Kit.Root) -cne $Kit.UserFile)
    $inventory = & (Get-Module ToolchainStaging) { Get-PayloadInventory @args } $Kit.Root $names
    $bad = [Collections.Generic.HashSet[string]]::new($Kit.Index.Keys, [StringComparer]::Ordinal)
    foreach ($file in $inventory.Files) {
        $expected = $Kit.Index[$file.path]
        if ($file.size -eq $expected.size -and $file.sha256 -ceq $expected.sha256) {
            $null = $bad.Remove($file.path)
        }
    }
    # One nonrecursive NSIS File command covers the immediate files in a directory.
    $dirs = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $bad) { $null = $dirs.Add([IO.Path]::GetDirectoryName($name)) }
    $selected = [Collections.Generic.List[object]]::new()
    foreach ($file in $Kit.Manifest.files) {
        if ($bad.Contains($file.path) -or
            ($Strategy -eq 'Directory' -and $dirs.Contains([IO.Path]::GetDirectoryName($file.path)))) {
            $selected.Add($file)
        }
    }
    return ,$selected
}

function Measure-Repair($Kit, [string]$Case, [string]$Strategy, [int]$Round) {
    $damaged = Set-RepairScenario $Kit $Case
    $userPath = [IO.Path]::Combine($Kit.Root, $Kit.UserFile)
    $marker = [guid]::NewGuid().ToString()
    [IO.File]::WriteAllText($userPath, $marker)

    $timer = [Diagnostics.Stopwatch]::StartNew()
    $selection = Get-RepairFiles $Kit $Strategy
    $detect = $timer.Elapsed.TotalSeconds
    $bytes = 0L
    foreach ($file in $selection) {
        [IO.File]::Copy([IO.Path]::Combine($Kit.Source, $file.path),
            [IO.Path]::Combine($Kit.Root, $file.path), $true)
        $bytes += $file.size
    }
    $repair = $timer.Elapsed.TotalSeconds

    # Keep the normal installer integrity check strict. Remove only our own
    # marker after proving it survived, then compare the entire compiler tree.
    if ([IO.File]::ReadAllText($userPath) -cne $marker) { throw 'Repair changed the user file.' }
    [IO.File]::Delete($userPath)
    Assert-PackagedToolchains $release $Kit.Id $Kit.Root
    $timer.Stop()
    # Check the amount of work independently of the detection pass. A full
    # rewrite would also pass the integrity check in a selective trial.
    $expectedCount = switch ($Strategy) {
        'Full' { $Kit.Manifest.fileCount }
        'File' { $damaged.Count }
        'Directory' {
            $parents = @($damaged | ForEach-Object { [IO.Path]::GetDirectoryName($_) } | Sort-Object -Unique)
            $count = 0
            foreach ($dir in $parents) { $count += $Kit.DirectoryCounts[$dir] }
            $count
        }
    }
    if ($selection.Count -ne $expectedCount) {
        throw "$Strategy repair selected $($selection.Count) files instead of $expectedCount."
    }
    [pscustomobject]@{
        Variant = $Kit.Id
        Scenario = $Case
        Strategy = $Strategy
        Round = $Round
        DamagedFiles = $damaged.Count
        WrittenFiles = $selection.Count
        WrittenBytes = $bytes
        DetectSeconds = [math]::Round($detect, 4)
        WriteSeconds = [math]::Round($repair - $detect, 4)
        RepairSeconds = [math]::Round($repair, 4)
        VerifySeconds = [math]::Round($timer.Elapsed.TotalSeconds - $repair, 4)
        TotalSeconds = [math]::Round($timer.Elapsed.TotalSeconds, 4)
    }
}

function Get-Median([double[]]$Values) {
    [array]::Sort($Values)
    $middle = $Values.Count -shr 1
    if ($Values.Count % 2) { return $Values[$middle] }
    return ($Values[$middle - 1] + $Values[$middle]) / 2
}

function Write-RepairReports {
    $medians = @(foreach ($group in $samples | Group-Object Variant, Scenario, Strategy) {
        $rows = $group.Group
        $row = $rows[0]
        $result = [ordered]@{
            Variant = $row.Variant
            Scenario = $row.Scenario
            Strategy = $row.Strategy
            WrittenFiles = $row.WrittenFiles
            WrittenBytes = $row.WrittenBytes
        }
        foreach ($field in 'DetectSeconds','WriteSeconds','RepairSeconds','VerifySeconds','TotalSeconds') {
            $result[$field] = Get-Median $rows.$field
        }
        [pscustomobject]$result
    })
    $report = [ordered]@{
        StartedUtc = $started
        ProductVersion = $release.Version
        OS = $PSVersionTable.OS
        PowerShellVersion = $PSVersionTable.PSVersion.ToString()
        Iterations = $Iterations
        Samples = $samples
        Medians = $medians
    }
    $report | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$output/results.json" -Encoding utf8
    $samples | Export-Csv -LiteralPath "$output/results.csv" -Encoding utf8
    @(
        '# Compiler repair benchmark'
        ''
        "Medians of $Iterations rounds in seconds. Local copies use staged files and exclude NSIS and live setup."
        'Repair includes detection and writes. Total includes the independent manifest and user-file checks.'
        ''
        '| Stage | Scenario | Strategy | Files written | Bytes written | Detect | Write | Repair | Verify | Total |'
        '| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |'
        foreach ($m in $medians) {
            "| $($m.Variant) | $($m.Scenario) | $($m.Strategy) | $($m.WrittenFiles) | $($m.WrittenBytes) | $($m.DetectSeconds) | $($m.WriteSeconds) | $($m.RepairSeconds) | $($m.VerifySeconds) | $($m.TotalSeconds) |"
        }
    ) | Set-Content -LiteralPath "$output/summary.md" -Encoding utf8
    $medians | Format-Table Variant, Scenario, Strategy, WrittenFiles, RepairSeconds, TotalSeconds -AutoSize
    Write-Host "[OK] Reports in $output"
}

$started = [DateTime]::UtcNow.ToString('o')
$run = [IO.Path]::GetRandomFileName()
$output = Join-Path $build "benchmarks/repair/$run"
foreach ($id in $Variant) {
    $manifest = Invoke-ToolchainStaging -Release $release -Variant $id -CheckOnly -Offline -PassThru
    $source = Join-Path $build "staging/$id/payload"
    $root = (New-Item -ItemType Directory -Path (Join-Path $build ('.repair-' + [IO.Path]::GetRandomFileName()))).FullName
    try {
        Write-Host "Preparing an independent copy of $($manifest.fileCount) files for $id."
        $index = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
        $directoryCounts = @{}
        foreach ($file in $manifest.files) {
            $index.Add($file.path, $file)
            $parent = [IO.Path]::GetDirectoryName($file.path)
            if (!$directoryCounts.ContainsKey($parent)) {
                $null = [IO.Directory]::CreateDirectory([IO.Path]::Combine($root, $parent))
                $directoryCounts[$parent] = 0
            }
            $directoryCounts[$parent]++
            $target = [IO.Path]::Combine($root, $file.path)
            [IO.File]::Copy([IO.Path]::Combine($source, $file.path), $target)
        }
        $kit = @{
            Id = $id
            Source = $source
            Root = $root
            Manifest = $manifest
            Index = $index
            DirectoryCounts = $directoryCounts
            UserFile = "$($manifest.packages[0].installDirectory)/bin/repair-$run.txt"
        }
        Assert-PackagedToolchains $release $id $root
        # A verified repair restores the starting tree for the next sample.
        foreach ($case in $Scenario) {
            for ($i = 0; $i -lt $Iterations; $i++) {
                for ($j = 0; $j -lt $strategies.Count; $j++) {
                    $strategy = $strategies[($i + $j) % $strategies.Count]
                    Write-Host "[$($i + 1)/$Iterations] $id $case $strategy"
                    $sample = Measure-Repair $kit $case $strategy ($i + 1)
                    $samples.Add($sample)
                    Write-Host "[OK] $($sample.WrittenFiles) files written. Repair $($sample.RepairSeconds)s, verification $($sample.VerifySeconds)s."
                }
            }
        }
    } finally {
        Remove-BuildStage $root $build
    }
}
$null = New-Item -ItemType Directory -Path $output
Write-RepairReports
