#requires -Version 7.0
# Called only by Test-WinLibsArchiveBenchmark.ps1 -Native, inside its private fixture.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Work,
    [Parameter(Mandatory)][string]$Stage,
    [Parameter(Mandatory)]$Probe,
    [Parameter(Mandatory)]$Release,
    [Parameter(Mandatory)][string]$Reference,
    [switch]$ParallelRestore = $true
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$bin = Join-Path $repo 'build/staging/winlibs-no-fonts/payload/toolchains/winlibs/ucrt/x86/bin'
if (!$IsWindows -or ![IO.File]::Exists("$bin/gcc.exe") -or ![IO.File]::Exists("$bin/libarchive-13.dll")) {
    throw 'Native fixtures require the staged WinLibs x86 compiler and libarchive on Windows.'
}

function Invoke-FixtureTool([string]$Program, [string[]]$Arguments, [switch]$SystemPath) {
    $start = [Diagnostics.ProcessStartInfo]::new($Program)
    $start.WorkingDirectory = $Work
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.Environment['PATH'] = "$env:SystemRoot\System32;$env:SystemRoot"
    if (!$SystemPath) { $start.Environment['PATH'] = "$bin;" + $start.Environment['PATH'] }
    foreach ($arg in $Arguments) { $start.ArgumentList.Add($arg) }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        if (!$process.WaitForExit(30000)) { $process.Kill($true); throw "$Program timed out." }
        if ($process.ExitCode) { throw "$Program failed with exit code $($process.ExitCode)." }
        $output.Result.Trim()
    } finally { $process.Dispose() }
}

$flags = '-m32','-std=c11','-Os','-Wall','-Wextra','-Werror','-static-libgcc'
$dll = Join-Path $Work 'WinLibsArchive.dll'
$driver = Join-Path $Work 'WinLibsArchiveHost.exe'
$readerFlags = $flags
if ($ParallelRestore) { $readerFlags += '-DDEVCPP_WINLIBS_PARALLEL_RESTORE' }
$null = Invoke-FixtureTool "$bin/gcc.exe" ($readerFlags + @('-shared','-Wl,--kill-at',
    "$repo/installer/WinLibsArchive.c","$bin/libarchive-13.dll",'-lbcrypt','-o',$dll))
$null = Invoke-FixtureTool "$bin/gcc.exe" ($flags + @('-municode',"$PSScriptRoot/WinLibsArchiveHost.c",'-o',$driver))

$source = (New-Item -ItemType Directory -Path "$Work/native inputs").FullName
$kit = Join-Path $Work 'native kit Ă'
$parent = [IO.Directory]::CreateDirectory("$kit/toolchains").FullName
$root = Join-Path $parent 'winlibs'
$names = 'ToolchainRepair.dat','x86.zip','x64.zip','copies.tsv'
$pins = @{}
foreach ($name in $names) {
    if ($name -eq 'ToolchainRepair.dat') {
        [IO.File]::Copy("$Stage/installer/$name", "$source/$name")
        $pins[$name] = (Get-FileHash -LiteralPath "$Stage/installer/$name").Hash
    } else {
        [IO.File]::Copy("$($Probe.Directory)/$name", "$source/$name")
        $pins[$name] = $Probe.Digests[$name]
    }
}

function Assert-Restore([int]$Expected, [string]$Case, [hashtable]$Hashes = $pins, [string]$Destination = $root) {
    $actual = Invoke-FixtureTool $driver (@($bin,$dll,$source,$Destination) + $Hashes[$names])
    if ($actual -cne "$Expected") { throw "$Case expected $Expected, received '$actual'." }
    if ($Expected -lt 0 -and $Expected -ne -4 -and (Test-Path -LiteralPath $Destination)) {
        throw "$Case left a partial output."
    }
}

