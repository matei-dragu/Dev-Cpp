#requires -Version 7.0
<#
.SYNOPSIS
Select fast or full validation. Fast validation skips the NSIS installer steps.
.PARAMETER BaseSha
Base commit for the checked-out pull request merge. Both commits must be available locally.
.PARAMETER ChangedFiles
Supply the complete PR path list instead of reading Git, for offline previews and tests.
#>
[CmdletBinding()]
param(
    [string]$EventName = $env:GITHUB_EVENT_NAME,
    [string]$RequestedMode = $env:REQUESTED_BUILD_MODE,
    [string]$BaseSha = $env:PR_BASE_SHA,
    [string[]]$ChangedFiles
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

if ($EventName -ceq 'workflow_dispatch' -and $RequestedMode -ceq 'fast') { return 'fast' }
if ($EventName -cne 'pull_request') { return 'full' }

if (!$PSBoundParameters.ContainsKey('ChangedFiles')) {
    if ($BaseSha -notmatch '\A[0-9a-f]{40}\z') {
        Write-Warning 'Missing or invalid PR base commit. Running full validation.'
        return 'full'
    }
    # Compare the PR merge result to its base. Treat moves as delete/add so a
    # file moved out of an installer directory still triggers the full suite.
    # Read NUL-delimited paths verbatim, including spaces and embedded newlines.
    $start = [Diagnostics.ProcessStartInfo]::new('git', "diff --no-ext-diff --no-renames --name-only -z $BaseSha HEAD --")
    $start.WorkingDirectory = Split-Path -Parent $PSScriptRoot
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    $process = $null
    try {
        $process = [Diagnostics.Process]::Start($start)
        $gitError = $process.StandardError.ReadToEndAsync()
        $paths = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw "git diff failed. $($gitError.Result.Trim())" }
        $ChangedFiles = $paths.Split([char]0, [StringSplitOptions]::RemoveEmptyEntries)
    } catch {
        Write-Warning "Cannot determine PR changes. Running full validation. $_"
        return 'full'
    } finally {
        if ($process) { $process.Dispose() }
    }
}

# Allow only known non-packaging inputs through the fast path. Scripts,
# workflows, NSIS sources, assets and any unrecognized paths default to full.
if (!$ChangedFiles) { return 'full' }
foreach ($file in $ChangedFiles) {
    if ([string]::IsNullOrWhiteSpace($file)) { return 'full' }
    $path = $file.Replace('\', '/')
    if ($path -in 'README.md', 'SECURITY.md', '.gitignore') { continue }
    if ($path -like 'Source/Tools/ConsolePauser/*' -or $path -like 'Source/Tools/DevCppPortable/*' -or
        $path -in 'Source/BundledFonts.pas', 'Source/Release.inc', 'Source/Version.pas') {
        return 'full'
    }
    if ($path -notmatch '\ASource/.+\.(pas|dfm|dpr|dproj|inc|md|txt)\z') { return 'full' }
}
return 'fast'
