#requires -Version 7.0
<#
.SYNOPSIS
Check the Windows workflow's validation modes offline with PowerShell 7.
.PARAMETER CheckWorkflow
Also check required jobs and NSIS coverage using the local distribution YAML parser.
#>
[CmdletBinding()]
param([switch]$CheckWorkflow)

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
    '.github/workflows/build.yml', 'scripts/Get-InstallerMatrix.ps1', 'scripts/Test-Installer.ps1', 'scripts/Prepare-InstallerTests.ps1',
    'installer/toolchains.yaml', 'installer/Release.nsh', 'devcppnocompilerNoFonts.nsi', 'Fonts/test.ttf', 'Lang/English.lng',
    'Templates/test.txt', 'Help/test.txt', 'Icons/test.ico', 'AStyle/test.exe', 'devcpp.exe.manifest',
    'devcpp.ico', 'COPYING.txt', 'NEWS.txt', 'Source/ConsoleRunner.pas', 'Source\IDEStartup.pas',
    'Source/BundledFonts.pas', 'Source/WindowsRequirements.pas', 'Source/Release.inc', 'Source/Version.pas', 'Source/DevCppVersion.rc',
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

if (!$CheckWorkflow) { return }

. "$PSScriptRoot/Import-BuildModules.ps1"
$workflow = Read-DistributionYaml -Path "$PSScriptRoot/../.github/workflows/build.yml" -Offline
$jobs = $workflow.jobs
$gate = $jobs.required
if ($gate.name -cne 'Windows x64' -or $gate.if -cne 'always()' -or
    (Compare-Object @('validation', 'windows', 'toolchains', 'installers') $gate.needs -CaseSensitive) -or
    $jobs.toolchains.name -cne '${{ matrix.toolchain }} (x86 and x64)' -or
    (Compare-Object @('winlibs', 'mingw-builds', 'tdm-gcc') $jobs.toolchains.strategy.matrix.toolchain -CaseSensitive)) {
    throw 'The protected Windows and compiler checks must cover all required jobs.'
}

$installers = $jobs.installers
$release = Get-ReleaseMetadata
$layout = Get-InstallerLayout $release
$checkout = $installers.steps[0]
# Cone mode keeps the root files. Test the directories against the actual
# installer layout so a new asset folder cannot silently drop out of CI.
$inputs = @('scripts', 'installer', 'Fonts') + $layout.Assets
if ($checkout.uses -cne $jobs.windows.steps[0].uses -or
    $checkout.with['persist-credentials'] -ne $false -or
    $checkout.with['sparse-checkout-cone-mode'] -ne $true -or
    (Compare-Object $inputs ($checkout.with['sparse-checkout'].Trim() -split '\r?\n') -CaseSensitive)) {
    throw 'Bundle runners must check out all installer inputs in cone mode.'
}
$core = $jobs.windows.steps | Where-Object { $_['id'] -eq 'installer' }
$bundled = $installers.steps | Where-Object { $_['id'] -eq 'installer' }
$full = "needs.validation.outputs.mode == 'full'"
if ($installers.needs -cne 'validation' -or $installers.if -cne $full -or $core.if -cne $full -or
    $installers.strategy.'fail-fast' -ne $false -or $core.run -cne $bundled.run -or
    !$bundled.run.Contains('Test-Installer.ps1 -Variant $env:VARIANT -RunInstaller')) {
    throw 'Full mode must run independent compiler installers and the compiler-free installer tests.'
}

if ($core['continue-on-error'] -or $core.env.BUNDLE_ONLY -cne 'false' -or $bundled.env.BUNDLE_ONLY -cne 'true' -or
    !$core.run.Contains('$bundleOnly = $env:BUNDLE_ONLY -eq ''true''') -or
    !$core.run.Contains('-RunInstaller -BundleOnly:$bundleOnly')) {
    throw 'Shared installer scenarios must run in the core job and only bundle-specific scenarios in the matrix.'
}