Assert-Restore 1 'Reconstruct'
# Simulate the three ordinary NSIS File commands, then compare the complete
# output with the same staged manifest as the PowerShell reference.
$referenceFiles = Get-PayloadFiles "$Reference/toolchains/winlibs"
foreach ($file in $referenceFiles) {
    if ($file -eq 'default-runtime.txt' -or $file.Replace('\','/').EndsWith('/specs')) {
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName("$root/$file"))
        [IO.File]::Copy("$Reference/toolchains/winlibs/$file", "$root/$file")
    }
}
Assert-PackagedToolchains $Release 'winlibs-no-fonts' $kit $Work
Assert-PackagedToolchains $Release 'winlibs-fonts' $kit $Work
Assert-Restore -4 'Existing output'
[IO.File]::WriteAllText("$root/ucrt/x64/include/other.h", 'changed')
foreach ($name in 'x86/path with spaces/a.h','x86/include/other.h','x64/path with spaces/a.h') {
    if ([IO.File]::ReadAllText("$root/ucrt/$name") -cne ('shared header' * 512)) { throw "Aliased $name." }
}
Remove-BuildStage $root $parent
Write-Host '[OK] Native x86 ZIP reconstruction, both kit manifests, empty and multi-buffer files, independent copies.'

# First keep the original pins, including when the changes would still form
# valid ZIP or text input. Then pin deliberately invalid synthetic inputs to
# exercise the reader and its cleanup independently of the outer hashes.
foreach ($name in $names) {
    $path = Join-Path $source $name
    $bytes = [IO.File]::ReadAllBytes($path)
    try {
        [IO.File]::AppendAllText($path, 'changed')
        $status = if ($name -eq 'ToolchainRepair.dat') { -2 } else { -3 }
        Assert-Restore $status "Changed $name"
    } finally { [IO.File]::WriteAllBytes($path, $bytes) }
}
$alias = Join-Path $Work 'linked.zip'
$null = New-Item -ItemType HardLink -Path $alias -Target "$source/x86.zip"
try { Assert-Restore -3 'Hard-linked input' } finally { [IO.File]::Delete($alias) }
$junction = New-Item -ItemType Junction -Path "$Work/redirect" -Target $parent
try {
    Assert-Restore -4 'Junction parent' -Destination (Join-Path $junction.FullName 'winlibs')
    if (Test-Path -LiteralPath $root) { throw 'Wrote through a junction.' }
} finally { [IO.Directory]::Delete($junction.FullName) }
Write-Host '[OK] All four input pins enforced. Rejected hard links, redirected parents and existing destinations.'

function Assert-InvalidInput([string]$Name, [int]$Expected, [string]$Case, [scriptblock]$Change) {
    $path = Join-Path $source $Name
    $original = [IO.File]::ReadAllBytes($path)
    try {
        & $Change $path
        $hashes = $pins.Clone()
        $hashes[$Name] = (Get-FileHash -LiteralPath $path).Hash
        if ($hashes[$Name] -eq $pins[$Name]) { throw "$Case did not change the fixture." }
        Assert-Restore $Expected $Case $hashes
    } finally { [IO.File]::WriteAllBytes($path, $original) }
}

