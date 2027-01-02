#requires -Version 7.0
# Called inside Test-WinLibsArchiveBenchmark.ps1 with synthetic ZIPs and a
# verified text-only inventory. Never invoke a compiler or installer.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Work,
    [Parameter(Mandatory)]$Release,
    [Parameter(Mandatory)]$Manifest,
    [Parameter(Mandatory)][string]$Reference
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../WinLibsPreparedInputs.psm1" -Scope Local
$windows = Get-Module WindowsBuild
$producer = "$Work/producer"
$inputs = "$producer/inputs"
$commit = 'a' * 40
$null = [IO.Directory]::CreateDirectory("$inputs/installer")
$null = [IO.Directory]::CreateDirectory("$producer/installer")
$null = [IO.Directory]::CreateDirectory("$producer/build/downloads/winlibs")
$null = [IO.Directory]::CreateDirectory("$producer/build/staging")
Copy-Item -LiteralPath "$Work/staging/winlibs-no-fonts" -Destination "$producer/build/staging" -Recurse
foreach ($hostName in 'x86','x64') { [IO.File]::Copy("$Work/$hostName.zip","$producer/build/downloads/winlibs/$hostName.zip") }
foreach ($ext in 'c','h') { [IO.File]::WriteAllText("$producer/installer/WinLibsArchive.$ext", 'source fixture') }
$layout = Get-InstallerLayout $Release 'winlibs-no-fonts'
$plan = & $windows {
    param($repo,$stage,$layout,$manifest)
    function Build-PrivateDll($Stage,$Bin,$Output,$Options) {
        if (![IO.Path]::IsPathRooted($Output)) { $Output = "$Stage/installer/$Output" }
        [IO.File]::WriteAllText($Output, 'text fixture')
    }
    function Copy-WinLibsRuntime($Bin,$Manifest,$Dir) {
        $name = 'libarchive-13.dll'
        [IO.File]::WriteAllText("$Dir/$name", 'runtime fixture')
        @{ Name = $name; Hash = (Get-FileHash -LiteralPath "$Dir/$name").Hash }
    }
    Get-InstallerCompilerPlan $stage $layout $manifest
} $producer $inputs $layout $Manifest
$saved = "$Work/staging/winlibs-no-fonts/manifest.json"
$file = "$producer/winlibs-inputs.zip"
$hash = Write-WinLibsPreparedInputs $inputs $plan $saved $file $commit
$oldCommit = $env:DEVCPP_BUILD_SHA
try {
    $env:DEVCPP_BUILD_SHA = $commit
    foreach ($id in 'winlibs-no-fonts','winlibs-fonts') {
        $consumer = "$Work/consumer-$id"
        $stage = "$consumer/inputs"
        $null = [IO.Directory]::CreateDirectory("$consumer/build")
        $null = [IO.Directory]::CreateDirectory("$stage/installer")
        $layout = Get-InstallerLayout $Release $id
        [IO.File]::Copy($file,"$consumer/build/winlibs-inputs.zip")
        $restored = & $windows {
            param($repo,$stage,$layout,$digest)
            function Build-ToolchainScanner { throw 'Recompiled a cached scanner.' }
            function Write-ToolchainInclude { throw 'Read an expanded stage.' }
            Get-InstallerCompilerPlan $stage $layout -BenchmarkInputsSha256 $digest
        } $consumer $stage $layout $hash
        if ($restored.Mode -cne $plan.Mode -or $restored.ToolchainBytes -ne $plan.ToolchainBytes -or
            $restored.Archive.ScannerHash -cne $plan.Archive.ScannerHash -or
            ('/DDEVCPP_FONTS' -cin $restored.Arguments) -ne $layout.Kit.Fonts -or
            '/DDEVCPP_WINLIBS_ARCHIVE' -cnotin $restored.Arguments -or '/DDEVCPP_LARGE_PAYLOAD' -cnotin $restored.Arguments -or
            (Test-Path -LiteralPath "$consumer/build/staging/winlibs-no-fonts/payload")) {
            throw "Wrong prepared WinLibs plan for $id."
        }
        foreach ($path in Get-PayloadFiles $stage) {
            if ($path -ceq "manifest-$commit.json") { continue }
            if ((Get-FileHash -LiteralPath "$stage/$path").Hash -cne (Get-FileHash -LiteralPath "$inputs/$path").Hash) {
                throw "Prepared file differs from the original at $path."
            }
        }
        Assert-PackagedToolchains $Release $id $Reference "$consumer/build"
        # Stand in for the extracted NSIS private directory. Exercise the
        # release inspector, including copies with a source in the other ZIP.
        foreach ($parallel in $false,$true) {
            $root = "$consumer/inspected $parallel"
            $null = [IO.Directory]::CreateDirectory($root)
            Copy-Item -LiteralPath "$stage/WinLibs" -Destination $root -Recurse
            [IO.File]::Copy("$stage/installer/ToolchainRepair.dat", "$root/WinLibs/ToolchainRepair.dat")
            [IO.File]::Copy("$stage/installer/ToolchainScan.dll", "$root/ToolchainScan.dll")
            Expand-WinLibsInstaller $root $restored.Archive -Parallel:$parallel
            Assert-PackagedToolchains $Release $id $root "$consumer/build"
        }
        $broken = "$consumer/broken"
        $null = [IO.Directory]::CreateDirectory($broken)
        [IO.File]::Copy("$root/ToolchainScan.dll", "$broken/ToolchainScan.dll")
        Copy-Item -LiteralPath "$root/WinLibs" -Destination $broken -Recurse
        [IO.File]::AppendAllText("$broken/WinLibs/x64.zip", 'altered')
        Assert-Rejected { Expand-WinLibsInstaller $broken $restored.Archive -Parallel } 'Changed WinLibs archive input'
        if (Test-Path -LiteralPath "$broken/toolchains") { throw 'Worker started before both ZIPs were authenticated.' }
        [IO.File]::Copy("$root/WinLibs/x64.zip", "$broken/WinLibs/x64.zip", $true)
        $collision = "$broken/toolchains/winlibs/ucrt/x64/version_info.txt"
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($collision))
        [IO.File]::WriteAllText($collision, 'keep')
        Assert-Rejected { Expand-WinLibsArchiveInputs $broken "$broken/WinLibs" $restored.Archive -Parallel } 'extraction failed'
        if ([IO.File]::ReadAllText($collision) -cne 'keep' -or
            (Test-Path -LiteralPath "$broken/toolchains/winlibs/ucrt/x64/include/other.h")) {
            throw 'Worker overwrote a file or copied duplicates after a failure.'
        }
        Assert-Rejected { Restore-WinLibsPreparedInputs "$consumer/build" $stage $layout $hash $commit } 'fresh runner'
    }
} finally { $env:DEVCPP_BUILD_SHA = $oldCommit }
Write-Host '[OK] Serial and parallel release inspection matched both compiler trees. Corruption and worker failures stopped restoration.'

