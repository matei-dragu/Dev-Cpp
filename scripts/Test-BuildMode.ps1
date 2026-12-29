#requires -Version 7.0
<#
.SYNOPSIS
Check the Windows workflow's validation modes offline with PowerShell 7.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

function Assert-BuildMode {
    param([string]$Case, [string]$Expected, [hashtable]$Options)
    $actual = @(& "$PSScriptRoot/Get-BuildMode.ps1" @Options -WarningAction SilentlyContinue)
    if ($actual.Count -ne 1 -or $actual[0] -cne $Expected) {
        throw "$Case expected '$Expected', received '$actual'."
    }
}

foreach ($mode in 'quick', 'fast') {
    Assert-BuildMode 'Push' full @{ EventName = 'push'; RequestedMode = $mode; ChangedFiles = 'README.md' }
}
Assert-BuildMode 'Unknown event' full @{ EventName = 'other'; ChangedFiles = 'README.md' }
foreach ($mode in 'quick', 'fast', 'full') {
    Assert-BuildMode "Manual run '$mode'" $mode @{ EventName = 'workflow_dispatch'; RequestedMode = $mode }
}
foreach ($mode in '', 'unknown', 'QUICK') {
    Assert-BuildMode "Manual fallback '$mode'" full @{ EventName = 'workflow_dispatch'; RequestedMode = $mode }
}

$routine = @('README.md', 'SECURITY.md', '.gitignore', 'Source/README.txt', 'Source/main.pas',
    'Source/Tools/Packman/Main.dfm', 'Source/devcpp.dpr', 'Source/devcpp.dproj', 'Source/With Spaces/test.inc')
Assert-BuildMode 'Documentation' quick @{ EventName = 'pull_request'; ChangedFiles = 'README.md' }
Assert-BuildMode 'Routine changes' quick @{ EventName = 'pull_request'; ChangedFiles = $routine }
foreach ($path in @(
    'Source/Compiler.pas', 'Source/CompilerDiscovery.pas', 'Source\devCFG.pas',
    'Source/CompOptionsFrame.dfm', 'Source/CompOptionsFrm.pas', 'Source/devExec.pas', 'Source/devRun.pas',
    'Source/Project.pas', 'Source/ProjectOptionsFrm.dfm', 'Source/ProjectTypes.pas', 'Source/Macros.pas',
    'Source/Templates.pas', 'Source/NewTemplateFrm.dfm', 'Source/CPUFrm.pas',
    'Source/Debugger.pas', 'Source/DebugReader.pas', 'Source/ProfileAnalysisFrm.dfm', 'Source/Tests.pas'
)) {
    Assert-BuildMode "Compiler integration $path" fast @{
        EventName = 'pull_request'; ChangedFiles = @($path) + $routine; RequestedMode = 'quick'
    }
}
Assert-BuildMode 'Compiler change after docs' fast @{
    EventName = 'pull_request'; ChangedFiles = $routine + 'Source/Debugger.pas'
}
foreach ($path in @(
    '.github/workflows/build.yml', 'scripts/Test-Installer.ps1', 'installer/toolchains.yaml',
    'installer/Release.nsh', 'devcppnocompilerNoFonts.nsi', 'Fonts/test.ttf', 'Lang/English.lng',
    'Templates/test.txt', 'Help/test.txt', 'Icons/test.ico', 'AStyle/test.exe', 'devcpp.exe.manifest',
    'devcpp.ico', 'COPYING.txt', 'NEWS.txt', 'Source/Tools/ConsolePauser/main.cpp',
    'Source\Tools\DevCppPortable\resource.rc', 'Source/Tools/ConsolePauser/test.inc',
    'Source/BundledFonts.pas', 'Source/Release.inc', 'Source/Version.pas', 'Source/DevCppVersion.rc',
    'Source/Tools/Packman/PackmanVersion.rc', 'unknown.file'
)) {
    Assert-BuildMode "Mixed PR with $path" full @{
        EventName = 'pull_request'; ChangedFiles = $routine + 'Source/Compiler.pas' + $path; RequestedMode = 'quick'
    }
}
# A rename contributes both paths. Moving an asset into Source still changes the kit.
Assert-BuildMode 'Moved asset' full @{ EventName = 'pull_request'; ChangedFiles = 'Help/file.txt', 'Source/file.txt' }
Assert-BuildMode 'Moved compiler unit' fast @{
    EventName = 'pull_request'; ChangedFiles = 'Source/Compiler.pas', 'Source/Renamed.pas'
}
$manyFiles = 1..301 | ForEach-Object { "Source/unit$_.pas" }
Assert-BuildMode 'Late compiler change' fast @{ EventName = 'pull_request'; ChangedFiles = $manyFiles + 'Source/devCFG.pas' }
Assert-BuildMode 'Large PR' full @{ EventName = 'pull_request'; ChangedFiles = $manyFiles + 'installer/release.yaml' }
Assert-BuildMode 'Empty PR' full @{ EventName = 'pull_request'; ChangedFiles = @() }
Assert-BuildMode 'Invalid path' full @{ EventName = 'pull_request'; ChangedFiles = 'README.md', '' }
foreach ($base in '', 'invalid', ('0' * 40)) {
    Assert-BuildMode 'Unavailable base' full @{ EventName = 'pull_request'; BaseSha = $base }
}
Write-Host '[OK] Quick, fast and full validation, compiler and installer inputs, mixed PRs and missing Git history.'
