#requires -Version 7.0
<#
.SYNOPSIS
Compile disposable installers and test shared or bundle-specific scenarios.
Compiler-free variants run an unprivileged version probe with no installation actions.
Only GitHub-hosted Windows runners may run the lifecycle tests with -RunInstaller.
.PARAMETER Variant
Also test a font or compiler variant using its verified local inputs.
.PARAMETER BundleOnly
Test one compiler bundle and its transitions to and from the compiler-free kit.
Skip shared header, branding and standalone compiler-free scenarios.
With -FastPackaging, build and verify the two test installers in parallel.
.PARAMETER PrepareBundle
Stage the selected compiler payload before packaging and reuse its verified manifest.
.PARAMETER Offline
Use cached downloads only during bundle preparation.
.PARAMETER PreparationMetrics
Optional hashtable for preparation status and timings.
.PARAMETER WinLibsArchive
Both WinLibs kits use native ZIP restoration by default outside -FastPackaging.
Use -WinLibsArchive:$false to test the grouped zlib fallback.
.PARAMETER WinLibsParallelRestore
Fresh WinLibs installations and compiler-free upgrades restore both ZIPs in parallel.
Use -WinLibsParallelRestore:$false to test sequential ZIP restoration. Repairs stay sequential.
.PARAMETER W64devkitArchive
Both w64devkit kits use native 7z restoration by default outside -FastPackaging.
Use -W64devkitArchive:$false to test the grouped solid LZMA fallback.
.PARAMETER CheckRepairRollback
For the manual w64devkit lifecycle comparison, deny the second backup and
verify rollback before retrying the normal selective repair.
.PARAMETER FastPackaging
Store disposable test payloads without compression when they fit safely in NSIS.
.PARAMETER PackagingMetrics
Optional hashtable for shared fixture timing and the selected kit's packaging
timings, compression mode, bytes and NSIS seconds. Excludes companion builds.
.PARAMETER LifecycleMetrics
Optional list of live installer operations, results and timings in execution order.
Compile-only runs leave this list empty.
.PARAMETER BundleScenario
Full runs both bundle scenarios. CleanInstall and UpgradeRepair are for separate
WinLibs runners on Full PRs, pushes and opt-in manual runs with -RunInstaller and -BundleOnly.
.PARAMETER BenchmarkVersionReader
Manual WinLibs lifecycle comparison only. Profile the selected bundle's version
check with release compression. The compiler-free companion keeps its usual reader.
.PARAMETER BenchmarkInputsSha256
Manual WinLibs input comparison only. Authenticate the preparation job's cache
before using its compiler inputs on a fresh Windows runner.
#>
[CmdletBinding()]
param(
    [switch]$RunInstaller,
    [string]$Variant,
    [switch]$BundleOnly,
    [switch]$PrepareBundle,
    [switch]$Offline,
    [hashtable]$PreparationMetrics = @{},
    [switch]$FastPackaging,
    [switch]$WinLibsArchive,
    [Alias('BenchmarkParallelRestore')][switch]$WinLibsParallelRestore,
    [switch]$W64devkitArchive,
    [switch]$CheckRepairRollback,
    [hashtable]$PackagingMetrics,
    [Collections.Generic.List[object]]$LifecycleMetrics = [Collections.Generic.List[object]]::new(),
    [ValidateSet('Full', 'CleanInstall', 'UpgradeRepair')][string]$BundleScenario = 'Full',
    [ValidateSet('Default','PowerShell','Resource')][string]$BenchmarkVersionReader = 'Default',
    [ValidatePattern('\A[0-9a-f]{64}\z')][string]$BenchmarkInputsSha256
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if ($BenchmarkInputsSha256 -and (!$RunInstaller -or !$BundleOnly -or !$PrepareBundle -or
    $FastPackaging -or $BenchmarkVersionReader -ne 'Default' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
    $Variant -cnotin 'winlibs-no-fonts','winlibs-fonts' -or $BundleScenario -ceq 'Full')) {
    throw 'Prepared inputs require a manual split WinLibs installer benchmark.'
}
if ($CheckRepairRollback -and (!$RunInstaller -or !$BundleOnly -or $FastPackaging -or
    $BundleScenario -cne 'Full' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
    $Variant -cnotin 'w64devkit-no-fonts','w64devkit-fonts')) {
    throw 'Rollback checks require a manual full w64devkit bundle lifecycle with release compression.'
}
if ($BenchmarkVersionReader -ne 'Default' -and (!$RunInstaller -or !$BundleOnly -or $FastPackaging -or
    $BundleScenario -ne 'Full' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
    $Variant -cnotin 'winlibs-no-fonts','winlibs-fonts')) {
    throw 'Benchmark readers require a manual full WinLibs bundle lifecycle with release compression.'
}
if (!$IsWindows -or ![Environment]::Is64BitProcess) {
    throw 'Use 64-bit PowerShell 7 on Windows.'
}
if ($Offline -and !$PrepareBundle) { throw '-Offline requires -PrepareBundle.' }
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
$W64devkitArchive = Resolve-W64devkitArchive $selected.Kit.Id -Requested $PSBoundParameters['W64devkitArchive'] -FastPackaging:$FastPackaging
$WinLibsArchive = Resolve-WinLibsArchive $selected.Kit.Id -Requested $PSBoundParameters['WinLibsArchive'] -FastPackaging:$FastPackaging
$WinLibsParallelRestore = Resolve-WinLibsParallelRestore $WinLibsArchive -Requested $PSBoundParameters['WinLibsParallelRestore']
if ($BundleOnly -and !$selected.Kit.Toolchains.Count) {
    throw '-BundleOnly requires a compiler bundle. Select one with -Variant.'
}
if ($BundleScenario -ne 'Full' -and (!$RunInstaller -or !$BundleOnly -or !$selected.Kit.Toolchains.Contains('winlibs'))) {
    throw 'Split scenarios require -RunInstaller, -BundleOnly and a WinLibs variant.'
}
$previousName = 'Embarcadero Dev-C++'
$exampleName = 'Example Studio'
# Check for stale registrations and shortcuts even when the example kit is omitted.
$productNames = $metadata.Name, $previousName, $exampleName

function Test-WindowsRequirement {
    # This user-level probe has an empty section and no installation actions.
    # Seed WinVer.nsh's cache only in the probe. No argument tests real detection.
    $source = Join-Path $stage 'WindowsVersion.nsi'
    @'
!define DEVCPP_VARIANT "version-probe"
!include "installer\Release.nsh"
!include "FileFunc.nsh"
RequestExecutionLevel user
SilentInstall silent
Function .onInit
  !insertmacro __WinVer_DeclareVars
  ${GetParameters} $__WINVERV
  !insertmacro RequireSupportedWindows
FunctionEnd
Section
SectionEnd
'@ | Set-Content -LiteralPath $source -Encoding utf8
    & $makeNsis /V2 $source | Out-Host
    if ($LASTEXITCODE) { throw 'Cannot compile Windows version probe.' }
    $exe = Join-Path $stage "$($metadata.Slug)-$($metadata.Version)-version-probe-Setup.exe"
    # Windows 7, 8, 8.1 and 10 (also reported by 11), then the current host.
    foreach ($version in '0x86010000', '0x86020000', '0x86030000', '0x8A000000', '') {
        $expected = if ($version -like '0x86*') { 1150 } else { 0 }
        $start = [Diagnostics.ProcessStartInfo]::new($exe, $version)
        $start.UseShellExecute = $false
        $start.WindowStyle = 'Hidden'
        $process = [Diagnostics.Process]::Start($start)
        try {
            if (!$process.WaitForExit(15000)) {
                $process.Kill($true)
                throw 'Windows version probe timed out.'
            }
            if ($process.ExitCode -ne $expected) {
                throw "Windows version '$version' returned $($process.ExitCode), expected $expected."
            }
        } finally {
            $process.Dispose()
        }
    }
    Write-Host '[OK] Setup rejects simulated Windows 7, 8 and 8.1 and accepts Windows 10 and the host.'
}

function Test-VariantHeaders {
    # Compile the shared header with each legacy script's actual variant ID.
    # These tiny probes need neither fonts nor a legacy compiler payload.
    foreach ($variant in Get-NsisScripts $metadata) {
        if ($variant.Id -eq $metadata.DefaultInstaller.Id) { continue }
        $header = Get-Content -LiteralPath (Join-Path $repo $variant.Script) |
            Where-Object { $_ -match '^!define DEVCPP_VARIANT |^!include "installer\\Release\.nsh"' }
        $scriptPath = Join-Path $stage $variant.Script
        @($header; 'Function .onInit'; '  !insertmacro RequireSupportedWindows'; 'FunctionEnd'; 'Section'; 'SectionEnd') |
            Set-Content -LiteralPath $scriptPath -Encoding utf8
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
    $path = Invoke-InstallerCompiler $stage $testLayout $makeNsis -FastPackaging:$FastPackaging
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
        # Full extraction and the compiler integrity scan can take minutes.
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
            Where-Object { $_.DisplayName -in $productNames }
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

function Measure-LifecycleStep([string]$Operation, [scriptblock]$Action, [scriptblock]$Verify) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $result = 'failure'
    $runTime = $null
    try {
        & $Action
        if ($Verify) {
            $runTime = $timer.Elapsed
            $timer.Restart()
            $result = 'verification failed'
            & $Verify
        }
        $result = 'success'
    } finally {
        # Preserve partial timings on failure and let the original error propagate.
        $timer.Stop()
        $format = 'hh\:mm\:ss\.ff'
        $verification = if ($null -ne $runTime) { $timer.Elapsed.ToString($format) } else { '-' }
        $LifecycleMetrics.Add([pscustomobject]@{
            Operation = $Operation
            Result = $result
            Duration = ($runTime ?? $timer.Elapsed).ToString($format)
            Verification = $verification
        })
    }
}

function Install-AndVerify($Package, [string]$Operation) {
    Measure-LifecycleStep $Operation {
        Invoke-Setup $Package.Setup "/S /D=$install"
    } -Verify { Assert-Installation $Package }
}

function Assert-Installation($Package) {
    $identity = $Package.Identity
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
    Assert-NoLegacyLaunchers $install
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

function Uninstall-AndVerify([string]$Operation, [string]$ExpectedC = 'Original.c', [hashtable]$Preserve = @{}) {
    # Run the installed uninstaller from outside its directory. _?= avoids the
    # usual detached temporary process so its exit code and cleanup are observable.
    Measure-LifecycleStep $Operation {
        $copy = Join-Path $stage 'uninstall.exe'
        Copy-Item -LiteralPath "$install\uninstall.exe" -Destination $copy -Force
        Invoke-Setup $copy "/S _?=$install"
    } -Verify { Assert-Removal $ExpectedC $Preserve }
}

function Assert-Removal([string]$ExpectedC, [hashtable]$Preserve) {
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
    Install-AndVerify $current 'Install without fonts'
    Install-AndVerify $bundled 'Add private fonts'
    [IO.File]::Delete("$install\BundledFonts\Heebo-Regular.ttf")
    Install-AndVerify $bundled 'Repair private fonts'
    Install-AndVerify $current 'Switch to the font-free kit'
    Uninstall-AndVerify 'Remove the font-free kit'

    Install-AndVerify $bundled 'Clean install with fonts'
    $keep = "$install\BundledFonts\user.txt"
    [IO.File]::WriteAllText($keep, 'user data')
    Uninstall-AndVerify 'Remove kit and preserve user fonts' -Preserve @{ $keep = 'user data' }
    Measure-LifecycleStep 'Reject unmanaged font directory' {
        Invoke-Setup $bundled.Setup "/S /D=$install" -ExpectRejection
    } -Verify {
        Assert-Registration 0
        if ([IO.File]::ReadAllText($keep) -cne 'user data') { throw 'Setup modified unmanaged fonts.' }
    }
}

function Test-BundledLifecycle {
    if ($BundleScenario -in 'Full', 'CleanInstall') { Test-CleanBundleInstall }
    if ($BundleScenario -in 'Full', 'UpgradeRepair') { Test-BundleUpgradeRepair }
}

function Test-CleanBundleInstall {
    Write-Host 'Clean compiler bundle installation and removal'
    Install-AndVerify $bundled 'Clean compiler bundle installation'
    Measure-LifecycleStep 'Compiler tests including pre- and post-test integrity checks' {
        & "$PSScriptRoot\Test-Toolchains.ps1" -StagedVariant $selected.Kit.Id -InstalledRoot $install
    }
    # A compiler-free upgrade must not replace the registered bundle uninstaller.
    $before = (Get-FileHash -LiteralPath "$install\uninstall.exe").Hash
    Measure-LifecycleStep 'Reject compiler-free downgrade' {
        Invoke-Setup $current.Setup "/S /D=$install" -ExpectRejection
    } -Verify {
        if ((Get-FileHash -LiteralPath "$install\uninstall.exe").Hash -ne $before) {
            throw 'Compiler-free setup replaced the bundle uninstaller.'
        }
    }
    Uninstall-AndVerify 'Remove clean compiler bundle'
}

function Test-W64devkitRepairRollback([string]$Tools, [string]$HeaderPath) {
    # README.md precedes include/windows.h in the ordinal repair index.
    # Permit scanning both damaged files but prevent moving the second one.
    $first = Join-Path $Tools 'README.md'
    $marker = 'damaged w64devkit fixture'
    [IO.File]::WriteAllText($first, $marker)
    $before = (Get-FileHash -LiteralPath $HeaderPath).Hash
    Measure-LifecycleStep 'Roll back interrupted repair' {
        $locked = [IO.File]::Open($HeaderPath, 'Open', 'Read', 'Read')
        try { Invoke-Setup $bundled.Setup "/S /D=$install" -ExpectRejection }
        finally { $locked.Dispose() }
    } -Verify {
        if ([IO.File]::ReadAllText($first) -cne $marker -or
            (Get-FileHash -LiteralPath $HeaderPath).Hash -cne $before -or
            [IO.File]::Exists("$Tools/bin/gcc.exe") -or
            [IO.File]::ReadAllText("$Tools/bin/user.txt") -cne 'user data') {
            throw 'Interrupted w64devkit repair failed to preserve the original files.'
        }
    }
    # Leave both damaged files for the timed retry and whole-tree check.
}

function Test-BundleUpgradeRepair {
    Write-Host 'Upgrade a compiler-free installation and repair the compiler'
    Install-AndVerify $current 'Install compiler-free baseline'
    if (Test-Path -LiteralPath "$install\toolchains") { throw 'Compiler-free kit installed a toolchain.' }
    $preserve = @{ $userFile = 'int main() {}' }
    [IO.File]::WriteAllText($userFile, $preserve[$userFile])
    Install-AndVerify $bundled 'Upgrade to compiler bundle'
    Measure-LifecycleStep 'Check compiler integrity after upgrade' {
        Assert-PackagedToolchains $metadata $selected.Kit.Id $install
    }
    # NSIS restores archive timestamps when extracting. A sentinel timestamp
    # distinguishes a healthy file left alone from an identical rewrite.
    $stamp = [datetime]::new(2011, 8, 2, 1, 1, 0, [DateTimeKind]::Utc)
    foreach ($package in $manifest.packages) {
        $tools = Join-Path $install $package.installDirectory
        [IO.File]::Delete("$tools\bin\gcc.exe")
        [IO.File]::SetLastWriteTimeUtc("$tools\bin\g++.exe", $stamp)
        [IO.File]::WriteAllText("$tools\bin\user.txt", 'user data')
        $preserve["$tools\bin\user.txt"] = 'user data'
    }
    $header = $manifest.files | Where-Object path -CLike '*/include/windows.h' | Select-Object -First 1
    $headerPath = Join-Path $install $header.path
    $modified = [IO.File]::GetLastWriteTimeUtc($headerPath)
    $bytes = [IO.File]::ReadAllBytes($headerPath)
    $bytes[0] = $bytes[0] -bxor 1
    [IO.File]::WriteAllBytes($headerPath, $bytes)
    [IO.File]::SetLastWriteTimeUtc($headerPath, $modified)
    if ($CheckRepairRollback) { Test-W64devkitRepairRollback $tools $headerPath }
    if ($selected.Kit.Fonts) {
        [IO.File]::Delete("$install\BundledFonts\SourceCodePro-Regular.ttf")
        $preserve["$install\BundledFonts\user.txt"] = 'user data'
    }
    Install-AndVerify $bundled 'Repair compiler bundle'
    Measure-LifecycleStep 'Check compiler integrity after repair' {
        foreach ($package in $manifest.packages) {
            $tools = Join-Path $install $package.installDirectory
            if ([IO.File]::GetLastWriteTimeUtc("$tools\bin\g++.exe") -ne $stamp) {
                throw "Repair rewrote a healthy compiler in $tools."
            }
            if ([IO.File]::ReadAllText("$tools\bin\user.txt") -cne 'user data') {
                throw "Repair modified a user file in $tools."
            }
            # Restore the exact inventory for the independent whole-tree check.
            # The fixture is recreated below for the uninstall check.
            [IO.File]::Delete("$tools\bin\user.txt")
        }
        Assert-PackagedToolchains $metadata $selected.Kit.Id $install
    }
    $preserve["$install\toolchains\other\user.txt"] = 'other toolchain'
    $null = [IO.Directory]::CreateDirectory("$install\toolchains\other")
    foreach ($path in $preserve.Keys) {
        if ($path -ne $userFile) { [IO.File]::WriteAllText($path, $preserve[$path]) }
    }
    Uninstall-AndVerify 'Remove repaired bundle and preserve user files' -Preserve $preserve

    # The remaining user-owned folder is no longer managed by setup.
    Measure-LifecycleStep 'Reject unmanaged compiler directory' {
        Invoke-Setup $bundled.Setup "/S /D=$install" -ExpectRejection
    } -Verify {
        Assert-Registration 0
        if ((Test-Path -LiteralPath "$install\devcpp.exe") -or (Test-Path -LiteralPath "$tools\bin\gcc.exe") -or
            [IO.File]::ReadAllText("$tools\bin\user.txt") -cne 'user data') {
            throw 'Setup modified an unmanaged compiler directory.'
        }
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
    $shortcutPaths = foreach ($name in $productNames) {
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

    if ($BundleOnly) {
        Test-BundledLifecycle
        return
    }

    Write-Host 'Alternative product installation and removal'
    Install-AndVerify $example 'Install alternative product'
    Uninstall-AndVerify 'Remove alternative product'

    Write-Host 'Clean installation and removal'
    Install-AndVerify $current 'Clean compiler-free installation'
    Uninstall-AndVerify 'Remove compiler-free installation'

    if ($bundled) {
        if ($selected.Kit.Toolchains.Count) { Test-BundledLifecycle }
        else { Test-FontLifecycle }
        $install = Join-Path $stage 'Upgrade Dev-Cpp'
        $userFile = Join-Path $install 'user-file.cpp'
    }

    Write-Host 'Upgrade from the previous branding, reinstall and removal'
    Install-AndVerify $previous 'Install previous branding'
    # Simulate the files shipped by versions before native console and portable startup.
    foreach ($legacy in 'ConsolePauser.exe', 'devcppPortable.exe') {
        Copy-Item -LiteralPath "$install\devcpp.exe" -Destination (Join-Path $install $legacy)
    }
    $oldMenu = Join-Path $programs $previousName
    $null = New-Item -ItemType Directory -Path $settingsDir
    $settings = "$settingsDir\devcpp.cfg", "$settingsDir\devcpp.ini", "$install\devcpp.ini"
    foreach ($path in $settings) { [IO.File]::WriteAllText($path, 'preserve settings') }
    [IO.File]::WriteAllText($userFile, 'int main() {}')
    Install-AndVerify $current 'Upgrade previous branding'
    if ((Test-Path -LiteralPath $oldMenu) -or (Test-Path -LiteralPath "$desktopRoot\$previousName.lnk")) {
        throw 'Upgrade left old shortcuts.'
    }
    Install-AndVerify $current 'Reinstall after branding upgrade'
    foreach ($path in $settings) {
        if ([IO.File]::ReadAllText($path) -cne 'preserve settings') { throw "Upgrade changed $path." }
    }
    Write-Host '[OK] Upgraded shortcuts, settings and registration.'
    [Microsoft.Win32.Registry]::SetValue('HKEY_CLASSES_ROOT\.c', '', 'NewEditor.c')
    Uninstall-AndVerify 'Remove upgraded installation' -ExpectedC 'NewEditor.c' -Preserve @{ $userFile = 'int main() {}' }
}

$manifest = $null
$prepared = @{}
if ($BenchmarkInputsSha256) {
    if (!$WinLibsParallelRestore) { throw 'Prepared inputs require parallel WinLibs ZIPs.' }
    $PackagingMetrics ??= @{}
    $prepared.BenchmarkInputsSha256 = $BenchmarkInputsSha256
} elseif ($selected.Kit.Toolchains.Count) {
    if ($PrepareBundle) {
        $PreparationMetrics.status = 'failure'
        $manifest = & "$PSScriptRoot/Prepare-InstallerTests.ps1" -Variant $selected.Kit.Id -Offline:$Offline -Metrics $PreparationMetrics -PassThru
        $PreparationMetrics.status = 'success'
    } else {
        # A separate invocation must independently verify the stage on disk.
        $manifest = Invoke-ToolchainStaging -Release $metadata -Variant $selected.Kit.Id -CheckOnly -PassThru
    }
}

$dependencies = Read-DistributionYaml -Path (Join-Path $repo 'installer/dependencies.yaml') -Offline
$nsis = $dependencies.dependencies.nsis
$makeNsis = Join-Path $build "dependencies/nsis/$($nsis.version)/$($nsis.executable)"
$parent = if ($RunInstaller) { $env:RUNNER_TEMP } else { $build }
$parent = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($parent))
$stage = Join-Path $parent ('.installer-test-' + [IO.Path]::GetRandomFileName())
$companion = $null
$null = New-Item -ItemType Directory -Path $stage
try {
    Measure-InstallerPackagingStep $PackagingMetrics 'Prepare test fixtures' {
        New-InstallerTestInputs $stage $selected $makeNsis
    }
    if ($BundleOnly -and $FastPackaging) {
        # Both kits read the same fixtures and write distinct installers. Only
        # the bundle generates the scanner and repair files in this stage.
        Write-Host 'Building the compiler-free installer and compiler bundle in parallel.'
        $module = Join-Path $PSScriptRoot 'WindowsBuild.psm1'
        $companion = Start-ThreadJob {
            $ErrorActionPreference = 'Stop'
            Import-Module $using:module -Scope Local
            Invoke-InstallerCompiler $using:stage $using:layout $using:makeNsis -FastPackaging
        }
    } else {
        $metrics = if ($selected.Kit.Id -eq $layout.Kit.Id) { $PackagingMetrics }
        $baseSetup = Invoke-InstallerCompiler $stage $layout $makeNsis -FastPackaging:$FastPackaging -Metrics $metrics
    }
    if (!$BundleOnly) { Test-VariantHeaders }
    if (!$selected.Kit.Toolchains.Count) { Test-WindowsRequirement }
    $bundled = $null
    if ($selected.Kit.Id -ne $layout.Kit.Id) {
        $setup = Invoke-InstallerCompiler $stage $selected $makeNsis -Manifest $manifest -FastPackaging:$FastPackaging `
            -Metrics $PackagingMetrics -BenchmarkVersionReader $BenchmarkVersionReader `
            -WinLibsArchive:$WinLibsArchive -WinLibsParallelRestore:$WinLibsParallelRestore -W64devkitArchive:$W64devkitArchive @prepared
        if ($BenchmarkInputsSha256) { $manifest = $PackagingMetrics.Archive.Manifest }
        $bundled = [pscustomobject]@{ Identity = $metadata; Setup = $setup }
    }
    if ($companion) {
        $baseSetup = Receive-Job -Job $companion -Wait -ErrorAction Stop
        if ($companion.State -ne 'Completed' -or $baseSetup -isnot [string] -or
            $baseSetup -ne (Join-Path $stage $layout.FileName)) {
            throw 'Missing compiler-free installer for the bundle tests.'
        }
    }
    $current = [pscustomobject]@{ Identity = $metadata; Setup = $baseSetup }
    if (!$BundleOnly) {
        $previous = New-IdentityFixture $previousName 'Dev-Cpp'
        $example = New-IdentityFixture $exampleName 'Example-Studio'
    }
    $payload = @(Get-InstallerPayload $stage $layout)
    if ($RunInstaller) { Measure-LifecycleStep 'Total lifecycle' { Test-InstallerLifecycle } }
    else { Write-Host '[OK] Compile-only check completed without running the installer.' }
} finally {
    if ($companion) {
        # The foreground build can fail while NSIS is still reading the stage.
        $null = Wait-Job -Job $companion
        Remove-Job -Job $companion
    }
    Remove-BuildStage $stage $parent
}
