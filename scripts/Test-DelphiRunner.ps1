#requires -Version 7.0
<#
.SYNOPSIS
Check the dedicated Windows account and fresh source checkout before runner registration.
.DESCRIPTION
Run as the intended Delphi build account. This offline check never starts the
runner or IDE. Activation, isolation and unattended builds need separate checks.
.PARAMETER ExpectedCommit
Full, independently reviewed source commit. Omit for a local inventory only.
.PARAMETER RunnerRoot
Optional directory of a freshly unpacked Windows x64 Actions runner.
.PARAMETER BdsRoot
Override Delphi discovery for this diagnostic only.
.PARAMETER BdsCommonDir
Override shared Delphi files for this diagnostic only.
.EXAMPLE
./scripts/Test-DelphiRunner.ps1 -RunnerRoot C:\actions-runner -ExpectedCommit $approvedSha
#>
[CmdletBinding()]
param(
    [ValidatePattern('\A[0-9a-f]{40}\z')][string]$ExpectedCommit,
    [ValidateNotNullOrEmpty()][string]$RunnerRoot,
    [string]$BdsRoot,
    [string]$BdsCommonDir
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
if (!$IsWindows) { throw 'Run the Delphi runner checks on Windows.' }

# Match the release job's clean-source requirements. Avoid refreshing the Git
# index and reject a loose copy of the scripts inside another working tree.
if (!(Get-Command git -ErrorAction Ignore)) { throw 'Install Git for Windows on the runner account PATH.' }
$top = git --no-optional-locks -C $repo rev-parse --show-toplevel
if ($LASTEXITCODE -or !$top -or [IO.Path]::GetFullPath($top) -ne $repo) {
    throw 'Run from a dedicated Dev-Cpp Git checkout.'
}
$head = git --no-optional-locks -C $repo rev-parse --verify HEAD
if ($LASTEXITCODE -or $head -cnotmatch '\A[0-9a-f]{40}\z') { throw 'Cannot identify the source checkout commit.' }
if ($ExpectedCommit -and $head -ne $ExpectedCommit) { throw 'Checkout differs from the expected source commit.' }
$changes = git --no-optional-locks -C $repo -c core.fsmonitor=false status --porcelain=v1 --untracked-files=all
if ($LASTEXITCODE -or $changes -or (Test-Path -LiteralPath "$repo/build")) {
    throw 'Use a fresh, clean checkout without a build directory. Leave existing work intact.'
}
Write-Host "[OK] Clean source checkout at $head"
if (!$ExpectedCommit) { Write-Warning 'No approved source commit supplied. Compare HEAD before using this checkout.' }

# AutoBuild uses the account's profile for temporary IDE settings.
foreach ($name in 'APPDATA','LOCALAPPDATA','TEMP') {
    $path = [Environment]::GetEnvironmentVariable($name)
    if (!$path -or ![IO.Path]::IsPathFullyQualified($path) -or !(Test-Path -LiteralPath $path -PathType Container)) {
        throw "Missing $name directory. Check the profile of the intended runner account."
    }
}
Write-Host '[OK] Roaming, local and temporary profile directories exist.'
try {
    $status = @(Get-MpComputerStatus -ErrorAction Stop)
} catch {
    throw 'Cannot read Microsoft Defender status. Check Defender availability and account access on the runner.'
}
if ($status.Count -ne 1 -or !$status[0]) { throw 'Expected a single Microsoft Defender status report.' }
foreach ($flag in 'AMServiceEnabled','AntivirusEnabled','RealTimeProtectionEnabled') {
    $property = $status[0].PSObject.Properties[$flag]
    if (!$property -or $property.Value -isnot [bool] -or !$property.Value) {
        throw "Microsoft Defender did not confirm $flag. Check Windows Security before continuing."
    }
}
Write-Host '[OK] Microsoft Defender service, antivirus and real-time protection enabled.'

if ($RunnerRoot) {
    $folder = Get-Item -LiteralPath $RunnerRoot -Force
    if ($folder -isnot [IO.DirectoryInfo] -or !$folder.Parent -or
        $folder.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
        throw 'Use a standalone runner directory outside the checkout.'
    }
    $runner = [IO.Path]::TrimEndingDirectorySeparator($folder.FullName)
    if ("$runner\".StartsWith("$repo\", [StringComparison]::OrdinalIgnoreCase) -or
        "$repo\".StartsWith("$runner\", [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Use a standalone runner directory separate from this preflight checkout.'
    }
    # Check presence only. Never open registration or credential files.
    foreach ($name in '.runner','.credentials','.credentials_rsaparams','.credentials_migrated','.service') {
        if (Test-Path -LiteralPath "$runner/$name") {
            throw 'Existing runner state detected. Use a fresh extraction and leave the configured runner intact.'
        }
    }
    $bin = Get-Item -LiteralPath "$runner/bin" -Force -ErrorAction Ignore
    if (!$bin -or !$bin.PSIsContainer -or $bin.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
        throw 'Missing or invalid runner bin directory. Check the Windows x64 runner extraction.'
    }
    foreach ($name in 'config.cmd','run.cmd','bin/Runner.Listener.exe','bin/Runner.Worker.exe') {
        $item = Get-Item -LiteralPath "$runner/$name" -Force -ErrorAction Ignore
        if (!$item -or $item.PSIsContainer -or !$item.Length -or $item.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
            throw "Missing or invalid runner file $name. Check the Windows x64 runner extraction."
        }
    }
    Write-Host '[OK] Runner layout checked. No existing registration files detected.'
} else {
    Write-Host '[SKIP] Supply -RunnerRoot to inspect an unpacked runner.'
}

& "$PSScriptRoot/Test-ReleaseReadiness.ps1" -BdsRoot $BdsRoot -BdsCommonDir $BdsCommonDir
if ($LASTEXITCODE -ne 0) { throw 'Delphi release readiness failed.' }
Write-Host '[OK] Local checks passed. Confirm isolation, Delphi activation and unattended AutoBuild separately.'
