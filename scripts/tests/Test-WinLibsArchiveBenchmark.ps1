#requires -Version 7.0
# Synthetic timings, text-only compiler trees and tiny ZIPs. Never run NSIS.
# -Native also builds and exercises the x86 reader with staged WinLibs tools.
# -Native uses the default parallel reader. Add -ParallelRestore:$false for sequential ZIPs.
[CmdletBinding()]
param([switch]$Native, [switch]$ParallelRestore)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$restoreOptions = @{}
if ($PSBoundParameters.ContainsKey('ParallelRestore')) {
    if (!$Native) { throw 'ZIP restoration fixtures require -Native.' }
    $restoreOptions.ParallelRestore = $ParallelRestore
}
$scripts = Split-Path -Parent $PSScriptRoot
. "$scripts/Import-BuildModules.ps1"
Import-Module "$scripts/WinLibsArchiveBenchmark.psm1" -Scope Local

function Assert-Rejected([scriptblock]$Action, [string]$Reason) {
    try { $null = & $Action }
    catch {
        if (!$_.Exception.Message.Contains($Reason)) { throw }
        return
    }
    throw "Expected rejection for '$Reason'."
}

$trials = @(Get-WinLibsArchiveTrials 3)
$first = 'winlibs-no-fonts/zlib,winlibs-no-fonts/reuse,winlibs-fonts/zlib,winlibs-fonts/reuse'
$second = 'winlibs-fonts/reuse,winlibs-fonts/zlib,winlibs-no-fonts/reuse,winlibs-no-fonts/zlib'
$order = $trials | ForEach-Object { "$($_.Variant)/$($_.Mode)" }
if (($order -join ',') -cne "$first,$second,$first" -or
    ($trials.Iteration -join ',') -cne '1,1,1,1,2,2,2,2,3,3,3,3' -or
    @(Get-WinLibsArchiveTrials 1).Count -ne 4) { throw 'Incorrect archive trial order.' }

$rows = @(foreach ($trial in $trials) {
    $i = $trial.Iteration - 1
    $zlib = $trial.Mode -ceq 'zlib'
    $seconds = if ($zlib) { @(240,250,280)[$i] } else { @(45,30,55)[$i] }
    $size = if ($zlib) { 100MB } elseif ($trial.Variant -ceq 'winlibs-fonts') { 106MB } else { 105MB }
    [pscustomobject]@{
        Variant = $trial.Variant; Mode = $trial.Mode; Iteration = $trial.Iteration
        VerifiedFiles = 12; InputBytes = 200MB; InstallerBytes = $size
        PeakWorkingSetBytes = 64MB; UniqueFiles = 4; CopiedFiles = 2
        PlanSeconds = 5; CompileSeconds = $seconds - 6; BinaryCheckSeconds = 1
        PackagingSeconds = $seconds; ExtractSeconds = 15; VerifySeconds = 2
        CleanupSeconds = 3; IterationSeconds = $seconds + 20
    }
})
$report = { Format-WinLibsArchiveReport $rows 3 }
$summary = & $report
if ($summary -cnotcontains '| Packaging including preparation and checks (s) | 250 | 45 | -220 |' -or
    $summary -cnotcontains '| NSIS peak (MiB) | 64 | 64 | 0 |' -or
    @($summary -match 'Targets met').Count -ne 1 -or @($summary -match 'Targets missed').Count -ne 1) {
    throw "Incorrect paired medians or size targets. $summary"
}
$smoke = Format-WinLibsArchiveReport $rows[0..3] 1
if (!($smoke -match 'smoke test') -or ($smoke -match 'median|Targets')) { throw 'A smoke test must not qualify.' }
$rows[1].PackagingSeconds = 60
$rows[6].PackagingSeconds = 60
if ((& $report) -match 'Targets met') { throw 'Packaging must be strictly below 60 seconds.' }
Assert-Rejected { Format-WinLibsArchiveReport $rows[0..10] 3 } 'Incomplete'
$rows[1].ExtractSeconds = $null
Assert-Rejected $report 'Invalid WinLibs archive metric'
$rows[1].ExtractSeconds = 15
$rows[1].VerifiedFiles++
Assert-Rejected $report 'Inconsistent'
$rows[1].VerifiedFiles--
$rows[0],$rows[1] = $rows[1],$rows[0]
Assert-Rejected $report 'Invalid WinLibs archive trial'
Write-Host '[OK] Alternating archive trial order, paired medians, smoke tests, size and time limits.'