$bad = "$Work/rejected"
$null = [IO.Directory]::CreateDirectory("$bad/installer")
Assert-Rejected { Get-InstallerCompilerPlan $bad $layout $Manifest -BenchmarkInputsSha256 $hash } 'without a separate stage'
Assert-Rejected { Get-InstallerCompilerPlan $bad $layout -WinLibsParallelRestore:$false -BenchmarkInputsSha256 $hash } 'parallel WinLibs'
Assert-Rejected { Restore-WinLibsPreparedInputs $producer $bad $layout $hash ('b' * 40) } 'Unexpected or duplicate'
Assert-Rejected { Restore-WinLibsPreparedInputs $producer $bad $layout ('0' * 64) $commit } 'SHA-256 mismatch'
# Model a malformed producer record even when the transport digest matches.
foreach ($fault in 'pins','counts','path') {
    $scratch = "$Work/bad-$fault"
    $null = [IO.Directory]::CreateDirectory("$scratch/stage/installer")
    $copy = "$scratch/winlibs-inputs.zip"
    [IO.File]::Copy($file,$copy)
    $zip = [IO.Compression.ZipFile]::Open($copy,[IO.Compression.ZipArchiveMode]::Update)
    try {
        $entry = $zip.GetEntry('inspection.json')
        $reader = [IO.StreamReader]::new($entry.Open())
        try { $record = $reader.ReadToEnd() | ConvertFrom-Json -AsHashtable } finally { $reader.Dispose() }
        $entry.Delete()
        $reason = switch ($fault) {
            pins { $record.Digests['x64.zip'] = 'missing'; 'inspection pin' }
            counts { $record.UniqueFiles++; 'inspection inventory' }
            path { $record.Extras['x86.specs'] = '../escape'; 'destination' }
        }
        $writer = [IO.StreamWriter]::new($zip.CreateEntry('inspection.json').Open())
        try { $writer.Write(($record | ConvertTo-Json -Depth 4 -Compress)) } finally { $writer.Dispose() }
    } finally { $zip.Dispose() }
    $digest = (Get-FileHash -LiteralPath $copy).Hash
    Assert-Rejected { Restore-WinLibsPreparedInputs $scratch "$scratch/stage" $layout $digest $commit } $reason
    if (Test-Path -LiteralPath "$scratch/staging") { throw 'Invalid metadata created a staging inventory.' }
}
Write-Host '[OK] Invalid inspection pins, inventory counts and destinations rejected even with a matching outer digest.'
$zip = [IO.Compression.ZipFile]::Open($file,[IO.Compression.ZipArchiveMode]::Update)
try { $zip.GetEntry('installer/ToolchainRepair.dat').Delete() } finally { $zip.Dispose() }
$incomplete = (Get-FileHash -LiteralPath $file).Hash
Assert-Rejected { Restore-WinLibsPreparedInputs $producer $bad $layout $incomplete $commit } 'Missing prepared'
$zip = [IO.Compression.ZipFile]::Open($file,[IO.Compression.ZipArchiveMode]::Update)
try { $null = $zip.CreateEntry('../escape') } finally { $zip.Dispose() }
$escaped = (Get-FileHash -LiteralPath $file).Hash
Assert-Rejected { Restore-WinLibsPreparedInputs $producer $bad $layout $escaped $commit } 'Unexpected or duplicate'
Assert-Rejected { Restore-WinLibsPreparedInputs $producer $bad $layout $hash $commit } 'SHA-256 mismatch'
if ((Get-PayloadFiles $bad).Count -or (Test-Path -LiteralPath "$Work/escape")) { throw 'Invalid cache wrote files.' }
Write-Host '[OK] Both prepared WinLibs plans match staged inputs. Stale, tampered, incomplete and unsafe caches rejected.'
