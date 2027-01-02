#requires -Version 7.0
<#
.SYNOPSIS
Exercise staging offline with tiny archive fixtures and the cached 7-Zip reader.
.PARAMETER NativeRepair
On Windows, use the staged w64devkit and local NSIS to test repair on a synthetic WinLibs tree.
#>
[CmdletBinding()]
param([switch]$NativeRepair)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Import-BuildModules.ps1"
$repo = Split-Path -Parent $PSScriptRoot
$build = Join-Path $repo 'build'
$test = Join-Path $build ('.staging-test-' + [IO.Path]::GetRandomFileName())

function Assert-Rejected([scriptblock]$Action, [string]$Reason) {
    try { & $Action }
    catch {
        if ($_.Exception.Message -notmatch $Reason) { throw }
        return
    }
    throw "Expected staging failure matching '$Reason'."
}

function Get-FixtureContent([string]$Path) {
    # Exercise two full hash read buffers and a one-byte tail.
    if ($Path -ceq 'kit/include/windows.h') { return ('h' * 32KB) + 'x' }
    return $Path
}

function New-Archive([string]$Path, [string[]]$Files) {
    $archive = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($file in $Files) {
            $writer = [IO.StreamWriter]::new($archive.CreateEntry($file).Open())
            try { $writer.Write((Get-FixtureContent $file)) } finally { $writer.Dispose() }
        }
    } finally { $archive.Dispose() }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Assert-RepairIndex([string]$Directory, $Manifest) {
    $include = [IO.File]::ReadAllText("$Directory/ToolchainFiles.nsh")
    if ($include -cnotmatch '(?m)^!define BUNDLE_SHA256 "([0-9a-fA-F]{64})"\r?$') {
        throw 'Missing NSIS bundle ownership token.'
    }
    $token = $Matches[1]
    $digest = (Get-FileHash -LiteralPath "$Directory/ToolchainRepair.dat" -Algorithm SHA256).Hash
    if (!$include.Contains('!define REPAIR_SHA256 "' + $digest + '"') -or
        !$include.Contains('!define REPAIR_COUNT ' + $Manifest.fileCount) -or
        !$include.Contains('!define REPAIR_BYTES ' + $Manifest.totalBytes) -or
        !$include.Contains('!define REPAIR_STAGE "' + $Manifest.variant + '"')) {
        throw 'NSIS does not pin the verified compiler repair index.'
    }
    $data = [IO.File]::ReadAllBytes("$Directory/ToolchainRepair.dat")
    $lines = [Text.Encoding]::ASCII.GetString($data).Split("`n")
    $header = "DevCppRepair`t1`t$($Manifest.variant)`t$token`t$($Manifest.fileCount)`t$($Manifest.totalBytes)"
    if ($lines[0] -cne $header -or $lines.Length -ne $Manifest.fileCount + 2 -or $lines[-1] -ne '') {
        throw 'Unexpected repair header, file count or line endings.'
    }
    $prefix = "toolchains/$($Manifest.packages[0].toolchain)/"
    for ($i = 0; $i -lt $Manifest.fileCount; $i++) {
        $record = $lines[$i + 1].Split("`t")
        $file = $Manifest.files[$i]
        if ($record.Length -ne 3 -or $record[0] -cne $file.sha256 -or $record[1] -cne [string]$file.size -or
            ($prefix + $record[2]) -cne $file.path) {
            throw "Incorrect repair record for '$($file.path)'."
        }
    }
}

