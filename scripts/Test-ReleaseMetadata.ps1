#requires -Version 7.0
<#
.SYNOPSIS
Validate release.yaml, the manual build defaults, installer variants and
release channel rules without Delphi, NSIS or network access.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Import-BuildModules.ps1"
$root = Split-Path -Parent $PSScriptRoot
$release = Get-ReleaseMetadata
& "$PSScriptRoot/Sync-ReleaseMetadata.ps1" -CheckOnly
Import-Module "$PSScriptRoot/DelphiBuild.psm1" -Scope Local

# Check the actual Delphi project wiring even on runners without a compiler.
foreach ($stem in 'devcpp', 'Tools/Packman/Packman') {
    $base = Join-Path $root "Source/$stem"
    [xml]$project = Get-Content -LiteralPath "$base.dproj" -Raw
    $program = Get-Content -LiteralPath "$base.dpr" -Raw
    if ($program -notmatch '(?m)^begin\s+RequireSupportedWindows\(') {
        throw "Expected the Windows version check at the start of $stem."
    }
    $resource = (Split-Path $stem -Leaf) + 'Version'
    $versions = $project.SelectNodes("//*[local-name()='VerInfo_IncludeVerInfo']")
    $inputs = $project.SelectNodes("//*[local-name()='RcCompile']/@Include").Value
    if ($versions.Count -ne 1 -or $versions[0].InnerText -ne 'false' -or
        "$resource.rc" -notin $inputs -or $program -notmatch "\{\`$R '$resource\.res' '$resource\.rc'\}") {
        throw "Unexpected version resource setup in $stem."
    }
}
# Manual scripts keep their own historical IDs even if they have no entry
# in the current packaging matrix.
$layout = Get-InstallerLayout $release
$scripts = @(Get-NsisScripts $release)
$defaultScript = @($scripts | Where-Object Script -CEQ $layout.Script)
if ($defaultScript.Count -ne 1 -or $defaultScript[0].Id -cne $release.DefaultInstaller.Id -or
    $defaultScript[0].FileName -cne $layout.FileName) {
    throw 'The automated NSIS script and default release variant disagree.'
}
foreach ($variant in $scripts) {
    $lines = Get-Content -LiteralPath (Join-Path $root $variant.Script)
    if ($lines -match '^\s*File\s+.*(ConsolePauser|devcppPortable)\.exe') {
        throw "Retired Win32 launcher in $($variant.Script)."
    }
    if (('!define DEVCPP_VARIANT "' + $variant.Id + '"') -cnotin $lines -or
        '!include "installer\Release.nsh"' -cnotin $lines -or
        ($lines -join "`n") -notmatch '(?m)^Function \.onInit\s+!insertmacro RequireSupportedWindows\s*$' -or
        '!include "installer\Shortcuts.nsh"' -cnotin $lines -or
        !($lines -match '^\s*!insertmacro UninstallShortcuts$') -or
        $lines -match 'Embarcadero Dev-C\+\+|SectionSetFlags\s+\$\{SectionConfig\}' -or
        $lines -match '^\s*(!define\s+DEVCPP_(VERSION|FILE_VERSION)|OutFile\s)' -or
        $variant.FileName -cne "$($release.Slug)-$($release.Version)-$($variant.Id)-Setup.exe") {
        throw "Invalid release settings in $($variant.Script)."
    }
}
Write-Host "[OK] $($release.Version) and $($scripts.Count) existing NSIS scripts."

# The English fallback supplies untranslated menu and wizard labels.
$english = Get-Content -LiteralPath (Join-Path $root 'Lang/English.lng')
foreach ($id in 3004, 9001, 36001, 76015, 76016, 76017) {
    if (!($english -cmatch "^$id=.*<PRODUCT_NAME>")) { throw "Missing product placeholder in English string $id." }
}
Write-Host '[OK] Product placeholders in the English menus, About dialog and setup wizard.'

# Use independent examples so the tests also work after promoting the release.
$build = Join-Path $root 'build'
$stage = Join-Path $build ('.release-test-' + [IO.Path]::GetRandomFileName())
$sample = Join-Path $stage 'release.yaml'
$commit = '0123456789abcdef0123456789abcdef01234567'
$fixture = @'
schemaVersion: 2
product:
  name: "Example Studio"
  slug: "Example-Studio"
  version: "9.10.42"
  channel: dev
  revision: 0
components:
  packman:
    version: "3.1.2"
installers:
  default: no-compiler-no-fonts
  formats: [nsis, msi]
  variants:
    no-compiler-no-fonts:
      toolchains: []
      fonts: false
'@

function Assert-Rejected([scriptblock]$Action, [string]$Case) {
    try { & $Action | Out-Null }
    catch { return }
    throw "Accepted invalid release metadata ($Case)."
}

