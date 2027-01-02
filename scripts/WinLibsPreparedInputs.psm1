#requires -Version 7.0
# Only for the manual, same-run WinLibs comparison. The digest travels via
# a job output, never alongside the cache or artifact it authenticates.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

$includes = 'ToolchainFiles.nsh','WinLibsFiles.nsh','WinLibsUninstall.nsh','ToolchainRepair.dat','ToolchainScan.dll'
$required = 'x86.zip','x64.zip','copies.tsv','x86.specs','x64.specs','default-runtime.txt','WinLibsArchive.dll','libarchive-13.dll'

function Write-WinLibsPreparedInputs([string]$Stage, $Plan, [string]$ManifestPath,
    [string]$Output, [ValidatePattern('^[0-9a-f]{40}$')][string]$Commit) {
    if ($Plan.Mode -cne 'winlibs-zip-parallel') { throw 'Expected parallel WinLibs ZIP inputs.' }
    $members = [ordered]@{ "manifest-$Commit.json" = $ManifestPath }
    foreach ($name in $includes) { $members["installer/$name"] = "$Stage/installer/$name" }
    foreach ($name in $Plan.Archive.Digests.Keys) {
        if ($name -ceq 'ToolchainRepair.dat') { continue }
        if ($name -cnotin $required -and $name -cnotmatch '\A[A-Za-z0-9_-]+\.dll\z') {
            throw "Unexpected WinLibs input '$name'."
        }
        $members["WinLibs/$name"] = "$Stage/WinLibs/$name"
    }
    foreach ($name in $required) {
        if (!$members.Contains("WinLibs/$name")) { throw "Missing WinLibs input '$name'." }
    }
    # Copy compressed streams verbatim. No setup, application, user data or
    # expanded compiler tree belongs in the comparison cache.
    $zip = [IO.Compression.ZipFile]::Open($Output, [IO.Compression.ZipArchiveMode]::Create)
    try {
        # Preserve the producer's pre-compilation expectations. The release
        # inspector must check the packaged bytes independently of the consumer.
        $inspection = $Plan.Archive | Select-Object Digests, Extras, UniqueFiles, CopiedFiles, CompressedBytes
        $writer = [IO.StreamWriter]::new($zip.CreateEntry('inspection.json').Open())
        try { $writer.Write(($inspection | ConvertTo-Json -Depth 4 -Compress)) } finally { $writer.Dispose() }
        foreach ($member in $members.GetEnumerator()) {
            $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $zip, $member.Value, $member.Key, [IO.Compression.CompressionLevel]::NoCompression)
        }
    } finally { $zip.Dispose() }
    (Get-FileHash -LiteralPath $Output -Algorithm SHA256).Hash
}

