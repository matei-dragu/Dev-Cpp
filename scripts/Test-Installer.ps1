#requires -Version 7.0
<#
.SYNOPSIS
Compile a disposable no-compiler, no-fonts installer. Only GitHub-hosted Windows
runners may run the install, reinstall and uninstall checks with -RunInstaller.
#>
[CmdletBinding()]
param([switch]$RunInstaller)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or ![Environment]::Is64BitProcess) {
    throw 'Use 64-bit PowerShell 7 on Windows.'
}
if ($RunInstaller) {
    # Silent removal also deletes user configuration. Never run it on a developer PC.
    if ($env:GITHUB_ACTIONS -cne 'true' -or $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or
        $env:RUNNER_OS -cne 'Windows' -or !$env:RUNNER_TEMP) {
        throw 'Live installer tests require a disposable GitHub-hosted Windows runner.'
    }
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'The installer test requires an elevated runner.'
    }
}

$repo = Split-Path -Parent $PSScriptRoot
$build = Join-Path $repo 'build'
$scriptName = 'devcppnocompilerNoFonts.nsi'
$assets = 'Lang', 'Templates', 'Help', 'Icons', 'AStyle'
$files = 'devcpp.ico', 'devcpp.exe.manifest', 'COPYING.txt', 'NEWS.txt'
$helpers = 'ConsolePauser.exe', 'devcppPortable.exe'

function New-TestInstaller {
    foreach ($name in @($scriptName) + $files + $assets) {
        Copy-Item -LiteralPath (Join-Path $repo $name) -Destination $stage -Recurse
    }
    $null = New-Item -ItemType Directory -Path (Join-Path $stage 'installer')
    Copy-Item -LiteralPath (Join-Path $repo 'installer/Uninstall.nsh') -Destination (Join-Path $stage 'installer')
    foreach ($name in $helpers) {
        Copy-Item -LiteralPath (Join-Path $build "helpers/Win32/$name") -Destination $stage
    }

    # Never package local Delphi output or write stand-ins into the checkout.
    $probe = Join-Path $stage 'HelperProbe.exe'
    $savedPath = $env:Path
    try {
        $env:Path = "$bin;$savedPath"
        $source = Join-Path $PSScriptRoot 'tests/HelperProbe.cpp'
        & (Join-Path $bin 'g++.exe') -m32 -std=c++17 -mwindows -static $source -o $probe
        if ($LASTEXITCODE -ne 0) { throw "Probe compilation failed with exit code $LASTEXITCODE." }
    } finally {
        $env:Path = $savedPath
    }
    foreach ($name in 'devcpp', 'Packman') {
        Copy-Item -LiteralPath $probe -Destination (Join-Path $stage "$name.exe")
        [IO.File]::WriteAllText((Join-Path $stage "$name.map"), "Test fixture for $name")
    }

    & $makeNsis /V2 (Join-Path $stage $scriptName) | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "NSIS compilation failed with exit code $LASTEXITCODE." }
    $packages = @(Get-ChildItem -LiteralPath $stage -File -Filter '*_Setup.exe')
    if ($packages.Count -ne 1 -or !$packages[0].Length) { throw 'Expected one non-empty test installer.' }
    Write-Host "[OK] Compiled $scriptName with the Win32 helpers and test fixtures."
    return $packages[0].FullName
}

function Invoke-Setup([string]$Path, [string]$Arguments) {
    # NSIS expects /D= and _?= last, with the full directory unquoted even for spaces.
    $start = [Diagnostics.ProcessStartInfo]::new($Path, $Arguments)
    $start.WorkingDirectory = $stage
    $start.UseShellExecute = $false
    $start.WindowStyle = 'Hidden'
    $process = [Diagnostics.Process]::Start($start)
    try {
        if (!$process.WaitForExit(60000)) {
            $process.Kill($true)
            $null = $process.WaitForExit(5000)
            throw "$Path timed out after 60 seconds."
        }
        if ($process.ExitCode -ne 0) { throw "$Path exited with $($process.ExitCode)." }
    } finally {
        $process.Dispose()
    }
}

