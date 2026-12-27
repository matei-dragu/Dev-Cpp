#requires -Version 5.1
<#
.SYNOPSIS
Validate and smoke-test the Win32 executables produced by Build-Helpers.ps1.
.EXAMPLE
.\scripts\Test-Helpers.ps1
.EXAMPLE
.\scripts\Test-Helpers.ps1 -StaticOnly
.EXAMPLE
.\scripts\Test-Helpers.ps1 -RuntimeOnly
#>
[CmdletBinding(DefaultParameterSetName='Static')]
param(
    [Parameter(ParameterSetName='Static')][switch]$StaticOnly,
    [Parameter(ParameterSetName='Runtime')][switch]$RuntimeOnly
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$build = Join-Path $repo 'build'
$pauser = Join-Path $build 'helpers/Win32/ConsolePauser.exe'
$launcher = Join-Path $build 'helpers/Win32/devcppPortable.exe'

function Test-Executable([string]$Path, [int]$Subsystem) {
    $name = Split-Path -Leaf $Path
    $headers = & $objdump -p $Path
    if ($LASTEXITCODE -ne 0) { throw "objdump could not read $name." }
    if (!($headers -match 'file format pei-i386$') -or !($headers -match '^Magic\s+010b\b') -or
        !($headers -match '^\s+executable$') -or ($headers -match '^\s+DLL$')) {
        throw "Expected an x86 PE32 executable at $Path."
    }
    if (!($headers -match "^Subsystem\s+0*$Subsystem\b")) {
        throw "$name has the wrong Windows subsystem (expected $Subsystem)."
    }

    # Keep the pinned build self-contained by allowing only its known Windows imports.
    $allowed = 'KERNEL32.dll', 'msvcrt.dll', 'SHELL32.dll', 'SHLWAPI.dll', 'USER32.dll'
    $imports = ($headers -match '^\s+DLL Name:') -replace '^\s+DLL Name:\s*', ''
    if ('KERNEL32.dll' -notin $imports) { throw "Missing Windows imports in $name." }
    foreach ($dll in $imports) {
        if ($dll -notin $allowed) { throw "$name imports an unexpected DLL ($dll)." }
    }

    # objdump indents top-level resource types by three spaces. Nested icon
    # IDs can have the same numbers as RT_ICON (3) and RT_GROUP_ICON (14).
    if ($Subsystem -eq 2 -and (!($headers -match '^[0-9a-f]+   Entry: ID: 0x0*3,') -or
                              !($headers -match '^[0-9a-f]+   Entry: ID: 0x0*e,'))) {
        throw "$name is missing the embedded application icon."
    }
    Write-Host "[OK] $name is Win32, subsystem $Subsystem, imports $($imports -join ', ')"
}

function Invoke-Helper([string]$Path, [string]$Arguments, [string]$Directory, [int]$ExpectedExit = 0) {
    $name = Split-Path -Leaf $Path
    $start = [Diagnostics.ProcessStartInfo]::new($Path, $Arguments)
    $start.WorkingDirectory = $Directory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.WindowStyle = 'Hidden'
    $start.EnvironmentVariables['PATH'] = [Environment]::SystemDirectory
    $start.RedirectStandardInput = $name -eq 'ConsolePauser.exe'
    $start.RedirectStandardOutput = $true
    $process = [Diagnostics.Process]::Start($start)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        if ($start.RedirectStandardInput) {
            # ConsolePauser calls system("pause") on both success and failure.
            $process.StandardInput.WriteLine('x')
            $process.StandardInput.Close()
        }
        if (!$process.WaitForExit(10000)) {
            throw "$name timed out after 10 seconds."
        }
        if (!$output.Wait(1000)) { throw "Timed out reading output from $name." }
        if ($process.ExitCode -ne $ExpectedExit) {
            throw "$name exited with $($process.ExitCode), expected $ExpectedExit. $($output.Result)"
        }
        return $output.Result
    } finally {
        if (!$process.HasExited) {
            if ($PSVersionTable.PSVersion.Major -ge 7) { $process.Kill($true) }
            else { $process.Kill() }
            $null = $process.WaitForExit(1000)
        }
        $process.Dispose()
    }
}