foreach ($bad in '../escape','NUL.txt','other:stream','end.','name\file','a//b','other.h ','OTHER.H') {
    Assert-InvalidInput 'ToolchainRepair.dat' -2 "Invalid inventory $bad" {
        param($file)
        $text = [IO.File]::ReadAllText($file)
        $new = if ($bad -eq 'OTHER.H') { $text.Replace('include/large.h', 'include/OTHER.H') }
               else { $text.Replace('include/other.h', "include/$bad") }
        [IO.File]::WriteAllText($file, $new)
    }
}
Assert-InvalidInput 'ToolchainRepair.dat' -2 'Wrong byte total' {
    param($file)
    $lines = [IO.File]::ReadAllText($file).Split("`n")
    $lines[0] += '0'
    [IO.File]::WriteAllText($file, ($lines -join "`n"))
}
Assert-InvalidInput 'ToolchainRepair.dat' -2 'Truncated inventory' {
    param($file)
    [IO.File]::WriteAllText($file, [IO.File]::ReadAllText($file).TrimEnd())
}
foreach ($entry in 'mingw32/../outside','mingw64/wrong-root','mingw32/version_info.txt','mingw32/unlisted') {
    Assert-InvalidInput 'x86.zip' -5 "Unexpected entry $entry" {
        param($file)
        $zip = [IO.Compression.ZipFile]::Open($file, [IO.Compression.ZipArchiveMode]::Update)
        try { $null = $zip.CreateEntry($entry) } finally { $zip.Dispose() }
    }
}
foreach ($replacement in 'fake x64','wrong size') {
    Assert-InvalidInput 'x64.zip' -6 "Damaged second ZIP ($replacement)" {
        param($file)
        $zip = [IO.Compression.ZipFile]::Open($file, [IO.Compression.ZipArchiveMode]::Update)
        try {
            $zip.GetEntry('mingw64/version_info.txt').Delete()
            $stream = $zip.CreateEntry('mingw64/version_info.txt').Open()
            try { $stream.Write([Text.Encoding]::ASCII.GetBytes($replacement)) } finally { $stream.Dispose() }
        } finally { $zip.Dispose() }
    }
}
Assert-InvalidInput 'x64.zip' -6 'Truncated second ZIP' {
    param($file)
    [IO.File]::WriteAllBytes($file, [byte[]](0..9))
}
if ($ParallelRestore) {
    # Neither worker reaches a file. Remove the shared directory and prefer the x86 error.
    $broken = $pins.Clone()
    try {
        foreach ($name in 'x86.zip','x64.zip') {
            [IO.File]::WriteAllBytes("$source/$name", [byte[]](0..9))
            $broken[$name] = (Get-FileHash -LiteralPath "$source/$name").Hash
        }
        Assert-Restore -5 'Both ZIPs truncated' $broken
    } finally {
        foreach ($name in 'x86.zip','x64.zip') { [IO.File]::Copy("$($Probe.Directory)/$name","$source/$name",$true) }
    }
}
Write-Host '[OK] Invalid inventories, ZIP paths, duplicate entries, wrong sizes and changed bytes rejected without partial output.'

$prefix = 'toolchains/winlibs/ucrt'
foreach ($mutation in 'duplicate','missing','traversal','unknown','chain','different','extra','case','malformed') {
    Assert-InvalidInput 'copies.tsv' -7 "Invalid copy map ($mutation)" {
        param($file)
        $lines = [IO.File]::ReadAllLines($file)
        switch ($mutation) {
            duplicate { $lines += $lines[0] }
            missing   { $lines = $lines[1..($lines.Count - 1)] }
            traversal { $lines[0] = "$prefix/x86/path with spaces/a.h`t$prefix/../../escape" }
            unknown   { $lines[0] = "$prefix/x86/unknown`t$prefix/x86/include/other.h" }
            chain     { $lines = $lines -replace 'x86/path with spaces/a\.h(?=\t.*/x64/include/other\.h$)', 'x86/include/other.h' }
            different { $lines[0] = "$prefix/x86/version_info.txt`t$prefix/x86/include/other.h" }
            extra     { $lines[0] = "$prefix/x86/version_info.txt`ttoolchains/winlibs/default-runtime.txt" }
            case      { $lines[0] = $lines[0].Replace('ucrt/', 'UCRT/') }
            malformed { $lines[0] = 'missing tab' }
        }
        [IO.File]::WriteAllLines($file, $lines)
    }
}
Assert-Restore 1 'Clean retry after failures'
Remove-BuildStage $root $parent
Write-Host '[OK] Invalid and incomplete copy maps rejected. A clean retry after failures succeeded.'