$benchmark = $workflow.on.workflow_dispatch.inputs.split_winlibs
$selector = $jobs.validation.steps | Where-Object { $_['id'] -eq 'select' }
$paths = $jobs.validation.steps[0].with.'sparse-checkout' -split '\s+'
if ($benchmark.type -cne 'boolean' -or $benchmark.default -isnot [bool] -or $benchmark.default -or
    $paths -cnotcontains 'scripts/Get-InstallerMatrix.ps1' -or
    $selector.env.SPLIT_WINLIBS -cne '${{ inputs.split_winlibs }}' -or
    !$selector.run.Contains('./scripts/Get-InstallerMatrix.ps1 -Mode $mode -SplitWinLibs:($env:SPLIT_WINLIBS -eq ''true'')') -or
    !$selector.run.Contains('"installer_matrix=$matrix" >> $env:GITHUB_OUTPUT') -or
    !$selector.run.Contains('($matrix | ConvertFrom-Json).include.scenario -ccontains ''CleanInstall''') -or
    $jobs.validation.outputs.installer_matrix -cne '${{ steps.select.outputs.installer_matrix }}' -or
    $installers.strategy.matrix -cne '${{ fromJSON(needs.validation.outputs.installer_matrix) }}' -or
    $installers.env.VARIANT -cne '${{ matrix.variant }}' -or $installers.env.BUNDLE_SCENARIO -cne '${{ matrix.scenario }}' -or
    $core.env.BUNDLE_SCENARIO -cne 'Full' -or !$bundled.run.Contains('-BundleScenario $env:BUNDLE_SCENARIO')) {
    throw 'Report the selected WinLibs layout, keep manual splitting opt-in and pass each scenario to its own runner.'
}

# Compiler-only runners start without an installed parser or a guaranteed PSGallery registration.
$compilerSetup = @($jobs.toolchains.steps | Where-Object { $_['run'] -match 'Install-Toolchains\.ps1' -and $_['run'] -notmatch '-CheckOnly' })
$setupCommands = @(
    'Import-Module ./scripts/DistributionYaml.psm1 -ErrorAction Stop'
    '$null = Import-DistributionYamlParser -UseArchive'
    './scripts/Install-Toolchains.ps1 -Toolchain $env:TOOLCHAIN'
) -join "`n"
if ($compilerSetup.Count -ne 1 -or $compilerSetup[0].if -cne "needs.validation.outputs.mode != 'quick'" -or
    $compilerSetup[0]['continue-on-error'] -or !$compilerSetup[0].run.Contains($setupCommands)) {
    throw 'Fast and Full compiler jobs must load the pinned YAML archive before installing toolchains.'
}

# Keep staging and its first consumer in one invocation. Separate commands
# would each have to hash the entire payload before using it.
foreach ($job in 'windows', 'toolchains') {
    $steps = $jobs[$job].steps
    $tests = @($steps | Where-Object { $_['run'] -match 'Test-Toolchains\.ps1 -StagedVariant' })
    $variant = if ($job -eq 'windows') { 'w64devkit-no-fonts' } else { '$variant' }
    if ($tests.Count -ne 1 -or $tests[0]['continue-on-error'] -or
        $tests[0].if -cne "needs.validation.outputs.mode != 'quick'" -or
        !$tests[0].run.Contains("Test-Toolchains.ps1 -StagedVariant $variant -StageOffline") -or
        ($steps | Where-Object { $_['run'] -match 'Stage-Toolchains\.ps1' })) {
        throw "Fast and Full must stage and test offline in one invocation in '$job'."
    }
}
$ids = @($installers.steps | ForEach-Object { $_['id'] })
$index = [array]::IndexOf($ids, 'installer')
if ($index -lt 1 -or $ids[$index - 1] -cne 'distribution' -or
    $bundled.Contains('if') -or $bundled['continue-on-error'] -or
    !$bundled.run.Contains('-PrepareBundle -PreparationMetrics $preparation') -or
    ($installers.steps | Where-Object { $_['run'] -match '(Prepare-InstallerTests|Install-Toolchains|Stage-Toolchains)\.ps1' })) {
    throw 'Bundled installer tests must stage their own payload after distribution setup.'
}
$distributionCache = ($installers.steps | Where-Object { $_['id'] -eq 'downloads' }).with
$archives = 'build/downloads/nsis', 'build/downloads/powershell-yaml'
if ((Compare-Object $archives ($distributionCache.path.Trim() -split '\r?\n') -CaseSensitive) -or
    !$distributionCache.key.Contains("hashFiles('installer/dependencies.yaml', 'scripts/DistributionYaml.psm1')") -or
    $installers.steps[$index - 1].run -cne './scripts/Install-DistributionDependencies.ps1 -UseParserArchive') {
    throw 'Restore only pinned NSIS and YAML archives and invalidate them when either pin changes.'
}
$compilerCache = ($installers.steps | Where-Object { $_['id'] -eq 'compiler_downloads' }).with
if (($compilerCache.path.Trim() -split '\r?\n' -join ',') -cne 'build/downloads/7zip,build/downloads/${{ env.TOOLCHAIN }}' -or
    $jobs.windows.env.TOOLCHAIN -cne 'w64devkit' -or $installers.env.TOOLCHAIN -cne '${{ matrix.toolchain }}' -or
    $jobs.toolchains.env.TOOLCHAIN -cne '${{ matrix.toolchain }}' -or
    ($jobs.windows.steps | Where-Object { ($_['uses'] -like 'actions/upload-artifact@*' -and $_.with['name'] -eq 'devcpp-helpers-win32') -or
        $_['run'] -match '(Build|Test)-Helpers\.ps1' })) {
    throw 'Restore only the selected compiler and keep retired helper builds and uploads out of CI.'
}

