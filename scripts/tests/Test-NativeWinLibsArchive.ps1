#requires -Version 7.0
# Called only by Test-WinLibsArchiveBenchmark.ps1 -Native, inside its private fixture.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Work,
    [Parameter(Mandatory)][string]$Stage,
    [Parameter(Mandatory)]$Probe,
    [Parameter(Mandatory)]$Release,
    [Parameter(Mandatory)][string]$Reference
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$bin = Join-Path $repo 'build/staging/winlibs-no-fonts/payload/toolchains/winlibs/ucrt/x86/bin'
if (!$IsWindows -or ![IO.File]::Exists("$bin/gcc.exe") -or ![IO.File]::Exists("$bin/libarchive-13.dll")) {
    throw 'Native fixtures require the staged WinLibs x86 compiler and libarchive on Windows.'
}

function Invoke-FixtureTool([string]$Program, [string[]]$Arguments) {
    $start = [Diagnostics.ProcessStartInfo]::new($Program)
    $start.WorkingDirectory = $Work
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.Environment['PATH'] = "$bin;$env:SystemRoot\System32;$env:SystemRoot"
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
$null = Invoke-FixtureTool "$bin/gcc.exe" ($flags + @('-shared','-Wl,--kill-at',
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
