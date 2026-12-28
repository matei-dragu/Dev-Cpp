#requires -Version 7.0
<#
.SYNOPSIS
Compile disposable installers for the current, previous and example products.
Only GitHub-hosted Windows runners may run the lifecycle tests with -RunInstaller.
.PARAMETER Variant
Also test a font or compiler variant using its verified local inputs.
#>
[CmdletBinding()]
param([switch]$RunInstaller, [string]$Variant)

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
. "$PSScriptRoot/Import-BuildModules.ps1"
$metadata = Get-ReleaseMetadata
$layout = Get-InstallerLayout $metadata
$selected = Get-InstallerLayout $metadata -Variant $Variant
$scriptName = $layout.Script
$previousName = 'Embarcadero Dev-C++'

function New-TestInstaller {
    Copy-InstallerInputs $stage $layout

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

    $package = Invoke-InstallerCompiler $stage $layout $makeNsis
    Write-Host "[OK] Compiled $scriptName with the Win32 helpers and test fixtures."
    return $package
}

function Test-VariantHeaders {
    # Compile the shared header with each legacy script's actual variant ID.
    # These tiny probes need neither fonts nor a legacy compiler payload.
    foreach ($variant in Get-NsisScripts $metadata) {
        if ($variant.Id -eq $metadata.DefaultInstaller.Id) { continue }
        $header = Get-Content -LiteralPath (Join-Path $repo $variant.Script) |
            Where-Object { $_ -match '^!define DEVCPP_VARIANT |^!include "installer\\Release\.nsh"' }
        $scriptPath = Join-Path $stage $variant.Script
        @($header; 'Section'; 'SectionEnd') | Set-Content -LiteralPath $scriptPath -Encoding utf8
        & $makeNsis /V2 $scriptPath | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "Failed to compile release header for $($variant.Script)." }
        $file = Join-Path $stage $variant.FileName
        Assert-ReleaseBinary $file $metadata.Name $metadata.FileVersion $metadata.Version
    }
    Write-Host '[OK] Verified filenames and embedded versions for existing NSIS scripts.'
}

function New-IdentityFixture([string]$Name, [string]$Slug) {
    # Reuse the probe payload. Only the temporary release mapping changes.
    $config = Read-DistributionYaml -Path "$repo/installer/release.yaml" -Offline
    $config.product.name = $Name
    $config.product.slug = $Slug
    $null = $config.product.Remove('windowTitle')
    $sample = Join-Path $stage 'identity.yaml'
    $config | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $sample -Encoding utf8
    $identity = Get-ReleaseMetadata -Path $sample -Commit ''
    $testLayout = Get-InstallerLayout $identity
    Set-InstallerRelease $stage $identity
    $path = Invoke-InstallerCompiler $stage $testLayout $makeNsis
    [pscustomobject]@{ Identity = $identity; Setup = $path }
}

function Invoke-Setup([string]$Path, [string]$Arguments, [switch]$ExpectRejection) {
    # NSIS expects /D= and _?= last, with the full directory unquoted even for spaces.
    $start = [Diagnostics.ProcessStartInfo]::new($Path, $Arguments)
    $start.WorkingDirectory = $stage
    $start.UseShellExecute = $false
    $start.WindowStyle = 'Hidden'
    $process = [Diagnostics.Process]::Start($start)
    try {
        # A complete WinLibs repair writes over 46,000 files on a hosted runner.
        if (!$process.WaitForExit(600000)) {
            $process.Kill($true)
            $null = $process.WaitForExit(5000)
            throw "$Path timed out after 600 seconds."
        }
        if ($ExpectRejection) {
            if ($process.ExitCode -ne 2) { throw "Expected setup to abort, got exit code $($process.ExitCode)." }
        } elseif ($process.ExitCode -ne 0) { throw "$Path exited with $($process.ExitCode)." }
    } finally {
        $process.Dispose()
    }
}