$packaging = $workflow.on.workflow_dispatch.inputs.fast_packaging
if ($packaging.type -cne 'boolean' -or $packaging.default -isnot [bool] -or $packaging.default -or
    $selector.env.FAST_PACKAGING -cne '${{ inputs.fast_packaging }}' -or
    !$selector.run.Contains('$fastPackaging = $env:GITHUB_EVENT_NAME -eq ''workflow_dispatch'' -and $env:FAST_PACKAGING -eq ''true''') -or
    !$selector.run.Contains('"fast_packaging=$fastPackaging" >> $env:GITHUB_OUTPUT') -or
    $jobs.validation.outputs.fast_packaging -cne '${{ steps.select.outputs.fast_packaging }}' -or
    !$bundled.run.Contains('$fastPackaging = ''${{ needs.validation.outputs.fast_packaging }}'' -eq ''true''') -or
    !$bundled.run.Contains('-FastPackaging:$fastPackaging -PackagingMetrics $metrics') -or
    !$bundled.run.Contains('packaging=$($metrics.Mode), $($metrics.Bytes) bytes, $($metrics.Seconds)s')) {
    throw 'Fast packaging requires an explicit manual opt-in. Report the actual NSIS mode, size and duration.'
}

# Both installer jobs share this step. A failing setup must still publish the
# operations that ran, without reporting timings for skipped work.
$invocation, $report = $bundled.run -split '\bfinally\s*\{', 2
if (!$invocation.Contains('-LifecycleMetrics $lifecycle') -or
    !$report -or !$report.Contains('if ($lifecycle.Count)') -or
    !$report.Contains('foreach ($step in $lifecycle)') -or
    !$report.Contains('| $($step.Operation) | $($step.Result) | $($step.Duration) | $($step.Verification) |') -or
    !$report.Contains('>> $env:GITHUB_STEP_SUMMARY')) {
    throw 'Report installer operations, outcomes, run times and verification times even on failure.'
}
if (!$report.Contains("if (`$metrics['Timings'])") -or
    !$report.Contains('foreach ($entry in $metrics.Timings.GetEnumerator())') -or
    !$report.Contains('| $($entry.Key) | $($entry.Value.Result) | $duration |') -or
    !$report.Contains('$packagingSummary >> $env:GITHUB_STEP_SUMMARY')) {
    throw 'Report completed and failed packaging operations separately from the installer lifecycle.'
}
& "$PSScriptRoot/tests/Test-InstallerTimings.ps1"

# The core job covers both compiler-free kits. Bundle jobs still need the
# default kit to test upgrades and rejection of incompatible downgrades.
$available = Get-InstallerOptions $release | Where-Object { $_.Format -eq 'nsis' -and $_.Status -eq 'Available' }
$shared = @($release.DefaultInstaller.Id, $core.env.VARIANT)
$compilerFree = $available.Variant | Where-Object { !$release.Installers[$_].Toolchains.Count }
if ((Compare-Object $compilerFree $shared -CaseSensitive) -or !$release.Installers[$core.env.VARIANT].Fonts) {
    throw 'The core installer step must exercise both compiler-free kits including the font lifecycle.'
}
$bundles = $available.Variant | Where-Object { $_ -cnotin $compilerFree }
$standard = foreach ($kit in $bundles) { "$kit/Full" }
$split = foreach ($kit in $bundles) {
    if ($kit -clike 'winlibs-*') { "$kit/CleanInstall", "$kit/UpgradeRepair" }
    else { "$kit/Full" }
}