# Prepare both actual compiler plans, stopping before NSIS. The synthetic
# payload contains no binaries. Only the build tools and their dependency
# records come from the staged x86 compiler.
$driver = Join-Path $Work 'WinLibsInstallHost.exe'
$null = Invoke-FixtureTool "$bin/gcc.exe" ($flags + @('-municode',"$PSScriptRoot/WinLibsInstallHost.c",'-o',$driver))
$tools = Get-Content -LiteralPath "$repo/build/staging/winlibs-no-fonts/manifest.json" -Raw | ConvertFrom-Json -AsHashtable
$fixture = Join-Path $Work 'fixture'
$cache = [IO.Directory]::CreateDirectory("$fixture/build/downloads/winlibs").FullName
$null = [IO.Directory]::CreateDirectory("$fixture/build/staging")
$null = [IO.Directory]::CreateDirectory("$fixture/installer")
Copy-Item -LiteralPath "$Work/staging/winlibs-no-fonts" -Destination "$fixture/build/staging" -Recurse
foreach ($name in 'x86.zip','x64.zip') { [IO.File]::Copy("$Work/$name", "$cache/$name") }
foreach ($name in 'WinLibsArchive.c','WinLibsArchive.h') {
    [IO.File]::Copy("$repo/installer/$name", "$fixture/installer/$name")
}
$inventory = Get-Content -LiteralPath "$Work/staging/winlibs-no-fonts/manifest.json" -Raw | ConvertFrom-Json -AsHashtable
function Assert-Install([string]$Expected, [int]$Existing = 1) {
    $actual = Invoke-FixtureTool $driver @($scanner,$source,$root,$indexPin,$inventory.fileCount,$Existing,"$Work/backup") -SystemPath
    if ($actual -cne $Expected -or (Test-Path -LiteralPath "$Work/backup")) {
        throw "Expected pending/damaged/result '$Expected', received '$actual'."
    }
}

# Exercise the production default unless the caller explicitly selects a reader.
$planOptions = @{}
if ($PSBoundParameters.ContainsKey('ParallelRestore')) { $planOptions.WinLibsParallelRestore = $ParallelRestore }
$expectedMode = if ($ParallelRestore) { 'winlibs-zip-parallel' } else { 'winlibs-zip' }
$plans = [ordered]@{}
foreach ($variant in 'winlibs-no-fonts','winlibs-fonts') {
    $layout = Get-InstallerLayout $Release $variant
    $output = Join-Path $Work $variant
    $null = [IO.Directory]::CreateDirectory("$output/installer")
    [IO.File]::Copy("$repo/installer/ToolchainScan.c", "$output/installer/ToolchainScan.c")
    if (!$layout.Kit.Fonts) {
        # The ordinary scanner must still compile without the archive headers.
        & (Get-Module WindowsBuild) { Build-ToolchainScanner @args } $output $tools
        if (!(Get-Item -LiteralPath "$output/installer/ToolchainScan.dll").Length) { throw 'Empty scanner.' }
    }
    $plan = & (Get-Module WindowsBuild) {
        param($repo,$compilerBin,$toolStage,$stage,$layout,$manifest,$options)
        $copyRuntime = ${function:Copy-WinLibsRuntime}
        function Get-ScannerBin { $compilerBin }
        function Copy-WinLibsRuntime { & $copyRuntime $args[0] $toolStage $args[2] }
        Get-InstallerCompilerPlan $stage $layout $manifest @options
    } $fixture $bin $tools $output $layout $inventory $planOptions
    if ($plan.Mode -cne $expectedMode -or '/DDEVCPP_WINLIBS_ARCHIVE' -cnotin $plan.Arguments -or
        '/DDEVCPP_LARGE_PAYLOAD' -cnotin $plan.Arguments -or
        ('/DDEVCPP_FONTS' -cin $plan.Arguments) -ne $layout.Kit.Fonts) { throw "Wrong flags for $variant." }
    $plans[$variant] = $plan
}