$null = New-Item -ItemType Directory -Path $stage
try {
    $null = [IO.Directory]::CreateDirectory("$stage/Source/Tools/Packman")
    $null = [IO.Directory]::CreateDirectory("$stage/installer")
    foreach ($channel in 'dev', 'alpha', 'beta', 'rc', 'stable') {
        $revision = if ($channel -in 'dev', 'stable') { 0 } else { 12 }
        $yaml = $fixture.Replace('channel: dev', "channel: $channel").Replace('revision: 0', "revision: $revision")
        [IO.File]::WriteAllText($sample, $yaml)
        $local = Get-ReleaseMetadata -Path $sample -Commit ''
        $ci = Get-ReleaseMetadata -Path $sample -Commit $commit
        $expected = switch ($channel) {
            'dev' { '9.10.42-dev' }
            'stable' { '9.10.42' }
            default { "9.10.42-$channel.12" }
        }
        $ciVersion = if ($channel -eq 'dev') { '9.10.42-dev+g0123456' } else { $expected }
        if ($local.WindowTitle -cne $local.Name -or $local.Version -cne $expected -or $ci.Version -cne $ciVersion -or
            $ci.FileVersion -cne "9.10.42.$revision" -or $ci.PackmanFileVersion -cne '3.1.2.0' -or
            $ci.DefaultInstaller.FileName -cne "Example-Studio-$ciVersion-no-compiler-no-fonts-Setup.exe" -or
            $ci.DefaultInstaller.FileNames.msi -cne "Example-Studio-$ciVersion-no-compiler-no-fonts-Setup.msi") {
            throw "Incorrect $channel release metadata."
        }
        Set-DelphiRelease $stage $ci
        Set-InstallerRelease $stage $ci
        Set-DelphiRelease $stage $ci -CheckOnly
        Set-InstallerRelease $stage $ci -CheckOnly
        foreach ($path in 'Source/Release.inc', 'Source/DevCppVersion.rc', 'installer/ReleaseVersion.nsh') {
            if (![IO.File]::ReadAllText("$stage/$path").Contains($ciVersion)) { throw "Missing $ciVersion in $path." }
        }
    }
    [IO.File]::WriteAllText("$stage/Source/Release.inc", 'stale')
    [IO.File]::WriteAllText("$stage/installer/ReleaseVersion.nsh", 'stale')
    Assert-Rejected { Set-DelphiRelease $stage $ci -CheckOnly } 'stale Delphi defaults'
    Assert-Rejected { Set-InstallerRelease $stage $ci -CheckOnly } 'stale installer defaults'
    $customTitle = $fixture.Replace('  channel: dev', "  windowTitle: Example IDE`n  channel: dev")
    [IO.File]::WriteAllText($sample, $customTitle)
    $custom = Get-ReleaseMetadata -Path $sample -Commit ''
    Set-DelphiRelease $stage $custom
    Set-InstallerRelease $stage $custom
    $constants = Get-Content -LiteralPath "$stage/Source/Release.inc"
    if ("  DEVCPP_TITLE = 'Example IDE ' + DEVCPP_VERSION;" -cnotin $constants -or
        "  DEVCPP = 'Example Studio';" -cnotin $constants -or
        '!define DEVCPP_NAME "Example Studio"' -cnotin (Get-Content -LiteralPath "$stage/installer/ReleaseVersion.nsh") -or
        '!define DEVCPP_SLUG "Example-Studio"' -cnotin (Get-Content -LiteralPath "$stage/installer/ReleaseVersion.nsh") -or
        ![IO.File]::ReadAllText("$stage/Source/DevCppVersion.rc").Contains('VALUE "ProductName", "Example Studio\0"')) {
        throw 'The window title must be independent of the product and installer names.'
    }
    [IO.File]::WriteAllText($sample, $customTitle.Replace('Example IDE', "Bad'Title"))
    Assert-Rejected { Get-ReleaseMetadata -Path $sample -Commit '' } 'invalid window title'
    Write-Host '[OK] IDE title override and product name fallback.'
    $cases = @(
        'schemaVersion: 3', 'formats: [nsis, bogus]', 'formats: [nsis, nsis]', 'channel: nightly', 'channel: alpha', 'revision: -1',
        'revision: 1', 'revision: "0"', 'revision: 65536', 'channel: [dev]',
        'version: "01.2.3"', 'version: "1.2"', 'version: "65536.0.0"', 'version: "1.2.3-dev"',
        'name: "bad;name"', 'name: "NUL"', 'name: "Bad."', 'default: unknown',
        'slug: "../bad"', 'slug: "two words"', 'slug: "bad--slug"', 'slug: ""'
    )
    foreach ($case in $cases) {
        $key = $case.Split(':')[0]
        $line = [regex]::new("(?m)^( *)$($key): .*")
        [IO.File]::WriteAllText($sample, $line.Replace($fixture, '$1' + $case, 1))
        Assert-Rejected { Get-ReleaseMetadata -Path $sample -Commit '' } $case
    }
    [IO.File]::WriteAllText($sample, $fixture.Replace('3.1.2', '3.1'))
    Assert-Rejected { Get-ReleaseMetadata -Path $sample -Commit '' } 'Packman version'
    [IO.File]::WriteAllText($sample, $fixture)
    Assert-Rejected { Get-ReleaseMetadata -Path $sample -Commit 'not-a-sha' } 'invalid commit'
    Write-Host '[OK] All release channels, CI versions, stale defaults and invalid inputs.'
} finally {
    Remove-BuildStage $stage $build
}