function Test-HelperRuntime {
    $stage = Join-Path $build ('.helper-test-' + [IO.Path]::GetRandomFileName())
    $caller = Join-Path $stage 'caller'
    $probeName = 'HelperProbe.exe'
    $probe = Join-Path $stage $probeName
    $report = Join-Path $stage 'args.txt'
    $console = Join-Path $stage 'ConsolePauser.exe'
    $portable = Join-Path $stage 'devcppPortable.exe'
    $savedPath = $env:Path
    [IO.Directory]::CreateDirectory($caller) | Out-Null
    try {
        Copy-Item -LiteralPath $pauser, $launcher -Destination $stage
        $env:Path = "$bin;$savedPath"
        $source = Join-Path $PSScriptRoot 'tests/HelperProbe.cpp'
        & (Join-Path $bin 'g++.exe') -m32 -std=c++17 -mwindows -static $source -o $probe
        if ($LASTEXITCODE -ne 0) { throw "Helper probe compilation failed with exit code $LASTEXITCODE." }

        $arguments = '"my source.cpp" argument'
        $output = Invoke-Helper $console ".\$probeName $arguments" $stage
        if ($output -notmatch 'return value 37\b') { throw "Unexpected child exit report. $output" }
        if (([IO.File]::ReadAllLines($report) -join '|') -cne 'my source.cpp|argument') {
            throw 'ConsolePauser changed the child arguments.'
        }
        [IO.File]::Delete($report)
        Write-Host '[OK] ConsolePauser preserves arguments and reports child exit code 37.'

        $output = Invoke-Helper $console '.\missing.exe' $stage 1
        if ($output -notmatch 'Failed to execute') { throw "Expected a missing child error. $output" }
        Write-Host '[OK] ConsolePauser rejects a missing child executable.'

        # The production launcher looks for devcpp.exe beside itself.
        Copy-Item -LiteralPath $probe -Destination (Join-Path $stage 'devcpp.exe')
        $null = Invoke-Helper $portable $arguments $caller
        # The launcher can exit before its child writes the report.
        $timer = [Diagnostics.Stopwatch]::StartNew()
        while (![IO.File]::Exists($report)) {
            if ($timer.ElapsedMilliseconds -ge 10000) { throw 'No probe report in the portable directory after 10 seconds.' }
            Start-Sleep -Milliseconds 50
        }
        $received = [IO.File]::ReadAllLines($report) -join '|'
        if ($received -cne '-c|.\config|my source.cpp|argument') {
            throw "Unexpected portable arguments '$received'."
        }
        Write-Host '[OK] devcppPortable uses its own directory and forwards the config and file arguments.'
    } finally {
        $env:Path = $savedPath
        $resolved = (Resolve-Path -LiteralPath $stage).ProviderPath
        if ((Split-Path -Parent $resolved) -eq $build -and
            (Split-Path -Leaf $resolved) -match '^\.helper-test-[a-z0-9]{8}\.[a-z0-9]{3}$') {
            # The portable probe can still have its executable open just after rename.
            for ($attempt = 1; ; $attempt++) {
                try {
                    Remove-Item -LiteralPath $resolved -Recurse -Force
                    break
                } catch {
                    if ($attempt -ge 10) { throw }
                    Start-Sleep -Milliseconds 100
                }
            }
        }
    }
}

if ($env:OS -ne 'Windows_NT') { throw 'Testing the Windows helpers requires Windows.' }
foreach ($file in $pauser, $launcher) {
    if (!(Test-Path -LiteralPath $file -PathType Leaf) -or (Get-Item -LiteralPath $file).Length -eq 0) {
        throw "Missing or empty $file. Run scripts\Build-Helpers.ps1 first."
    }
}
Import-Module (Join-Path $PSScriptRoot 'DistributionYaml.psm1') -Scope Local -Force
$config = Read-DistributionYaml -Path (Join-Path $repo 'installer/toolchains.yaml') -Offline
$bin = Join-Path $build "toolchains/w64devkit/$($config.toolchains.w64devkit.version)/x64/bin"
if (!$RuntimeOnly) {
    $objdump = Join-Path $bin 'objdump.exe'
    Test-Executable $pauser -Subsystem 3  # Windows console
    Test-Executable $launcher -Subsystem 2  # Windows GUI
}
if (!$StaticOnly) { Test-HelperRuntime }
