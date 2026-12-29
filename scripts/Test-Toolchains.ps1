#requires -Version 7.0
<#
.SYNOPSIS
Verify installed Windows compiler packages, then build, run, debug and profile each target.
.EXAMPLE
.\scripts\Test-Toolchains.ps1 -Toolchain w64devkit,winlibs
.EXAMPLE
.\scripts\Test-Toolchains.ps1 -All
.EXAMPLE
.\scripts\Test-Toolchains.ps1 -StagedVariant all-compilers-no-fonts
.PARAMETER StageOffline
Create or verify the selected stage from cached archives before testing. Always recheck it after the probes.
.PARAMETER InstalledRoot
Test the extracted or installed kit against its staging manifest, using only the packaged tools.
#>
[CmdletBinding(DefaultParameterSetName='Selected')]
param(
    [Parameter(ParameterSetName='Selected')][string[]]$Toolchain = @('w64devkit'),
    [Parameter(Mandatory, ParameterSetName='All')][switch]$All,
    [Parameter(Mandatory, ParameterSetName='Staged')]
    [Parameter(Mandatory, ParameterSetName='Prepare')][string]$StagedVariant,
    [Parameter(Mandatory, ParameterSetName='Prepare')][switch]$StageOffline,
    [Parameter(ParameterSetName='Staged')][ValidateNotNullOrEmpty()][string]$InstalledRoot
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or ![Environment]::Is64BitProcess) {
    throw 'Use 64-bit PowerShell 7 on Windows to run the Windows compiler tests.'
}
$repo = Split-Path -Parent $PSScriptRoot
$build = Join-Path $repo 'build'
. "$PSScriptRoot/Import-BuildModules.ps1"

function Invoke-TestProgram([string]$File, [string[]]$Arguments, [string]$Directory, [string]$Bin) {
    $start = [Diagnostics.ProcessStartInfo]::new($File)
    $start.WorkingDirectory = $Directory
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    foreach ($arg in $Arguments) { $start.ArgumentList.Add($arg) }

    # Do not inherit compiler search paths, make flags or debugger startup settings.
    # The compiled programs must also work without the toolchain on PATH.
    $start.Environment.Clear()
    foreach ($key in 'SystemRoot', 'SystemDrive', 'windir', 'ComSpec', 'OS', 'PATHEXT') {
        $start.Environment[$key] = [Environment]::GetEnvironmentVariable($key)
    }
    foreach ($key in 'TEMP', 'TMP', 'HOME', 'USERPROFILE', 'APPDATA', 'LOCALAPPDATA') {
        $start.Environment[$key] = $Directory
    }
    # TDM-GCC's GDB also reads the split Windows home path during startup.
    $drive = [IO.Path]::GetPathRoot($Directory).TrimEnd('\')
    $start.Environment['HOMEDRIVE'] = $drive
    $start.Environment['HOMEPATH'] = $Directory.Substring($drive.Length)
    $start.Environment['PATH'] = [Environment]::SystemDirectory
    if ($Bin) { $start.Environment['PATH'] = "$Bin;$($start.Environment['PATH'])" }
    $start.Environment['LC_ALL'] = 'C'
    # Embedded Python in GDB must not add cache files to the release payload.
    $start.Environment['PYTHONDONTWRITEBYTECODE'] = '1'

    $process = [Diagnostics.Process]::Start($start)
    try {
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit(60000)) { throw "$File timed out after 60 seconds." }
        if (!$stdout.Wait(5000) -or !$stderr.Wait(5000)) { throw "Timed out reading output from $File." }
        if ($process.ExitCode -ne 0) {
            throw "$File exited with $($process.ExitCode). $($stdout.Result) $($stderr.Result)"
        }
        return $stdout.Result.Trim()
    } finally {
        if (!$process.HasExited) {
            $process.Kill($true)
            $null = $process.WaitForExit(5000)
        }
        $process.Dispose()
    }
}

function Test-Probe([string]$Directory, [string]$Name, [int]$Bits, [string]$Expected) {
    $file = Join-Path $Directory $Name
    $stream = [IO.File]::OpenRead($file)
    try {
        $headers = [Reflection.PortableExecutable.PEHeaders]::new($stream)
        $machine = if ($Bits -eq 32) { 'I386' } else { 'Amd64' }
        if (!$headers.IsExe -or $headers.CoffHeader.Machine -ne $machine) {
            throw "$Name is not a $Bits-bit Windows executable."
        }
    } finally { $stream.Dispose() }
    $actual = Invoke-TestProgram $file @() $Directory
    if ($actual -cne $Expected) { throw "$Name returned '$actual', expected '$Expected'." }
    Write-Host "[OK] $actual"
}

