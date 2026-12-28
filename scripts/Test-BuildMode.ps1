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

Assert-BuildMode 'Push' full @{ EventName = 'push'; RequestedMode = 'fast' }
Assert-BuildMode 'Unknown event' full @{ EventName = 'other'; ChangedFiles = 'README.md' }
foreach ($mode in '', 'full', 'unknown', 'fast') {
    $expected = if ($mode -ceq 'fast') { 'fast' } else { 'full' }
    Assert-BuildMode "Manual run '$mode'" $expected @{ EventName = 'workflow_dispatch'; RequestedMode = $mode }
}

$routine = @('README.md', 'SECURITY.md', '.gitignore', 'Source/README.txt', 'Source/main.pas',
    'Source/Tools/Packman/Main.dfm', 'Source/devcpp.dpr', 'Source/devcpp.dproj', 'Source/With Spaces/test.inc')
Assert-BuildMode 'Routine changes' fast @{ EventName = 'pull_request'; ChangedFiles = $routine }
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
        EventName = 'pull_request'; ChangedFiles = $routine + $path; RequestedMode = 'fast'
    }
}
# A rename contributes both paths. Moving an asset into Source still changes the kit.
Assert-BuildMode 'Moved asset' full @{ EventName = 'pull_request'; ChangedFiles = 'Help/file.txt', 'Source/file.txt' }
$manyFiles = 1..301 | ForEach-Object { "Source/unit$_.pas" }
Assert-BuildMode 'Large PR' full @{ EventName = 'pull_request'; ChangedFiles = $manyFiles + 'installer/release.yaml' }
Assert-BuildMode 'Empty PR' full @{ EventName = 'pull_request'; ChangedFiles = @() }
foreach ($base in '', 'invalid', ('0' * 40)) {
    Assert-BuildMode 'Unavailable base' full @{ EventName = 'pull_request'; BaseSha = $base }
}
Write-Host '[OK] Fast and full validation, installer inputs, mixed PRs and missing Git history.'
