# Matei Dev-Cpp

Matei Dev-Cpp is a native Windows IDE for C and C++. It supports MinGW,
Cygwin and other GCC-based toolchains. The IDE and its package manager are
built with Delphi.

The 7.x series is in development, starting with `7.0.0-dev`. It continues
[Embarcadero Dev-C++](https://github.com/Embarcadero/Dev-Cpp/releases),
which builds on Bloodshed Dev-C++ and Orwell Dev-C++.

Keystone Features:
 - C++17/C++20 (partial) support.
 - Unicode support.
 - Parallel Compilation support.

Main Features include:

- [GCC-based toolchains](#installing-compiler-toolchains) for x86 and x64
- Integrated debugging (using GDB)
- GPROF profiling
- Project Manager
- Customizable syntax highlighting editor
- Class Browser
- Code Completion
- Code Insight
- Function listing
- AStyle code formatting support
- GPROF Profiling support
- Quickly create Windows, console, static libraries and DLLs
- Support of templates for creating your own project types
- Makefile creation
- Edit and compile Resource files
- Tool Manager
- Devpak IDE extensions
- Print support
- Find and replace facilities
- CVS support

## Windows compatibility

**Matei Dev-Cpp 7.x requires Windows 10 or later.** Setup, the IDE (including
portable mode) and Packman reject earlier Windows versions. The IDE and
Packman remain 32-bit applications. Compiler kits require 64-bit Windows
and support [x86 and x64 targets](#testing-compiler-toolchains).

We build and verify release packages on Windows 11 x64. Windows 10 runtime
testing is pending. [GitHub Actions](.github/workflows/build.yml) tests the
toolchains and installers on Windows Server 2022 with test programs
in place of the Delphi applications. See [Source/README.txt](Source/README.txt)
for the desktop verification procedure.

## Building from source

### Local Windows release build

Use 64-bit PowerShell 7 on Windows x64 with a configured Delphi IDE and the
Windows 32-bit VCL tools. The automated build has been tested with Delphi 13
Community Edition using the English IDE. From the repository root run

```powershell
.\scripts\Build-All.ps1
```

This prepares the pinned distribution dependencies, builds both Win32 Release
applications in an isolated copy and compiles the compiler-free NSIS installer
without fonts by default. To include
WinLibs for x86 and x64 with private IDE fonts, run
`.\scripts\Build-All.ps1 -Variant winlibs-fonts`.
Each build extracts the package to verify its contents without running setup. The installer and
SHA-256 checksum go under `build/installers/`. The unpacked applications and
runtime assets are in `build/delphi/Win32/Release/`.

Use `-Offline` to reuse locally installed tools and cached archives. Use
`-BdsRoot` to select a Delphi installation. The build checks the VCL styles for
both projects and does not accept licenses or install missing styles. On a fresh
checkout, run `./scripts/Test-ReleaseReadiness.ps1` to check the inputs.
`./scripts/Install-Dependencies.ps1 -Project All -CheckOnly` also requires
up-to-date compiled resources in the source tree. AutoBuild compiles its own
copy of those resources.

On Delphi 13 the script starts AutoBuild with a temporary IDE profile.
It skips the GetIt feed, background indexing and the first-run file association
prompt. The script removes the temporary registry key and profile folders
when the build finishes. Your normal IDE settings stay separate.

To run individual steps after preparing the dependencies, use

```powershell
.\scripts\Build-Delphi.ps1 -Project Packman
.\scripts\Build-Delphi.ps1 -Project DevCpp
.\scripts\Build-Installer.ps1
.\scripts\Build-Installer.ps1 -CheckOnly
```

Matei Dev-Cpp and Packman share a source hash. Changing any Delphi build input for
either project invalidates both builds. After such a change or a manual build
in Delphi, run `.\scripts\Build-Delphi.ps1` without `-Project` to rebuild both
applications before packaging. Build logs are in `build/delphi/logs/`.

`Build-Installer.ps1` checks the source and output hashes recorded by the
scripted builds. Use `-CheckOnly` to validate existing inputs without
downloading, rebuilding or packaging anything.

### Product name and release versions

[installer/release.yaml](installer/release.yaml) sets the display name
(`product.name`) and filename prefix (`product.slug`). The IDE title defaults
to the display name. Set `product.windowTitle` only to override that title.
The same file controls the version, release channel and revision.
Packman has its own version. The automated build
applies these values to temporary copies and checks both executables and the
installer before publishing local outputs. Changing the release metadata
requires rebuilding both applications.

| Channel | Revision | Example display version | Windows file version |
| --- | --- | --- | --- |
| `dev` | 0 | `7.0.0-dev` | `7.0.0.0` |
| `alpha`, `beta`, `rc` | 1–65535 | `7.0.0-rc.2` | `7.0.0.2` |
| `stable` | 0 | `7.0.0` | `7.0.0.0` |

GitHub Actions sets `DEVCPP_BUILD_SHA` to the checked-out commit SHA.
Development builds append its first seven characters, as in
`7.0.0-dev+g13435ef`. Other channels keep their release version.

After editing the YAML, run these commands from the repository root in
PowerShell 7. The first command prepares the local YAML parser.

```powershell
.\scripts\Install-DistributionDependencies.ps1
.\scripts\Sync-ReleaseMetadata.ps1
.\scripts\Test-ReleaseMetadata.ps1
.\scripts\Test-ToolchainMetadata.ps1
```

Keep the generated Delphi and NSIS defaults with the YAML change so manual
builds use the same version. Use `Sync-ReleaseMetadata.ps1 -CheckOnly` to
check them without writing files. CI rejects stale defaults.

### Windows installer variants

Use PowerShell 7 with the local YAML parser to list the Windows kits and
their filenames. Listing works offline without Delphi, NSIS or compiler
downloads.

```powershell
.\scripts\Build-Installer.ps1 -List | Format-Table -Wrap
```

**Available** means the automated build supports the kit. **Planned** reserves
its filename for a future build. Six NSIS kits are available.

| Variant | Local installer |
| --- | --- |
| `no-compiler-no-fonts` (default) | `Matei-Dev-Cpp-7.0.0-dev-no-compiler-no-fonts-Setup.exe` |
| `no-compiler-fonts` | `Matei-Dev-Cpp-7.0.0-dev-no-compiler-fonts-Setup.exe` |
| `w64devkit-no-fonts` | `Matei-Dev-Cpp-7.0.0-dev-w64devkit-2.12.1-no-fonts-Setup.exe` |
| `w64devkit-fonts` | `Matei-Dev-Cpp-7.0.0-dev-w64devkit-2.12.1-fonts-Setup.exe` |
| `winlibs-no-fonts` | `Matei-Dev-Cpp-7.0.0-dev-winlibs-16.2.0-r3-no-fonts-Setup.exe` |
| `winlibs-fonts` | `Matei-Dev-Cpp-7.0.0-dev-winlibs-16.2.0-r3-fonts-Setup.exe` |

Kits with fonts place Heebo Regular, Source Code Pro Regular and their two
license files in `BundledFonts\` beside the IDE. The IDE loads them privately
before reading preferences. Windows font settings and saved IDE choices stay
unchanged. The font-free kits use the existing system fonts and fallbacks.

To package an existing verified Delphi build, run

```powershell
.\scripts\Build-Installer.ps1 -Variant w64devkit-no-fonts -Offline
.\scripts\Build-Installer.ps1 -Variant winlibs-fonts -Offline
.\scripts\Build-Installer.ps1 -Variant winlibs-fonts -CheckOnly
```

The build creates the compiler stage if missing, or verifies the existing
stage. Omit `-Offline` to allow downloads. `-CheckOnly` requires an existing
stage. To refresh an older WinLibs stage for either font choice, run
`.\scripts\Stage-Toolchains.ps1 -Variant winlibs-no-fonts -Offline -Force`.
Before writing the installer and checksum to `build/installers/`, the build
extracts the kit into `Installed Dev-Cpp`, compares the compiler files with
the stage manifest and runs the x86 and x64 tests from that path with spaces.

Both `winlibs-no-fonts` and `winlibs-fonts` use
[native ZIP restoration](#native-winlibs-zip-restoration) by default.
Offline builds and `-CheckOnly` need both pinned ZIPs in `build/downloads/winlibs/`
even when the compiler stage exists.

Both w64devkit kits use [native 7z restoration](#native-w64devkit-7z-restoration)
by default. Offline builds and `-CheckOnly` need the pinned w64devkit
archive and x64 7-Zip reader even when the compiler stage exists.

Compiler kits require 64-bit Windows. Setup installs w64devkit in
`toolchains\w64devkit` or the x86 and x64 WinLibs packages in
`toolchains\winlibs\ucrt\<host>` beside the IDE. Allow about 1.94 GB
for the WinLibs files alone. Setup leaves the system `PATH` unchanged. On a fresh
profile the IDE discovers the compilers automatically. With saved profiles, use
**Tools > Compiler Options > Find and automatically configure compilers**.
Setup can upgrade the compiler-free kit or repair the same bundle. Repair
checks the bundled files and replaces only missing or damaged files. Close
running compiler tools before starting setup. Setup refuses to replace a
manually installed compiler in that directory. Uninstall the
bundle before switching compiler distributions, dropping the compiler or
changing installation directories. You can change the font choice in place.
Removal deletes the listed compiler and font files and preserves user-added files.

WinLibs 16.2.0-r3 kits include a [GCC specs override](installer/winlibs-16.2.0-r3.specs)
so executables keep their default Windows manifest when the compiler path
contains spaces. Staging adds the override to both WinLibs packages and
leaves the archives and developer copies unchanged.

**Uninstall older WinLibs kits first** if they included MSVCRT or predate
the GCC specs fix. Keep your configuration when prompted.
The new setup refuses to replace a different bundle, even at the same GCC
version. See [saved compiler profiles](#finding-compilers-in-the-ide).

All MSI packages are planned. No MSI tools are required. The legacy NSIS
scripts remain separate from this list.

[release.yaml](installer/release.yaml) defines twelve variants. The compiler-free
kit, each distribution and the combined kit each have a version with fonts
and a version without fonts.
[toolchains.yaml](installer/toolchains.yaml) supplies the pinned versions,
host and target architectures, archive hashes and tool names. Changing a
distribution version updates the individual and combined filenames while
keeping the variant IDs and installation directories stable.

The combined payload includes all four distributions. The MinGW-Builds,
TDM-GCC and combined installers remain planned.

| Distribution | C runtimes | Targets per runtime |
| --- | --- | --- |
| w64devkit | MSVCRT | x86, x64 |
| WinLibs | UCRT | x86, x64 |
| MinGW-Builds | UCRT | x86, x64 |
| TDM-GCC | MSVCRT | x86, x64 |

Each distribution has its own `toolchains/<id>/` directory. WinLibs and
MinGW-Builds use `<runtime>/<host>/` subdirectories such as `ucrt/x64/`.
The `defaultRuntime` field in [toolchains.yaml](installer/toolchains.yaml)
sets the value of `default-runtime.txt` for these two distributions.

The compiler family supplies the default executable names, which a distribution
can override under `tools`. A synthetic Clang test checks the format without
adding a Clang download or enabling Clang in the IDE.

### Upgrading from Embarcadero Dev-C++

Install into the existing directory to upgrade in place. Keep the shortcut
options enabled to replace the old Start Menu and desktop links. The installer
reuses the Windows uninstall entry and keeps file association backups.
It preserves settings by default. The **Safe** install type selects
**Remove old configuration files**. Leave that option unchecked to keep your
settings.

The executable names (`devcpp.exe` and `Packman.exe`), default installation
directory and `%APPDATA%\Embarcadero\Dev-Cpp` settings path remain unchanged.

### Manual Delphi build

To build the Matei Dev-Cpp IDE, use Delphi 10.4 or later with Win32 support. From the repository root, run these commands in Windows PowerShell 5.1 or PowerShell 7.

```powershell
# Check dependencies without changing any files.
.\scripts\Install-Dependencies.ps1 -CheckOnly

# Compile missing or outdated resources locally.
.\scripts\Install-Dependencies.ps1
```

If the script reports missing VCL styles, install them in Delphi's GetIt Package Manager. To let the script install the missing packages and accept their licenses on your behalf, review the licenses first, then run this command in a console.

```powershell
.\scripts\Install-Dependencies.ps1 -AcceptLicenses
```

Run the script again with `-CheckOnly`. Once it reports that all dependencies are ready, open [Source/devcpp.dproj](Source/devcpp.dproj) in Delphi, select **Win32** and **Release**, and build the project. See the [build guide](Source/README.txt) for the package list, form designer setup, and GetIt troubleshooting.

## Distribution tooling

Run [Install-DistributionDependencies.ps1](scripts/Install-DistributionDependencies.ps1)
from the repository root to prepare the local YAML parser and, on Windows, the portable
NSIS compiler. Neither dependency is needed to build the IDE in Delphi.

```powershell
# Install missing dependencies or repair a managed NSIS installation.
.\scripts\Install-DistributionDependencies.ps1

# Check installed files without downloading or writing anything.
.\scripts\Install-DistributionDependencies.ps1 -CheckOnly

# Install from the cached ZIP with the local YAML parser already available.
.\scripts\Install-DistributionDependencies.ps1 -Offline

# Bootstrap a missing parser from a verified package, as in the installer jobs.
.\scripts\Install-DistributionDependencies.ps1 -UseParserArchive
```

On Windows, [dependencies.yaml](installer/dependencies.yaml) pins NSIS 3.13 and its
SHA-256. The script verifies the ZIP under `build/downloads/nsis/` before extracting
it to `build/dependencies/nsis/3.13/`. It checks the compiler, required includes,
Unicode plugins and installer stub against an installation record. A failed check
or installation returns exit code 1. The script leaves the system PATH unchanged.

To check the local compiler version on Windows, run
`.\build\dependencies\nsis\3.13\makensis.exe /VERSION`.

Scripts that only need YAML can import [DistributionYaml.psm1](scripts/DistributionYaml.psm1)
and call `Read-DistributionYaml -Path <file>` with a UTF-8 file containing one YAML mapping.
By default, PowerShellGet saves the pinned version of `powershell-yaml` from PSGallery
under `build/dependencies/`. If Windows PowerShell 5.1 prompts for a NuGet provider,
you can prepare the cache with PowerShell 7 and use it from either shell.

With `-UseParserArchive`, the script reuses an installed parser or verifies the
SHA-256 of the Gallery package under `build/downloads/powershell-yaml/` before
extracting it. Add `-Offline` to require a cached package when the parser is missing.

### Installing compiler toolchains

The optional [toolchain installer](scripts/Install-Toolchains.ps1) prepares local compiler
distributions for development and testing. Building the IDE in Delphi does not require this step.
Run the following commands from the repository root.

```powershell
# List the pinned versions or preview an installation.
./scripts/Install-Toolchains.ps1 -List
./scripts/Install-Toolchains.ps1 -All -WhatIf

# Install a selection, or install all enabled distributions.
./scripts/Install-Toolchains.ps1 -Toolchain w64devkit,winlibs
./scripts/Install-Toolchains.ps1 -All

# Verify installed files without downloading or modifying anything.
./scripts/Install-Toolchains.ps1 -All -CheckOnly
```

The installer checks each pinned archive's SHA-256 before extraction.
Under `build/toolchains/<id>/<version>/`, w64devkit and TDM-GCC use one
`<host>/` folder for both targets. WinLibs and MinGW-Builds use separate
`ucrt/x86/` and `ucrt/x64/` directories. The host is the architecture of
the compiler executable.

When upgrading from the previous layout, run `./scripts/Install-Toolchains.ps1 -All`
once to refresh the managed installations and their verification records.
For WinLibs and MinGW-Builds, update scripts that refer to the retired
`msvcrt/` folders or lack a runtime folder to use `ucrt/<host>/`.

Use `-Offline` to reuse the YAML parser and archives cached under `build/`. Add `-Force` to
reinstall an existing version. The installer replaces a managed version only after checking
all its packages. It leaves the system PATH unchanged. A failed check or installation returns
exit code 1. Verification checks installation records and hashes of required files without
running the compilers.

The script uses the pinned 7-Zip reader for all four compiler distributions.
On PowerShell 7, installation and staging verify both WinLibs archives before
extracting x86 and x64 in parallel into separate temporary directories.
Both extractions must succeed before the new files replace an existing
installation or stage. Windows PowerShell 5.1 installs them sequentially.

For TDM-GCC it processes the components in manifest order, decompresses each
XZ or LZMA file once, checks the TAR entries, then extracts the files. The log
shows component numbers, filenames and elapsed times. Each archive has a
120-second processing limit. Downloads have a 180-second limit per attempt,
with up to two retries for transient failures. A checksum mismatch stops the
installation before the downloaded archive is used.

Only the initial unpacking of the verified 7-Zip reader depends on host tools.
On Windows, use Windows PowerShell 5.1 or PowerShell 7 and either an installed
7-Zip or `tar.exe` with LZMA support. On Linux and macOS, use PowerShell 7
and `tar` with XZ support on x64 or ARM64. All compiler packages currently
target Windows.

### Staging compiler payloads

Use PowerShell 7 with the [local YAML parser](scripts/Install-DistributionDependencies.ps1).
[Stage-Toolchains.ps1](scripts/Stage-Toolchains.ps1) prepares the compiler files for each
variant in [release.yaml](installer/release.yaml). Staging works independently of
Delphi, NSIS and MSI. It does not create an installer or change your development compilers.

```powershell
./scripts/Stage-Toolchains.ps1 -List
./scripts/Stage-Toolchains.ps1 -All -WhatIf
./scripts/Stage-Toolchains.ps1 -Variant winlibs-no-fonts
./scripts/Stage-Toolchains.ps1 -Variant all-compilers-no-fonts
./scripts/Stage-Toolchains.ps1 -Variant all-compilers-no-fonts -CheckOnly

# Once all compiler archives and the pinned reader are cached
./scripts/Stage-Toolchains.ps1 -All -Offline
./scripts/Stage-Toolchains.ps1 -All -CheckOnly
```

Each new stage extracts the verified archives under `build/downloads/`, including
license files, into a temporary directory. The script publishes the complete
`build/staging/<stage>/` directory only after checking every package. Both font
choices share the same `-no-fonts` stage. See the Stage column in `-List`. Its
`payload/` directory mirrors the installation layout. The compiler-free payload
is empty. With the current pins, allow about 4.81 GB for the combined payload or
9.61 GB for all variants, plus room for downloads and temporary files.

To replace older stages after installing all toolchains, run
`./scripts/Stage-Toolchains.ps1 -All -Offline -Force` once.

The adjacent `manifest.json` records the product version, package versions, runtimes,
hosts, targets, source URLs and archive hashes, plus the relative path, size and SHA-256
of each payload file. PowerShell checks the directory tree for links and conflicting
Windows paths, then hashes every file with up to six parallel workers. The manifest
stays in sorted path order regardless of which worker finishes first.
Rerunning the command verifies an existing stage against that inventory and
the current metadata. `-CheckOnly` requires an existing stage
and never downloads or writes files. Use `-Force` to rebuild a managed stage
from the pinned archives after changing versions or modifying its contents.
A failed extraction leaves the previous stage available.

On 64-bit Windows, test a staged variant directly with the following command.

```powershell
.\scripts\Test-Toolchains.ps1 -StagedVariant all-compilers-no-fonts
```

The test verifies the manifest before and after running the compiler probes.
Fast and Full CI use a single command to stage from cached downloads and test
each distribution. For example, run

```powershell
.\scripts\Test-Toolchains.ps1 -StagedVariant winlibs-no-fonts -StageOffline
```

Staging creates a verified inventory or checks an existing one. That first
scan covers the preflight. The test still checks every file after the probes.
Omit `-StageOffline` to require an existing stage. Installed and extracted kits
always get independent checks before and after the probes.

[Staging regression tests](scripts/Test-ToolchainStaging.ps1) use small local
archives and the cached 7-Zip reader to exercise combined and compiler-free
variants, Clang metadata and error recovery.

### Finding compilers in the IDE

When no compiler profiles are saved, the IDE looks beside `devcpp.exe` in
`toolchains/<id>/` and the legacy `TDM-GCC-64/` folder. It supports a single
`bin/` folder, separate `x86/bin/` and `x64/bin/` folders and the versioned
layout used by the toolchain installer. The no-compiler installer still
ships without GCC.

In **Tools > Compiler Options**, choose **Add compiler profiles from a folder**
and select a trusted installation or its `bin` folder. For a local build you can
also select the repository's `build/toolchains` folder to detect all installed
distributions. **Find and automatically configure compilers** rescans bundled
and configured installations. Discovery runs tools in those folders to check
C, C++, resources and linking for each advertised target.

The IDE adds Release profiles for working targets, Debug profiles when GDB
is available and Profiling profiles when gprof and the `-pg` link work.
On a fresh 64-bit Windows installation the IDE prefers w64devkit 64-bit Release.
For WinLibs and MinGW-Builds the IDE uses the distribution's runtime
preference when choosing a new default. Both ship UCRT only.

Rescans preserve profile positions, custom names, settings and the selected
default because existing `.dev` projects refer to profiles by number. Older
UCRT profiles without a runtime directory reconnect to the new path when
the original folder is gone. Separately installed MSVCRT compilers still work.

If a saved MSVCRT compiler is missing, its profile stays in place and builds
stop. Rescan in **Tools > Compiler Options**, select the matching UCRT profile
for the IDE and any affected projects, then clean and rebuild all objects
and static libraries. Click **OK** to save or **Cancel** to discard changes.

### Testing compiler toolchains

Use 64-bit PowerShell 7 on Windows. Install the selected toolchains once, then
run [Test-Toolchains.ps1](scripts/Test-Toolchains.ps1) offline. These tests
require no Delphi installation.

```powershell
.\scripts\Install-Toolchains.ps1 -Toolchain w64devkit
.\scripts\Test-Toolchains.ps1 -Toolchain w64devkit

# To test all enabled distributions instead
.\scripts\Install-Toolchains.ps1 -All
.\scripts\Test-Toolchains.ps1 -All
```

The test defaults to w64devkit. Use `-Toolchain w64devkit,winlibs` to select
multiple distributions. Each must pass `-CheckOnly` before its tools run.
`-All` tests 8 combinations of distribution, runtime and target architecture.
For each combination, `objdump` checks the C and C++ executables' imported
DLLs against the expected runtime.
For each target in [toolchains.yaml](installer/toolchains.yaml), the script
builds a [sample project](scripts/tests/toolchain) with GNU Make, GCC, G++
and windres. It checks the executable architecture, runs both programs with
only the Windows system directory on PATH and checks their output, including
a string loaded from the compiled resource. GDB must hit a C++ breakpoint,
read the expected argument and continue to a normal exit. A separate build
with `-pg` must produce profiling data that gprof can read.

The script runs the WinLibs x86 and x64 tests concurrently, each in its own
temporary project. Other toolchains run one target at a time. The script
groups output by target and reports the elapsed time for each toolchain.
For staged and installed kits, it verifies all compiler files before and
after the tests, outside that timing. Use `-SequentialTargets` to run the
same WinLibs checks one at a time for comparison.

The script removes its temporary projects under `build/` and returns a
nonzero exit code if any check fails. The [Windows workflow](.github/workflows/build.yml)
tests w64devkit in every validation mode. In Fast and Full modes, WinLibs,
MinGW-Builds and TDM-GCC run in separate parallel jobs.

To test the IDE's discovery and settings code locally, install all four
toolchains and run the following command with the Windows Delphi build
prerequisites available.

```powershell
.\scripts\Build-Delphi.ps1 -TestDiscovery
```

The test uses a temporary Delphi build, an isolated INI file and local
directory junctions. It checks the generated profiles against the manifest,
including installation paths with spaces, saved defaults and repeat scans.
It also verifies the Windows version boundary, missing MSVCRT profiles,
private font loading and IDE font enumeration. Startup tests cover portable
settings, dropped file arguments, console pausing, quoted arguments, a missing
program, exit code reporting and stopping a running program.
It leaves the release executables and your IDE configuration alone.

### Portable mode and console programs

From a writable copy of the IDE, run `devcpp.exe -portable`. Dev-Cpp stores
settings in `config\` and defaults to `Projects\` beside the executable. To open
files by drag and drop, create a Windows shortcut with a target such as
`"D:\My IDE\devcpp.exe" -portable`. Update existing portable shortcuts to use
that target. An explicit `-c "folder"` overrides the configuration directory.
Relative configuration paths resolve from the executable's directory.

Enable **Tools → Environment Options → General → Pause console programs after
return** to keep a console open after the program exits. A separate instance
of `devcpp.exe` hosts the console, displays elapsed time and the exit code,
and waits for a key. **Stop** ends the paused run and its program.

### Export a local Delphi build for GitHub packaging

Phase 10.11.1 uses the configured Delphi IDE on the development PC. Leave the
self-hosted runner and release workflows disabled for this path. The optional
[private transfer](#stage-the-delphi-export-privately) reuses this export.
The [private workflow](#build-all-six-installers-on-github) packages the same
export on six GitHub-hosted Windows runners.

Use x64 PowerShell 7 on Windows, a working Delphi installation with Win32 VCL
support, Git and the project-local YAML parser or its cached, pinned package.
If the parser is missing, prepare it once with
`Import-Module .\scripts\DistributionYaml.psm1` followed by
`Import-DistributionYamlParser -UseArchive`. The export uses offline mode.

Start with a clean `master` checkout. Copy the **full 40-character commit
SHA** from the reviewed merge on `matei-dragu/Dev-Cpp`. Check it against
your checkout before running code. The script checks the local branch, HEAD
and working tree before and after the export. It does not contact GitHub
to decide which commit is approved.

```powershell
$approvedSha = Read-Host 'Approved Dev-Cpp source commit'
.\scripts\Export-DelphiRelease.ps1 -ExpectedCommit $approvedSha
```

[Export-DelphiRelease.ps1](scripts/Export-DelphiRelease.ps1) checks the
Delphi inputs and uses AutoBuild to compile each Win32 Release project once.
It uses fresh output and leaves `build/delphi/Win32/Release` untouched.
It reads back the ZIP, checks the exact file list and uses the installer's
verifier to check both executable versions, x86 headers, linker maps, source
hashes and build receipts. A successful export prints the archive path and
SHA-256 and publishes the following pair under `build/delphi-exports/<sha>/`

- `delphi-win32-<sha>.zip` contains `devcpp` and `Packman`, each with
  `.exe`, `.map` and `.build.json` files under the full commit SHA.
- `delphi-win32-<sha>.zip.sha256` records the archive digest and filename.

Keep both files private. The linker maps support crash diagnostics and can
contain symbol names and local paths. The current installers also include
the maps, so review them before publication. Keep the digest independently
for later transfer verification. A checksum stored alongside a ZIP cannot
authenticate its origin.

An existing export is never replaced. To recheck it against the same clean
source commit without starting Delphi, use

```powershell
.\scripts\Export-DelphiRelease.ps1 -ExpectedCommit $approvedSha -CheckOnly
```

For offline tests, run `./scripts/tests/Test-DelphiRelease.ps1` with the
project YAML parser installed. The tests use a temporary checkout, synthetic
headers and simulated Git and AutoBuild commands. They do not require Delphi.

### Stage the Delphi export privately

Phase 10.11.2 uses [Send-DelphiRelease.ps1](scripts/Send-DelphiRelease.ps1)
to stage the ZIP and its checksum for later packaging. Start in the same
clean `master` checkout with the reviewed commit and the ZIP digest saved
from the export. The following preview runs offline and leaves `Uploaded`
set to `False`.

```powershell
$approvedSha = Read-Host 'Approved Dev-Cpp source commit'
$digest = Read-Host 'SHA-256 recorded when the ZIP was exported'
.\scripts\Send-DelphiRelease.ps1 -ExpectedCommit $approvedSha -ExpectedSha256 $digest
```

Both modes call `Export-DelphiRelease.ps1 -CheckOnly`. They verify the
checkout, archive contents and receipts without starting Delphi. The optional
`-ExpectedSha256` also checks the ZIP against the independently recorded digest.

**Only use `-Upload` when ready to transfer both files.** This requires an
initialized, private `matei-dragu/Dev-Cpp-Build` repository on GitHub.com and
a current GitHub CLI authenticated with permission to create releases there.
The script checks the destination and refuses existing tags, releases and
drafts for `delphi-win32-<full source SHA>`. It never creates a repository.

```powershell
$transfer = .\scripts\Send-DelphiRelease.ps1 -ExpectedCommit $approvedSha -ExpectedSha256 $digest -Upload
$transfer.Draft
```

The upload creates an **unpublished draft** on the private repository's
default branch. The draft name identifies the public source commit. The
script compares both uploaded names, sizes, states and SHA-256 digests with
the local files. Keep the verified draft URL, release ID, both asset IDs,
source commit and original ZIP digest for the import step. This command
does not dispatch packaging or publish a release.

If an upload or verification fails, inspect the private draft before retrying.
The script never replaces or deletes a draft. Keep the staging repository
private and review access to the linker maps. Drafts persist until removed.
The offline Delphi release tests simulate GitHub CLI, including upload
failures, collisions and altered assets.

### Build all six installers on GitHub

Phase 10.11.5 uses one local Delphi export for all six release installers.
One manual dispatch starts the following Windows jobs in parallel, subject
to runner availability. The entire run stays private and publishes no release.

| Compiler | Without bundled fonts | With bundled fonts |
| --- | --- | --- |
| None | `no-compiler-no-fonts` | `no-compiler-fonts` |
| w64devkit | `w64devkit-no-fonts` | `w64devkit-fonts` |
| WinLibs | `winlibs-no-fonts` | `winlibs-fonts` |

**Setup and upgrades.** Copy the reviewed [workflow template](scripts/workflows/release-hybrid.yml)
to `.github/workflows/release-hybrid.yml` on the default branch of the
private `matei-dragu/Dev-Cpp-Build` repository. Keep that branch restricted
to trusted maintainers. Updating this public template leaves the installed
private workflow unchanged until you copy it again.

Only the isolated Linux download job has `contents: write` on the private
repository for access to the unpublished draft. It checks the draft and
both asset IDs, downloads the ZIP and checksum once, verifies their sizes
and digests, and shares just those files for one day. It never checks out
the public source. Packaging and final verification have read-only access.
The workflow needs no personal token, self-hosted runner or Delphi on GitHub.

Export the reviewed `matei-dragu/Dev-Cpp` master commit and stage it using
the commands above. Use the original ZIP digest and the IDs returned by that
transfer. The following command **starts the full private Actions run**
and consumes runner minutes.

```powershell
if (!$transfer.Uploaded -or $transfer.Commit -ne $approvedSha -or $transfer.Sha256 -ne $digest) {
    throw 'Expected the verified transfer for the approved commit and ZIP.'
}
gh workflow run release-hybrid.yml --repo matei-dragu/Dev-Cpp-Build `
    -f "source_sha=$approvedSha" -f "archive_sha256=$digest" `
    -f "release_id=$($transfer.Draft.ReleaseId)" `
    -f "archive_asset_id=$($transfer.Draft.ArchiveAssetId)" `
    -f "checksum_asset_id=$($transfer.Draft.ChecksumAssetId)"
```

Each Windows job and the final verification job check out public `master`
and confirm its HEAD matches the approved SHA before running its scripts.
If `master` advances, review and export its new commit. `DEVCPP_BUILD_SHA`
identifies the public source throughout. `GITHUB_SHA` belongs to the private
workflow repository.

Each Windows job downloads the same input artifact by ID.
[Import-DelphiRelease.ps1](scripts/Import-DelphiRelease.ps1) verifies the ZIP
against the original digest and checksum, checks all six entries and both
build receipts, and restores the files to a fresh `build/delphi/Win32/Release`.
The build rechecks the applications and inspects the packaged payload.
Only pinned NSIS, YAML parser, 7-Zip and compiler downloads are cached.
Both font variants share their compiler cache key. Cache failures allow
normal downloads and every archive still undergoes SHA-256 verification.

**Download the results within one day.** Each successful job saves its
installer and checksum in `nsis-<input artifact ID>-<variant>`. If a job
fails, its siblings can finish, but the workflow produces no release report.
Keep the staging draft unpublished. To retry the full set while the approved
commit is still current, dispatch again with the same five inputs.

After all six jobs succeed, [New-ReleaseManifest.ps1](scripts/New-ReleaseManifest.ps1)
verifies the six separate artifacts from that input ID, rejects duplicate
contents and checks every SHA-256 record. Download
`release-manifest-<input artifact ID>-<attempt>` for `release-manifest.json`
and `SHA256SUMS.txt`. Together the six kits and report contain 14 files.
The separate Delphi input artifact stays private. The installers themselves
contain linker maps. Review them before sharing.

For offline testing with the project YAML parser installed, run
`./scripts/tests/Test-DelphiRelease.ps1` and `./scripts/tests/Test-ReleaseManifest.ps1`
in x64 PowerShell 7 on Windows. They simulate the transfer and packaging,
check the workflow permissions and matrix, and verify plain-text samples
without invoking Delphi, NSIS or GitHub.

### Compare WinLibs release build times

Phase 10.11.6 adds an optional `winlibs_rounds` choice to the private
[hybrid workflow](scripts/workflows/release-hybrid.yml). Leave it at
`0` for the normal six-kit build. After deploying the reviewed template,
use the same five inputs and append `-f winlibs_rounds=1` for a smoke test
or `-f winlibs_rounds=3` for paired medians. These options run the
comparison alone and consume Windows runner minutes.

| Mode | WinLibs inputs | ZIP inspection |
| --- | --- | --- |
| `baseline` | Restore the usual compiler download cache, fetch on a miss and stage each kit | Sequential |
| `direct` | Download the pinned ZIPs and stage each kit | Sequential |
| `parallel` | Download the pinned ZIPs and stage each kit | Concurrent x86 and x64 |
| `prepared` | Share one verified set of compiler inputs across both kits and all rounds | Concurrent x86 and x64 |

One Windows job stages the pinned downloads and prepares the compiler
inputs. Only the prepared trials fetch that artifact by ID and check its
SHA-256 against the producer's separate job output. They also check the
source commit, toolchain pins and inventory. Both ZIPs must pass their
hash checks before extraction. Copies between architectures wait for
both workers. Every trial imports the same Delphi export, builds with
release compression and runs the usual payload, compiler, debugger and
profiler checks.

Each round uses eight Windows jobs across the two font variants. Including
preparation, the smoke test uses nine Windows jobs and three rounds use 25.
The comparison reads existing caches without updating them. Each installer
and checksum is saved in a separate private `trial-` artifact for one day.
The comparison creates no release manifest and publishes nothing.

The Actions summary shows elapsed time through the last trial, total
Windows job time and per-kit timings through upload. The prepared path
includes the full one-time preparation cost in each comparison. Three
rounds with consistent baseline cache results are required for a verdict.
Both kits must have a median below 60 seconds, beat their baseline medians
and improve the median paired difference. Check the full six-kit workflow
for regressions before adopting a faster mode.

### Compare streamed WinLibs staging

Phase 10.11.8 adds two choices to the same private workflow. Use the five
approved Delphi export inputs and append `-f winlibs_rounds=stream-1` for
a smoke test or `-f winlibs_rounds=stream-3` for a scored comparison.
The default `0` still builds all six release kits with normal staging.

Each round runs these three modes with and without fonts. Six Windows
jobs can run concurrently. The smoke test uses six Windows jobs and the
three-round comparison uses 18. All start directly after the private
Delphi transfer. There is no shared compiler preparation job.

| Mode | Checkout and compiler downloads | Compiler inventory |
| --- | --- | --- |
| `baseline` | Full checkout and the usual compiler cache | Expand and hash both compiler trees |
| `stream` | Same checkout and cache as baseline | Hash files from both pinned ZIPs in parallel |
| `combined` | Sparse checkout including all Delphi receipt sources, parallel ZIP downloads during Delphi import | Same streamed inventory |

Both streamed modes check the archive pins and 7-Zip listings, then write
the x86 C build inputs for the embedded DLLs and the three generated
runtime and GCC files. The full file list, sizes and SHA-256 hashes still
drive repair and uninstall. Each job uses release compression, expands
the packaged ZIPs and verifies the entire installed compiler tree before
and after the x86 and x64 compiler, debugger and profiler tests.

The summary splits each job into setup, build and inspection, and upload
and cleanup. The build log also records ZIP inventory time. Scoring uses
the full job duration and the same paired improvement and strict 60-second
limits for both kits. Mixed compiler cache hits and misses across baseline
and stream jobs suppress scoring. Combined jobs always download directly.
Trial artifacts remain private for one day. No trial writes caches,
creates a release manifest or publishes a release.

Run `./scripts/Test-BuildMode.ps1 -CheckWorkflow` with the local parser
installed to exercise the offline workflow, synthetic ZIP and timing fixtures.

### Prepare a Delphi runner offline

Phase 10.11.0 checks a dedicated Windows machine **before registration**.
Skip this section when using the [local export](#export-a-local-delphi-build-for-github-packaging).
Keep `DEVCPP_RELEASE_READINESS` and `DEVCPP_RELEASE_DELPHI` unset for now.
GitHub [recommends private repositories for self-hosted runners](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/add-runners).
The existing self-hosted workflows still require `matei-dragu/Dev-Cpp`
and use its workflow commit as the source commit. Do not register the
machine with the public fork. The private hybrid workflow above runs on
GitHub-hosted Windows.

1. Prepare an isolated Windows 11 x64 VM or dedicated machine. Use a separate
   build account with its own profile, no personal credentials and no release
   write token. Install Git for Windows and x64 PowerShell 7. Keep Microsoft
   Defender and real-time protection enabled.
2. Configure Delphi 13 and its Win32 VCL tools under that account. Complete
   activation and first-launch prompts. Set `BDS` and `BDSCOMMONDIR` in the
   account environment if automatic discovery selects the wrong installation.
3. Use a fresh, short checkout path such as `C:\src\Dev-Cpp`. Verify that
   the code is from the reviewed `master` commit before running any scripts.
   Leave existing development checkouts and their `build` directories intact.
4. Optionally unpack the official Windows x64 Actions runner in a separate
   directory such as `C:\actions-runner`. Verify the download independently.
   Leave the runner unconfigured. Omit `-RunnerRoot` to check the host first.

From the fresh checkout, run as the intended build account. Supply the full
40-character SHA from the reviewed source commit.

```powershell
$approvedSha = Read-Host 'Approved Dev-Cpp source commit'
pwsh -NoProfile -File .\scripts\Test-DelphiRunner.ps1 -ExpectedCommit $approvedSha -RunnerRoot C:\actions-runner
```

The [runner diagnostic](scripts/Test-DelphiRunner.ps1) checks Git status,
the absence of previous build output, profile directories and
[Defender status](https://learn.microsoft.com/en-us/powershell/module/defender/get-mpcomputerstatus).
It checks the optional runner layout and looks for previous registration
without opening credentials. It then runs the same Delphi input checks
described below. Use `-BdsRoot` and `-BdsCommonDir` for diagnosis only.
Repeat without overrides to confirm discovery in the runner account.

On failure, correct the reported prerequisite and repeat. Use a new directory
if earlier runner state is detected. A pass leaves the machine unregistered.
Isolation, licensing and unattended AutoBuild still need independent
verification. The planned runner label is `devcpp-delphi`.

To test the diagnostic without a runner or Delphi installation, run
`./scripts/tests/Test-ReleaseReadinessFixtures.ps1` on Windows with the
project YAML parser available. It uses temporary files and simulated Git
and Defender responses. The same fixtures run as part of
`./scripts/Test-BuildMode.ps1 -CheckWorkflow`.

### Delphi release readiness

[Delphi release readiness](.github/workflows/release-readiness.yml) is a
manual, opt-in check for a dedicated Windows x64 machine. The existing
pull request and push workflows continue to use GitHub-hosted runners.

The check requires x64 PowerShell 7 on Windows 10 or later. It looks for
nonempty `bds.exe`, `dcc32.exe` and `brcc32.exe` files, reads both Delphi
project definitions, checks the VCL style headers and verifies the resource
scripts and their referenced assets. It uses the same Delphi discovery as
AutoBuild. Set `BDS` and `BDSCOMMONDIR` in the runner account to choose a
specific installation, or pass `-BdsRoot` and `-BdsCommonDir` locally.

The check leaves generated resources alone and runs without GetIt, NSIS,
compiler downloads or a previous build. It does not launch Delphi, verify
activation, compile either application, create installers or publish artifacts.
Packaging dependencies are checked separately by the Windows build.

#### Before enabling the workflow

Keep both workflows disabled during [offline runner preparation](#prepare-a-delphi-runner-offline).
Restrict runner access to trusted release workflows outside the workflow
itself. Labels route jobs and cannot prevent another workflow from targeting
the same machine. Follow GitHub's [runner isolation guidance](https://docs.github.com/en/actions/reference/security/secure-use#hardening-for-self-hosted-runners).
Keep personal machines and general-purpose runners out of this workflow.

The existing job expects a `devcpp-delphi` Windows x64 runner and the
[`delphi-release` environment](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments#deployment-branches-and-tags)
restricted to `master`. It requires a manual dispatch on protected `master`
in `matei-dragu/Dev-Cpp` with the **repository** variable
`DEVCPP_RELEASE_READINESS` set to `true`. The job checks out the dispatched
commit with read-only access. A skipped job gives no readiness result.

### Build both Delphi applications on GitHub

[Delphi release build](.github/workflows/release-delphi.yml) is a separate
manual workflow. Enabling readiness alone leaves compilation disabled.
Keep `DEVCPP_RELEASE_DELPHI` unset until the [runner isolation and environment
controls](#before-enabling-the-workflow) cover this workflow on protected
`master` as well. The runner account needs a working, activated Delphi IDE
that can run AutoBuild without interactive prompts.

1. Run **Delphi release readiness** on the dedicated runner and check that it
   passed. The two workflows share a concurrency group.
2. Set the **repository** Actions variable `DEVCPP_RELEASE_DELPHI` to `true`
   in `matei-dragu/Dev-Cpp`. Select **Actions → Delphi release build → Run
   workflow** and choose `master`. Leave both options unchecked for a
   compile-only run.
3. Check the run summary for the full commit, product versions, executable
   sizes and SHA-256 hashes of `devcpp.exe` and `Packman.exe`.

The job requires a clean checkout of the dispatched commit with no previous
`build/` directory. It repeats the readiness check, downloads the pinned
YAML parser and verifies its SHA-256 before use. One invocation of
`Build-Delphi.ps1 -Project All` compiles both Win32 Release projects.
Development versions include the short commit ID.

Before reporting success the job checks the checkout again and applies the
installer's existing verification to both outputs. It checks Win32 x86
headers, version fields, linker maps, the shared source hash and both file
hashes in each build receipt. By default, the outputs stay in
`build/delphi/Win32/Release/` on the Delphi runner.

#### Optional parallel NSIS builds

Select `build_installers` in the same manual workflow to build all six
available NSIS kits from one verified Delphi build.

**Artifact visibility** — Enabling this option shares both applications'
`.exe`, `.map` and `.build.json` files, the installers and the verification
report as Actions artifacts with one-day retention.
[Signed-in GitHub users with read access](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/download-workflow-artifacts)
can download them from this public repository. Linker maps can reveal
symbol names and paths. Leave the option off if these files must stay private.

After compilation succeeds, six GitHub-hosted Windows jobs run in parallel.
Each builds one kit with or without fonts for the compiler-free, w64devkit
or WinLibs distribution. Each job checks out the dispatched commit, downloads
the artifact by ID from the same run and requires a matching digest.
`Build-Installer.ps1` rechecks the applications against that checkout,
uses release compression and inspects the extracted payload. Compiler kits
also run the toolchain tests. A failed kit leaves the other jobs running.

#### Download and verify installers

Each successful packaging job uploads its installer and matching `.sha256`
file as `nsis-<Delphi artifact ID>-<variant>`. Individual kits can appear
before the full set passes. Wait for the final verification job to succeed
before using them as a release set.

The final job downloads the six artifacts from the same Delphi build into
separate directories. It checks the filenames against the dispatched commit's
release metadata, recomputes SHA-256 for every installer and rejects missing,
extra, empty, duplicate or mismatched files. It reports versions, file sizes
and hashes in the run summary. The `release-manifest-<commit>-<attempt>`
artifact contains two files.

- `release-manifest.json` records the full commit, product and Packman
  versions, Delphi artifact ID and each kit's variant, artifact name,
  filename, byte count and SHA-256.
- `SHA256SUMS.txt` lists the six installer hashes. To check the downloads,
  extract all six installers and this file into the same directory and run
  `sha256sum --check SHA256SUMS.txt` in Git Bash.

#### Optional draft GitHub Release

In **Delphi release build**, select both `build_installers` and
`create_draft` to prepare a release for manual review. Selecting only
`create_draft` skips the build. Leave it off to keep the run read-only.

Only the draft job gets `contents: write`. It runs on a GitHub-hosted
Ubuntu runner and performs the same checks as the read-only verification
job. Both paths check out only the scripts and release metadata for this
final job. A run collects and hashes the six installers once. The draft step
reuses those files and checks the manifest digest before contacting GitHub.

The workflow checks for an existing tag, draft or published release named
`v<version>`. If the name is free, it requests generated notes and creates
an [unpublished release](https://cli.github.com/manual/gh_release_create)
targeting the dispatched commit. Development, alpha, beta and RC versions
are marked as prereleases. The draft includes exactly 14 assets, comprising
six installers, six individual checksums, `SHA256SUMS.txt` and
`release-manifest.json`. The one-day Actions retention applies separately
from the draft. The raw Delphi outputs are excluded from the release assets.

Open the draft link in the run summary after all 14 uploaded names, sizes
and SHA-256 digests pass verification. Review the notes and assets before
publishing manually. If uploading or checking the assets fails, inspect
**Releases** for a partial draft. The workflow leaves existing releases,
drafts and tags untouched, so resolve any collision before retrying.

To exercise the workflow offline, run `./scripts/tests/Test-DelphiRelease.ps1`
and `./scripts/tests/Test-ReleaseManifest.ps1` with the same prerequisites
as the readiness fixtures. These tests use temporary files for the Delphi
handoff, plain text for installer contents and a stand-in for the GitHub
CLI to test the draft step. Both run under
`./scripts/Test-BuildMode.ps1 -CheckWorkflow`.

### GitHub Actions validation modes

The [Windows build](.github/workflows/build.yml) selects a validation mode once
for the entire run. The core Windows job always validates metadata and tests
w64devkit on x86 and x64.

| Mode | Pull request changes | Compiler and installer coverage |
|---|---|---|
| Quick | Ordinary IDE source and documentation under `Source/`, root `README.md`, `SECURITY.md` or `.gitignore` | Two w64devkit targets. The other jobs report the selection and skip compiler downloads and tests. No staging or installer tests. |
| Fast | Compiler discovery, compiler and project settings, execution, debugging or profiling units | All 8 targets before and after staging. No installer tests. |
| Full | Workflows, scripts, portable and console startup, installer inputs, fonts, Windows requirements, version files or unrecognized paths | All Fast checks plus all six NSIS installer kits. |

The [selection rules](scripts/Get-BuildMode.ps1) use the most comprehensive
mode required by any changed path, including both sides of a rename. Pushes
to `master` and PRs with an empty or unavailable diff always use Full.

As of Phase 10.10.0, Full validation runs up to ten Windows jobs in parallel
on pull requests and pushes to `master`. The core job tests both compiler-free kits
and runs the shared header, branding and upgrade checks once. Three jobs
test the additional compiler distributions. Each w64devkit kit gets one
installer job. Each WinLibs kit gets two parallel jobs for clean installation
and upgrade/repair. Manual Full runs default to eight Windows jobs by
combining both scenarios per kit.

Each bundled installer runner checks out the repository's top-level files
and the directories containing scripts, installer metadata, fonts and assets.
It uses test fixtures for the IDE, so it can skip the Delphi source tree.
The runner verifies its downloads and stages the selected compiler.
Before NSIS runs, the test compares the staged file names with the verified
manifest in memory without hashing the files again. Release builds reuse
the compressed ZIP entries for WinLibs and the pinned 7z archive for
w64devkit. Fast packaging groups compiler files by directory in
nonrecursive NSIS commands. The uninstaller removes
only the individual files listed in the manifest. The job summary
reports staging, packaging and installer test times separately.
Separate runners keep tests from overwriting each other's registry entries,
settings and shortcuts.

Full validation uses release compression across all six disposable kits.
To reproduce the automatic configuration on a manual Full run, enable
`split_winlibs` and leave `fast_packaging` off. The optional `fast_packaging`
input selects `-FastPackaging` for all six kits, with zlib as the fallback
when an uncompressed kit would exceed the size budget. Both policies run
the same checks.
Each installer job reports the selected kit's compression mode, size in bytes
and NSIS compile time separately from the total test duration.

The **Installer packaging** table in the job summary and log times shared test
fixtures, preparation of the selected kit's NSIS inputs, compilation, and
installer size and version checks. Input preparation includes the compiler
file list, repair index and scanner for bundled kits. The table excludes
the companion installer. A failed operation shows its elapsed time and later
operations are omitted. Payload staging and the live installer lifecycle
have separate timings. The installer test duration already includes packaging
and the lifecycle, so avoid adding those times to it.

The four required check names stay the same. The three compiler checks report
their results individually. `Windows x64` is the final check for mode selection,
the core build, the compiler jobs and the installer matrix. Only Quick and Fast
expect the installer matrix to be skipped. A failed or cancelled job blocks
the check from passing.

For a manual run, choose **Actions → Windows build → Run workflow** and
select `full` (default), `fast` or `quick`. Each job summary shows the selected
mode. Selection is path-based, so use a manual Fast run for compiler changes
inside a general-purpose file such as `Source/main.pas`.

#### Compare w64devkit solid LZMA with 7z reuse

Phase 10.9.3 adds a manual **Benchmark w64devkit packaging** workflow.
The default one-round smoke test runs four trials on one Windows runner.
Select three rounds for paired medians, or run the following after the
workflow is on `master`.

```powershell
gh workflow run benchmark-w64devkit.yml --repo matei-dragu/Dev-Cpp --ref master -f rounds=3
```

Each round compares the grouped solid LZMA fallback with a disposable
package that stores the pinned `.7z.exe` unchanged and uses non-solid zlib
for the other files. Both font variants share the verified compiler stage
and use stand-ins for Dev-C++ and Packman. Round two reverses both the
variant and packaging order.

The benchmark checks the download's SHA-256 on each reuse trial. After
extracting the NSIS output, it checks the embedded archive against the
same pin and expands it with the pinned 7-Zip reader. Both paths verify
the IDE assets, uninstaller and complete compiler manifest. The default
packaging comparison never launches the self-extractor or setup and uploads
no packages. Use the [lifecycle comparison](#compare-w64devkit-installer-lifecycles)
to measure the native release path.

The summary reports each kit separately. Packaging includes preparing
NSIS inputs, compilation and installer size and version checks. Shared
staging, extraction, verification and cleanup are timed separately.
For each kit the three-round targets are median reuse packaging below
60 seconds and median paired size growth of at most 5%.

To check the comparison offline with PowerShell 7, the local YAML parser
and the cached 7-Zip reader, run
`.\scripts\tests\Test-W64devkitArchiveBenchmark.ps1`. By default it uses a tiny
7z archive with a text prefix and invokes neither NSIS nor a compiler.

#### Native w64devkit 7z restoration

As of Phase 10.9.9, `Build-Installer.ps1` and `Test-Installer.ps1` default
to `w64devkit-7z` for `w64devkit-no-fonts` and `w64devkit-fonts`.
This covers GitHub release builds and automatic Full validation.
Pass `-W64devkitArchive:$false` to either script for grouped solid LZMA.
The optional `-FastPackaging` mode uses grouped files. Explicit
`-W64devkitArchive` requires a w64devkit kit without `-FastPackaging`.

For offline native packaging, keep the pinned w64devkit archive in
`build/downloads/w64devkit/` and the x64 7-Zip distribution in
`build/downloads/7zip/`. Missing or invalid cached inputs fail offline
verification. The build never switches compression modes automatically
to recover from an archive error.

The build matches archive members and sizes against the staged manifest
and records their stream order in the private scanner. NSIS stores the
upstream archive unchanged as `w64devkit.7z` and uses non-solid zlib for
the remaining files. Setup shows the bundled 7-Zip license alongside the
project license. The reader runs from temporary setup storage, works
offline and leaves no installed helper. Setup never runs the upstream
self-extractor.

The [native scanner](installer/W64devkitArchive.h) verifies and locks
the archive, `7z.exe` and `7z.dll` before requesting missing and damaged
members. It writes only paths from the authenticated repair index, checks
each file's length and SHA-256, and removes partial writes on error.
NSIS keeps its existing backups, final verification and exact uninstall
list. Repairing a single member can still require decoding its solid block.

With w64devkit staged, run the offline native fixtures with PowerShell 7.
Add `-Preprocess` when the pinned NSIS tools are available to check macro
expansion with `/SAFEPPO`. Neither test generates an installer.

```powershell
.\scripts\tests\Test-W64devkitArchiveBenchmark.ps1 -Native -Preprocess
```

#### Compare w64devkit installer lifecycles

Phase 10.9.6 adds an opt-in mode to **Benchmark w64devkit packaging**.
Start with one smoke round after the workflow reaches `master`.

```powershell
gh workflow run benchmark-w64devkit.yml --repo matei-dragu/Dev-Cpp --ref master -f rounds=1 -f compare_native_archive=true
```

This schedules two independent Windows jobs in parallel, one per font
variant. Each job compares solid LZMA and native 7z on the same runner
using release compression, the staged compiler and disposable stand-ins for
Dev-C++ and Packman. Both methods run setup, test the x86 and x64 compiler
targets, reject a downgrade, uninstall, upgrade a compiler-free kit and
check the compiler files against the SHA-256 manifest. A locked file
interrupts repair to test rollback. The retry must repair missing and
damaged files, leave healthy files alone and preserve user data through
uninstall. The workflow uploads no installers.

Use `-f rounds=3` for a decision. Each job reverses the order in round two
and reports the per-method medians and the median of paired differences
(native 7z minus solid LZMA). Check both job summaries. For each kit, the
target is median native packaging under 60 seconds and median paired size
growth of at most 5%. Packaging includes NSIS input preparation, compilation
and size and version verification. Review slower setup, upgrade, repair
or removal times separately before changing any release defaults.

Run `.\scripts\tests\Test-W64devkitLifecycle.ps1` for offline schedule,
timing and interrupted-repair fixtures without building or running setup.

#### Compare WinLibs installer times

Use these manual Full configurations on the same commit. The packaging
input affects all six kits. The layout input affects only WinLibs.

| Configuration | `split_winlibs` | `fast_packaging` |
|---|---|---|
| Automatic PR and push settings | On | Off |
| Combined release compression (manual default) | Off | Off |
| Split uncompressed tests (previous PR settings) | On | On |

For each WinLibs kit, `CleanInstall` tests the installed compiler, downgrade
rejection and removal.
`UpgradeRepair` starts from the compiler-free kit and tests upgrade, repair,
file ownership and removal. Splitting adds two Windows jobs that repeat
preparation and packaging, trading more runner time for a shorter wait.
Quick and Fast skip installer tests and ignore both options.

Run three rounds, rotating the order and letting each run finish before
starting the next. Check cache hits and the actual packaging modes. Compare
median workflow time, the slowest WinLibs installer job in each run and the
sum of Windows job durations. Compare the two split configurations to
measure packaging changes and the two release configurations to measure
the effect of splitting.

#### Compare WinLibs installer lifecycles with release compression

Under **Actions → Benchmark WinLibs packaging → Run workflow**, select
**Run both readers and both WinLibs kits through live installer tests with
release compression** alone. Start with one round for a smoke test, or run
three rounds for paired medians.

```powershell
gh workflow run benchmark-winlibs.yml --repo matei-dragu/Dev-Cpp --ref master -f rounds=3 -f compare_lifecycle=true
```

This opt-in job runs setup and uninstall on one disposable GitHub-hosted
Windows runner. It pins both readers to the original grouped zlib baseline
and uses test fixtures for Dev-C++ and Packman. It never publishes or
uploads installers. Normal PR, push and release settings stay unchanged.

Each round runs four full trials. Rounds 1 and 3 start without fonts and
then add fonts, using PowerShell followed by Resource for each kit. Round 2
reverses both orders. Each trial rechecks the shared compiler stage, builds
fresh companion and bundle installers and validates the bundle with one
reader. Both readers check the product name, both version strings and both
numeric versions. The compiler-free companion keeps the default reader.

The full suite checks clean installation, compiler operation, downgrade
rejection, upgrade, repair, file ownership and removal. A failed check
stops the job. Compare the paired **Resource minus PowerShell** times for
each kit. **Check + clean setup** adds the size and version check to the
first setup execution, so it can reveal work that moved to installation.
**Verified trial** includes both builds, the full lifecycle and cleanup.
Shared downloads and initial staging run once outside the trial timers.

#### Compare WinLibs release zlib with compressed ZIP reuse

For Phase 10.8.7, select only **Compare release zlib with compressed ZIP reuse**
under **Actions → Benchmark WinLibs packaging → Run workflow**. Start with one
round to check both variants. Choose three rounds for paired medians.

```powershell
gh workflow run benchmark-winlibs.yml --repo matei-dragu/Dev-Cpp --ref master -f rounds=1 -f compare_archive_reuse=true
```

Each round compares the grouped zlib baseline with ZIP reuse for
WinLibs without fonts and with fonts on one hosted Windows runner. Round two
reverses both orders. All four trials use disposable IDE fixtures and share
the verified compiler stage. The job never launches or uploads the outputs.

For each reuse trial, the benchmark checks the pinned x86 and x64 ZIPs
offline and removes duplicate entries from private copies by staged SHA-256.
NSIS stores the two ZIPs without recompressing them. The copy map, runtime
marker, GCC `specs` files and IDE assets use normal release compression.
After 7-Zip extracts the output, PowerShell verifies the ZIPs and copy map,
expands the retained entries and restores duplicates as independent files.
Both paths require the same full compiler manifest and IDE payload checks.
This packaging benchmark uses PowerShell to reconstruct the compiler tree.
It does not exercise the native setup path described below.

The job summary reports each kit separately. Packaging includes preparing
the inputs, compiling with NSIS and checking the output size and version.
Extraction includes reconstruction. The verified trial also includes hash
checks and cleanup. The summary reports NSIS peak memory per trial and
the PowerShell process's peak working set across the entire run.
The three-round targets are median packaging below 60 seconds and median
paired size growth of at most 5%. These targets exclude shared staging and
apply to each kit independently.

#### Native WinLibs ZIP restoration

As of Phase 10.10.3, `Build-Installer.ps1` and `Test-Installer.ps1` default
to `winlibs-zip-parallel` for both WinLibs kits, including GitHub release
builds and automatic Full validation. Fresh installs and upgrades from a
compiler-free kit extract the x86 and x64 ZIPs concurrently into separate
directories. Each reader has its own buffer and SHA-256 state. Both finish
before setup copies duplicates or rolls back a failure. Selective repairs
of an existing bundle stay sequential.

Both scripts support two explicit fallbacks. Use `-WinLibsParallelRestore:$false`
to read the same ZIPs sequentially (`winlibs-zip`), or `-WinLibsArchive:$false`
to package grouped files with zlib. Missing or invalid ZIP inputs fail
verification. Setup never switches modes on a verification failure.

The optional `-FastPackaging` mode uses grouped files. Explicit
`-WinLibsArchive` requires a WinLibs kit without `-FastPackaging`.
Enabling `-WinLibsParallelRestore` requires native WinLibs ZIP packaging.

The build removes duplicates from temporary ZIP copies and stores the
remaining compressed entries directly in setup. It builds a private x86
[ZIP reader](installer/WinLibsArchive.c) with the staged compiler and
packages its runtime dependencies from the same verified stage. Setup
checks the DLLs against SHA-256 hashes compiled into the repair scanner
before loading them. These temporary copies stay in the NSIS plug-in
directory. Setup requires no network access or external archive tool.

An intact installation skips ZIP extraction. For a new installation or
repair, the reader verifies the index, ZIPs and copy map, then writes only
requested files. This includes the runtime marker and both GCC `specs` files.
Each restored duplicate gets its own copy. NSIS retains the same ownership
checks, backups, verification, rollback and exact uninstall list.

Release inspection independently reconstructs the tree from the private
files extracted by 7-Zip, then runs the existing manifest and compiler
checks. To test the native reader offline with PowerShell 7, the local YAML
parser and the `winlibs-no-fonts` stage available, run

```powershell
.\scripts\tests\Test-WinLibsArchiveBenchmark.ps1 -Native
```

The fixture builds temporary x86 DLLs and test hosts under `build/`.
It uses synthetic ZIPs and text payloads to test both variants, including
failure cleanup, simulated NSIS rollback and selective repair. It does
not run NSIS, install software or change the staged toolchain.

#### Compare native ZIP and zlib installer lifecycles

Phase 10.9.1 adds `compare_native_archive` to **Benchmark WinLibs packaging**.
Select it alone. Start with one round to check that all four trials pass.

```powershell
gh workflow run benchmark-winlibs.yml --repo matei-dragu/Dev-Cpp --ref master -f rounds=1 -f compare_native_archive=true
```

One disposable Windows runner tests the two WinLibs kits, first without
fonts and then with fonts. Each kit gets a fresh grouped zlib build and
a fresh native ZIP build with the original sequential reader. Both use
the default version reader and stand-ins for the Delphi applications.
Each trial runs the full clean install, compiler, downgrade, upgrade,
repair, ownership and uninstall checks. A failed check stops the comparison.
The job uploads no installers.

Use `rounds=3` for twelve trials. Round two reverses both the kit order
and the packaging order. The summary reports each kit separately, including
the median of the three native ZIP minus zlib differences for each metric.
One round gives a smoke test without a performance verdict.

The targets for each kit are median native packaging **under 60 seconds**
and median paired installer size growth **at most 5%**. Packaging includes
preparing NSIS inputs, compiling and checking the output size and version.
The verified trial also includes rechecking the stage, preparing fixtures,
building the companion installer, running the lifecycle and cleaning up.
Initial staging and downloads are shared. The report flags slower clean
installs, upgrades and repairs for review even when both targets are met.
The comparison leaves PR, push and release settings unchanged.

#### Compare sequential and parallel WinLibs ZIP restoration

Select `compare_parallel_restore` alone in **Benchmark WinLibs packaging**.
The benchmark explicitly selects the sequential reader for the baseline
and the parallel reader for the comparison, regardless of the kit default.

For a local check with staged WinLibs x86 tools, run the synthetic archive
fixtures in both modes. Neither command generates an installer.

```powershell
./scripts/tests/Test-WinLibsArchiveBenchmark.ps1 -Native
./scripts/tests/Test-WinLibsArchiveBenchmark.ps1 -Native -ParallelRestore:$false
```

Use this manual GitHub Actions command for a four-trial smoke test.

```powershell
gh workflow run benchmark-winlibs.yml --repo matei-dragu/Dev-Cpp --ref master -f rounds=1 -f compare_parallel_restore=true
```

Use `rounds=3` for twelve trials on one Windows runner. Both modes build
fresh native ZIP installers with the default version reader and disposable
IDE fixtures. Each trial runs the full lifecycle. Round two reverses both
kit and reader order. The summary reports the median of the three paired
differences (parallel minus sequential) separately for each font variant.

Look for a decrease in both clean setup time and the clean scenario total
for both kits. The latter includes setup, compiler tests, downgrade rejection,
removal and their verification steps. Review upgrade, repair and total trial
times for regressions. The **under 60 seconds** goal applies to each complete
CI clean-install job. Measure it separately since these trials share checkout,
downloads and initial staging.

#### Compare complete WinLibs clean-install jobs

Phase 10.10.4 adds `compare_prepared_inputs` to **Benchmark WinLibs packaging**.
Select it alone. One round runs a smoke test. Three rounds compare full
staging with reuse for each font variant on fresh Windows runners.

```powershell
gh workflow run benchmark-winlibs.yml --repo matei-dragu/Dev-Cpp --ref master -f rounds=1 -f compare_prepared_inputs=true
```

One preparation job verifies the pinned ZIPs, stages the compiler and builds
the native packaging inputs once. It caches the deduplicated ZIPs, copy map,
GCC specs, runtime files, reader, scanner, repair index, generated NSIS includes
and original manifest. The cache key includes the run, attempt and commit.
Each reuse job checks the ZIP against the SHA-256 from the preparation job's
separate output before opening it. A mismatch fails the job. A miss runs
normal staging and suppresses the performance verdict. No installers are
uploaded. The cache uses repository cache space and is separate from the
download caches used by PR, push and release workflows.

Both paths build fresh installers with release compression and stand-ins
for the Delphi applications. Each clean job checks installation, both compiler
targets, the installed inventory before and after testing, downgrade rejection
and uninstall. Two additional jobs exercise upgrade, repair and ownership
with the prepared inputs. Including preparation, one round uses seven Windows
jobs and three rounds use fifteen. A Linux job reads the completed job times.

The report includes checkout, cache transfer, staging or input verification,
packaging, testing and cleanup. It excludes queue time and lists shared
preparation separately. Each kit must have a negative median paired difference
(reuse minus staging) and a median reuse job **under 60 seconds**. Account
for the preparation job when evaluating total workflow time. A shorter clean
job alone does not establish a faster release.

To check the workflow, report and synthetic package inputs without building
installers, use PowerShell 7 with the project YAML parser available.

```powershell
./scripts/Test-BuildMode.ps1 -CheckWorkflow
```

#### Profile WinLibs packaging on GitHub Actions

Under **Actions → Benchmark WinLibs packaging → Run workflow**, choose one
round for a smoke test or three rounds for a comparison. Leave
`compare_lifecycle`, `compare_archive_reuse`, `compare_native_archive`,
`compare_parallel_restore` and `compare_prepared_inputs` off for these measurements. They use
uncompressed test packaging and stop if the verified inputs exceed the
NSIS size budget. Choose one comparison at a time, or combine **both font
variants** with **PE version resource reads** to test both readers on both kits.
Ordinary PRs, pushes and release builds keep their existing settings.

By default, each font variant runs on a separate Windows runner. Each round
compares **Grouped** (one NSIS `File` command per directory) with **Recursive**
(one `File /r` for the verified WinLibs tree). The strategies alternate which
runs first. Both use the production WinLibs uninstall include, as does the
font comparison.

Enable **Compare both font variants on one runner** alone to measure the
effect of bundling fonts with Grouped packaging. You can also dispatch it from the CLI.

```powershell
gh workflow run benchmark-winlibs.yml --ref master -f rounds=3 -f compare_fonts=true
```

This runs six builds on one Windows runner over three rounds. Both variants
share the verified WinLibs compiler stage and use separate asset directories.
The no-fonts kit runs first in rounds 1 and 3, and second in round 2. The
summary shows each variant's median and the paired differences in seconds.
Each difference is the time with fonts minus the time without fonts in
that round. The median of these differences accounts for changes in runner
speed between rounds. The under-15-second target is evaluated per variant.

To measure how NSIS processes the uninstall list, leave the font comparison
off and select **Compare the uninstall macro and a direct include on one
runner without fonts**.

```powershell
gh workflow run benchmark-winlibs.yml --ref master -f rounds=3 -f compare_uninstall=true
```

This runs three alternating pairs on one Windows runner. Both strategies
install the same verified `winlibs-no-fonts` files grouped by directory.
For this comparison only, **Grouped** restores the previous baseline by
placing the removal commands back inside the NSIS macro. **DirectInclude**
uses the production `!include` directive to read the same commands from
`installer/WinLibsUninstall.nsh` when NSIS expands the macro.
The locked-file check and directory cleanup stay in place.

Paired differences are **DirectInclude minus Grouped**. A negative value
means the include was faster. Compare **Compile** and **Verified iteration**
alongside **Delete**. Reading the include falls inside **Delete**, while
defining the macro contributes to **Other**. **Prepare inputs** includes
generating and checking the list for both strategies and restoring the inline
commands for the baseline. It counts toward the verified iteration and is
excluded from compilation time.

To compare NSIS output buffers, enable **Compare 4, 16, 32 and 64 MiB NSIS
output buffers on one runner without fonts** or run the following command.

```powershell
gh workflow run benchmark-winlibs.yml --repo matei-dragu/Dev-Cpp --ref master -f rounds=3 -f compare_buffers=true
```

Each round builds `winlibs-no-fonts` four times with DirectInclude. Three
rounds rotate the order across 12 builds on one Windows runner. Each disposable
script sets `FileBufSize` after the last section and before the final timing
marker so the earlier `File` commands keep their usual settings. The workflow
rejects differences in installer size.

The summary compares each candidate with 32 MiB in the same round. Negative
differences mean less time. Check **After script**, **Growth** and the
compiler's peak working set alongside the total timings. After three rounds,
a candidate qualifies for follow-up on both kits if its median paired compile
time drops by at least 0.5 seconds and its median paired verified iteration
time does not increase. A single round only checks that the benchmark works.

To isolate the cost of reading Windows version information, enable **Compare
PowerShell and direct .NET version reads on fresh builds without fonts**.

```powershell
gh workflow run benchmark-winlibs.yml --repo matei-dragu/Dev-Cpp --ref master -f rounds=3 -f compare_version_readers=true
```

Three rounds produce six fresh `winlibs-no-fonts` builds on one Windows
runner. Both readers use DirectInclude and a fixed 32 MiB output buffer.
PowerShell goes first in rounds 1 and 3. Direct goes first in round 2.
Each trial reads version information once, after checking the installer size
and before extraction. The comparison rejects differences in installer size.

- **PowerShell** repeats `Get-Item` and reads the file's `.VersionInfo` property.
- **Direct** reuses the absolute path from the size check and calls
  `[System.Diagnostics.FileVersionInfo]::GetVersionInfo()`. Its extra lookup
  time is zero. PowerShell's property can call this same .NET method.

The report separates **Lookup**, **Read** and **Compare** in seconds. Both
readers check the product name, file and product version strings and both
numeric versions. The existing **Version check** timer includes these steps
and call overhead. Paired differences are **Direct minus PowerShell** within
each round. Compare the median difference in **Version check** with **Exit
to extraction** and **Verified iteration** to see whether any savings carry
through the full build. A slow read alone cannot identify the cause of a wait.

To see whether the delay is concentrated in the first read, select **Compare
first and repeated version reads on the same file for each reader**. Leave the
other comparison options off.

```powershell
gh workflow run benchmark-winlibs.yml --repo matei-dragu/Dev-Cpp --ref master -f rounds=3 -f repeat_version_reads=true
```

This uses the same alternating schedule and 32 MiB buffer. Each reader checks
its own fresh file three times in succession before extraction. Three rounds
give six builds and 18 full metadata checks. Any mismatch stops the trial.

**Same-file version reads** reports the read times alone. Each difference
subtracts the first read of that file from the second or third read. A negative
median means the repeat was typically faster. The first read is the benchmark's
first version lookup on that output. The timings cannot establish cache state
or explain why a read was slow.

**Version check** still covers only the first validation. **Repeat checks**
measures the two extra validations together, including lookups and comparisons.
The exit-to-extraction and verified iteration totals include this extra work.

To test a different way of reading the version on first access, select
**Compare PowerShell and targeted PE version resource reads on fresh builds**.

```powershell
gh workflow run benchmark-winlibs.yml --repo matei-dragu/Dev-Cpp --ref master -f rounds=3 -f compare_version_resource=true
```

By itself, this option builds `winlibs-no-fonts` twice per round with
DirectInclude and a 32 MiB buffer. PowerShell goes first in rounds 1 and 3.
Resource goes first in round 2. Each file gets one version check before extraction.

**Resource** reads the PE headers, follows the resource directory to
`RT_VERSION` and decodes the fixed versions and the single string table
expected from `installer/Release.nsh`. Both readers check the product name,
both version strings and both numeric versions against release metadata.
An unsupported layout or a mismatch fails the trial. The benchmark never
falls back to a second reader. Module loading counts toward **Version check**.

The summary reports **Resource minus PowerShell** within each round. Check
**Exit through extraction** (compiler exit through 7-Zip completion) and
**Verified iteration** alongside **Read**. If extraction absorbs the time
saved on the first read, the full build may see little benefit.

To check the savings on **both WinLibs variants** in one GitHub Actions job,
enable both `compare_version_resource` and `compare_fonts`.

```powershell
gh workflow run benchmark-winlibs.yml --repo matei-dragu/Dev-Cpp --ref master -f rounds=3 -f compare_version_resource=true -f compare_fonts=true
```

GitHub runs four fresh DirectInclude builds per round on one Windows runner.
The kits share the verified compiler stage and use separate asset directories.
Each reader pair uses the same 32 MiB buffer. The second round reverses
both the kit order and the reader order.

| Round | First pair | Second pair |
| --- | --- | --- |
| 1 and 3 | Without fonts, PowerShell then Resource | With fonts, PowerShell then Resource |
| 2 | With fonts, Resource then PowerShell | Without fonts, Resource then PowerShell |

Three rounds give 12 builds. The summary reports separate paired medians
for each kit. A negative **Verified iteration** difference means Resource
was faster for that kit. Use `rounds=1` for a four-build smoke test.

Each trial instruments a disposable copy of the NSIS script and its generated
include. All comparisons retain the explicit uninstall list, repair index
and directory checks.
Each sample must pass version and size checks, 7-Zip extraction, asset checks
and full compiler manifest verification. Packaging-only comparisons never
run or upload the installers.

Each job summary and log breaks **Compile** into four intervals.

- **File** and **Delete** estimate the time spent processing the compiler file
  commands and per-file uninstall instructions during macro expansion.
- **After script** measures time from the last script marker to compiler exit.
  It includes final output generation and shutdown, so it cannot isolate disk writes.
- **Other** covers the remaining compile time, including startup and other script
  processing. The benchmark calculates it separately for each sample.

**From NSIS exit to extraction** measures the delay from when PowerShell
observes compiler exit until the 7-Zip extraction timer starts. This interval
counts toward the verified iteration and falls outside the compile timer.

- **Read markers** reads and validates the timing files. **Output analysis**
  processes the file size and CPU samples collected during compilation.
- **Size check** looks up the installer and checks that it is nonempty. **Version check**
  measures the complete release metadata check, including any additional lookup.
  **Size + version** is the subtotal for these two steps. Count it only once.
- **Other** includes process bookkeeping, disposal and logging.

The buffer comparison also reports paired differences for size check time,
version check time and the total delay before extraction. These measurements
help explain changes in verified build time. The acceptance criteria stay the same.

The **NSIS output observations** table helps explain the time after the script.
The benchmark checks the output file's size about every 50 ms while NSIS runs.

- **First seen** measures the delay from the last script marker to the first
  sighting of the file. **Growth** runs from that sighting to the last observed
  size increase. Compare **First bytes** and **Last bytes** with **Installer bytes**
  to see how much of the file was visible during polling.
- **Final size to exit** starts when the last observed size change reaches the
  verified installer size. **Last write to exit** uses the filesystem's last
  write timestamp instead. NSIS can keep writing after the size stops changing.

These intervals overlap. A short write can fall between polls, and Windows can
delay size updates. A dash marks an unavailable observation, including growth
when no increase was seen. A median is shown only if every round for that
measurement has a value. Zero is a valid measurement.

**CPU and throughput during observed output growth** uses the same first
sighting and last size increase. CPU seconds are the change in `makensis`
process CPU time. Dividing by elapsed time gives CPU usage, where 100% means
one logical processor and higher values are possible. Growth in MiB/s uses
the net change in file length. A missed CPU reading leaves the growth rate
available.

After all builds pass, the **Sequential write reference** writes one temporary
data file per round in the same runner directory. Each file matches the
baseline installer size (about 1.95 GB) and is deleted on close. The buffer
comparison uses the 32 MiB build. Reader comparisons use the PowerShell
build without fonts, including when testing both kits. Other comparisons
use Grouped, without fonts when comparing the two font variants.
The benchmark reuses a 1 MiB block of pseudorandom data. Buffered throughput
includes flushing the stream buffer. Flushed throughput also includes the
time for an explicit OS flush. Both measurements are outside the build timers.
Three rounds write about 5.86 GB of extra data per runner, one file at a time.

Compare growth with both reference rates on the same runner. High compiler
CPU usage alongside much faster sequential writes suggests investigating
compiler processing. Similar rates with low CPU usage warrant a closer look
at storage. Caching, concurrent activity and sampling can affect both rates,
so this comparison alone cannot identify the bottleneck.

Each column has its own median. The interval medians may therefore add up to a
different value than the median compile time. **Verified iteration** also includes
preparing NSIS inputs, binary checks, extraction, file verification and cleanup.
The under-15-second target applies to median compilation only. A faster result
requires separate lifecycle validation before adopting a change to production packaging.

#### Check validation rules locally

Use PowerShell 7 to test the rules or preview changes locally.

```powershell
.\scripts\Test-BuildMode.ps1
.\scripts\Get-BuildMode.ps1 -EventName pull_request -ChangedFiles README.md,Source/main.pas
.\scripts\Get-BuildMode.ps1 -EventName pull_request -ChangedFiles Source/CompilerDiscovery.pas
.\scripts\Get-BuildMode.ps1 -EventName pull_request -ChangedFiles installer/toolchains.yaml
# Also compare the workflow with the available NSIS kits and required checks.
# Requires the project-local YAML parser from Install-DistributionDependencies.ps1.
.\scripts\Test-BuildMode.ps1 -CheckWorkflow
```

### GitHub Actions download cache

All modes reuse verified archives under `build/downloads/`. The core Windows
job and the bundled installer jobs share a cache for the NSIS ZIP and the
`powershell-yaml` package. Each compiler cache contains 7-Zip and the archives
for one distribution. Installer jobs restore the shared cache and the cache for
the compiler they stage. They report hits and misses and never publish entries.

The WinLibs, MinGW-Builds and TDM-GCC compiler jobs download the pinned
`powershell-yaml` package directly from the Gallery CDN and verify its SHA-256
before reading the toolchain manifest. These jobs need no registered `PSGallery`
repository or NSIS installation.

Only runs on `master` save new download entries. A pull request can reuse those entries
as soon as a run on `master` has populated them. Keys include the runner OS and
architecture. The shared key hashes [dependencies.yaml](installer/dependencies.yaml)
and [DistributionYaml.psm1](scripts/DistributionYaml.psm1), which pin NSIS and
the parser. Compiler keys hash [toolchains.yaml](installer/toolchains.yaml).

Every run checks the pinned SHA-256 values before extraction. A missing or
corrupt archive triggers a fresh download and another checksum check. Extracted
tools, the extracted YAML module, staged files and build outputs stay out of
the download cache. A cache hit preserves all checks selected for the run.
The [prepared-input comparison](#compare-complete-winlibs-clean-install-jobs)
uses its own cache exclusively for that manual run attempt.

### Testing the Windows installer

Use 64-bit PowerShell 7 on Windows to compile temporary installers without
running them. For compiler bundles, `-PrepareBundle` stages and verifies the
compiler in the same invocation. Add `-Offline` if all the required
archives are already cached. From the repository root, run

```powershell
.\scripts\Install-DistributionDependencies.ps1
.\scripts\Test-Installer.ps1 -Variant w64devkit-no-fonts -PrepareBundle
.\scripts\Test-Installer.ps1
# Match the WinLibs packaging used on pull requests and pushes.
.\scripts\Test-Installer.ps1 -Variant winlibs-fonts -PrepareBundle -BundleOnly
# A separate invocation verifies the existing stage again before packaging.
.\scripts\Test-Installer.ps1 -Variant winlibs-fonts
```

`-FastPackaging` skips compression and duplicate block detection to save CPU
time. Allow extra temporary disk space, about 2 GB for a WinLibs test installer.
If the staged files leave less than 128 MiB below the NSIS 2 GiB limit, the
test uses non-solid zlib instead. File checks and installer CRCs stay enabled.
The default test command, `Build-Installer.ps1` and `Build-All.ps1` use
solid LZMA for compiler-free kits, native 7z restoration for w64devkit
and native ZIP restoration for WinLibs.

Use `-BundleOnly` with a compiler variant to compile just the selected kit
and the current compiler-free installer. With `-FastPackaging`, the same
runner builds both installers in parallel. It checks both files and their
embedded versions before starting any installation. The packaging metrics
report NSIS time and output size for the selected kit only.

For each kit, the matrix tests upgrading to a bundle, rejecting a compiler-free
downgrade, running the installed compiler, repairing and removing the bundle,
and preserving user files. Full PRs and pushes distribute these checks across two
runners per WinLibs kit. Omit `-BundleOnly` to include shared checks in a
standalone run.

By default, [Test-Installer.ps1](scripts/Test-Installer.ps1) compiles
[`devcppnocompilerNoFonts.nsi`](devcppnocompilerNoFonts.nsi) with the real assets.
NSIS builds disposable Win32 stand-ins for `devcpp.exe` and `Packman.exe`.
The test creates placeholder map files and compiles the shared version
header for the other four variants to verify filenames and Windows version
fields without bundling legacy toolchains or fonts. It removes the temporary
packages afterward. This check does not build or launch the Delphi applications.

The compiler-free tests run the shared Windows check in a separate
unprivileged program with no installation actions. It checks simulated
Windows 7, 8, 8.1 and 10 versions and detects the host version.

The test also compiles packages with the previous name and a separate example
identity. On a disposable GitHub-hosted Windows runner, `-RunInstaller` tests
fresh installs, an upgrade from the old shortcut layout, removal of the retired
launchers during upgrades, reinstall and removal.
It checks installed files, shortcut targets, settings, the Windows uninstall
entry and file associations. Removal must preserve an unrelated file in the install directory,
other editors' registry data and a default changed after installation.
Full CI validation exercises all six kits. It tests installed w64devkit and WinLibs compilers,
upgrades a compiler-free installation, repairs missing fonts, missing GCC
executables and a corrupted header, and checks that healthy compilers keep
their timestamps. It also checks that repair and removal preserve user files.
Silent uninstallation also deletes IDE settings, so keep live tests on CI.

### Compiler repair

When preparing a compiler installer, [WindowsBuild.psm1](scripts/WindowsBuild.psm1)
writes `installer/ToolchainRepair.dat` beside `ToolchainFiles.nsh` in the temporary
build directory. It reuses the verified staging manifest without reopening each
compiler file. Both font variants share the same index. The build uses the
verified bundle's GCC with `-m32` to compile [ToolchainScan.c](installer/ToolchainScan.c)
for the 32-bit NSIS process. Compiler-free kits skip both steps.

Setup extracts the DLL and index to its temporary plug-in directory. Neither
file is installed. For a matching registered bundle, the scanner verifies the
index against the SHA-256 embedded in setup, then checks the size and SHA-256
of each managed file. An intact bundle skips compiler extraction entirely.
Unreadable files, hard links and redirected compiler directories stop repair.

[ToolchainRepair.nsh](installer/ToolchainRepair.nsh) moves damaged originals
aside, extracts only absent files and verifies the replacements before
deleting the backups. If extraction or verification fails, setup attempts to
restore the originals. Fresh installations verify every extracted compiler file.

The index uses tab-separated ASCII fields and LF line endings. The first line
contains `DevCppRepair`, format version `1`, the compiler stage ID, the existing
`BUNDLE_SHA256` ownership token, the file count and the total byte count.
Each subsequent line holds a file's SHA-256, size in bytes and path relative
to the bundle directory, using forward slashes in manifest order.

Both WinLibs variants generate `installer/WinLibsUninstall.nsh` in the
temporary build directory. Only NSIS reads this file, at compile time. This
keeps thousands of commands out of the macro definition while preserving one
exact deletion per verified file in manifest order. The uninstaller checks
for locked files before removing empty directories. w64devkit keeps its
inline removal commands.

Run `./scripts/Test-ToolchainStaging.ps1` with the cached YAML parser and 7-Zip
archive to check the format, repeatability and rejection of invalid inputs offline.
With NSIS available and `w64devkit-no-fonts` staged, add `-NativeRepair` to
exercise the scanner, extraction and rollback on a disposable WinLibs fixture.
This test runs without administrator rights or changes to Windows registration.

### Benchmarking compiler repair locally

Run [Benchmark-InstallerRepair.ps1](scripts/Benchmark-InstallerRepair.ps1) in
64-bit PowerShell 7 on Windows after staging the compiler bundles. It works
offline on disposable copies under `build/` and never runs setup. Both font
variants share the same compiler stage. Allow space for one extra copy of the
largest selected stage (about 2 GB for WinLibs).

```powershell
# Three rounds per stage, removing one gcc.exe per package as in the CI test.
.\scripts\Benchmark-InstallerRepair.ps1
# Also check a same-size, same-timestamp header change and an intact tree.
.\scripts\Benchmark-InstallerRepair.ps1 -Variant winlibs-no-fonts -Scenario MissingGcc,CorruptHeader,Intact -Iterations 1
```

Each round rotates the order of three strategies. **Full** recopies every
managed file. **Directory** rewrites the immediate files of any directory
with a missing or damaged file, matching the current NSIS file groups.
**File** rewrites individual missing or damaged files. Both selective strategies
compare installed files with the verified stage using SHA-256.

Each run writes `results.csv`, `results.json` and `summary.md` in a new directory
under `build/benchmarks/repair/`. Compare median repair times including detection
and writes. Total time also includes checking an unrelated user file and verifying
the complete repaired tree. Initial staging checks, fixture setup and cleanup
are excluded. These file-copy timings cannot predict NSIS extraction or the
duration of a complete GitHub Actions job.

### Benchmarking NSIS compression locally

Use 64-bit PowerShell 7 on Windows with the distribution dependencies and the
cached 7-Zip archive from the installer tests. Stage each
compiler once with `Stage-Toolchains.ps1`. The benchmark works offline and uses
the same test executables as the installer tests. It never launches setup.

```powershell
# Three grouped-file builds each for w64devkit and WinLibs without fonts.
.\scripts\Benchmark-InstallerCompression.ps1
# Select a kit and the number of measured builds.
.\scripts\Benchmark-InstallerCompression.ps1 -Variant winlibs-fonts -Iterations 3
# Quick check of uncompressed test packaging.
.\scripts\Benchmark-InstallerCompression.ps1 -Variant no-compiler-no-fonts -Iterations 1 -FastPackaging
# Profile both staged bundles with fast packaging, three times each.
.\scripts\Benchmark-InstallerCompression.ps1 -FastPackaging
# One build per eligible setting for each staged compiler bundle.
.\scripts\Benchmark-InstallerCompression.ps1 -Compare -Iterations 1
```

The local compression benchmark keeps grouped inputs for all compressors.
The baselines are solid LZMA for w64devkit and zlib for WinLibs.
Measure the release defaults on GitHub with the
[w64devkit lifecycle comparison](#compare-w64devkit-installer-lifecycles)
or the [WinLibs lifecycle comparison](#compare-native-zip-and-zlib-installer-lifecycles).

Use `-Compare` to measure each kit's baseline first, then test the other
eligible settings on the same inputs. The comparison covers uncompressed
storage, zlib with and without duplicate detection, solid zlib, non-solid LZMA
and solid LZMA with the default, 4 MiB and 1 MiB dictionaries. The benchmark
changes only disposable copies of the installer script. Run it separately
from `-FastPackaging` and allow time for each build to finish in sequence.

The existing NSIS size limits apply. WinLibs currently exceeds the solid
compression budget, so the benchmark skips all four solid settings for that
kit. It also skips uncompressed storage if the combined inputs exceed the
fast packaging budget. Skipped settings and reasons appear in JSON and Markdown.

Baseline and fast packaging runs write `results.json`, `results.csv` and
`summary.md` in `build/benchmarks/nsis/`. Comparisons write the same files in
`build/benchmarks/nsis/comparison/` after each verified sample. Check
`Complete` in the comparison JSON before using the results. Changes in size
and compile time are relative to the same kit's baseline median in that run.

JSON contains the environment, samples and medians. CSV contains individual
samples and Markdown shows the medians. The benchmark separately times NSIS
command preparation, compilation, installer size and version checks, 7-Zip
extraction, verification of the extracted files and cleanup.
It also reports the compiler's peak working set and installer size as a
percentage of uncompressed input bytes.

Each iteration runs from preparation of the NSIS commands through deletion
of the extracted kit and installer. The total is the median of whole
iterations, including the first. JSON and Markdown report the
initial verification of each staged bundle separately because it runs once
per kit. These local timings exclude setup of the test inputs and the live
install, upgrade and removal tests on GitHub-hosted runners.

### Before distributing a compiler kit

The w64devkit kit preserves the [upstream notices](https://github.com/skeeto/w64devkit#licenses),
including `COPYING.MinGW-w64-runtime.txt`, and its build recipe. Each WinLibs
package retains its `version_info.txt` and the files in its pinned archive. Before
publishing binaries, review each bundled component's license and make the
matching sources and build instructions available. For GCC, see
[GPLv3 section 6](https://github.com/gcc-mirror/gcc/blob/master/COPYING3#L218-L255).
This build does not publish installers or assemble source archives.

# Matei Dev-Cpp Release Notes

## Version 7.x (unreleased)

### Added

- Windows installers offer w64devkit, WinLibs or no compiler, each with optional private IDE fonts.
- [Compiler tests](scripts/Test-Toolchains.ps1) verify x86 and x64 builds, Windows resources and GDB breakpoints locally and in GitHub Actions.
- [Release metadata](installer/release.yaml) drives application and installer versions. All twelve variants have distinct filenames for NSIS and MSI.
- [Compiler staging](scripts/Stage-Toolchains.ps1) prepares and verifies individual and combined compiler payloads from pinned archives.
- [Build-All.ps1](scripts/Build-All.ps1) automates the Win32 release build, verifies the contents of the NSIS installer and writes a SHA-256 checksum.
- The [PowerShell dependency script](scripts/Install-Dependencies.ps1) detects Delphi, checks the project's VCL styles, and compiles resources with the Borland Resource Compiler (`brcc32.exe`). Use `-CheckOnly` for a read-only check.

### Changed

- Windows 10 is the minimum version for setup, the IDE and Packman.
- WinLibs and MinGW-Builds now ship UCRT only for both x86 and x64.
- The IDE, package manager, shortcuts and Windows installer now use the Matei Dev-Cpp name.
- **Light** replaces **Material Patterns Blue**. Existing users who selected the old style automatically get Light. All other saved style selections keep their original indexes.
- The first-run wizard and the Appearance tab both show the new Light preview.
- Matei Dev-Cpp falls back to **Windows Classic** when the saved style is unavailable or its index is invalid.

### Removed

- Removed `ConsolePauser.exe` and `devcppPortable.exe`. Console pausing and portable mode are now built directly into the IDE. Existing portable shortcuts should use `devcpp.exe -portable`.
- Removed the prebuilt `Source/Packman.exe` from version control. The release build compiles Packman from source and includes it in the installer.
- The build no longer requires the Material Patterns Blue package from GetIt. Delphi includes `Light.vsf`.

## Previous releases

Version 6.3 - 30 January 2021

 - Added: Parallel compilation enabled by default for release builds through MAKE Jobs.
 - Added: 3 Buttons for setting up custom shell command line tabs.
 - Updated: Code completion and menues for dark themes.
 - Updated: CTRL-TAB editor tab selection wrapping.
 - Fixed: Make clean file deletion issue.
 - Fixed: Status bar not showing all text.
 - Fixed: Debug/CPU Window hex column issue.
 - Fixed: Closing tabs in editor side by side view.

Version 6.2 - 13 November 2020

 - Added: 5 new UI styles. Windows 10 Black Pearl, Glossy, Calypso, Flat UI Light, Material Patterns Blue
 - Added: Default encoding for new documents option.
 - Added: New setting to enable and disable font ligature support.
 - Updated: Welcome screen hotkey backgrounds.
 - Updated: Allow multiple instances of Dev-C++ to run simaltaniously.
 - Fixed: Error on AStyle Formatting Config Form
 - Fixed: Double clicking text now selects the current line.
 - Fixed: Auto Indent to {} and : now works correctly.
 - Fixed: CTRL-Y will not delete the current line if there is nothing left to redo.
 - Fixed: Buggy behaviour when highlighting matching braces.

Version 6.1 - 2 November 2020

 - Updated: C++ keyword highlighting. Added some C++20 keywords.
 - Updated: Font ligature support.
 - Updated: SVGIconImageList dependency
 - Updated: SynEdit dependency.
 - Updated: Text file loading and saving dialogs with Encodings.
 - Added: Visual Studio Dark theme.
 - Fixed: Automatic Tab widths.
 - Fixed: Launching help from directory with spaces.
 - Fixed: Welcome screen issue when canceling closing.
 - Fixed: Shortcuts Form dark styling.
 - Fixed: Crash in Issue #26.

# Screenshot:

![Dev C++ Screenshot](https://raw.githubusercontent.com/Embarcadero/Dev-Cpp/master/Source/Images/screenshot800x600.png)

# Bundled Compiler

tdm-gcc: GCC compiler, Windows-friendly.
<https://jmeubank.github.io/tdm-gcc/>

# Third Party Libraries

"Artistic Style is a source code indenter, formatter, and beautifier for the C, C++, C++/CLI, Objective‑C, C# and Java programming languages."
<http://astyle.sourceforge.net/>

"SynEdit is a syntax highlighting edit control, not based on the Windows common controls. SynEdit is compatible with both Delphi and C++ Builder."
<https://github.com/TurboPack/SynEdit>

"FastMM is a fast replacement memory manager for Embarcadero Delphi applications that scales well across multiple threads and CPU cores."
<https://github.com/pleriche/FastMM5>

"VCL Styles Utils is a Delphi library which extend the RAD Studio VCL Styles."
<https://github.com/RRUZ/vcl-styles-utils>

"DDetours is a library allowing you to hook Delphi and Windows API functions."
<https://github.com/MahdiSafsafi/DDetours>

"Components to simplify use of SVG images (resize, fixedcolor, grayscale...). "
<https://github.com/EtheaDev/SVGIconImageList>

"Abbrevia is a compression toolkit for Delphi and C++Builder."
https://github.com/TurboPack/Abbrevia

"Monokai Theme"
<https://github.com/rbardini/devcpp-monokai>

"Monokai Fresh Theme"
<https://github.com/sspathare97/devcpp-monokai_fresh>

# Original Dev-C++ Developers

Find out more about the original developers of Bloodshed Dev-C++:

<https://www.bloodshed.net/devcpp.html>

# Built In Delphi

Find out more information about Embarcadero Delphi:

<https://www.embarcadero.com/products/delphi>