function Test-NativeInputs($variant, $output, $plan) {
    # Both readers produce the same files. Check the built DLL independently of its mode label.
    $imports = Invoke-FixtureTool "$bin/objdump.exe" @('-p', "$output/WinLibs/WinLibsArchive.dll")
    if ($imports.Contains('CreateThreadpoolWork') -ne $ParallelRestore -or
        $imports.Contains('WaitForThreadpoolWorkCallbacks') -ne $ParallelRestore) {
        throw "Unexpected ZIP reader for $variant ($expectedMode)."
    }
    # Recreate 7-Zip's private file tree from the exact generated file list.
    $raw = Join-Path $output 'inspected'
    $plugins = Join-Path $raw '$PLUGINSDIR'
    $source = [IO.Directory]::CreateDirectory("$plugins/WinLibs").FullName
    $scanner = Join-Path $plugins 'ToolchainScan.dll'
    [IO.File]::Copy("$output/installer/ToolchainScan.dll", $scanner)
    [IO.File]::Copy("$output/installer/ToolchainRepair.dat", "$source/ToolchainRepair.dat")
    $indexPin = $plan.Archive.Digests['ToolchainRepair.dat']
    $repair = [IO.File]::ReadAllText("$repo/installer/ToolchainRepair.nsh")
    $macro = [regex]::Match($repair, '(?s)!macro RestoreWinLibsArchive\b(.*?)!macroend').Groups[1].Value
    if ($macro -cnotmatch '(?s)SetOutPath "\$PLUGINSDIR\\WinLibs".*?SetCompress off\s+File "WinLibs\\x86\.zip"\s+File "WinLibs\\x64\.zip"\s+SetCompress auto' -or
        $macro -cnotmatch '::RestoreCompiler\(p \$RepairPlan, w "\$PLUGINSDIR\\WinLibs"\) i\.r0') {
        throw 'Missing ZIP storage or scanner call in the WinLibs setup macro.'
    }
    $commands = $macro.Replace('  !include "installer\WinLibsFiles.nsh"',
        [IO.File]::ReadAllText("$output/installer/WinLibsFiles.nsh")) -split '\r?\n'
    foreach ($line in $commands) {
        if ($line -cmatch '^\s*File "WinLibs\\([a-zA-Z0-9_.-]+)"$') {
            [IO.File]::Copy("$output/WinLibs/$($Matches[1])", "$source/$($Matches[1])")
        }
    }
    [IO.File]::AppendAllText("$source/x86.specs", 'changed')
    Assert-Rejected { Expand-WinLibsInstaller $raw $plan.Archive } 'Changed WinLibs archive input'
    [IO.File]::Copy("$output/WinLibs/x86.specs", "$source/x86.specs", $true)
    Expand-WinLibsInstaller $raw $plan.Archive
    Assert-PackagedToolchains $Release $variant $raw $Work
    [IO.File]::AppendAllText("$source/x64.specs", 'changed')
    Assert-Install "$($inventory.fileCount) 0 -7" 0
    if ([IO.Directory]::Exists($root)) { throw 'Partial output after a failed clean install.' }
    [IO.File]::Copy("$output/WinLibs/x64.specs", "$source/x64.specs", $true)
    Assert-Install "$($inventory.fileCount) 0 1" 0
    Assert-PackagedToolchains $Release $variant $kit $Work

    $healthy = "$root/ucrt/x86/path with spaces/a.h"
    $duplicate = "$root/ucrt/x64/include/other.h"
    $damaged = "$root/ucrt/x64/version_info.txt"
    $extra = "$root/default-runtime.txt"
    $marker = [datetime]::new(2001, 8, 2, 1, 1, 0, [DateTimeKind]::Utc)
    [IO.File]::SetLastWriteTimeUtc($healthy, $marker)
    [IO.File]::WriteAllText("$root/user.txt", 'preserve')
    Assert-Install '0 0 0'
    [IO.File]::Delete($duplicate)
    [IO.File]::WriteAllText($damaged, 'bad data')
    [IO.File]::Delete($extra)
    # Missing map destination, damaged retained entry and missing generated file.
    # Fail late, after ZIP and copy writes. The original damaged file must return.
    [IO.File]::AppendAllText("$source/default-runtime.txt", 'bad')
    Assert-Install '3 1 -7'
    if ([IO.File]::Exists($duplicate) -or [IO.File]::Exists($extra) -or
        [IO.File]::ReadAllText($damaged) -cne 'bad data') { throw 'Incomplete repair rollback.' }
    [IO.File]::Copy("$output/WinLibs/default-runtime.txt","$source/default-runtime.txt",$true)
    foreach ($name in 'WinLibsArchive.dll','zlib1.dll','x86.zip','x64.zip','copies.tsv') {
        $file = "$source/$name"
        $bytes = [IO.File]::ReadAllBytes($file)
        $bytes[-1] = $bytes[-1] -bxor 1
        [IO.File]::WriteAllBytes($file, $bytes)
        Assert-Install '3 1 -3'
        if ([IO.File]::ReadAllText($damaged) -cne 'bad data') { throw "Missing backup after changed $name." }
        [IO.File]::Copy("$output/WinLibs/$name",$file,$true)
    }
    Assert-Install '3 1 1'
    if ([IO.File]::GetLastWriteTimeUtc($healthy) -ne $marker -or
        [IO.File]::ReadAllText("$root/user.txt") -cne 'preserve') { throw 'Repair rewrote healthy or user files.' }
    [IO.File]::Delete("$root/user.txt")
    Assert-PackagedToolchains $Release $variant $kit $Work
    Remove-BuildStage $root $parent

    # A compiler-free upgrade and a missing owned tree both start without a
    # compiler directory. Only the upgrade has no registered bundle.
    $settings = "$kit/settings.ini"
    [IO.File]::WriteAllText($settings, 'preserve')
    foreach ($existing in 0,1) {
        Assert-Install "$($inventory.fileCount) 0 1" $existing
        Assert-PackagedToolchains $Release $variant $kit $Work
        if ([IO.File]::ReadAllText($settings) -cne 'preserve') { throw 'Existing application settings changed.' }
        Remove-BuildStage $root $parent
    }
    [IO.File]::Delete($settings)
    Write-Host "[OK] $variant ($expectedMode) clean install, compiler-free upgrade, missing bundle, intact scan, tamper rejection, rollback and selective repair."
}