# Use the production staging and include writers with fixture-only input.
$release = Get-ReleaseMetadata -Commit ('a' * 40)
$kits = Get-InstallerOptions $release | Where-Object { $_.Format -eq 'nsis' -and $_.Status -eq 'Available' }
foreach ($id in $kits.Variant) {
    $isWinLibs = $id -cin 'winlibs-no-fonts','winlibs-fonts'
    $archive = Resolve-WinLibsArchive $id
    if ($archive -ne $isWinLibs -or (Resolve-WinLibsArchive $id -FastPackaging) -or
        (Resolve-WinLibsArchive $id -Requested $false) -or
        (Resolve-WinLibsParallelRestore $archive) -ne $isWinLibs -or
        (Resolve-WinLibsParallelRestore $archive -Requested $false)) {
        throw "Wrong release, fast or fallback packaging for $id."
    }
    if ($isWinLibs) {
        if (!(Resolve-WinLibsArchive $id -Requested $true) -or !(Resolve-WinLibsParallelRestore $archive -Requested $true)) {
            throw "Explicit parallel ZIP selection failed for $id."
        }
    } else {
        Assert-Rejected { Resolve-WinLibsArchive $id -Requested $true } 'requires a WinLibs kit'
        Assert-Rejected { Resolve-WinLibsParallelRestore $archive -Requested $true } 'requires native WinLibs ZIPs'
    }
}
Write-Host '[OK] Parallel ZIP defaults only for both WinLibs kits. Sequential ZIP and grouped fallbacks remain available.'
$kit = $release.Installers['winlibs-no-fonts']
$spec = $kit.Toolchains.winlibs
$spec.tools = @{}
$staging = Get-Module ToolchainStaging
$windows = Get-Module WindowsBuild
$temp = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())
if ($Native) { $temp = (Resolve-Path -LiteralPath "$scripts/../build").ProviderPath }
$work = (New-Item -ItemType Directory -Path (Join-Path $temp ('WinLibs test ' + [IO.Path]::GetRandomFileName()))).FullName
$stage = Join-Path $work 'inputs'
$extracted = Join-Path $work 'extract with spaces'
$record = Join-Path $work 'staging/winlibs-no-fonts'
$payload = Join-Path $record 'payload'
try {
    $null = [IO.Directory]::CreateDirectory("$stage/installer")
    $null = [IO.Directory]::CreateDirectory("$extracted/WinLibsProbe")
    foreach ($pkg in $spec.packages) {
        $pkg.requiredFiles = @('version_info.txt')
        $pkg.url = "https://example.invalid/$($pkg.host).zip"
        $path = Join-Path $work "$($pkg.host).zip"
        $base = Join-Path $payload $pkg.installDirectory
        $triple = if ($pkg.host -ceq 'x86') { 'i686-w64-mingw32' } else { 'x86_64-w64-mingw32' }
        $null = [IO.Directory]::CreateDirectory("$base/lib/gcc/$triple/$($spec.compilerVersion)")
        $files = [ordered]@{
            'version_info.txt' = "test $($pkg.host)"
            "$triple/lib/default-manifest.o" = 'fixture'
            'path with spaces/a.h' = 'shared header' * 512
            'include/other.h' = 'shared header' * 512
        }
        if ($Native) {
            $files['empty.txt'] = ''
            $files['include/large.h'] = 'duplicate across multiple buffers' * 10000
        }
        $zip = [IO.Compression.ZipFile]::Open($path, [IO.Compression.ZipArchiveMode]::Create)
        try {
            $null = $zip.CreateEntry("$($pkg.root)/")
            foreach ($name in $files.Keys) {
                $file = Join-Path $base $name
                $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
                [IO.File]::WriteAllText($file, $files[$name])
                $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $file, "$($pkg.root)/$name")
            }
        } finally { $zip.Dispose() }
        $pkg.sha256 = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        & $staging { param($s,$p,$dir) Set-WinLibsSpecs $s $p $dir } $spec $pkg $base
    }
    [IO.File]::WriteAllText("$payload/toolchains/winlibs/default-runtime.txt", 'ucrt')
    $manifest = & $staging { param($r,$k,$dir) New-PayloadManifest $r $k $dir } $release $kit $payload
    $json = & $staging { param($m) ConvertTo-PayloadJson $m } $manifest
    [IO.File]::WriteAllText("$record/manifest.json", $json)
    $prepare = {
        & $windows { param($dir,$k,$m,$p) Write-ToolchainInclude $dir $k $m $p } $stage $kit $manifest $payload
    }
    & $prepare
    $uninstall = (Get-FileHash -LiteralPath "$stage/installer/WinLibsUninstall.nsh").Hash
    $grouped = [IO.File]::ReadAllText("$stage/installer/ToolchainFiles.nsh")
    if ($grouped.Contains('RestoreWinLibsArchive') -or !$grouped.Contains('File "${DEVCPP_PAYLOAD}\')) {
        throw 'Expected grouped files for the fallback.'
    }
    foreach ($id in 'winlibs-no-fonts','winlibs-fonts') {
        $layout = Get-InstallerLayout $release $id
        Assert-Rejected { Get-InstallerCompilerPlan $stage $layout $manifest -FastPackaging -WinLibsArchive } 'without -FastPackaging'
        Assert-Rejected { Get-InstallerCompilerPlan $stage $layout $manifest -WinLibsArchive:$false -WinLibsParallelRestore } 'requires native WinLibs ZIPs'
        Assert-Rejected { Get-InstallerCompilerPlan $stage $layout $manifest -FastPackaging -WinLibsParallelRestore } 'requires native WinLibs ZIPs'
        & $windows { Write-ToolchainInclude @args -WinLibsArchive } $stage $layout.Kit $manifest $payload
        $nativeInclude = [IO.File]::ReadAllText("$stage/installer/ToolchainFiles.nsh")
        if (!$nativeInclude.Contains('!insertmacro RestoreWinLibsArchive') -or
            $nativeInclude.Contains('File "${DEVCPP_PAYLOAD}\') -or
            ($grouped -creplace '(?s)!macro InstallBundledFiles.*?!macroend','') -cne
            ($nativeInclude -creplace '(?s)!macro InstallBundledFiles.*?!macroend','') -or
            (Get-FileHash -LiteralPath "$stage/installer/WinLibsUninstall.nsh").Hash -cne $uninstall) {
            throw "Incorrect install commands or changed repair, ownership or removal for $id."
        }
    }
    foreach ($id in 'no-compiler-no-fonts','w64devkit-no-fonts') {
        $layout = Get-InstallerLayout $release $id
        Assert-Rejected { Get-InstallerCompilerPlan $stage $layout $manifest -WinLibsArchive } 'requires a WinLibs kit'
        Assert-Rejected { Get-InstallerCompilerPlan $stage $layout $manifest -WinLibsParallelRestore } 'requires native WinLibs ZIPs'
    }
    & $prepare
    Write-Host '[OK] Both WinLibs defaults preserve the grouped fallback repair, ownership and removal commands.'
    $create = { New-WinLibsArchiveProbe $stage $manifest $spec.packages $work }
    $probe = & $create
    $expected = if ($Native) { 6 } else { 4 }
    if ($probe.UniqueFiles -ne $expected -or $probe.CopiedFiles -ne $expected -or
        (Get-FileHash -LiteralPath "$stage/installer/WinLibsUninstall.nsh").Hash -cne $uninstall) {
        throw 'Unexpected duplicate count or changed uninstall file.'
    }
    $lines = [IO.File]::ReadAllLines("$stage/installer/ToolchainFiles.nsh")
    if ($lines -cnotcontains '  SetCompress off' -or $lines -cnotcontains '  SetCompress auto' -or
        $lines -cnotcontains '!include "installer\WinLibsUninstall.nsh"' -or
        @($lines -match '^  File "WinLibsProbe\\').Count -ne 3) { throw 'Unexpected archive include.' }
    # Simulate only the File instructions from the generated text, without compiling anything.
    foreach ($line in $lines) {
        if ($line -cmatch '^  File "\$\{DEVCPP_PAYLOAD\}\\(.+)"$') {
            $relative = $Matches[1].Replace('\','/')
            $destination = Join-Path $extracted $relative
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
            [IO.File]::Copy((Join-Path $payload $relative), $destination)
        } elseif ($line -cmatch '^  File "WinLibsProbe\\(.+)"$') {
            [IO.File]::Copy("$stage/WinLibsProbe/$($Matches[1])", "$extracted/WinLibsProbe/$($Matches[1])")
        }
    }
    foreach ($pkg in $spec.packages) { $null = Get-ReleaseArchive $pkg $work -Offline }
    foreach ($name in 'copies.tsv','x86.zip') {
        $file = Join-Path $extracted "WinLibsProbe/$name"
        [IO.File]::AppendAllText($file, 'changed')
        Assert-Rejected { Expand-WinLibsArchiveProbe $extracted $probe } 'Changed WinLibs archive input'
        [IO.File]::Copy("$stage/WinLibsProbe/$name", $file, $true)
    }
    Expand-WinLibsArchiveProbe $extracted $probe
    Assert-PackagedToolchains $release 'winlibs-no-fonts' $extracted $work
    Assert-PackagedToolchains $release 'winlibs-fonts' $extracted $work
    & "$PSScriptRoot/Test-WinLibsPreparedInputs.ps1" -Work $work -Release $release -Manifest $manifest -Reference $extracted
    if (!$Native) { & "$PSScriptRoot/Test-WinLibsStreamBenchmark.ps1" -Work $work }
    if ($Native) {
        & "$PSScriptRoot/Test-NativeWinLibsArchive.ps1" -Work $work -Stage $stage -Probe $probe -Release $release `
            -Reference $extracted @restoreOptions
    }
    [IO.File]::WriteAllText("$extracted/toolchains/winlibs/ucrt/x64/include/other.h", 'changed')
    Assert-Rejected { Assert-PackagedToolchains $release 'winlibs-fonts' $extracted $work } 'differ from the verified'
    Write-Host '[OK] Duplicate paths within and across ZIPs, both specs, runtime, hashes and unchanged cache and uninstall list.'

    Remove-BuildStage $probe.Directory $stage
    & $prepare
    $source = Join-Path $work "$($spec.packages[0].host).zip"
    $original = [IO.File]::ReadAllBytes($source)
    [IO.File]::AppendAllText($source, 'changed')
    Assert-Rejected $create 'SHA-256 mismatch'
    foreach ($case in 'duplicate','missing','traversal') {
        Remove-BuildStage (Join-Path $stage 'WinLibsProbe') $stage
        [IO.File]::WriteAllBytes($source, $original)
        $zip = [IO.Compression.ZipFile]::Open($source, [IO.Compression.ZipArchiveMode]::Update)
        try {
            $prefix = $spec.packages[0].root
            switch ($case) {
                duplicate { $null = $zip.CreateEntry("$prefix/version_info.txt") }
                missing { $zip.GetEntry("$prefix/version_info.txt").Delete() }
                traversal { $null = $zip.CreateEntry("$prefix/../unexpected") }
            }
        } finally { $zip.Dispose() }
        $spec.packages[0].sha256 = (Get-FileHash -LiteralPath $source).Hash.ToLowerInvariant()
        $reason = if ($case -eq 'missing') { 'Incomplete WinLibs ZIP inventory' } else { 'Unmatched' }
        Assert-Rejected $create $reason
    }
    Write-Host '[OK] Tampered ZIP, copy map, corrupted restored file, wrong pin, duplicate, missing and unsafe entries rejected.'
} finally {
    Remove-BuildStage $work $temp
}