function Test-WinLibsManifest([string]$Bin, [string]$Work) {
    $gcc = Join-Path $Bin 'gcc.exe'
    # Compare with GCC's built-in rule so a compiler upgrade cannot silently
    # change the other endfile options. The driver must find specs by itself.
    $dump = Invoke-TestProgram $gcc @('-dumpspecs') $Work $Bin
    $rule = [regex]::Match($dump, '(?m)^\*endfile:\r?\n([^\r\n]+)').Groups[1].Value
    $lookup = '%:if-exists(default-manifest.o%s)'
    $specs = Invoke-TestProgram $gcc @('-print-file-name=specs') $Work $Bin
    if (!$rule.Contains($lookup) -or
        [IO.File]::ReadAllText($specs) -cne "*endfile:`n$($rule.Replace($lookup, 'default-manifest.o%s'))`n`n") {
        throw 'WinLibs specs must change only the default manifest lookup.'
    }

    # The installed kit already has a path with spaces. For a checkout without
    # spaces, point GCC at a copy of just the object in a spaced directory.
    $link = @('manifest.c', '-o', 'manifest.exe')
    if (!$Bin.Contains(' ')) {
        $object = Invoke-TestProgram $gcc @('-print-file-name=default-manifest.o') $Work $Bin
        $prefix = Join-Path $Work 'link objects'
        $null = [IO.Directory]::CreateDirectory($prefix)
        Copy-Item -LiteralPath $object -Destination $prefix
        $link = @("-B$prefix/") + $link
    }
    $null = Invoke-TestProgram $gcc $link $Work $Bin
    $null = Invoke-TestProgram "$Work\manifest.exe" @() $Work
    Write-Host '[OK] WinLibs linked and loaded the default manifest from a path with spaces.'
}

function Test-CompilerTarget([string]$Bin, [string]$Target, [string]$Runtime, [string]$Inspector, [switch]$CheckWinLibs) {
    switch ($Target) {
        'x86' { $bits = 32; $format = 'pe-i386' }
        'x64' { $bits = 64; $format = 'pe-x86-64' }
        default { throw "Unsupported Windows target '$Target'." }
    }
    $stage = Join-Path $build ('.toolchain-test-' + [IO.Path]::GetRandomFileName())
    $null = New-Item -ItemType Directory -Path $stage
    try {
        $work = Join-Path $stage 'test project'
        Copy-Item -LiteralPath "$PSScriptRoot/tests/toolchain" -Destination $work -Recurse
        if ($CheckWinLibs) { Test-WinLibsManifest $Bin $work }
        $makeArgs = @('--no-builtin-rules', "BITS=$bits", "FORMAT=$format", 'all')
        $null = Invoke-TestProgram "$Bin\mingw32-make.exe" $makeArgs $work $Bin
        Test-Probe $work 'probe-c.exe' $bits "C $bits-bit resource loaded"
        Test-Probe $work 'probe-cpp.exe' $bits "C++ $bits-bit 42"

        # Verify the linked programs, not just the archive names. Both toolchains
        # can report the same GCC version and target triple for different CRTs.
        foreach ($program in 'probe-c.exe','probe-cpp.exe') {
            $headers = Invoke-TestProgram $Inspector @('-p', $program) $work $Bin
            $ucrt = $headers -match '(?im)DLL Name:\s*(ucrtbase|api-ms-win-crt-[\w-]+)\.dll\b'
            $msvcrt = $headers -match '(?im)DLL Name:\s*msvcrt\.dll\b'
            if (($Runtime -eq 'ucrt') -ne $ucrt -or ($Runtime -eq 'msvcrt') -ne $msvcrt) {
                throw "$program does not exclusively use the expected $Runtime runtime."
            }
        }
        Write-Host "[OK] C and C++ link against $Runtime."

        # Some bundled GDB launchers split quoted -ex commands at spaces.
        $gdbArgs = @('-nx', '-batch', '-x', 'probe.gdb')
        $log = Invoke-TestProgram "$Bin\gdb.exe" $gdbArgs $work $Bin
        if ($log -notmatch '(?m)^checkpoint argument=41\r?$' -or
            $log -notmatch '(?m)^program exit=0\r?$') {
            throw "GDB did not stop at checkpoint(41) and resume to a clean exit. $log"
        }
        Write-Host "[OK] GDB $bits-bit breakpoint, argument and normal exit."

        # Discovery offers a profiling preset when the -pg link and gprof work.
        # Verify the complete runtime path independently of the Delphi build.
        $profileArgs = @("-m$bits", '-static', '-pg', 'probe.cpp', '-o', 'profile.exe')
        $null = Invoke-TestProgram "$Bin\g++.exe" $profileArgs $work $Bin
        Test-Probe $work 'profile.exe' $bits "C++ $bits-bit 42"
        $report = Invoke-TestProgram "$Bin\gprof.exe" @('-p', 'profile.exe', 'gmon.out') $work $Bin
        if ($report -notmatch '(?m)^Flat profile:') {
            throw "gprof did not read the $bits-bit profile. $report"
        }
        Write-Host "[OK] gprof read $bits-bit profiling data."
    } finally {
        Remove-BuildStage $stage $build
    }
}