foreach ($variant in $plans.Keys) {
    Test-NativeInputs $variant (Join-Path $Work $variant) $plans[$variant]
}
if ($ParallelRestore) {
    # The scanner pins its own build's DLLs. Authenticate both restored kits
    # against the one producer's hashes, then check each installed inventory.
    Import-Module "$PSScriptRoot/../WinLibsPreparedInputs.psm1" -Scope Local
    $commit = 'a' * 40
    $producer = $plans['winlibs-no-fonts']
    $pin = Write-WinLibsPreparedInputs "$Work/winlibs-no-fonts" $producer "$Work/staging/winlibs-no-fonts/manifest.json" `
        "$Work/winlibs-inputs.zip" $commit
    foreach ($variant in $plans.Keys) {
        $layout = Get-InstallerLayout $Release $variant
        $output = Join-Path $Work $variant
        $restored = "$output/prepared"
        $null = [IO.Directory]::CreateDirectory("$restored/installer")
        [IO.File]::Copy("$Work/winlibs-inputs.zip","$output/winlibs-inputs.zip")
        $null = Restore-WinLibsPreparedInputs $output $restored $layout $pin $commit
        foreach ($file in 'ToolchainRepair.dat','WinLibsUninstall.nsh','ToolchainFiles.nsh','WinLibsFiles.nsh') {
            if ((Get-FileHash -LiteralPath "$output/installer/$file").Hash -cne
                (Get-FileHash -LiteralPath "$restored/installer/$file").Hash) { throw "Changed $variant input $file." }
        }
        Write-Host "Testing prepared inputs for $variant."
        Test-NativeInputs $variant $restored $producer
    }
}