function Assert-Registration([int]$ExpectedCount) {
    $roots = 'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node', 'HKCU:\SOFTWARE', 'HKCU:\SOFTWARE\WOW6432Node'
    $entries = @(foreach ($root in $roots) {
        Get-ItemProperty -Path "$root\$uninstallRoot\*" -Name DisplayName -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -eq 'Embarcadero Dev-C++' }
    })
    if ($entries.Count -ne $ExpectedCount) {
        throw "Expected $ExpectedCount Dev-C++ uninstall entries, found $($entries.Count)."
    }
    if (!$ExpectedCount -and (Test-Path -LiteralPath $key)) { throw "Unexpected uninstall key $key." }
}

function Assert-Association([string]$Extension, [string]$Expected) {
    $actual = [Microsoft.Win32.Registry]::GetValue("HKEY_CLASSES_ROOT\$Extension", '', $null)
    if ([string]$actual -ne $Expected) { throw "Expected $Extension default '$Expected', found '$actual'." }
}

function Install-AndVerify {
    Invoke-Setup $setup "/S /D=$install"
    Assert-Registration 1
    $registration = Get-ItemProperty -LiteralPath $key
    $expected = @{
        DisplayName = 'Embarcadero Dev-C++'
        DisplayVersion = $version
        DisplayIcon = "$install\devcpp.exe"
        Publisher = 'Embarcadero Technologies Inc.'
        UninstallString = '"{0}\uninstall.exe"' -f $install
    }
    foreach ($name in $expected.Keys) {
        if ($registration.$name -ne $expected[$name]) {
            throw "Expected $name '$($expected[$name])' in $key, found '$($registration.$name)'."
        }
    }
    $backup = Get-ItemProperty -LiteralPath "$key\Backup"
    foreach ($ext in '.c', '.cpp') {
        Assert-Association $ext "DevCpp$ext"
        if ($backup.$ext -ne "Original$ext") { throw "Missing or overwritten backup for $ext." }
    }
    Assert-Association '.devpak' 'DevCpp.devpak'
    foreach ($path in $payload) {
        $original = (Get-FileHash -LiteralPath (Join-Path $stage $path)).Hash
        $installed = (Get-FileHash -LiteralPath (Join-Path $install $path)).Hash
        if ($original -ne $installed) { throw "Installed file differs from the fixture at $path." }
    }
    if (!(Get-Item -LiteralPath "$install\uninstall.exe").Length) { throw 'Empty uninstaller.' }
    foreach ($path in $shortcuts) {
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing shortcut $path." }
    }
    Write-Host "[OK] Verified $($payload.Count) files, registration, shortcuts and association backups."
}

function Uninstall-AndVerify([string]$ExpectedC = 'Original.c', [switch]$KeepUserFile) {
    # Run the installed uninstaller from outside its directory. _?= avoids the
    # usual detached temporary process so its exit code and cleanup are observable.
    $copy = Join-Path $stage 'uninstall.exe'
    Copy-Item -LiteralPath "$install\uninstall.exe" -Destination $copy -Force
    Invoke-Setup $copy "/S _?=$install"
    Assert-Registration 0
    foreach ($path in $menu, $desktop) {
        if (Test-Path -LiteralPath $path) { throw "Uninstall left $path." }
    }
    Assert-Association '.cpp' 'Original.cpp'
    Assert-Association '.c' $ExpectedC
    Assert-Association '.devpak' ''
    foreach ($ext in '.c', '.cpp', '.devpak') {
        if (Test-Path -LiteralPath "Registry::HKEY_CLASSES_ROOT\DevCpp$ext") { throw "Orphaned DevCpp$ext." }
        if ([Microsoft.Win32.Registry]::GetValue("HKEY_CLASSES_ROOT\$ext", 'OtherEditor', $null) -ne 'Keep') {
            throw "Uninstall deleted unrelated $ext metadata."
        }
    }
    if ($KeepUserFile) {
        $remaining = @(Get-ChildItem -LiteralPath $install -Force)
        if ($remaining.Count -ne 1 -or $remaining[0].FullName -ne $userFile -or
            [IO.File]::ReadAllText($userFile) -cne 'int main() {}') {
            throw 'Expected only the unchanged user file after removal.'
        }
    } elseif (Test-Path -LiteralPath $install) {
        throw "Uninstall left the installation directory $install."
    }
    Write-Host '[OK] Verified removal, file associations and user data.'
}

