#requires -Version 7.0
# Called by Test-WinLibsArchiveBenchmark.ps1 with only synthetic ZIPs and text files.
param([Parameter(Mandatory)][string]$Work)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../WinLibsStreamBenchmark.psm1" -Scope Local
$release = Get-ReleaseMetadata -Commit ('a' * 40)
$kit = $release.Installers['winlibs-no-fonts']
$spec = $kit.Toolchains.winlibs
$spec.tools = @{ gcc = 'bin/gcc.exe' }
$base = "$Work/stream"
$build = "$base/build"
$cache = "$build/downloads/winlibs"
$full = "$base/full"
$record = "$build/staging/winlibs-no-fonts"
$null = [IO.Directory]::CreateDirectory($cache)
$null = [IO.Directory]::CreateDirectory("$base/installer")
Copy-Item -LiteralPath "$Work/staging/winlibs-no-fonts/payload" -Destination $full -Recurse
foreach ($ext in 'c','h') { [IO.File]::WriteAllText("$base/installer/WinLibsArchive.$ext", 'fixture') }
foreach ($pkg in $spec.packages) {
    $pkg.requiredFiles = @('version_info.txt')
    $pkg.url = "https://example.invalid/$($pkg.host).zip"
    $file = "$cache/$($pkg.host).zip"
    [IO.File]::Copy("$Work/$($pkg.host).zip", $file)
    $zip = [IO.Compression.ZipFile]::Open($file, [IO.Compression.ZipArchiveMode]::Update)
    try {
        $triple = if ($pkg.host -ceq 'x86') { 'i686-w64-mingw32' } else { 'x86_64-w64-mingw32' }
        foreach ($name in 'bin/gcc.exe','bin/gdb.exe','bin/libarchive-13.dll','bin/as.exe','bin/ld.exe',
            "$triple/include/windows.h","$triple/lib/libkernel32.a","$triple/include/c++/iostream",
            "libexec/gcc/$triple/16.2.0/cc1.exe",'docs/guide.txt','empty.txt') {
            $path = "$full/$($pkg.installDirectory)/$name"
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
            $text = switch ($name) {
                'empty.txt' { '' }
                'bin/libarchive-13.dll' { 'runtime block' * 24576 }
                'docs/guide.txt' { 'documentation' * 16384 }
                default { "fixture $name" }
            }
            [IO.File]::WriteAllText($path, $text)
            $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,$path,"$($pkg.root)/$name")
        }
    } finally { $zip.Dispose() }
    $pkg.sha256 = (Get-FileHash -LiteralPath $file).Hash.ToLowerInvariant()
}

$imported = @{ Count = 0 }
Invoke-WinLibsParallelSetup $spec $cache { $imported.Count++ } -Offline
if ($imported.Count -ne 1) { throw 'Expected exactly one application import.' }
Assert-Rejected { Invoke-WinLibsParallelSetup $spec $cache { throw 'bad receipts' } -Offline } 'bad receipts'
$pin = $spec.packages[1].sha256
$spec.packages[1].sha256 = '0' * 64
Assert-Rejected { Invoke-WinLibsParallelSetup $spec $cache {} -Offline } 'SHA-256 mismatch'
$spec.packages[1].sha256 = $pin

