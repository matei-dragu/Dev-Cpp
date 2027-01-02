#requires -Version 7.0
# Exercise the packaging path with this text file as the size fixture.
# The substitutes exist only in this invocation of the module's scope.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$buildModule = Import-Module "$PSScriptRoot/../WindowsBuild.psm1" -Scope Local -PassThru
& $buildModule {
    param($fixture)
    $layout = @{
        FileName = $fixture.Name
        Metadata = @{ Name = 'Test'; FileVersion = '1.0.0.0'; Version = '1.0' }
    }
    $requested = @{}
    function Get-InstallerCompilerPlan($Stage, $Layout, $Manifest, [switch]$FastPackaging,
        [switch]$WinLibsArchive, [switch]$W64devkitArchive, [switch]$WinLibsParallelRestore, [string]$BenchmarkInputsSha256) {
        foreach ($option in 'WinLibsArchive','W64devkitArchive','WinLibsParallelRestore','BenchmarkInputsSha256') {
            if ($PSBoundParameters.ContainsKey($option) -ne $requested.ContainsKey($option) -or
                $PSBoundParameters[$option] -ne $requested[$option]) {
                throw "Compiler invocation changed the requested $option setting."
            }
        }
        if ($failAt -eq 1) { throw 'Test plan failure' }
        [pscustomobject]@{ Mode = 'store'; Arguments = @() }
    }
    function Invoke-TestCompiler {
        # No external program. The calling scope supplies its exit code.
    }
    function Assert-ReleaseBinary {
        if ($args[0] -cne $fixture.FullName) { throw 'Unexpected verification path.' }
        if ($failAt -eq 3) { throw 'Test version failure' }
    }

    $operations = 'Prepare test fixtures', 'Prepare NSIS inputs', 'Compile installer', 'Verify installer size and version'
    $errors = 'Test fixture failure', 'Test plan failure', 'NSIS compilation failed with exit code 17.', 'Test version failure'
    # The final case completes every operation.
    foreach ($failAt in 0..$operations.Count) {
        $metrics = @{}
        $LASTEXITCODE = if ($failAt -eq 2) { 17 } else { 0 }
        $failure = $null
        try {
            Measure-InstallerPackagingStep $metrics $operations[0] {
                if ($failAt -eq 0) { throw 'Test fixture failure' }
            }
            $path = Invoke-InstallerCompiler $fixture.DirectoryName $layout Invoke-TestCompiler -Metrics $metrics 6>$null
        } catch { $failure = $_.Exception.Message }
        $expected = $operations[0..([math]::Min($failAt, $operations.Count - 1))]
        if (($metrics.Timings.Keys -join ',') -cne ($expected -join ',')) {
            throw "Incorrect packaging operations for failure index $failAt."
        }
        for ($i = 0; $i -lt $expected.Count; $i++) {
            $key = $expected[$i]
            $step = $metrics.Timings[$key]
            $result = if ($i -eq $failAt) { 'failure' } else { 'success' }
            if ($step.Result -cne $result -or $step.Duration -isnot [timespan] -or $step.Duration.Ticks -lt 0) {
                throw "Invalid timing or result for $key."
            }
        }
        if ($failAt -lt $operations.Count) {
            if ($failure -cne $errors[$failAt] -or $metrics.ContainsKey('Mode')) {
                throw "Failure was masked or reported as a completed kit. $failure"
            }
        } elseif ($failure -or $path -isnot [string] -or $path -cne $fixture.FullName -or
            $metrics.Mode -cne 'store' -or $metrics.Bytes -ne $fixture.Length -or
            $metrics.Seconds -ne [math]::Round($metrics.Timings['Compile installer'].Duration.TotalSeconds, 1)) {
            throw "Incorrect packaging output or NSIS duration. $failure"
        }
    }
    $path = Invoke-InstallerCompiler $fixture.DirectoryName $layout Invoke-TestCompiler 6>$null
    if ($path -isnot [string] -or $path -cne $fixture.FullName) { throw 'Unexpected output without metrics.' }
    foreach ($requested in @(@{ W64devkitArchive = $false }, @{ W64devkitArchive = $true },
                             @{ WinLibsArchive = $false }, @{ WinLibsArchive = $true },
                             @{ WinLibsArchive = $true; WinLibsParallelRestore = $true },
                             @{ WinLibsArchive = $true; WinLibsParallelRestore = $false },
                             @{ BenchmarkInputsSha256 = ('a' * 64) })) {
        $null = Invoke-InstallerCompiler $fixture.DirectoryName $layout Invoke-TestCompiler @requested 6>$null
    }
    $requested = @{}

    function Measure-ReleaseBinaryVersion($File, $Metadata, $Reader) {
        if ($File.FullName -cne $fixture.FullName -or $Metadata -ne $layout.Metadata) { throw 'Unexpected benchmark input.' }
        $reads.Add($Reader)
        if ($reject) { throw 'Test reader failure' }
        @{ VersionReadSeconds = 0.125 }
    }
    $reads = [Collections.Generic.List[string]]::new()
    $reject = $false
    foreach ($reader in 'PowerShell','Resource') {
        $metrics = @{}
        $path = Invoke-InstallerCompiler $fixture.DirectoryName $layout Invoke-TestCompiler -Metrics $metrics `
            -BenchmarkVersionReader $reader 6>$null
        if ($metrics.VersionProfile.VersionReadSeconds -ne 0.125 -or $path -cne $fixture.FullName) {
            throw 'The measured reader must preserve the normal compiler output.'
        }
    }
    $reject = $true
    $metrics = @{}
    try {
        Invoke-InstallerCompiler $fixture.DirectoryName $layout Invoke-TestCompiler -Metrics $metrics -BenchmarkVersionReader Resource 6>$null
        throw 'Reader failure was ignored.'
    } catch { if ($_.Exception.Message -cne 'Test reader failure') { throw } }
    if (($reads -join ',') -cne 'PowerShell,Resource,Resource' -or $metrics.ContainsKey('Mode') -or
        $metrics.Timings['Verify installer size and version'].Result -cne 'failure') {
        throw 'Each fresh installer needs exactly one validation with no fallback.'
    }
} (Get-Item -LiteralPath $PSCommandPath)
Write-Host '[OK] Packaging timings preserve output, failures and the order of attempted operations.'
