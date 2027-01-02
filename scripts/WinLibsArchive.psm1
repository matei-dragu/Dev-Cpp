#requires -Version 7.0
# Shared by packaging and the disposable comparison. Only mutate private ZIP copies.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/ToolchainArchives.psm1" -Scope Local

function New-WinLibsArchiveInputs([string]$Directory, $Manifest, $Packages, [string]$Cache) {
    if ($Manifest.variant -cne 'winlibs-no-fonts' -or $Manifest.files.Count -ne $Manifest.fileCount -or
        $Packages.Count -ne 2 -or ($Packages.host | Sort-Object) -join ',' -cne 'x64,x86') {
        throw 'Expected the verified WinLibs stage and two UCRT archives.'
    }
    $null = New-Item -ItemType Directory -Path $directory
    # Only match exact, safe paths from the newly verified staging inventory.
    $remaining = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($file in $Manifest.files) {
        if ($file.path -cnotmatch '\Atoolchains/winlibs/[A-Za-z0-9._+@/ \[\]()-]+\z' -or
            $file.path -match '/(\.{0,2}/|[^/]*[. ](/|$))|/$' -or !$seen.Add($file.path) -or
            $file.sha256 -cnotmatch '\A[0-9a-f]{64}\z' -or $file.size -lt 0) {
            throw "Invalid WinLibs inventory entry '$($file.path)'."
        }
        $remaining.Add($file.path, $file)
    }

    $roots = @{ x86 = 'mingw32'; x64 = 'mingw64' }
    $unique = @{}
    $copies = [Collections.Generic.List[string]]::new()
    $digests = @{}
    $compressed = 0L
    foreach ($pkg in $Packages) {
        if ($pkg.format -cne 'zip' -or $pkg.runtime -cne 'ucrt' -or
            $pkg.installDirectory -cne "toolchains/winlibs/ucrt/$($pkg.host)" -or
            $pkg.root -cne $roots[$pkg.host]) {
            throw 'Unexpected WinLibs ZIP layout.'
        }
        $source = Get-ReleaseArchive $pkg $Cache -Offline
        $name = "$($pkg.host).zip"
        $path = Join-Path $directory $name
        [IO.File]::Copy($source, $path)
        # Never open retained entries for writing. Update copies their compressed
        # streams and rewrites the ZIP directory when duplicate entries are deleted.
        $zip = [IO.Compression.ZipFile]::Open($path, [IO.Compression.ZipArchiveMode]::Update)
        try {
            $prefix = "$($pkg.root)/"
            foreach ($entry in @($zip.Entries)) {
                if (!$entry.Name -and !$entry.Length) { $entry.Delete(); continue }
                if (!$entry.FullName.StartsWith($prefix, [StringComparison]::Ordinal)) {
                    throw "Unexpected ZIP root in '$($entry.FullName)'."
                }
                $relative = "$($pkg.installDirectory)/" + $entry.FullName.Substring($prefix.Length)
                if (!$remaining.ContainsKey($relative) -or $remaining[$relative].size -ne $entry.Length) {
                    throw "Unmatched, duplicate or wrong-sized ZIP entry '$relative'."
                }
                $file = $remaining[$relative]
                $null = $remaining.Remove($relative)
                if ($unique.ContainsKey($file.sha256)) {
                    $first = $unique[$file.sha256]
                    if ($first.size -ne $file.size) { throw 'Inconsistent duplicate size.' }
                    $copies.Add("$($first.path)`t$relative")
                    $entry.Delete()
                } else {
                    $unique[$file.sha256] = $file
                    $compressed += $entry.CompressedLength
                }
            }
        } finally { $zip.Dispose() }
        $digests[$name] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
    }

    # Fail on missing upstream files instead of silently packaging them from the stage.
    $extras = [ordered]@{'default-runtime.txt' = 'toolchains/winlibs/default-runtime.txt'}
    foreach ($pkg in $Packages) {
        $specs = @($remaining.Keys | Where-Object {
            $_.StartsWith("$($pkg.installDirectory)/lib/gcc/", [StringComparison]::Ordinal) -and
                $_.EndsWith('/specs', [StringComparison]::Ordinal)
        })
        if ($specs.Count -ne 1) { throw 'Expected one generated specs file per WinLibs architecture.' }
        $extras["$($pkg.host).specs"] = $specs[0]
    }
    if ($remaining.Count -ne 3 -or !$remaining.ContainsKey($extras['default-runtime.txt'])) { throw 'Incomplete WinLibs ZIP inventory.' }
    $extraHashes = @{}
    foreach ($name in $extras.Keys) { $extraHashes[$name] = $remaining[$extras[$name]].sha256 }
    $index = Join-Path $directory 'copies.tsv'
    [IO.File]::WriteAllLines($index, $copies)
    $digests['copies.tsv'] = (Get-FileHash -LiteralPath $index -Algorithm SHA256).Hash

    [pscustomobject]@{
        Directory = $directory
        Packages = $Packages
        Extras = $extras
        ExtraHashes = $extraHashes
        Digests = $digests
        UniqueFiles = $unique.Count
        CopiedFiles = $copies.Count
        CompressedBytes = $compressed
    }
}

