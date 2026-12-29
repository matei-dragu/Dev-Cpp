#requires -Version 7.0
<#
.SYNOPSIS
Select quick (w64devkit), fast (all compilers and staging) or full (also NSIS) validation.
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

if ($EventName -ceq 'workflow_dispatch' -and $RequestedMode -cin 'quick', 'fast') { return $RequestedMode }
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

# Only recognized documentation and IDE files can skip installer tests.
# A compiler-related unit raises the minimum to fast. Keep checking for full.
if (!$ChangedFiles) { return 'full' }
$mode = 'quick'
$compilerUnits = @(
    'Compiler', 'CompilerDiscovery', 'CompOptionsFrame', 'CompOptionsFrm', 'devCFG', 'devExec', 'devRun',
    'Project', 'ProjectOptionsFrm', 'ProjectTypes', 'Macros', 'Templates', 'NewTemplateFrm',
    'CPUFrm', 'Debugger', 'DebugReader', 'ProfileAnalysisFrm', 'Tests'
)
foreach ($file in $ChangedFiles) {
    if ([string]::IsNullOrWhiteSpace($file)) { return 'full' }
    $path = $file.Replace('\', '/')
    if ($path -in 'README.md', 'SECURITY.md', '.gitignore') { continue }
    if ($path -like 'Source/Tools/ConsolePauser/*' -or $path -like 'Source/Tools/DevCppPortable/*' -or
        $path -in 'Source/BundledFonts.pas', 'Source/WindowsRequirements.pas', 'Source/Release.inc', 'Source/Version.pas') {
        return 'full'
    }
    if ($path -notmatch '\ASource/.+\.(pas|dfm|dpr|dproj|inc|md|txt)\z') { return 'full' }
    if ($path -match '\ASource/([^/]+)\.(pas|dfm|inc)\z' -and $Matches[1] -in $compilerUnits) {
        $mode = 'fast'
    }
}
return $mode