function Test-InstallerLifecycle {
    $install = Join-Path $stage 'Installed Dev-Cpp'
    $userFile = Join-Path $install 'user-file.cpp'
    $uninstallRoot = 'Microsoft\Windows\CurrentVersion\Uninstall'
    $key = "HKLM:\SOFTWARE\WOW6432Node\$uninstallRoot\Embarcadero Dev-Cpp"
    $menu = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'Embarcadero Dev-C++'
    $desktop = Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'Embarcadero Dev-C++.lnk'
    $shortcuts = $desktop, "$menu\Dev-C++.lnk", "$menu\License.lnk", "$menu\Uninstall Dev-C++.lnk"
    Assert-Registration 0
    if ((Test-Path -LiteralPath $menu) -or (Test-Path -LiteralPath $desktop)) { throw 'Existing Dev-C++ shortcuts.' }
    foreach ($ext in '.c', '.cpp') {
        [Microsoft.Win32.Registry]::SetValue("HKEY_CLASSES_ROOT\$ext", '', "Original$ext")
    }
    Assert-Association '.devpak' ''
    foreach ($ext in '.c', '.cpp', '.devpak') {
        [Microsoft.Win32.Registry]::SetValue("HKEY_CLASSES_ROOT\$ext", 'OtherEditor', 'Keep')
    }

    Write-Host 'Clean installation and removal'
    Install-AndVerify
    Uninstall-AndVerify

    Write-Host 'Fresh installation, in-place reinstall and removal after changing the .c default'
    Install-AndVerify
    [IO.File]::WriteAllText($userFile, 'int main() {}')
    Install-AndVerify
    [Microsoft.Win32.Registry]::SetValue('HKEY_CLASSES_ROOT\.c', '', 'NewEditor.c')
    Uninstall-AndVerify -ExpectedC 'NewEditor.c' -KeepUserFile
}

Import-Module (Join-Path $PSScriptRoot 'DistributionYaml.psm1') -Scope Local -Force
$tools = Read-DistributionYaml -Path (Join-Path $repo 'installer/toolchains.yaml') -Offline
$dependencies = Read-DistributionYaml -Path (Join-Path $repo 'installer/dependencies.yaml') -Offline
$bin = Join-Path $build "toolchains/w64devkit/$($tools.toolchains.w64devkit.version)/x64/bin"
$nsis = $dependencies.dependencies.nsis
$makeNsis = Join-Path $build "dependencies/nsis/$($nsis.version)/$($nsis.executable)"
$parent = if ($RunInstaller) { $env:RUNNER_TEMP } else { $build }
$parent = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($parent))
$stage = Join-Path $parent ('.installer-test-' + [IO.Path]::GetRandomFileName())
$null = New-Item -ItemType Directory -Path $stage
try {
    $setup = New-TestInstaller
    $definition = Get-Content -LiteralPath (Join-Path $stage $scriptName) -Raw
    if ($definition -notmatch '(?m)^!define\s+DEVCPP_VERSION\s+"([^"]+)"') { throw 'Missing installer version.' }
    $version = $Matches[1]
    $payload = $files + $helpers + @('devcpp.exe', 'devcpp.map', 'Packman.exe', 'Packman.map')
    foreach ($folder in $assets) {
        $items = @(Get-ChildItem -LiteralPath (Join-Path $stage $folder) -File -Recurse)
        if (!$items.Count) { throw "Empty asset folder $folder." }
        $payload += $items | ForEach-Object { [IO.Path]::GetRelativePath($stage, $_.FullName) }
    }
    if ($RunInstaller) { Test-InstallerLifecycle }
    else { Write-Host '[OK] Compile-only check completed without running the installer.' }
} finally {
    $resolved = (Resolve-Path -LiteralPath $stage).ProviderPath
    if ((Split-Path -Parent $resolved) -ne $parent -or
        (Get-Item -LiteralPath $resolved).Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
        throw "Unexpected test directory $resolved."
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