function Restore-WinLibsPreparedInputs([string]$Build, [string]$Stage, $Layout,
    [ValidatePattern('^[0-9a-f]{64}$')][string]$Digest, [ValidatePattern('^[0-9a-f]{40}$')][string]$Commit) {
    if ($Layout.Kit.Id -cnotin 'winlibs-no-fonts','winlibs-fonts' -or $Layout.Kit.StageId -cne 'winlibs-no-fonts') {
        throw 'Prepared inputs require a WinLibs kit.'
    }
    $source = Join-Path $Build 'winlibs-inputs.zip'
    $manifestName = "manifest-$Commit.json"
    $inventory = Join-Path $Build 'staging/winlibs-no-fonts'
    foreach ($path in $Build, $source, "$Build/staging", $inventory, $Stage, "$Stage/installer") {
        $item = [IO.FileInfo]::new($path)
        if ($item.Attributes -ne -1 -and $item.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
            throw "Link in prepared input path '$path'."
        }
    }
    if (Test-Path -LiteralPath $inventory) { throw 'Prepared inputs require a fresh runner without an existing stage.' }
    # Pin the exact bytes before parsing anything, including NSIS source or DLLs.
    # Keep the same read-only handle until the last member has been copied.
    $stream = [IO.File]::OpenRead($source)
    try {
        if ((Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -ne $Digest) {
            throw 'Prepared WinLibs input SHA-256 mismatch.'
        }
        $stream.Position = 0
        $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Read)
        try {
            $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($entry in $zip.Entries) {
                $name = $entry.FullName
                if (!$names.Add($name) -or !$entry.Length -or
                    ($name -cne $manifestName -and $name -cne 'inspection.json' -and
                     !($name -ceq "installer/$($entry.Name)" -and $entry.Name -cin $includes) -and
                     !($name -ceq "WinLibs/$($entry.Name)" -and
                       ($entry.Name -cin $required -or $entry.Name -cmatch '\A[A-Za-z0-9_-]+\.dll\z')))) {
                    throw "Unexpected or duplicate prepared WinLibs entry '$name'."
                }
            }
            $expected = @($manifestName, 'inspection.json') + ($includes -replace '^','installer/') + ($required -replace '^','WinLibs/')
            foreach ($name in $expected) {
                if (!$zip.GetEntry($name)) { throw "Missing prepared WinLibs entry '$name'." }
            }
            $reader = [IO.StreamReader]::new($zip.GetEntry('inspection.json').Open())
            try { $inspection = $reader.ReadToEnd() | ConvertFrom-Json -AsHashtable } finally { $reader.Dispose() }
            $pinned = @('ToolchainRepair.dat') + @($zip.Entries | Where-Object FullName -CLike 'WinLibs/*' | ForEach-Object Name)
            if ($inspection.Digests.Count -ne $pinned.Count) { throw 'Unexpected WinLibs inspection pins.' }
            foreach ($name in $pinned) {
                if ($inspection.Digests[$name] -cnotmatch '\A[0-9A-F]{64}\z') { throw "Missing WinLibs inspection pin for '$name'." }
            }
            $null = New-Item -ItemType Directory -Path "$Stage/WinLibs"
            foreach ($entry in $zip.Entries) {
                if ($entry.FullName -ceq 'inspection.json') { continue }
                $target = Join-Path $Stage $entry.FullName
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $false)
            }
        } finally { $zip.Dispose() }
    } finally { $stream.Dispose() }
    $manifest = Get-Content -LiteralPath "$Stage/$manifestName" -Raw | ConvertFrom-Json -AsHashtable
    $pins = $Layout.Kit.Toolchains.winlibs.packages
    if ($manifest.schemaVersion -ne 2 -or $manifest.variant -cne $Layout.Kit.StageId -or
        $manifest.product -cne $Layout.Metadata.Name -or $manifest.version -cne $Layout.Metadata.Version -or
        $manifest.fileCount -le 0 -or $manifest.files.Count -ne $manifest.fileCount -or
        $manifest.packages.Count -ne 2 -or ($manifest.packages.sha256 -join ',') -cne ($pins.sha256 -join ',')) {
        throw 'Prepared WinLibs inventory does not match the selected kit.'
    }
    # Use only the reviewed package roots and generated files. Never use
    # arbitrary destination paths from the transferred inspection record.
    $version = $Layout.Kit.Toolchains.winlibs.compilerVersion
    $extras = [ordered]@{
        'default-runtime.txt' = 'toolchains/winlibs/default-runtime.txt'
        'x86.specs' = "toolchains/winlibs/ucrt/x86/lib/gcc/i686-w64-mingw32/$version/specs"
        'x64.specs' = "toolchains/winlibs/ucrt/x64/lib/gcc/x86_64-w64-mingw32/$version/specs"
    }
    if ($inspection.UniqueFiles -le 0 -or $inspection.CopiedFiles -lt 0 -or $inspection.CompressedBytes -le 0 -or
        $inspection.Extras.Count -ne $extras.Count -or
        $inspection.UniqueFiles + $inspection.CopiedFiles + $extras.Count -ne $manifest.fileCount) {
        throw 'Invalid prepared WinLibs inspection inventory.'
    }
    foreach ($name in $extras.Keys) {
        if ($inspection.Extras[$name] -cne $extras[$name]) { throw "Unexpected prepared WinLibs destination for '$name'." }
    }
    # Keep the original bytes for independent pre/post-install tree comparisons.
    # This directory is reserved for this one disposable job.
    $null = [IO.Directory]::CreateDirectory($inventory)
    [IO.File]::Copy("$Stage/$manifestName", "$inventory/manifest.json")
    [pscustomobject]@{
        Directory = "$Stage/WinLibs"; Manifest = $manifest; Packages = $pins
        Extras = $extras; Digests = $inspection.Digests
        UniqueFiles = $inspection.UniqueFiles; CopiedFiles = $inspection.CopiedFiles
        CompressedBytes = $inspection.CompressedBytes
    }
}

Export-ModuleMember -Function Write-WinLibsPreparedInputs, Restore-WinLibsPreparedInputs