function Assert-Registration([int]$ExpectedCount) {
    $roots = 'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node', 'HKCU:\SOFTWARE', 'HKCU:\SOFTWARE\WOW6432Node'
    $entries = @(foreach ($root in $roots) {
        Get-ItemProperty -Path "$root\$uninstallRoot\*" -Name DisplayName -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -in $metadata.Name, $previousName, $example.Identity.Name }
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

function Install-AndVerify($Package) {
    $identity = $Package.Identity
    Invoke-Setup $Package.Setup "/S /D=$install"
    Assert-Registration 1
    $registration = Get-ItemProperty -LiteralPath $key
    $expected = @{
        DisplayName = $identity.Name
        DisplayVersion = $identity.Version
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
    $fileTypes = @{ '.dev' = 'Project'; '.devpak' = 'Package'; '.devpackage' = 'Package'; '.template' = 'Template' }
    foreach ($ext in $fileTypes.Keys) {
        Assert-Association $ext "DevCpp$ext"
        Assert-Association "DevCpp$ext" "$($identity.Name) $($fileTypes[$ext]) File"
    }
    $expectedFiles = $payload
    if ($Package -eq $bundled -and $selected.Kit.Fonts) {
        if ($registration.BundledFonts -ne "$install\BundledFonts") { throw 'Missing private font ownership.' }
        $expectedFiles = @(Get-InstallerPayload $stage $selected)
    } elseif (Test-Path -LiteralPath "$install\BundledFonts") {
        throw 'Font-free setup left the private fonts directory.'
    }
    foreach ($path in $expectedFiles) {
        $original = (Get-FileHash -LiteralPath (Join-Path $stage $path)).Hash
        $installed = (Get-FileHash -LiteralPath (Join-Path $install $path)).Hash
        if ($original -ne $installed) { throw "Installed file differs from the fixture at $path." }
    }
    if (!(Get-Item -LiteralPath "$install\uninstall.exe").Length) { throw 'Empty uninstaller.' }
    $folder = Join-Path $programs $identity.Name
    $link = if ($identity.Name -eq $previousName) { 'Dev-C++' } else { $identity.Name }
    $shortcuts = @{
        "$desktopRoot\$($identity.Name).lnk" = 'devcpp.exe'
        "$folder\$link.lnk" = 'devcpp.exe'
        "$folder\License.lnk" = 'copying.txt'
        "$folder\Uninstall $link.lnk" = 'uninstall.exe'
    }
    foreach ($path in $shortcuts.Keys) {
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing shortcut $path." }
        $target = $shell.CreateShortcut($path).TargetPath
        if ($target -ne (Join-Path $install $shortcuts[$path])) { throw "Unexpected target $target for $path." }
    }
    Write-Host "[OK] Verified $($expectedFiles.Count) files, registration, shortcuts and association backups."
}

function Uninstall-AndVerify([string]$ExpectedC = 'Original.c', [hashtable]$Preserve = @{}) {
    # Run the installed uninstaller from outside its directory. _?= avoids the
    # usual detached temporary process so its exit code and cleanup are observable.
    $copy = Join-Path $stage 'uninstall.exe'
    Copy-Item -LiteralPath "$install\uninstall.exe" -Destination $copy -Force
    Invoke-Setup $copy "/S _?=$install"
    Assert-Registration 0
    foreach ($path in $shortcutPaths) {
        if (Test-Path -LiteralPath $path) { throw "Uninstall left $path." }
    }
    Assert-Association '.cpp' 'Original.cpp'
    Assert-Association '.c' $ExpectedC
    Assert-Association '.devpak' ''
    foreach ($ext in '.dev', '.devpackage', '.template', '.c', '.cpp', '.devpak') {
        if (Test-Path -LiteralPath "Registry::HKEY_CLASSES_ROOT\DevCpp$ext") { throw "Orphaned DevCpp$ext." }
    }
    foreach ($ext in '.c', '.cpp', '.devpak') {
        if ([Microsoft.Win32.Registry]::GetValue("HKEY_CLASSES_ROOT\$ext", 'OtherEditor', $null) -ne 'Keep') {
            throw "Uninstall deleted unrelated $ext metadata."
        }
    }
    if ($Preserve.Count) {
        $remaining = @(Get-ChildItem -LiteralPath $install -File -Recurse -Force)
        if ($remaining.Count -ne $Preserve.Count) { throw 'Unexpected files after removal.' }
        foreach ($path in $Preserve.Keys) {
            if ([IO.File]::ReadAllText($path) -cne $Preserve[$path]) { throw "Removal changed $path." }
        }
    } elseif (Test-Path -LiteralPath $install) {
        throw "Uninstall left the installation directory $install."
    }
    Write-Host '[OK] Verified removal, file associations and user data.'
}

function Test-FontLifecycle {
    Write-Host 'Private font installation, repair, removal and unmanaged directory protection'
    Install-AndVerify $current
    Install-AndVerify $bundled
    [IO.File]::Delete("$install\BundledFonts\Heebo-Regular.ttf")
    Install-AndVerify $bundled
    Install-AndVerify $current
    Uninstall-AndVerify

    Install-AndVerify $bundled
    $keep = "$install\BundledFonts\user.txt"
    [IO.File]::WriteAllText($keep, 'user data')
    Uninstall-AndVerify -Preserve @{ $keep = 'user data' }
    Invoke-Setup $bundled.Setup "/S /D=$install" -ExpectRejection
    Assert-Registration 0
    if ([IO.File]::ReadAllText($keep) -cne 'user data') { throw 'Setup modified unmanaged fonts.' }
}

function Test-BundledLifecycle {
    Write-Host 'Clean compiler bundle installation and removal'
    Install-AndVerify $bundled
    & "$PSScriptRoot\Test-Toolchains.ps1" -StagedVariant $selected.Kit.Id -InstalledRoot $install
    # A compiler-free upgrade must not replace the registered bundle uninstaller.
    $before = (Get-FileHash -LiteralPath "$install\uninstall.exe").Hash
    Invoke-Setup $current.Setup "/S /D=$install" -ExpectRejection
    if ((Get-FileHash -LiteralPath "$install\uninstall.exe").Hash -ne $before) {
        throw 'Compiler-free setup replaced the bundle uninstaller.'
    }
    Uninstall-AndVerify

    Write-Host 'Upgrade a compiler-free installation and repair the compiler'
    Install-AndVerify $current
    if (Test-Path -LiteralPath "$install\toolchains") { throw 'Compiler-free kit installed a toolchain.' }
    $preserve = @{ $userFile = 'int main() {}' }
    [IO.File]::WriteAllText($userFile, $preserve[$userFile])
    Install-AndVerify $bundled
    Assert-PackagedToolchains $metadata $selected.Kit.Id $install
    foreach ($package in $manifest.packages) {
        $tools = Join-Path $install $package.installDirectory
        [IO.File]::Delete("$tools\bin\gcc.exe")
        $preserve["$tools\bin\user.txt"] = 'user data'
    }
    if ($selected.Kit.Fonts) {
        [IO.File]::Delete("$install\BundledFonts\SourceCodePro-Regular.ttf")
        $preserve["$install\BundledFonts\user.txt"] = 'user data'
    }
    Install-AndVerify $bundled
    Assert-PackagedToolchains $metadata $selected.Kit.Id $install
    $preserve["$install\toolchains\other\user.txt"] = 'other toolchain'
    $null = [IO.Directory]::CreateDirectory("$install\toolchains\other")
    foreach ($path in $preserve.Keys) {
        if ($path -ne $userFile) { [IO.File]::WriteAllText($path, $preserve[$path]) }
    }
    Uninstall-AndVerify -Preserve $preserve

    # The remaining user-owned folder is no longer managed by setup.
    Invoke-Setup $bundled.Setup "/S /D=$install" -ExpectRejection
    Assert-Registration 0
    if ((Test-Path -LiteralPath "$install\devcpp.exe") -or (Test-Path -LiteralPath "$tools\bin\gcc.exe") -or
        [IO.File]::ReadAllText("$tools\bin\user.txt") -cne 'user data') {
        throw 'Setup modified an unmanaged compiler directory.'
    }
    Write-Host '[OK] Bundled compiler upgrade, repair, ownership checks and cleanup.'
}

function Test-InstallerLifecycle {
    $install = Join-Path $stage 'Installed Dev-Cpp'
    $userFile = Join-Path $install 'user-file.cpp'
    $uninstallRoot = 'Microsoft\Windows\CurrentVersion\Uninstall'
    $key = "HKLM:\SOFTWARE\WOW6432Node\$uninstallRoot\Embarcadero Dev-Cpp"
    $programs = [Environment]::GetFolderPath('CommonPrograms')
    $desktopRoot = [Environment]::GetFolderPath('DesktopDirectory')
    $settingsDir = Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'Embarcadero\Dev-Cpp'
    if (Test-Path -LiteralPath $settingsDir) { throw "Unexpected existing settings at $settingsDir." }
    $shell = New-Object -ComObject WScript.Shell
    $shortcutPaths = foreach ($name in $metadata.Name, $previousName, $example.Identity.Name) {
        Join-Path $programs $name
        Join-Path $desktopRoot "$name.lnk"
    }
    Assert-Registration 0
    foreach ($path in $shortcutPaths) {
        if (Test-Path -LiteralPath $path) { throw "Existing shortcut path $path." }
    }
    foreach ($ext in '.c', '.cpp') {
        [Microsoft.Win32.Registry]::SetValue("HKEY_CLASSES_ROOT\$ext", '', "Original$ext")
    }
    Assert-Association '.devpak' ''
    foreach ($ext in '.c', '.cpp', '.devpak') {
        [Microsoft.Win32.Registry]::SetValue("HKEY_CLASSES_ROOT\$ext", 'OtherEditor', 'Keep')
    }

    Write-Host 'Alternative product installation and removal'
    Install-AndVerify $example
    Uninstall-AndVerify

    Write-Host 'Clean installation and removal'
    Install-AndVerify $current
    Uninstall-AndVerify

    if ($bundled) {
        if ($selected.Kit.Toolchains.Count) { Test-BundledLifecycle }
        else { Test-FontLifecycle }
        $install = Join-Path $stage 'Upgrade Dev-Cpp'
        $userFile = Join-Path $install 'user-file.cpp'
    }

    Write-Host 'Upgrade from the previous branding, reinstall and removal'
    Install-AndVerify $previous
    $oldMenu = Join-Path $programs $previousName
    $null = New-Item -ItemType Directory -Path $settingsDir
    $settings = "$settingsDir\devcpp.cfg", "$settingsDir\devcpp.ini", "$install\devcpp.ini"
    foreach ($path in $settings) { [IO.File]::WriteAllText($path, 'preserve settings') }
    [IO.File]::WriteAllText($userFile, 'int main() {}')
    Install-AndVerify $current
    if ((Test-Path -LiteralPath $oldMenu) -or (Test-Path -LiteralPath "$desktopRoot\$previousName.lnk")) {
        throw 'Upgrade left old shortcuts.'
    }
    Install-AndVerify $current
    foreach ($path in $settings) {
        if ([IO.File]::ReadAllText($path) -cne 'preserve settings') { throw "Upgrade changed $path." }
    }
    Write-Host '[OK] Upgraded shortcuts, settings and registration.'
    [Microsoft.Win32.Registry]::SetValue('HKEY_CLASSES_ROOT\.c', '', 'NewEditor.c')
    Uninstall-AndVerify -ExpectedC 'NewEditor.c' -Preserve @{ $userFile = 'int main() {}' }
}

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
    $current = [pscustomobject]@{ Identity = $metadata; Setup = New-TestInstaller }
    Test-VariantHeaders
    $bundled = $null
    if ($selected.Kit.Id -ne $layout.Kit.Id) {
        $manifest = $null
        if ($selected.Kit.Fonts) { Copy-InstallerFonts $stage }
        if ($selected.Kit.Toolchains.Count) {
            $manifest = Invoke-ToolchainStaging -Release $metadata -Variant $selected.Kit.Id -CheckOnly -PassThru
        }
        $setup = Invoke-InstallerCompiler $stage $selected $makeNsis -Manifest $manifest
        $bundled = [pscustomobject]@{ Identity = $metadata; Setup = $setup }
    }
    $previous = New-IdentityFixture $previousName 'Dev-Cpp'
    $example = New-IdentityFixture 'Example Studio' 'Example-Studio'
    $payload = @(Get-InstallerPayload $stage $layout)
    if ($RunInstaller) { Test-InstallerLifecycle }
    else { Write-Host '[OK] Compile-only check completed without running the installer.' }
} finally {
    Remove-BuildStage $stage $parent
}
