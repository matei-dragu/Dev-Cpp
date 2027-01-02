#requires -Version 7.0
# Offline fixtures only. -Native also compiles the scanner and its x86 test
# host with the staged w64devkit. -Preprocess checks NSIS macro expansion only.
[CmdletBinding()]
param([switch]$Native, [switch]$Preprocess)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if ($Preprocess -and !$Native) { throw '-Preprocess requires -Native.' }
$scripts = Split-Path -Parent $PSScriptRoot
. "$scripts/Import-BuildModules.ps1"
Import-Module "$scripts/ArchiveBenchmark.psm1" -Scope Local
Import-Module "$scripts/W64devkitArchiveBenchmark.psm1" -Scope Local

function Assert-Rejected([scriptblock]$Action, [string]$Reason) {
    try { $null = & $Action }
    catch {
        if (!$_.Exception.Message.Contains($Reason)) { throw }
        return
    }
    throw "Expected rejection for '$Reason'."
}

$trials = @(Get-ArchiveBenchmarkTrials 3 w64devkit)
$first = 'w64devkit-no-fonts/solid-lzma,w64devkit-no-fonts/reuse,w64devkit-fonts/solid-lzma,w64devkit-fonts/reuse'
$second = 'w64devkit-fonts/reuse,w64devkit-fonts/solid-lzma,w64devkit-no-fonts/reuse,w64devkit-no-fonts/solid-lzma'
$order = $trials | ForEach-Object { "$($_.Variant)/$($_.Mode)" }
if (($order -join ',') -cne "$first,$second,$first" -or
    ($trials.Iteration -join ',') -cne '1,1,1,1,2,2,2,2,3,3,3,3' -or
    @(Get-ArchiveBenchmarkTrials 1 w64devkit).Count -ne 4) { throw 'Incorrect w64devkit archive trial order.' }
$rows = @(foreach ($trial in $trials) {
    $i = $trial.Iteration - 1
    $baseline = $trial.Mode -ceq 'solid-lzma'
    $seconds = if ($baseline) { @(240,250,280)[$i] } else { @(45,30,55)[$i] }
    $size = if ($baseline) { 100MB } elseif ($trial.Variant -ceq 'w64devkit-fonts') { 106MB } else { 105MB }
    [pscustomobject]@{
        Variant = $trial.Variant; Mode = $trial.Mode; Iteration = $trial.Iteration
        VerifiedFiles = 12; InputBytes = 200MB; InstallerBytes = $size; PeakWorkingSetBytes = 64MB
        PlanSeconds = 5; CompileSeconds = $seconds - 6; BinaryCheckSeconds = 1
        PackagingSeconds = $seconds; ExtractSeconds = 15; VerifySeconds = 2
        CleanupSeconds = 3; IterationSeconds = $seconds + 20
    }
})
$report = { Format-ArchiveBenchmarkReport $rows 3 w64devkit }
$summary = & $report
if ($summary -cnotcontains '| Packaging including preparation and checks (s) | 250 | 45 | -220 |' -or
    @($summary -match '^### w64devkit-').Count -ne 2 -or
    @($summary -match 'Targets met').Count -ne 1 -or @($summary -match 'Targets missed').Count -ne 1) {
    throw 'Wrong w64devkit paired medians or thresholds.'
}
$smoke = Format-ArchiveBenchmarkReport $rows[0..3] 1 w64devkit
if (!($smoke -match 'smoke test') -or ($smoke -match 'median|Targets')) { throw 'A smoke test must not qualify.' }
$rows[1].PackagingSeconds = 60
$rows[6].PackagingSeconds = 60
if ((& $report) -match 'Targets met') { throw 'Packaging must be strictly below 60 seconds.' }
Assert-Rejected { Format-ArchiveBenchmarkReport $rows[0..10] 3 w64devkit } 'Incomplete'
$rows[0].VerifiedFiles++
Assert-Rejected $report 'Inconsistent'
$rows[0].VerifiedFiles--
$rows[1].Mode = 'solid-lzma'
Assert-Rejected $report 'Invalid w64devkit archive trial'
Write-Host '[OK] w64devkit trial order, paired medians, time and size limits, missing and inconsistent results.'