# Replace only the external 7-Zip process in this scope. Exercise the real
# listing parser and safety checks, including disagreement with ZipArchive.
$archives = & (Get-Module WinLibsStreamBenchmark) { (Get-Command Get-CheckedArchiveEntries).Module }
$original = & $archives { (Get-Command Invoke-ArchiveCommand).ScriptBlock }
& $archives {
    function script:Invoke-ArchiveCommand($Reader,$Arguments,$Timer) {
        if ($Reader -cnotin 'fixture','wrong-size','link' -or $Arguments[0] -cne 'l') { throw 'Unexpected reader.' }
        $zip = [IO.Compression.ZipFile]::OpenRead($Arguments[-1])
        try {
            $listing = foreach ($entry in $zip.Entries) {
                "Path = $($entry.FullName)"
                if ($entry.Name) { 'Folder = -' } else { 'Folder = +' }
                if ($Reader -eq 'wrong-size') { 'Size = 9999' } else { "Size = $($entry.Length)" }
                if ($Reader -eq 'link') { 'Symbolic Link = other' }
                ''
            }
            $listing -join [Environment]::NewLine
        } finally { $zip.Dispose() }
    }
}
try {
    $staging = Get-Module ToolchainStaging
    $expected = & $staging { ConvertTo-PayloadJson (New-PayloadManifest @args) } $release $kit $full
    $windows = Get-Module WindowsBuild
    $reference = "$base/reference"
    $null = [IO.Directory]::CreateDirectory("$reference/installer")
    $stage = "$base/inputs"
    $null = [IO.Directory]::CreateDirectory("$stage/installer")
    $stream = New-WinLibsBenchmarkStage $release $build $stage 'fixture' -Offline
    if ($expected -cne [IO.File]::ReadAllText("$record/manifest.json") -or
        (Test-Path -LiteralPath "$record/payload") -or $stream.Materialized.Count -ge $stream.Manifest.fileCount) {
        throw 'Streamed verification must match full staging without writing a full payload.'
    }
    $selected = @($stream.Materialized | Where-Object { !$_.EndsWith('/specs') -and !$_.EndsWith('default-runtime.txt') })
    if ($selected.Count -ne 9 -or $selected -match '/x64/|gdb.exe|/docs/|/c\+\+/') {
        throw "Unexpected x86 C build subset: $selected"
    }
    Assert-Rejected { New-WinLibsBenchmarkStage $release $build $stage 'fixture' -Offline } 'fresh runner'
    & $windows { Write-ToolchainInclude @args -WinLibsArchive } $reference $kit $stream.Manifest $full
    foreach ($id in 'winlibs-no-fonts','winlibs-fonts') {
        $layout = Get-InstallerLayout $release $id
        $out = "$base/$id"
        $null = [IO.Directory]::CreateDirectory("$out/installer")
        $plan = & $windows {
            param($repo,$stage,$layout,$stream)
            function Build-PrivateDll($Stage,$Bin,$Output,$Options) {
                if ([IO.File]::ReadAllText("$Bin/gcc.exe") -cne 'fixture bin/gcc.exe') { throw 'Wrong scanner compiler.' }
                if (![IO.Path]::IsPathRooted($Output)) { $Output = "$Stage/installer/$Output" }
                [IO.File]::WriteAllText($Output, 'text fixture')
            }
            function Copy-WinLibsRuntime($Bin,$Manifest,$Dir) {
                $name = 'libarchive-13.dll'
                [IO.File]::Copy("$Bin/$name", "$Dir/$name")
                @{ Name = $name; Hash = (Get-FileHash -LiteralPath "$Dir/$name").Hash }
            }
            Get-InstallerCompilerPlan $stage $layout $stream.Manifest -BenchmarkStream $stream
        } $base $out $layout $stream
        if ($plan.Mode -cne 'winlibs-zip-parallel' -or ('/DDEVCPP_FONTS' -cin $plan.Arguments) -ne $layout.Kit.Fonts) {
            throw "Wrong streamed packaging for $id."
        }
        foreach ($file in 'ToolchainRepair.dat','WinLibsUninstall.nsh','ToolchainFiles.nsh') {
            if ((Get-FileHash -LiteralPath "$out/installer/$file").Hash -cne
                (Get-FileHash -LiteralPath "$reference/installer/$file").Hash) { throw "Changed $file." }
        }
        [IO.File]::Copy("$out/installer/ToolchainRepair.dat", "$out/WinLibs/ToolchainRepair.dat")
        Expand-WinLibsInstaller $out $plan.Archive
        Assert-PackagedToolchains $release $id $out $build
    }
    [IO.File]::AppendAllText("$out/toolchains/winlibs/ucrt/x64/docs/guide.txt", 'bad')
    Assert-Rejected { Assert-PackagedToolchains $release $id $out $build } 'differ from the verified'
    $check = { & $windows { param($dir,$k,$s) Write-ToolchainInclude $dir $k $s.Manifest $s.Payload -WinLibsArchive -BenchmarkStream $s } $reference $kit $stream }
    $first = $stream.Paths[0]
    $stream.Paths[0] = 'wrong'
    Assert-Rejected $check 'payload file list differs'
    $stream.Paths[0] = $first
    [IO.File]::WriteAllText("$($stream.Payload)/extra", 'unexpected')
    Assert-Rejected $check 'build file list'
    foreach ($case in 'wrong-size','link','pin','empty','missing-object','duplicate','unsafe','root','specs') {
        $folder = "$base/$case"
        $null = [IO.Directory]::CreateDirectory("$folder/downloads/winlibs")
        $reader = 'fixture'
        foreach ($pkg in $spec.packages) {
            $path = "$folder/downloads/winlibs/$($pkg.host).zip"
            [IO.File]::Copy("$cache/$($pkg.host).zip", $path)
            if ($pkg.host -ceq 'x64') {
                $zip = [IO.Compression.ZipFile]::Open($path, [IO.Compression.ZipArchiveMode]::Update)
                try {
                    $reason = switch ($case) {
                        wrong-size { $reader = $case; 'differs from the checked listing' }
                        link { $reader = $case; 'Link entries' }
                        pin { 'SHA-256 mismatch' }
                        empty { $zip.GetEntry('mingw64/bin/gcc.exe').Delete(); $null = $zip.CreateEntry('mingw64/bin/gcc.exe'); 'Missing or empty' }
                        missing-object { $zip.GetEntry('mingw64/x86_64-w64-mingw32/lib/default-manifest.o').Delete(); 'Missing or empty WinLibs object' }
                        duplicate { $null = $zip.CreateEntry('mingw64/BIN/gcc.exe'); 'Duplicate archive file' }
                        unsafe { $null = $zip.CreateEntry('mingw64/../other'); 'Unsafe archive path' }
                        root { $null = $zip.CreateEntry('other/entry'); 'Unexpected WinLibs ZIP path' }
                        specs { $null = $zip.CreateEntry('mingw64/lib/gcc/x86_64-w64-mingw32/16.2.0/specs'); 'Unexpected upstream' }
                    }
                } finally { $zip.Dispose() }
                $pkg.sha256 = if ($case -eq 'pin') { '0' * 64 } else { (Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant() }
            }
        }
        Assert-Rejected { New-WinLibsBenchmarkStage $release $folder $folder $reader -Offline } $reason
        if (Test-Path -LiteralPath "$folder/staging") { throw 'Failed trial published a manifest.' }
    }
} finally { & $archives { Set-Item -Path Function:script:Invoke-ArchiveCommand -Value $args[0] } $original }
Write-Host '[OK] Streamed staging parity, minimal C inputs, both kit plans, complete verification and parallel setup failures.'