$null = New-Item -ItemType Directory -Path $test
try {
    $cache = Join-Path $test 'downloads'
    $null = [IO.Directory]::CreateDirectory($cache)
    Copy-Item -LiteralPath "$build/downloads/7zip" -Destination $cache -Recurse
    $plan = Read-DistributionYaml -Path "$repo/installer/release.yaml" -Offline
    $config = Read-DistributionYaml -Path "$repo/installer/toolchains.yaml" -Offline
    $combined = 'all-compilers-no-fonts'
    # Exercise the real distribution layout plus a synthetic non-GCC package.
    # No test executable is launched and the real archive cache stays untouched.
    $config.toolchains['test-clang'] = @{
        name = 'Test Clang'; enabled = $true; version = '1.0'; compiler = 'clang'
        compilerVersion = '21.1.0'; multilib = $true; hostOS = 'windows'; targetOS = 'windows'
        packages = @(@{ host = 'x64'; targets = @('x86','x64') })
    }
    $plan.installers.variants[$combined].toolchains += 'test-clang'
    $expected = @{}
    foreach ($id in $plan.installers.variants[$combined].toolchains) {
        $spec = $config.toolchains[$id]
        $null = [IO.Directory]::CreateDirectory((Join-Path $cache $id))
        $groups = @{ '' = $spec }
        if ($spec.Contains('runtimes')) {
            $groups = $spec.runtimes
            $expected["toolchains/$id/default-runtime.txt"] = $spec.defaultRuntime
        }
        foreach ($runtime in $groups.Keys) {
            foreach ($pkg in $groups[$runtime].packages) {
                $archiveName = if ($runtime) { "$runtime-$($pkg.host)" } else { $pkg.host }
                $pkg['root'] = 'kit'
                $pkg['format'] = 'zip'
                $pkg['url'] = "https://example.invalid/$archiveName.zip"
                $pkg['requiredFiles'] = @('include/windows.h')
                $tools = $config.compilerFamilies[$spec.compiler].tools.Clone()
                if ($spec.Contains('tools')) {
                    foreach ($role in $spec.tools.Keys) { $tools[$role] = $spec.tools[$role] }
                }
                $names = @($tools.Values | Sort-Object -Unique | ForEach-Object { "bin/$_.exe" })
                $names += 'include/windows.h', 'COPYING', 'lib/runtime.dll'
                $names += 'share/Bin/one.exe', 'share/bin/two.exe'
                $prefix = "toolchains/$id"
                if ($runtime) {
                    $prefix += "/$runtime"
                    $names += "lib/$runtime.txt"
                }
                if ($groups[$runtime].packages.Count -gt 1) { $prefix += "/$($pkg.host)" }
                if ($id -eq 'w64devkit') {
                    $names += 'COPYING.MinGW-w64-runtime.txt', 'README.md', 'Dockerfile'
                }
                if ($id -eq 'winlibs') {
                    # Sort a subdirectory between two files with the same parent.
                    $names += 'version_info.txt', 'include/a.h', 'include/nested/b.h'
                    $triple = if ($pkg.host -eq 'x86') { 'i686-w64-mingw32' } else { 'x86_64-w64-mingw32' }
                    $gcc = "lib/gcc/$triple/$($spec.compilerVersion)"
                    $names += "$triple/lib/default-manifest.o", "$gcc/crtend.o"
                    $rule = Get-Content -LiteralPath "$repo/installer/winlibs-$($spec.version).specs"
                    $expected["$prefix/$gcc/specs"] = ($rule -join "`n") + "`n`n"
                }
                foreach ($name in $names) { $expected["$prefix/$name"] = Get-FixtureContent "kit/$name" }
                $pkg['sha256'] = New-Archive "$cache/$id/$archiveName.zip" ($names | ForEach-Object { "kit/$_" })
            }
        }
    }
    $config | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath "$test/tools.yaml" -Encoding utf8
    $plan | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath "$test/release.yaml" -Encoding utf8
    $release = Get-ReleaseMetadata -Path "$test/release.yaml" -ToolchainsPath "$test/tools.yaml" -Commit ''
    $options = @{ Release = $release; Build = $test; Offline = $true; Variant = $combined }
    Assert-Rejected { Invoke-ToolchainStaging @options -CheckOnly } 'Missing staged'
    if (Test-Path -LiteralPath "$test/staging") { throw 'CheckOnly created a staging directory.' }
    $created = Invoke-ToolchainStaging @options -PassThru
    $stage = Join-Path $test "staging/$combined"
    $record = Join-Path $stage 'manifest.json'
    $original = [IO.File]::ReadAllText($record)
    $inventory = ConvertFrom-Json -InputObject $original
    if ($inventory.fileCount -ne $expected.Count -or $inventory.files.Count -ne $expected.Count -or
        $inventory.totalBytes -ne ($inventory.files | Measure-Object -Property size -Sum).Sum -or
        !$expected.Contains('toolchains/test-clang/bin/clang++.exe') -or $original.Contains($test)) {
        throw 'Incorrect inventory totals, tool names or host-specific paths.'
    }
    foreach ($id in 'winlibs', 'mingw-builds') {
        $packages = @($inventory.packages | Where-Object toolchain -EQ $id)
        if ($packages.Count -ne 2 -or @($packages.runtime -cne 'ucrt').Count -or
            (Compare-Object @('x86','x64') $packages.host)) {
            throw "Incorrect runtime inventory for $id."
        }
    }
    foreach ($file in $inventory.files) {
        $path = Join-Path "$stage/payload" $file.path
        if (!$expected.Contains($file.path) -or [IO.File]::ReadAllText($path) -cne $expected[$file.path] -or
            $file.sha256 -ne (Get-FileHash -LiteralPath $path).Hash -or $file.size -ne (Get-Item -LiteralPath $path).Length) {
            throw "Incorrect inventory entry $($file.path)."
        }
        $expected.Remove($file.path)
    }
    Invoke-ToolchainStaging @options -Force
    if ($original -cne [IO.File]::ReadAllText($record)) { throw 'Non-deterministic manifest.' }
    $checked = Invoke-ToolchainStaging @options -CheckOnly -PassThru
    foreach ($manifest in $created, $checked) {
        # Keep the original PowerShell encoding as an independent reference.
        $reference = ConvertTo-Json -InputObject $manifest -Depth 8 -Compress
        if (![string]::Equals($reference, $original, [StringComparison]::Ordinal)) {
            throw 'Staging must preserve the exact manifest encoding and file order.'
        }
    }
    $sorted = [string[]]$inventory.files.path
    [array]::Sort($sorted, [StringComparer]::Ordinal)
    if (![Linq.Enumerable]::SequenceEqual($sorted, [string[]]$inventory.files.path, [StringComparer]::Ordinal)) {
        throw 'Inventory paths are not in ordinal order.'
    }
    Write-Host '[OK] Repeatable combined stage, split hosts, licenses, runtime files and Clang fixture.'

    # A trailing separator and partial last batch must leave the inventory unchanged.
    $hashBatches = {
        & (Get-Module ToolchainStaging) {
            param($root)
            Get-PayloadInventory $root (Get-PayloadFiles $root) -BatchSize 5
        } "$stage/payload/"
    }
    $locked = [IO.File]::Open("$stage/payload/toolchains/test-clang/COPYING", 'Open', 'Read', 'None')
    try {
        Assert-Rejected $hashBatches 'COPYING|Incomplete SHA-256'
    } finally { $locked.Dispose() }
    $batched = & $hashBatches
    if ($batched.TotalBytes -ne $created.totalBytes -or
        (ConvertTo-Json -InputObject $batched.Files -Depth 8 -Compress) -cne
        (ConvertTo-Json -InputObject $created.files -Depth 8 -Compress)) {
        throw 'Hash batches changed the verified inventory or file order.'
    }
    Write-Host '[OK] Hash batches reject unreadable files and reproduce the complete ordered inventory on retry.'

    $installed = Join-Path $test 'installed kit'
    Copy-Item -LiteralPath "$stage/payload" -Destination $installed -Recurse
    [IO.File]::WriteAllText("$installed/devcpp.exe", 'application')
    Assert-PackagedToolchains $release $combined $installed $test
    # Even a logically equivalent JSON document must fail the exact comparison.
    [IO.File]::WriteAllText($record, $original + ' ')
    try {
        Assert-Rejected { Invoke-ToolchainStaging @options -CheckOnly } 'Stale metadata'
        Assert-Rejected { Assert-PackagedToolchains $release $combined $installed $test } 'differ'
    } finally { [IO.File]::WriteAllText($record, $original) }
    $extraTool = "$installed/toolchains/unexpected.dll"
    [IO.File]::WriteAllText($extraTool, 'extra')
    Assert-Rejected { Assert-PackagedToolchains $release $combined $installed $test } 'differ'
    [IO.File]::Delete($extraTool)
    $header = "$installed/toolchains/test-clang/include/windows.h"
    $stamp = [IO.File]::GetLastWriteTimeUtc($header)
    $bytes = [IO.File]::ReadAllBytes($header)
    $bytes[-1] = $bytes[-1] -bxor 1
    [IO.File]::WriteAllBytes($header, $bytes)
    [IO.File]::SetLastWriteTimeUtc($header, $stamp)
    Assert-Rejected { Assert-PackagedToolchains $release $combined $installed $test } 'differ'
    [IO.File]::Copy("$stage/payload/toolchains/test-clang/include/windows.h", $header, $true)
    Assert-PackagedToolchains $release $combined $installed $test
    $notice = "$installed/toolchains/test-clang/COPYING"
    [IO.File]::WriteAllText($notice, 'kit/copying') # Same length as kit/COPYING.
    Assert-Rejected { Assert-PackagedToolchains $release $combined $installed $test } 'differ'
    [IO.File]::Delete($notice)
    Assert-Rejected { Assert-PackagedToolchains $release $combined $installed $test } 'differ'
    Write-Host '[OK] Added, modified and missing packaged toolchain files rejected.'

    $marker = Join-Path $stage 'payload/toolchains/winlibs/default-runtime.txt'
    [IO.File]::WriteAllText($marker, 'msvcrt')
    Assert-Rejected { Invoke-ToolchainStaging @options -CheckOnly } 'Incorrect default runtime'
    [IO.File]::WriteAllText($marker, 'ucrt')
    $license = Join-Path $stage 'payload/toolchains/test-clang/COPYING'
    $extra = Join-Path $stage 'payload/unexpected.dll'
    [IO.File]::WriteAllText($extra, 'extra')
    Assert-Rejected { Invoke-ToolchainStaging @options -CheckOnly } 'changed payload'
    [IO.File]::Delete($extra)
    [IO.File]::WriteAllText($license, 'kit/copying')
    Assert-Rejected { Invoke-ToolchainStaging @options -CheckOnly } 'changed payload'
    [IO.File]::Delete($license)
    Assert-Rejected { Invoke-ToolchainStaging @options -CheckOnly } 'changed payload'
    [IO.File]::WriteAllText($license, 'kit/COPYING')
    $kind = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
    $link = New-Item -ItemType $kind -Path "$stage/payload/linked" -Target $cache
    try {
        Assert-Rejected { Get-PayloadFiles $link.FullName } 'Link in compiler payload'
        Assert-Rejected { Invoke-ToolchainStaging @options -CheckOnly } 'Link in compiler payload'
        Assert-Rejected { Invoke-ToolchainStaging @options -Force } 'Link in compiler payload'
    } finally { $link.Delete() }
    $temporary = Join-Path $test 'temporary'
    $null = [IO.Directory]::CreateDirectory($temporary)
    $readonly = Join-Path $temporary 'readonly.txt'
    [IO.File]::WriteAllText($readonly, 'temporary')
    [IO.File]::SetAttributes($readonly, [IO.FileAttributes]::ReadOnly)
    $null = New-Item -ItemType $kind -Path "$temporary/linked" -Target $cache
    Remove-BuildStage $temporary $test
    if ((Test-Path -LiteralPath $temporary) -or !(Test-Path -LiteralPath "$cache/7zip")) {
        throw 'Cleanup must remove read-only entries and leave link targets intact.'
    }
    $spec = $release.Installers[$combined].Toolchains['test-clang']
    $spec.version = '2.0'
    Assert-Rejected { Invoke-ToolchainStaging @options -CheckOnly } 'Stale metadata'
    $spec.version = '1.0'
    Invoke-ToolchainStaging @options -CheckOnly
    Write-Host '[OK] Added, modified and missing files, links and changed metadata rejected.'

    # Break the last archive after earlier packages have been extracted.
    $pkg = $spec.packages[0]
    $pin = $pkg.sha256
    $archive = Join-Path $cache 'test-clang/x64.zip'
    [IO.File]::AppendAllText($archive, 'corrupt')
    Assert-Rejected { Invoke-ToolchainStaging @options -Force } 'SHA-256 mismatch'
    [IO.File]::Delete($archive)
    Assert-Rejected { Invoke-ToolchainStaging @options -Force } 'Missing offline archive'
    foreach ($bad in @(
        @{ names = @('kit/../escape'); reason = 'Unsafe archive path' }
        @{ names = @('kit/A.dll','kit/a.dll'); reason = 'Duplicate archive file' }
        @{ names = @('kit/lib','kit/Lib/runtime.dll'); reason = 'Conflicting file and directory' }
        @{ names = @('kit/COPYING'); reason = 'Missing or empty' }
    )) {
        $pkg.sha256 = New-Archive $archive $bad.names
        Assert-Rejected { Invoke-ToolchainStaging @options -Force } $bad.reason
        [IO.File]::Delete($archive)
    }
    $pkg.sha256 = $pin
    Invoke-ToolchainStaging @options -CheckOnly
    if ($original -cne [IO.File]::ReadAllText($record) -or
        (Get-ChildItem -LiteralPath $test -Force -Filter '.stage-*')) {
        throw 'Failed staging changed the previous output or left temporary files.'
    }
    Write-Host '[OK] Invalid inputs rejected without replacing the previous stage.'

    $options.Variant = 'no-compiler-no-fonts'
    $empty = Join-Path $test "staging/$($options.Variant)"
    $null = [IO.Directory]::CreateDirectory($empty)
    Assert-Rejected { Invoke-ToolchainStaging @options -Force } 'unmanaged'
    [IO.Directory]::Delete($empty)
    Invoke-ToolchainStaging @options
    $emptyManifest = Invoke-ToolchainStaging @options -CheckOnly -PassThru
    $reference = ConvertTo-Json -InputObject $emptyManifest -Depth 8 -Compress
    if ([IO.Directory]::GetFileSystemEntries("$empty/payload").Count -ne 0 -or
        ![string]::Equals($reference, [IO.File]::ReadAllText("$empty/manifest.json"), [StringComparison]::Ordinal)) {
        throw 'Compiler-free payload must be empty and preserve the original manifest encoding.'
    }
    $options.Variant = 'winlibs-fonts'
    $shared = Invoke-ToolchainStaging @options -PassThru
    if ($shared.variant -cne 'winlibs-no-fonts' -or (Test-Path -LiteralPath "$test/staging/winlibs-fonts")) {
        throw 'Font variants must share a single compiler stage.'
    }
    $options.Variant = 'winlibs-no-fonts'
    Invoke-ToolchainStaging @options -CheckOnly
    Assert-PackagedToolchains $release 'winlibs-fonts' "$test/staging/winlibs-no-fonts/payload" $test

    # Exercise the real generator with a tiny stage, without running NSIS.
    $root = "$test/staging/winlibs-no-fonts/payload"
    $null = [IO.Directory]::CreateDirectory("$test/installer")
    $index = "$test/installer/ToolchainRepair.dat"
    $removal = "$test/installer/WinLibsUninstall.nsh"
    $directive = '!include "installer\WinLibsUninstall.nsh"'
    foreach ($variant in 'no-compiler-no-fonts', 'no-compiler-fonts') {
        $null = Get-InstallerCompilerPlan $test (Get-InstallerLayout $release $variant)
        if ((Test-Path -LiteralPath $index) -or (Test-Path -LiteralPath $removal) -or
            (Test-Path -LiteralPath "$test/installer/ToolchainScan.dll")) {
            throw "Unexpected compiler files for $variant."
        }
    }
    $w64 = Invoke-ToolchainStaging -Release $release -Build $test -Offline -Variant w64devkit-no-fonts -PassThru
    $indexHashes = @{}
    foreach ($manifest in $w64, $shared) {
        $payload = "$test/staging/$($manifest.variant)/payload"
        $fontVariant = $manifest.variant -replace '-no-fonts$', '-fonts'
        foreach ($variant in $manifest.variant, $fontVariant) {
            $kit = $release.Installers[$variant]
            & (Get-Module WindowsBuild) { Write-ToolchainInclude @args } $test $kit $manifest $payload
            Assert-RepairIndex "$test/installer" $manifest
            $lines = [IO.File]::ReadAllLines("$test/installer/ToolchainFiles.nsh")
            $first = [array]::IndexOf($lines, '!macro RemoveBundledFiles') + 1
            if ($kit.StageId -ceq 'winlibs-no-fonts') {
                if (!$first -or $lines[$first] -cne $directive -or $lines[$first + 1] -cne '  IfErrors bundle_locked' -or
                    @($lines -ceq $directive).Count -ne 1 -or ($lines -match '^\s*Delete\b')) {
                    throw "Expected the direct include before the locked-file check for $variant."
                }
                $hash = (Get-FileHash -LiteralPath $removal).Hash
                if (!$kit.Fonts) { $removalHash = $hash }
                elseif ($hash -cne $removalHash) { throw 'Fonts changed the WinLibs uninstall commands.' }
                [IO.File]::Delete($removal)
            } elseif ((Test-Path -LiteralPath $removal) -or $lines -ccontains $directive -or
                @($lines -cmatch '^  Delete ').Count -ne $manifest.fileCount) {
                throw "Expected inline removal for $variant."
            }
            $hash = (Get-FileHash -LiteralPath $index).Hash
            if (!$kit.Fonts) { $indexHashes[$variant] = $hash }
            elseif ($hash -cne $indexHashes[$kit.StageId]) { throw "Fonts changed the repair index for $variant." }
            [IO.File]::Delete($index)
        }
    }
    Write-Host '[OK] Both compiler repair indexes match the verified inventory and are identical across font variants.'

    $kit = $release.Installers[$options.Variant]
    $generate = {
        & (Get-Module WindowsBuild) { Write-ToolchainInclude @args } $test $kit $shared $root
    }
    $entry = $shared.files | Where-Object path -Like '*/include/a.h' | Select-Object -First 1
    # Generation must reuse the manifest even when a file cannot be opened again.
    $locked = [IO.File]::Open((Join-Path $root $entry.path), 'Open', 'Read', 'None')
    try { & $generate } finally { $locked.Dispose() }
    $plainHash = $indexHashes[$shared.variant]
    if ((Get-FileHash -LiteralPath $index).Hash -cne $plainHash) { throw 'Non-deterministic repair index.' }
    foreach ($bad in @(
        @{ target = $shared; key = 'schemaVersion'; value = 1; reason = 'incompatible staging manifest' }
        @{ target = $shared; key = 'fileCount'; value = 1; reason = 'incompatible staging manifest' }
        @{ target = $shared; key = 'totalBytes'; value = 1; reason = 'repair byte count' }
        @{ target = $entry; key = 'size'; value = -1; reason = 'Invalid repair size' }
        @{ target = $entry; key = 'sha256'; value = ('z' * 64); reason = 'Invalid repair size or SHA-256' }
        @{ target = $entry; key = 'sha256'; value = ('a' * 63); reason = 'Invalid repair size or SHA-256' }
        @{ target = $entry; key = 'path'; value = 'toolchains/winlibs/../escape'; reason = 'Unsafe NSIS payload path' }
        @{ target = $entry; key = 'path'; value = $shared.files[0].path; reason = 'file list differs' }
    )) {
        $saved = $bad.target[$bad.key]
        try {
            $bad.target[$bad.key] = $bad.value
            Assert-Rejected $generate $bad.reason
        } finally { $bad.target[$bad.key] = $saved }
    }
    if ((Get-FileHash -LiteralPath $index).Hash -cne $plainHash -or
        (Get-FileHash -LiteralPath $removal).Hash -cne $removalHash) {
        throw 'Rejected input replaced the repair index or the uninstall list.'
    }
    Write-Host '[OK] Invalid repair records, totals, unsafe paths and duplicates rejected.'
    $lines = Get-Content -LiteralPath "$test/installer/ToolchainFiles.nsh"
    $parents = $shared.files.path | ForEach-Object { [IO.Path]::GetDirectoryName($_).Replace('/', '\') } | Sort-Object -Unique
    $groups = $parents | ForEach-Object { '  File "${DEVCPP_PAYLOAD}\' + $_ + '\*"' }
    # Reconstruct each Delete target, including when a nested directory
    # separates two files in the same parent or both architectures use a name.
    $deletes = [Collections.Generic.List[string]]::new()
    $parent = $null
    $commands = [IO.File]::ReadAllLines($removal)
    foreach ($line in $commands) {
        if ($line -cmatch '^  StrCpy \$BundleParent "\$INSTDIR\\([^"]+)"$') {
            if ($parent -ceq $Matches[1]) { throw "Repeated compiler directory assignment: $line" }
            $parent = $Matches[1]
        } elseif ($line -match '^\s*Delete\b') {
            if (!$parent -or $line -cnotmatch '^  Delete "\$BundleParent\\([^"\\]+)"$') {
                throw "Unexpected compiler removal instruction: $line"
            }
            $deletes.Add(($parent + '\' + $Matches[1]).Replace('\', '/'))
        } else { throw "Unexpected command in the WinLibs uninstall list: $line" }
    }
    if ((Compare-Object $groups @($lines -cmatch '^  File ') -CaseSensitive) -or
        ![Linq.Enumerable]::SequenceEqual([string[]]$shared.files.path, $deletes, [StringComparer]::Ordinal) -or
        $lines -match '^\s*RMDir\s+/r') {
        throw 'Expected one nonrecursive File per directory and one exact Delete per manifest file in order.'
    }
    $extra = Join-Path $root "$($kit.Toolchains.winlibs.packages[0].installDirectory)/include/unlisted.h"
    [IO.File]::WriteAllText($extra, 'extra')
    Assert-Rejected $generate 'Compiler payload file list differs'
    # Replacing a file leaves the count unchanged.
    $missing = Join-Path $root 'toolchains/winlibs/default-runtime.txt'
    $runtime = [IO.File]::ReadAllText($missing)
    [IO.File]::Delete($missing)
    Assert-Rejected $generate 'Compiler payload file list differs'
    [IO.File]::Delete($extra)
    Assert-Rejected $generate 'Compiler payload file list differs'
    [IO.File]::WriteAllText($missing, $runtime)
    Write-Host '[OK] Both WinLibs kits use the same exact removal paths. w64devkit retains inline removal.'
    Write-Host '[OK] NSIS groups verified directories and rejects changes to the file list.'

    # Probe copies of the real generated include. No compiler or installer runs here.
    Import-Module "$PSScriptRoot/WinLibsPackaging.psm1" -Scope Local -Force
    $trials = @(Get-WinLibsPackagingTrials 3)
    if (($trials.Strategy -join ',') -cne 'Grouped,Recursive,Recursive,Grouped,Grouped,Recursive' -or
        ($trials.Iteration -join ',') -cne '1,1,2,2,3,3') { throw 'Incorrect paired benchmark order.' }
    $probeStage = Join-Path $test 'probe'
    $null = [IO.Directory]::CreateDirectory("$probeStage/installer")
    $include = "$probeStage/installer/ToolchainFiles.nsh"
    $source = Join-Path $probeStage 'staged script.nsi'
    $original = "# WinLibs test — no trailing newline`r`nSectionEnd"
    [IO.File]::WriteAllText($source, $original)
    $startUtc = [datetime]::new(2026, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
    $compilation = @{ StartedUtc = $startUtc; ExitedUtc = $startUtc.AddSeconds(12.5); Seconds = 13.0 }
    $uninstallTrials = @(Get-WinLibsPackagingTrials 1 -CompareUninstall)
    $bufferTrials = @(Get-WinLibsPackagingTrials 1 -CompareBuffers)
    $readerTrials = @(Get-WinLibsPackagingTrials 1 -CompareVersionReaders)
    $readerTrials += @(Get-WinLibsPackagingTrials 1 winlibs-no-fonts,winlibs-fonts -CompareVersionResource)
    $probeRemoval = "$probeStage/installer/WinLibsUninstall.nsh"
    Copy-Item -LiteralPath $removal -Destination $probeRemoval
    foreach ($trial in @(Get-WinLibsPackagingTrials 1) + $uninstallTrials + $bufferTrials + $readerTrials) {
        Copy-Item -LiteralPath "$test/installer/ToolchainFiles.nsh" -Destination $include -Force
        $prefix = Set-WinLibsPackagingProbe $probeStage $shared $trial $source
        $lastMarker = '!appendfile "' + [IO.Path]::GetFileName($prefix) + '.script-end" "1"'
        $expectedScript = "$original`r`n"
        if ($trial -in $bufferTrials) { $expectedScript += "FileBufSize $($trial.BufferMiB)`r`n" }
        if ($trial -in $readerTrials) { $expectedScript += "FileBufSize 32`r`n" }
        if ([IO.File]::ReadAllText($source) -cne $original -or
            [IO.File]::ReadAllText("$prefix.nsi") -cne "$expectedScript$lastMarker`r`n") {
            throw 'Unexpected script changes, buffer directive or final marker in the private script copy.'
        }
        $marked = [IO.File]::ReadAllLines($include)
        $plain = [string[]]($marked -cnotmatch '^!appendfile ')
        $expected = [string[]]$lines
        if ($trial.Strategy -eq 'Recursive') {
            $start = [array]::IndexOf($expected, '!macro InstallBundledFiles')
            $end = [array]::IndexOf($expected, '!macroend')
            $expected = $expected[0..$start] + '  SetOutPath "$INSTDIR\toolchains\winlibs"' +
                '  File /r "${DEVCPP_PAYLOAD}\toolchains\winlibs\*"' + $expected[$end..($expected.Count - 1)]
        } elseif ($trial.InlineUninstall) {
            $position = [array]::IndexOf($expected, $directive)
            $expected = $expected[0..($position - 1)] + $commands + $expected[($position + 1)..($expected.Count - 1)]
        }
        $name = [IO.Path]::GetFileName($prefix)
        $start = [array]::IndexOf($marked, '!macro RemoveBundledFiles') + 1
        $end = [array]::IndexOf($marked, '  IfErrors bundle_locked') - 1
        $count = if ($trial.InlineUninstall) { $commands.Length } else { 1 }
        if ($end - $start - 1 -ne $count -or
            $marked[$start] -cne ('!appendfile "' + $name + '.delete-start" "1"') -or
            $marked[$end] -cne ('!appendfile "' + $name + '.delete-end" "1"')) {
            throw 'The uninstall timing markers must surround only the removal commands or their include.'
        }
        if (![Linq.Enumerable]::SequenceEqual([string[]]$expected, $plain, [StringComparer]::Ordinal) -or
            (Get-FileHash -LiteralPath $probeRemoval).Hash -cne $removalHash) {
            throw "Unexpected changes to the $($trial.Strategy) include."
        }
        $readProbe = { Read-WinLibsPackagingProbe $prefix $compilation }
        Assert-Rejected $readProbe 'Missing or repeated'
        $time = $startUtc.AddSeconds(1)
        foreach ($marker in $marked -cmatch '^!appendfile ') {
            if ($marker -cnotmatch '^!appendfile "([^"\\/]+)" "1"$') { throw 'Invalid timing marker.' }
            $path = Join-Path $probeStage $Matches[1]
            [IO.File]::WriteAllText($path, '1')
            [IO.File]::SetLastWriteTimeUtc($path, $time)
            $time = $time.AddSeconds(2)
        }
        Assert-Rejected $readProbe "Missing or repeated NSIS timing marker 'script-end'"
        [IO.File]::WriteAllText("$prefix.script-end", '1')
        [IO.File]::SetLastWriteTimeUtc("$prefix.script-end", $time)
        $probe = & $readProbe
        if ($probe.ScriptEndUtc -ne $time -or $probe.FileSeconds -ne 2 -or $probe.DeleteSeconds -ne 2 -or
            $probe.AfterScriptSeconds -ne 3.5 -or $probe.OtherCompileSeconds -ne 5.5) {
            throw 'Incorrect NSIS probe durations.'
        }
        $compilation.Seconds = 7.0
        Assert-Rejected $readProbe 'exceed the measured compilation time'
        $compilation.Seconds = 13.0
        [IO.File]::SetLastWriteTimeUtc("$prefix.script-end", $compilation.ExitedUtc.AddSeconds(1))
        Assert-Rejected $readProbe 'outside the compiler process'
        [IO.File]::SetLastWriteTimeUtc("$prefix.script-end", $time.AddSeconds(-3))
        Assert-Rejected $readProbe 'out of order'
        [IO.File]::AppendAllText("$prefix.script-end", '1')
        Assert-Rejected $readProbe 'Missing or repeated'
        [IO.File]::SetLastWriteTimeUtc("$prefix.files-start", $startUtc.AddSeconds(-1))
        Assert-Rejected $readProbe 'outside the compiler process'
        [IO.File]::SetLastWriteTimeUtc("$prefix.files-start", $time)
        Assert-Rejected $readProbe 'out of order'
        [IO.File]::AppendAllText("$prefix.files-start", '1')
        Assert-Rejected $readProbe 'Missing or repeated'
    }
    $badBuffer = $bufferTrials[0].PSObject.Copy()
    foreach ($invalid in 0,128,"32`r`nFileBufSize 1") {
        $badBuffer.BufferMiB = $invalid
        Assert-Rejected { Set-WinLibsPackagingProbe $probeStage $shared $badBuffer $source } 'Invalid WinLibs output buffer trial'
    }
    $badBuffer = $readerTrials[-1].PSObject.Copy()
    $badBuffer.BufferMiB = 16
    Assert-Rejected { Set-WinLibsPackagingProbe $probeStage $shared $badBuffer $source } 'Invalid WinLibs output buffer trial'
    $badBuffer.BufferMiB = 32
    $badBuffer.VersionReader = 'Direct'
    Assert-Rejected { Set-WinLibsPackagingProbe $probeStage $shared $badBuffer $source } 'Invalid WinLibs output buffer trial'
    Write-Host '[OK] Buffer trials vary FileBufSize and reader trials on both kits use 32 MiB before the final marker.'
    $changed = [string[]]$lines.Clone()
    $changed[[array]::IndexOf($changed, '!macro InstallBundledFiles') + 1] = '  ClearErrors'
    [IO.File]::WriteAllLines($include, $changed)
    Assert-Rejected { Set-WinLibsPackagingProbe $probeStage $shared $trials[1] $source } 'Unexpected WinLibs file group'
    $changed = [string[]]$lines.Clone()
    $changed[[array]::IndexOf($lines, $directive)] = '!include "installer\other.nsh"'
    [IO.File]::WriteAllLines($include, $changed)
    Assert-Rejected { Set-WinLibsPackagingProbe $probeStage $shared $uninstallTrials[0] $source } 'Unexpected WinLibs include'
    [IO.File]::WriteAllLines($include, [string[]]$lines)
    foreach ($change in @(
        @{ position = 0; line = '  ClearErrors' }
        @{ position = 1; line = '  Delete "$BundleParent\*"' }
    )) {
        $changed = $commands.Clone()
        $changed[$change.position] = $change.line
        [IO.File]::WriteAllLines($probeRemoval, $changed)
        foreach ($trial in $uninstallTrials) {
            Assert-Rejected { Set-WinLibsPackagingProbe $probeStage $shared $trial $source } 'Unexpected WinLibs uninstall instruction'
        }
    }
    Write-Host '[OK] WinLibs comparisons preserve removal paths, measure time to compiler exit and reject invalid markers.'

    # Reproduce size observations independently of filesystem caching and process scheduling.
    $endUtc = $probe.ScriptEndUtc
    $binary = @{ Length = 100L; LastWriteTimeUtc = $endUtc.AddSeconds(3.25) }
    $readOutput = { Get-WinLibsOutputProfile $compilation $endUtc $binary }
    $compilation.OutputSizes = @(
        @{ Utc = $endUtc.AddSeconds(0.5); Bytes = 0L }
        @{ Utc = $endUtc.AddSeconds(1); Bytes = 50L }
        @{ Utc = $endUtc.AddSeconds(2); Bytes = 100L }
    )
    $observed = & $readOutput
    if ($observed.OutputFirstSeenSeconds -ne 0.5 -or $observed.OutputGrowthSeconds -ne 1.5 -or
        $observed.OutputFirstBytes -ne 0 -or $observed.OutputLastBytes -ne 100 -or
        $observed.OutputIncreases -ne 2 -or $observed.OutputFinalSizeToExitSeconds -ne 1.5 -or
        $observed.OutputLastWriteToExitSeconds -ne 0.25) {
        throw 'Incorrect output growth or compiler exit timing.'
    }
    # A preallocated file can shrink and regain its final size before the last write.
    $compilation.OutputSizes += @{ Utc = $endUtc.AddSeconds(2.5); Bytes = 90L }
    $compilation.OutputSizes += @{ Utc = $endUtc.AddSeconds(3); Bytes = 100L }
    if ((& $readOutput).OutputFinalSizeToExitSeconds -ne 0.5) { throw 'Stale final size observation.' }
    $compilation.OutputSizes = @($compilation.OutputSizes[2])
    $observed = & $readOutput
    if ($null -ne $observed.OutputGrowthSeconds -or $observed.OutputIncreases -ne 0 -or
        $observed.OutputFinalSizeToExitSeconds -ne 1.5) { throw 'Unexpected growth for a single visible size.' }
    $compilation.OutputSizes = @(
        @{ Utc = $endUtc.AddSeconds(1); Bytes = 20L }
        @{ Utc = $compilation.ExitedUtc.AddMilliseconds(1); Bytes = 100L }
    )
    $observed = & $readOutput
    if ($observed.OutputLastBytes -ne 20 -or $null -ne $observed.OutputFinalSizeToExitSeconds) {
        throw 'A post-exit sample contributed to output timings.'
    }
    $compilation.OutputSizes = @()
    $binary.LastWriteTimeUtc = $endUtc.AddSeconds(-1)
    if ((& $readOutput).Values.Where({ $null -ne $_ }).Count) { throw 'Missing observations must stay unavailable.' }
    $compilation.OutputSizes = @(@{ Utc = $endUtc; Bytes = 2L }, @{ Utc = $endUtc.AddSeconds(-1); Bytes = 3L })
    Assert-Rejected $readOutput 'out of order'
    Write-Host '[OK] WinLibs output profiling handles growth, preallocation, missed observations and exit races.'

    # CPU and net bytes must use the first observation and the last increase.
    # The later truncation and post-exit poll must affect neither rate.
    $compilation.OutputSizes = @(
        @{ Utc = $endUtc; Bytes = 1MB; CpuSeconds = 4.0 }
        @{ Utc = $endUtc.AddSeconds(2); Bytes = 101MB; CpuSeconds = 6.5 }
        @{ Utc = $endUtc.AddSeconds(3); Bytes = 80MB; CpuSeconds = 6.9 }
        @{ Utc = $endUtc.AddSeconds(4); Bytes = 150MB; CpuSeconds = 7.5 }
    )
    $observed = & $readOutput
    if ($observed.GrowthCpuSeconds -ne 2.5 -or $observed.GrowthCpuPercent -ne 125 -or
        $observed.GrowthMiBPerSecond -ne 50) { throw 'Incorrect CPU or throughput during output growth.' }
    $compilation.OutputSizes[1].CpuSeconds = 4.0
    if ((& $readOutput).GrowthCpuPercent -ne 0) { throw 'Lost a valid zero CPU delta.' }
    $compilation.OutputSizes[1].CpuSeconds = 3.5
    Assert-Rejected $readOutput 'CPU time went backwards'
    $compilation.OutputSizes[1].CpuSeconds = $null
    $observed = & $readOutput
    if ($null -ne $observed.GrowthCpuSeconds -or $null -ne $observed.GrowthCpuPercent -or
        $observed.GrowthMiBPerSecond -ne 50) { throw 'Missing CPU counter affected the growth rate.' }
    $compilation.OutputSizes[1].Utc = $endUtc
    $compilation.OutputSizes[1].CpuSeconds = 4.0
    $observed = & $readOutput
    if ($null -ne $observed.GrowthMiBPerSecond -or $null -ne $observed.GrowthCpuPercent) {
        throw 'Unexpected rates with no elapsed time.'
    }

    $writeStage = Join-Path $test 'write reference'
    $null = [IO.Directory]::CreateDirectory($writeStage)
    $write = Measure-WinLibsSequentialWrite $writeStage (1MB + 17) 2
    if ($write.Iteration -ne 2 -or $write.Bytes -ne (1MB + 17) -or $write.WriteSeconds -le 0 -or
        $write.FlushSeconds -lt 0 -or $write.FlushedMiBPerSecond -le 0 -or
        $write.BufferedMiBPerSecond -lt $write.FlushedMiBPerSecond -or
        (Get-ChildItem -LiteralPath $writeStage -Force)) {
        throw 'Incorrect sequential write size, timing or cleanup.'
    }
    Write-Host '[OK] WinLibs CPU and growth rates, missing counters and partial-block sequential writes.'

    if ($NativeRepair) {
        if (!$IsWindows) { throw 'Native NSIS repair tests require Windows.' }
        $nsis = (Read-DistributionYaml -Path "$repo/installer/dependencies.yaml" -Offline).dependencies.nsis
        & "$PSScriptRoot/tests/Test-CompilerRepair.ps1" -Stage $test -Payload $root -Manifest $shared `
            -Compiler "$build/dependencies/nsis/$($nsis.version)/$($nsis.executable)"
    }

    $overrides = @($shared.files | Where-Object path -Like '*/specs')
    if ($overrides.Count -ne $shared.packages.Count) { throw 'Expected one GCC override per WinLibs package.' }
    $winlibs = $release.Installers[$options.Variant].Toolchains['winlibs']
    # Pin a well-formed ZIP with an unsafe entry to exercise each worker's
    # extraction error after both archive checksums have passed.
    $winlibsRecord = "$test/staging/winlibs-no-fonts/manifest.json"
    $before = [IO.File]::ReadAllText($winlibsRecord)
    foreach ($pkg in $winlibs.packages) {
        $url = $pkg.url
        $pin = $pkg.sha256
        $badName = "unsafe-$($pkg.host).zip"
        try {
            $pkg.url = "https://example.invalid/$badName"
            $pkg.sha256 = New-Archive "$cache/winlibs/$badName" @('kit/../escape')
            Assert-Rejected { Invoke-ToolchainStaging @options -Force } "winlibs \($($pkg.host)\).*Unsafe archive path"
        } finally {
            $pkg.url = $url
            $pkg.sha256 = $pin
        }
        if ($before -cne [IO.File]::ReadAllText($winlibsRecord) -or
            (Get-ChildItem -LiteralPath $test -Force -Filter '.stage-*')) {
            throw "Failed $($pkg.host) extraction changed the previous stage or left temporary files."
        }
        Invoke-ToolchainStaging @options -CheckOnly
    }
    Write-Host '[OK] Both WinLibs workers report invalid archives and preserve the verified stage.'

    $pinnedVersion = $winlibs.version
    $winlibs.version = '17.0.0-r1'
    Assert-Rejected { Invoke-ToolchainStaging @options -CheckOnly } 'Review the WinLibs GCC'
    $winlibs.version = $pinnedVersion
    $override = Join-Path $root $overrides[0].path
    [IO.File]::WriteAllText($override, 'changed')
    Assert-Rejected { Assert-PackagedToolchains $release 'winlibs-fonts' $root $test } 'incorrect WinLibs specs'
    [IO.File]::Delete($override)
    Assert-Rejected { Invoke-ToolchainStaging @options -CheckOnly } 'incorrect WinLibs specs.*-Force'
    Invoke-ToolchainStaging @options -Force
    $object = $shared.files | Where-Object path -Like '*/default-manifest.o' | Select-Object -First 1
    [IO.File]::Delete((Join-Path $root $object.path))
    Assert-Rejected { Invoke-ToolchainStaging @options -CheckOnly } 'Missing or empty WinLibs object'
    Write-Host '[OK] Both WinLibs kits require the corrected GCC specs and manifest objects.'
    Write-Host '[OK] Unmanaged directory protected and compiler-free payload empty.'
} finally {
    Remove-BuildStage $test $build
}