$build = (Resolve-Path -LiteralPath "$scripts/../build").ProviderPath
$work = (New-Item -ItemType Directory -Path (Join-Path $build ('w64 test ' + [IO.Path]::GetRandomFileName()))).FullName
try {
    $release = Get-ReleaseMetadata -Commit ('a' * 40)
    $spec = $release.Installers['w64devkit-no-fonts'].Toolchains.w64devkit
    $spec.tools = @{}
    $pkg = $spec.packages[0]
    $pkg.requiredFiles = @('include/windows.h')
    $pkg.url = 'https://example.invalid/fixture.7z'
    $cache = [IO.Directory]::CreateDirectory("$work/downloads/w64devkit").FullName
    Copy-Item -LiteralPath "$build/downloads/7zip" -Destination "$work/downloads" -Recurse
    $reader = Get-ArchiveReader (Get-ToolchainMetadata -Offline).sevenZip "$work/downloads" $work -Offline
    $null = [IO.Directory]::CreateDirectory("$work/w64devkit/include")
    $null = [IO.Directory]::CreateDirectory("$work/w64devkit/share/nsis/Bin")
    [IO.File]::WriteAllText("$work/w64devkit/share/nsis/Bin/RegTool-amd64.bin", 'first text member')
    [IO.File]::WriteAllText("$work/w64devkit/share/nsis/Bin/makensis.exe", 'second text member')
    foreach ($name in 'README.md','Dockerfile','COPYING.MinGW-w64-runtime.txt','include/windows.h','include/with spaces.h') {
        [IO.File]::WriteAllText("$work/w64devkit/$name", "fixture $name")
    }
    [IO.File]::WriteAllText("$work/w64devkit/include/empty.h", '')
    [IO.File]::WriteAllText("$work/w64devkit/include/large [1].h", ('many buffers' * 60000))
    Push-Location -LiteralPath $work
    try {
        & $reader a -t7z -bso0 data.7z w64devkit
        if ($LASTEXITCODE) { throw 'Cannot create the tiny 7z fixture.' }
        # Windows cannot create the two directory spellings on disk. Reproduce
        # the upstream NSIS layout by renaming just one member inside the 7z.
        if ($IsWindows) {
            & $reader rn -bso0 data.7z w64devkit/share/nsis/Bin/makensis.exe w64devkit/share/nsis/bin/makensis.exe
            if ($LASTEXITCODE) { throw 'Cannot create the mixed-case directory fixture.' }
        }
    } finally { Pop-Location }
    # A text prefix simulates a nonzero 7z offset without creating an executable.
    $archive = "$cache/fixture.7z"
    [IO.File]::WriteAllBytes($archive, [Text.Encoding]::ASCII.GetBytes('test prefix') + [IO.File]::ReadAllBytes("$work/data.7z"))
    $pkg.sha256 = (Get-FileHash -LiteralPath $archive).Hash.ToLowerInvariant()
    $manifest = Invoke-ToolchainStaging -Release $release -Variant w64devkit-no-fonts -Build $work -Offline -PassThru
    $entries = Get-CheckedArchiveEntries $reader '-t7z' $archive ([Diagnostics.Stopwatch]::StartNew())
    $names = @($entries | ForEach-Object { $_.Groups[1].Value.Replace('\','/') })
    if ($IsWindows -and ($names -cnotcontains 'w64devkit/share/nsis/Bin/RegTool-amd64.bin' -or
        $names -cnotcontains 'w64devkit/share/nsis/bin/makensis.exe')) {
        throw 'Expected both Bin and bin in the archive.'
    }
    $archiveModule = Get-Module W64devkitArchive
    $order = @(& $archiveModule { Get-W64devkitArchiveOrder @args } $manifest $entries)
    if ($order.Count -ne $manifest.fileCount -or
        (Compare-Object (0..($manifest.fileCount - 1)) $order)) { throw 'Expected each repair row exactly once.' }

    # Even a second spelling with the correct size must not claim the same row.
    $alias = 'w64devkit/share/nsis/BIN/makensis.exe'
    $size = ($manifest.files | Where-Object path -IEQ "toolchains/$alias").size
    $extra = @{ path = "toolchains/$alias"; size = $size }
    $duplicate = @{ files = @($manifest.files) + $extra }
    Assert-Rejected {
        & $archiveModule { Get-W64devkitArchiveOrder @args } $duplicate $entries
    } 'Duplicate w64devkit manifest path'
    $second = [regex]::Match("Path = $alias`nSize = $size", '(?s)^Path = ([^\n]+)(\n.*)$')
    Assert-Rejected {
        & $archiveModule { Get-W64devkitArchiveOrder @args } $manifest (@($entries) + $second)
    } 'Unexpected w64devkit archive member'
    $extra.size++
    Assert-Rejected {
        & $archiveModule { Get-W64devkitArchiveOrder @args } @{ files = @($extra) } @($second)
    } 'Unexpected w64devkit archive member'
    Write-Host '[OK] Mixed-case NSIS directories map once per repair row. Duplicate paths and incorrect sizes rejected.'
    $null = [IO.Directory]::CreateDirectory("$work/build")
    Copy-Item -LiteralPath "$work/staging" -Destination "$work/build" -Recurse
    foreach ($id in 'w64devkit-no-fonts','w64devkit-fonts') {
        $layout = Get-InstallerLayout $release $id
        $stage = Join-Path $work $id
        $null = [IO.Directory]::CreateDirectory("$stage/installer")
        # Exercise both grouped paths without NSIS or a compiler.
        $plan = & (Get-Module WindowsBuild) {
            param($repo,$stage,$layout,$manifest)
            function Build-ToolchainScanner { [IO.File]::WriteAllText("$stage/installer/ToolchainScan.dll", 'fixture') }
            function Get-InstallerPayload { 'installer/ToolchainFiles.nsh' }
            $fast = Get-InstallerCompilerPlan $stage $layout $manifest -FastPackaging
            if ($fast.Mode -cne 'store' -or $fast.Archive -or '/DDEVCPP_FAST_PACKAGING' -cnotin $fast.Arguments -or
                '/DDEVCPP_W64DEVKIT_ARCHIVE' -cin $fast.Arguments) {
                throw "Unexpected fast packaging for $($layout.Kit.Id)."
            }
            Get-InstallerCompilerPlan $stage $layout $manifest -W64devkitArchive:$false
        } $work $stage $layout $manifest
        $include = "$stage/installer/ToolchainFiles.nsh"
        $before = [IO.File]::ReadAllText($include)
        $index = (Get-FileHash -LiteralPath "$stage/installer/ToolchainRepair.dat").Hash
        $prepare = { New-W64devkitArchiveProbe $stage $manifest $spec.packages $cache $plan }
        if ($plan.Mode -cne 'solid-lzma' -or $plan.Archive -or '/DDEVCPP_W64DEVKIT_ARCHIVE' -cin $plan.Arguments) {
            throw "Expected the grouped solid LZMA fallback for $id."
        }
        $wrongPin = $pkg.Clone()
        $wrongPin.sha256 = '0' * 64
        Assert-Rejected { New-W64devkitArchiveProbe $stage $manifest @($wrongPin) $cache $plan } 'archive identity'
        $badCache = [IO.Directory]::CreateDirectory("$stage/bad-cache").FullName
        Assert-Rejected { New-W64devkitArchiveProbe $stage $manifest $spec.packages $badCache $plan } 'Missing offline archive'
        [IO.File]::WriteAllText("$badCache/fixture.7z", 'invalid')
        Assert-Rejected { New-W64devkitArchiveProbe $stage $manifest $spec.packages $badCache $plan } 'SHA-256 mismatch'
        $plan.Mode = 'store'
        Assert-Rejected $prepare 'solid LZMA'
        $plan.Mode = 'solid-lzma'
        [IO.File]::WriteAllText($include, $before.Replace('  File "', '  Unexpected "'))
        Assert-Rejected $prepare 'file group'
        [IO.File]::WriteAllText($include, $before)
        $probe = & $prepare
        $after = [IO.File]::ReadAllText($include)
        $body = '(?s)!macro InstallBundledFiles.*?!macroend'
        if (($before -creplace $body,'') -cne ($after -creplace $body,'') -or
            (Get-FileHash -LiteralPath "$stage/installer/ToolchainRepair.dat").Hash -cne $index -or
            $after.Contains('File "${DEVCPP_PAYLOAD}\') -or
            $after -cnotmatch '  SetCompress off\r?\n  File "W64devkitProbe\\fixture\.7z"\r?\n  SetCompress auto' -or
            $plan.Arguments[0] -cne '/DDEVCPP_LARGE_PAYLOAD' -or
            ('/DDEVCPP_FONTS' -cin $plan.Arguments) -ne $layout.Kit.Fonts) {
            throw "Unexpected NSIS commands or changed ownership, repair or removal checks for $id."
        }
        # Reproduce the single stored File directive. No installer is built.
        $root = [IO.Directory]::CreateDirectory("$stage/Extracted kit").FullName
        Copy-Item -LiteralPath $probe.Directory -Destination $root -Recurse
        $embedded = "$root/W64devkitProbe/fixture.7z"
        $expand = { Expand-W64devkitArchiveProbe $root $probe $reader }
        [IO.File]::AppendAllText($embedded,'changed')
        Assert-Rejected $expand 'SHA-256 mismatch'
        [IO.File]::Copy("$stage/W64devkitProbe/fixture.7z",$embedded,$true)
        & $expand
        Assert-PackagedToolchains $release $id $root $work
        Assert-Rejected $expand 'probe contents'
        [IO.File]::AppendAllText("$root/toolchains/w64devkit/include/windows.h",'changed')
        Assert-Rejected { Assert-PackagedToolchains $release $id $root $work } 'differ'
        Write-Host "[OK] $id package commands, exact manifest, tamper checks and unchanged repair and uninstall data."
    }
    if ($Native) {
        & "$PSScriptRoot/Test-NativeW64devkitArchive.ps1" -Work $work -Release $release -Manifest $manifest `
            -Reader $reader -Preprocess:$Preprocess
    }
    $null = Get-ReleaseArchive $pkg $cache -Offline
} finally {
    Remove-BuildStage $work $build
}