function Expand-WinLibsZip($Package, [string]$Root, [string]$Directory) {
    $prefix = "$($Package.root)/"
    $zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $Directory "$($Package.host).zip"))
    try {
        $bytes = 0L
        foreach ($entry in $zip.Entries) {
            if (!$entry.FullName.StartsWith($prefix, [StringComparison]::Ordinal) -or
                $entry.FullName -match '[:\\]|/(\.{0,2}/|[^/]*[. ](/|$))|/$') {
                throw "Unexpected retained ZIP path '$($entry.FullName)'."
            }
            $relative = "$($Package.installDirectory)/" + $entry.FullName.Substring($prefix.Length)
            $destination = [IO.Path]::Combine($Root, $relative)
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $destination, $false)
            $bytes += $entry.CompressedLength
        }
        [pscustomobject]@{ Files = $zip.Entries.Count; Bytes = $bytes; Failure = $null }
    } finally { $zip.Dispose() }
}

function Expand-WinLibsArchiveInputs([string]$Root, [string]$Directory, $Archive, [switch]$Parallel) {
    # Bind every ZIP and the copy instructions to the files validated before
    # compilation. Never extract arbitrary archive names or overwrite an output.
    foreach ($name in $Archive.Digests.Keys) {
        if ((Get-FileHash -LiteralPath (Join-Path $directory $name) -Algorithm SHA256).Hash -cne $Archive.Digests[$name]) {
            throw "Changed WinLibs archive input '$name'."
        }
    }
    if (($Archive.Packages.host | Sort-Object) -join ',' -cne 'x64,x86') { throw 'Expected two distinct WinLibs hosts.' }
    foreach ($pkg in $Archive.Packages) {
        if ($pkg.installDirectory -cne "toolchains/winlibs/ucrt/$($pkg.host)") { throw 'Unexpected WinLibs extraction root.' }
    }
    # Copies can depend on files from either ZIP. Join both disjoint trees
    # before applying the map, propagating errors or removing the scratch tree.
    if ($Parallel) {
        $modulePath = $PSCommandPath
        $results = @($Archive.Packages | ForEach-Object -ThrottleLimit 2 -Parallel {
            $ErrorActionPreference = 'Stop'
            try {
                $module = Import-Module $using:modulePath -PassThru -Scope Local
                & $module { Expand-WinLibsZip @args } $_ $using:Root $using:Directory
            } catch { [pscustomobject]@{ Failure = $_.Exception.Message } }
        })
    } else {
        $results = @(foreach ($pkg in $Archive.Packages) { Expand-WinLibsZip $pkg $Root $Directory })
    }
    if ($results.Count -ne 2) { throw 'Incomplete WinLibs ZIP extraction.' }
    foreach ($result in $results) {
        if ($result.Failure) { throw "WinLibs extraction failed. $($result.Failure)" }
    }
    if ($results[0].Files + $results[1].Files -ne $Archive.UniqueFiles -or
        $results[0].Bytes + $results[1].Bytes -ne $Archive.CompressedBytes) {
        throw 'Unexpected retained WinLibs ZIP inventory.'
    }
    $copies = [IO.File]::ReadAllLines((Join-Path $directory 'copies.tsv'))
    if ($copies.Length -ne $Archive.CopiedFiles) { throw 'Incomplete WinLibs copy map.' }
    foreach ($copy in $copies) {
        $source, $target = $copy.Split("`t")
        $destination = [IO.Path]::Combine($Root, $target)
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
        [IO.File]::Copy([IO.Path]::Combine($Root, $source), $destination)
    }
    # The caller performs the full staged tree comparison.
}

function Expand-WinLibsInstaller([string]$Root, $Archive, [switch]$Parallel) {
    # 7-Zip exposes NSIS private files as archive entries. Authenticate the
    # extracted bytes, never execute the extracted DLLs or inspect the originals.
    $zips = @(Get-ChildItem -LiteralPath $Root -File -Recurse -Filter 'x86.zip')
    $scanners = @(Get-ChildItem -LiteralPath $Root -File -Recurse -Filter 'ToolchainScan.dll')
    if ($zips.Count -ne 1 -or $scanners.Count -ne 1 -or
        (Get-FileHash -LiteralPath $scanners[0].FullName).Hash -cne $Archive.ScannerHash -or
        (Test-Path -LiteralPath "$Root/toolchains")) {
        throw 'Unexpected WinLibs installer payload or scanner.'
    }
    $directory = $zips[0].DirectoryName
    Expand-WinLibsArchiveInputs $Root $directory $Archive -Parallel:$Parallel
    foreach ($name in $Archive.Extras.Keys) {
        $target = Join-Path $Root $Archive.Extras[$name]
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        [IO.File]::Copy("$directory/$name", $target)
    }
    # Build-Installer follows this step with the full installed-tree check.
}

Export-ModuleMember -Function New-WinLibsArchiveInputs, Expand-WinLibsArchiveInputs, Expand-WinLibsInstaller