function Assert-InstallerMatrix {
    param([string]$EventName, [string]$Mode, [switch]$SplitWinLibs, [string[]]$Expected = $standard)
    $json = & "$PSScriptRoot/Get-InstallerMatrix.ps1" -EventName $EventName -Mode $Mode -SplitWinLibs:$SplitWinLibs
    if ($json -isnot [string] -or $json -match '[\r\n]') { throw 'Expected one JSON line for GITHUB_OUTPUT.' }
    $matrix = $json | ConvertFrom-Json -AsHashtable
    $actual = foreach ($entry in $matrix.include) {
        if (!$release.Installers[$entry.variant].Toolchains.Contains($entry.toolchain)) {
            throw "Invalid compiler cache selection for $($entry.variant)."
        }
        "$($entry.variant)/$($entry.scenario)"
    }
    if ($matrix.Count -ne 1 -or $actual.Count -ne $Expected.Count -or (Compare-Object $Expected $actual -CaseSensitive)) {
        throw "Unexpected installer scenarios for $EventName $Mode (split=$SplitWinLibs): $actual"
    }
}
foreach ($eventName in 'pull_request', 'push') {
    Assert-InstallerMatrix $eventName full -Expected $split
    Assert-InstallerMatrix $eventName full -SplitWinLibs -Expected $split
}
Assert-InstallerMatrix workflow_dispatch full
Assert-InstallerMatrix workflow_dispatch full -SplitWinLibs -Expected $split
foreach ($eventName in 'push', 'pull_request', 'workflow_dispatch') {
    foreach ($mode in 'quick', 'fast') {
        Assert-InstallerMatrix $eventName $mode
        Assert-InstallerMatrix $eventName $mode -SplitWinLibs
    }
}
Write-Host "[OK] Four protected checks, $($available.Count) NSIS kits and one shared installer suite in Full validation."
Write-Host "[OK] $($split.Count) bundle jobs on Full PRs, pushes and opt-in manual runs, $($standard.Count) on default manual runs."

$profiling = Read-DistributionYaml -Path "$PSScriptRoot/../.github/workflows/benchmark-winlibs.yml" -Offline
$probe = $profiling.jobs.benchmark
$options = 'compare_fonts','compare_uninstall','compare_buffers','compare_version_readers','repeat_version_reads',
    'compare_version_resource','compare_lifecycle','compare_archive_reuse','compare_native_archive','compare_parallel_restore'