function Assert-TestPayload {
    if ($InstalledRoot) {
        Assert-PackagedToolchains $release $StagedVariant $root
    } else {
        Invoke-ToolchainStaging -Release $release -Variant $StagedVariant -CheckOnly
    }
}

if ($StagedVariant) {
    $release = Get-ReleaseMetadata
    if ($StagedVariant -cnotin $release.Installers.Keys) { throw "Unknown installer variant '$StagedVariant'." }
    $StagedVariant = $release.Installers[$StagedVariant].StageId
    $root = if ($InstalledRoot) { (Resolve-Path -LiteralPath $InstalledRoot).ProviderPath }
            else { Join-Path $build "staging/$StagedVariant/payload" }
    # Staging verifies both freshly extracted and existing payloads. Keep the
    # independent preflight for standalone tests and installed directories.
    if ($StageOffline) {
        Invoke-ToolchainStaging -Release $release -Variant $StagedVariant -Offline
    } else {
        Assert-TestPayload
    }
    $catalog = $release.Installers[$StagedVariant].Toolchains
} else {
    $catalog = (Get-ToolchainMetadata -Offline).toolchains
}
$enabled = @($catalog.Keys | Where-Object { $catalog[$_].enabled } | Sort-Object)
if ($All -or $StagedVariant) {
    $selected = $enabled
} else {
    $selected = @($Toolchain -split ',' | Sort-Object -Unique)
}
if (!$selected.Count) { throw 'No toolchains selected.' }
foreach ($id in $selected) {
    if ($id -notin $enabled) { throw "Unknown or disabled toolchain '$id'. See Install-Toolchains.ps1 -List." }
}

$passed = 0
$failures = @()
foreach ($id in $selected) {
    if (!$StagedVariant) {
        & "$PSScriptRoot/Install-Toolchains.ps1" -Toolchain $id -CheckOnly
        if ($LASTEXITCODE) {
            $failures += "$id verification"
            continue
        }
    }
    $spec = $catalog[$id]
    if ($spec.compiler -ne 'gcc') { throw "No compiler probes for '$($spec.compiler)'." }
    foreach ($package in $spec.packages) {
        $bin = if ($StagedVariant) {
            Join-Path $root "$($package.installDirectory)/bin"
        } else {
            Join-Path $build "toolchains/$id/$($spec.version)/$($package.localDirectory)/bin"
        }
        foreach ($target in $package.targets) {
            $label = "$id $($spec.version) $($package.runtime) host $($package.host) -> $target"
            Write-Host "Testing $label"
            try {
                $inspector = Join-Path (Split-Path -Parent $bin) $spec.tools.objectInspector
                Test-CompilerTarget $bin $target $package.runtime $inspector -CheckWinLibs:($StagedVariant -and $id -eq 'winlibs')
                $passed++
            } catch {
                Write-Warning "[$label] $($_.Exception.Message)"
                $failures += $label
            }
        }
    }
}
if ($StagedVariant) {
    Assert-TestPayload
}
Write-Host "Compiler targets passed: $passed. Failed checks: $($failures.Count)."
if ($failures.Count) { throw "Failed checks: $($failures -join ', ')" }