foreach ($option in $options) {
    $setting = $profiling.on.workflow_dispatch.inputs[$option]
    if ($setting.type -cne 'boolean' -or $setting.default -isnot [bool] -or $setting.default) {
        throw "Benchmark option $option must be disabled by default."
    }
}
$flags = @($options | ForEach-Object { "inputs.$_" })
$variantMatrix = '${{ fromJSON((' + ($flags -join ' || ') + ') && ''["winlibs-no-fonts"]'' || ''["winlibs-no-fonts","winlibs-fonts"]'') }}'
$conflicts = @('(inputs.compare_fonts && inputs.compare_uninstall)')
for ($i = 2; $i -lt $flags.Count; $i++) {
    $others = $flags[0..($i - 1)]
    if ($options[$i] -eq 'compare_version_resource') { $others = $others -ne 'inputs.compare_fonts' }
    $conflicts += "($($flags[$i]) && ($($others -join ' || ')))"
}
$conflicts = $conflicts -join ' || '
$liveStep = @'
Import-Module ./scripts/WinLibsLifecycle.psm1
Invoke-WinLibsLifecycleBenchmark -Rounds $env:ROUNDS
'@
$benchmarkStep = @'
$variants = @($env:VARIANT)
if ($env:COMPARE_FONTS -eq 'true') { $variants += 'winlibs-fonts' }
$comparison = @{
  CompareUninstall = $env:COMPARE_UNINSTALL -eq 'true'
  CompareBuffers = $env:COMPARE_BUFFERS -eq 'true'
  CompareVersionReaders = $env:COMPARE_VERSION_READERS -eq 'true'
  RepeatVersionReads = $env:REPEAT_VERSION_READS -eq 'true'
  CompareVersionResource = $env:COMPARE_VERSION_RESOURCE -eq 'true'
}
./scripts/Benchmark-InstallerCompression.ps1 -WinLibsPackaging -Variant $variants -Iterations $env:ROUNDS @comparison
'@
if ($profiling.on.Count -ne 1 -or !$profiling.on.Contains('workflow_dispatch') -or
    $profiling.permissions.Count -ne 1 -or $profiling.permissions.contents -cne 'read' -or
    $profiling.jobs.Count -ne 4 -or $probe.'runs-on' -cne 'windows-2022' -or
    $probe.if -cne '${{ !inputs.compare_prepared_inputs }}' -or
    $probe.steps[0].uses -cne $checkout.uses -or $probe.steps[0].with.'persist-credentials' -ne $false -or
    (Compare-Object $inputs ($probe.steps[0].with.'sparse-checkout'.Trim() -split '\r?\n') -CaseSensitive) -or
    $probe.strategy.matrix.variant -cne $variantMatrix -or $probe.strategy.matrix.Count -ne 1 -or
    $probe.steps[1].if -cne $conflicts -or
    !$probe.steps[1].run.StartsWith('throw ') -or
    $release.Installers['winlibs-fonts'].StageId -cne 'winlibs-no-fonts' -or
    (Compare-Object @('1','3') $profiling.on.workflow_dispatch.inputs.rounds.options) -or
    $probe.env.VARIANT -cne '${{ matrix.variant }}' -or $probe.env.ROUNDS -cne '${{ inputs.rounds }}' -or
    $probe.steps.Count -ne 10 -or
    !$probe.steps[-6].run.Contains('./scripts/Stage-Toolchains.ps1 -Variant $env:VARIANT') -or
    $probe.steps[-5].if -cne 'inputs.compare_archive_reuse' -or
    $probe.steps[-5].run -cne './scripts/Benchmark-InstallerCompression.ps1 -CompareArchiveReuse -Iterations $env:ROUNDS' -or
    $probe.steps[-4].if -cne 'inputs.compare_lifecycle' -or
    ($probe.steps[-4].run.Trim() -replace '\r') -cne ($liveStep -replace '\r') -or
    $probe.steps[-3].if -cne 'inputs.compare_native_archive' -or
    ($probe.steps[-3].run.Trim() -replace '\r') -cne (($liveStep -replace '\r') + ' -CompareNativeArchive') -or
    $probe.steps[-2].if -cne 'inputs.compare_parallel_restore' -or
    ($probe.steps[-2].run.Trim() -replace '\r') -cne (($liveStep -replace '\r') + ' -CompareParallelRestore') -or
    $probe.steps[-1].if -cne '${{ !inputs.compare_lifecycle && !inputs.compare_archive_reuse && !inputs.compare_native_archive && !inputs.compare_parallel_restore }}' -or
    $probe.steps[-1].env.COMPARE_FONTS -cne '${{ inputs.compare_fonts }}' -or
    $probe.steps[-1].env.COMPARE_UNINSTALL -cne '${{ inputs.compare_uninstall }}' -or
    $probe.steps[-1].env.COMPARE_BUFFERS -cne '${{ inputs.compare_buffers }}' -or
    $probe.steps[-1].env.COMPARE_VERSION_READERS -cne '${{ inputs.compare_version_readers }}' -or
    $probe.steps[-1].env.REPEAT_VERSION_READS -cne '${{ inputs.repeat_version_reads }}' -or
    $probe.steps[-1].env.COMPARE_VERSION_RESOURCE -cne '${{ inputs.compare_version_resource }}' -or
    ($probe.steps[-1].run.Trim() -replace '\r') -cne ($benchmarkStep -replace '\r')) {
    throw 'The standalone NSIS benchmark must be manual, read-only and cover both WinLibs kits.'
}
Write-Host '[OK] Manual WinLibs packaging benchmark isolated from normal validation.'
& "$PSScriptRoot/tests/Test-WinLibsInputBenchmark.ps1"
$w64 = Read-DistributionYaml -Path "$PSScriptRoot/../.github/workflows/benchmark-w64devkit.yml" -Offline
$job = $w64.jobs.benchmark
$rounds = $w64.on.workflow_dispatch.inputs.rounds
$native = $w64.on.workflow_dispatch.inputs.compare_native_archive
$w64Matrix = '${{ fromJSON(inputs.compare_native_archive && ''["w64devkit-no-fonts","w64devkit-fonts"]'' || ''["both"]'') }}'
$prepareW64 = @'
./scripts/Install-DistributionDependencies.ps1 -UseParserArchive
./scripts/Stage-Toolchains.ps1 -Variant w64devkit-no-fonts
$live = '${{ inputs.compare_native_archive }}' -eq 'true'
./scripts/tests/Test-W64devkitArchiveBenchmark.ps1 -Native:$live -Preprocess:$live
'@
$liveW64 = @'
Import-Module ./scripts/InstallerLifecycle.psm1
Invoke-W64devkitLifecycleBenchmark -Variant $env:VARIANT -Rounds $env:ROUNDS
'@
if ($w64.on.Count -ne 1 -or !$w64.on.Contains('workflow_dispatch') -or
    $w64.on.workflow_dispatch.inputs.Count -ne 2 -or $rounds.type -cne 'choice' -or
    $native.type -cne 'boolean' -or $native.default -isnot [bool] -or $native.default -or
    $rounds.default -cne '1' -or ($rounds.options -join ',') -cne '1,3' -or
    $w64.permissions.Count -ne 1 -or $w64.permissions.contents -cne 'read' -or
    $w64.jobs.Count -ne 1 -or $job.'runs-on' -cne 'windows-2022' -or $job.'timeout-minutes' -ne 60 -or
    $job.strategy.Count -ne 2 -or $job.strategy.'fail-fast' -ne $false -or
    $job.strategy.matrix.Count -ne 1 -or $job.strategy.matrix.variant -cne $w64Matrix -or
    $job.Contains('permissions') -or $job.steps.Count -ne 6 -or
    $job.steps[0].uses -cne $checkout.uses -or $job.steps[0].with.'persist-credentials' -ne $false -or
    (Compare-Object $inputs ($job.steps[0].with.'sparse-checkout'.Trim() -split '\r?\n') -CaseSensitive) -or
    $job.steps[1].uses -cne $probe.steps[2].uses -or $job.steps[2].uses -cne $probe.steps[3].uses -or
    $job.env.ROUNDS -cne '${{ inputs.rounds }}' -or $job.env.VARIANT -cne '${{ matrix.variant }}' -or
    $release.Installers['w64devkit-fonts'].StageId -cne 'w64devkit-no-fonts' -or
    ($job.steps[3].run.Trim() -replace '\r') -cne ($prepareW64 -replace '\r') -or
    $job.steps[4].if -cne '${{ !inputs.compare_native_archive }}' -or
    $job.steps[4].run -cne './scripts/Benchmark-InstallerCompression.ps1 -CompareW64devkitArchive -Iterations $env:ROUNDS' -or
    $job.steps[5].if -cne 'inputs.compare_native_archive' -or
    ($job.steps[5].run.Trim() -replace '\r') -cne ($liveW64 -replace '\r')) {
    throw 'The manual w64devkit benchmark must be read-only and split only live comparisons by kit.'
}
Write-Host '[OK] Manual w64devkit benchmark uses one packaging job or two independent lifecycle jobs.'
& "$PSScriptRoot/tests/Test-VersionResource.ps1"
& "$PSScriptRoot/tests/Test-WinLibsPackaging.ps1"
& "$PSScriptRoot/tests/Test-WinLibsLifecycle.ps1"
& "$PSScriptRoot/tests/Test-W64devkitLifecycle.ps1"
& "$PSScriptRoot/tests/Test-WinLibsArchiveBenchmark.ps1"
& "$PSScriptRoot/tests/Test-ReleaseReadinessFixtures.ps1"
& "$PSScriptRoot/tests/Test-DelphiRelease.ps1"
& "$PSScriptRoot/tests/Test-ReleaseManifest.ps1"
