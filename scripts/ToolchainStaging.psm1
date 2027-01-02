#requires -Version 7.0
# A stage is a release input shared by installer formats. Its payload paths
# are relative to the application directory, independent of the build host.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/ToolchainMetadata.psm1" -Scope Local
Import-Module "$PSScriptRoot/ToolchainArchives.psm1" -Scope Local
Import-Module "$PSScriptRoot/WindowsBuild.psm1" -Scope Local
$buildRoot = Join-Path (Split-Path -Parent $PSScriptRoot) 'build'

function Assert-PlainPath([string]$Path) {
    $item = [IO.FileInfo]::new($Path)
    if ($item.Attributes -ne -1 -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Links are not allowed in staging: $Path"
    }
}

# WinLibs 16.2.0-r3 wraps default-manifest.o%s in %:if-exists, which splits
# the resolved path at spaces. Use GCC's ordinary object lookup for executables.
# Keep the reviewed *endfile rule portable without running gcc during staging.
function Set-WinLibsSpecs($Spec, $Package, [string]$Directory, [switch]$CheckOnly, $ArchiveSizes) {
    if ($Spec.compiler -cne 'gcc' -or $Spec.version -cne '16.2.0-r3' -or $Spec.compilerVersion -cne '16.2.0' -or
        $Package.targets.Count -ne 1 -or $Package.targets[0] -cnotin 'x86','x64') {
        throw 'Review the WinLibs GCC *endfile rule before staging this compiler or target.'
    }
    $triple = if ($Package.targets[0] -eq 'x86') { 'i686-w64-mingw32' } else { 'x86_64-w64-mingw32' }
    $relative = "$triple/lib/default-manifest.o"
    if ($null -ne $ArchiveSizes) {
        if (!$ArchiveSizes["$($Package.installDirectory)/$relative"]) { throw "Missing or empty WinLibs object $relative." }
    } else {
        $object = [IO.FileInfo]::new((Join-Path $Directory $relative))
        if (!$object.Exists -or !$object.Length) { throw "Missing or empty WinLibs object $($object.FullName)." }
    }

    $file = Join-Path $Directory "lib/gcc/$triple/$($Spec.compilerVersion)/specs"
    $template = [IO.File]::ReadAllText("$PSScriptRoot/../installer/winlibs-$($Spec.version).specs")
    $content = $template.Replace("`r`n", "`n").TrimEnd() + "`n`n"
    if ($CheckOnly) {
        if (![IO.File]::Exists($file) -or [IO.FileInfo]::new($file).Length -ne $content.Length -or
            [IO.File]::ReadAllText($file) -cne $content) {
            throw "Missing or incorrect WinLibs specs at $file. Run Stage-Toolchains.ps1 with -Force to rebuild."
        }
    } else {
        # Never overwrite an upstream specs file.
        if ($null -ne $ArchiveSizes) {
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
        }
        $stream = [IO.File]::Open($file, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
        try {
            $bytes = [Text.Encoding]::ASCII.GetBytes($content)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally { $stream.Dispose() }
    }
}

function New-PayloadManifest($Release, $Kit, [string]$Root, [switch]$Packaged, $Stream) {
    if ($Stream) {
        if ($Packaged -or $Kit.Id -cne 'winlibs-no-fonts') { throw 'Invalid streamed compiler stage.' }
        $inventory = $Stream.Inventory
    } elseif ($Packaged) {
        # Only the toolchains subtree belongs to this inventory. The IDE and
        # its other assets live alongside it in an extracted or installed kit.
        $tools = Join-Path $Root 'toolchains'
        Assert-PlainPath $tools
        $paths = Get-PayloadFiles $tools
        for ($i = 0; $i -lt $paths.Count; $i++) { $paths[$i] = 'toolchains/' + $paths[$i] }
    } else {
        $paths = Get-PayloadFiles $Root
    }
    $packages = @(
        foreach ($id in $Kit.Toolchains.Keys) {
            $spec = $Kit.Toolchains[$id]
            if ($spec.Contains('runtimes')) {
                $marker = Join-Path $Root "toolchains/$id/default-runtime.txt"
                if (![IO.File]::Exists($marker) -or [IO.File]::ReadAllText($marker) -cne $spec.defaultRuntime) {
                    throw "Incorrect default runtime for '$id'. Use -Force to rebuild this stage."
                }
            }
            foreach ($pkg in $spec.packages) {
                $directory = Join-Path $Root $pkg.installDirectory
                if ($id -eq 'winlibs') {
                    $sizes = if ($Stream) { $Stream.Sizes }
                    Set-WinLibsSpecs $spec $pkg $directory -CheckOnly -ArchiveSizes $sizes
                }
                foreach ($file in @($spec.tools.Values) + $pkg.requiredFiles) {
                    if ($Stream) {
                        if (!$Stream.Sizes["$($pkg.installDirectory)/$file"]) { throw "Missing or empty $($pkg.installDirectory)/$file." }
                        continue
                    }
                    $required = [IO.FileInfo]::new((Join-Path $directory $file))
                    if (!$required.Exists -or !$required.Length) {
                        throw "Missing or empty $($pkg.installDirectory)/$file."
                    }
                }
                [ordered]@{
                    toolchain = $id
                    version = $spec.version
                    compiler = $spec.compiler
                    compilerVersion = $spec.compilerVersion
                    runtime = $pkg.runtime
                    hostOS = $spec.hostOS
                    host = $pkg.host
                    targetOS = $spec.targetOS
                    targets = @($pkg.targets)
                    installDirectory = $pkg.installDirectory
                    url = $pkg.url
                    sha256 = $pkg.sha256
                }
            }
        }
    )

    if (!$Stream) { $inventory = Get-PayloadInventory $Root $paths }
    return [ordered]@{
        schemaVersion = 2
        product = $Release.Name
        version = $Release.Version
        variant = $Kit.Id
        packages = $packages
        fileCount = $inventory.Files.Count
        totalBytes = $inventory.TotalBytes
        files = $inventory.Files
    }
}

# A private trial owns a fresh runner. Publish only its complete verification
# record. The small compiler workspace lives and dies with the packaging job.
function New-WinLibsBenchmarkStage($Release, [string]$Build, [string]$Stage, [string]$Reader, [switch]$Offline) {
    Import-Module "$PSScriptRoot/WinLibsStreamBenchmark.psm1" -Scope Local
    $kit = $Release.Installers['winlibs-no-fonts']
    $spec = $kit.Toolchains.winlibs
    $record = Join-Path $Build 'staging/winlibs-no-fonts'
    foreach ($path in $Build, (Join-Path $Build 'staging'), $Stage) { Assert-PlainPath $path }
    if (Test-Path -LiteralPath $record) { throw 'Streaming requires a fresh runner without an existing stage.' }
    $root = (New-Item -ItemType Directory -Path (Join-Path $Stage 'WinLibsBuild')).FullName
    $stream = Read-WinLibsBenchmarkArchives $spec "$Build/downloads/winlibs" $root $Reader -Offline:$Offline
    $extras = @('toolchains/winlibs/default-runtime.txt')
    foreach ($pkg in $spec.packages) {
        $triple = if ($pkg.host -ceq 'x86') { 'i686-w64-mingw32' } else { 'x86_64-w64-mingw32' }
        $extras += "$($pkg.installDirectory)/lib/gcc/$triple/$($spec.compilerVersion)/specs"
        Set-WinLibsSpecs $spec $pkg (Join-Path $root $pkg.installDirectory) -ArchiveSizes $stream.Sizes
    }
    [IO.File]::WriteAllText((Join-Path $root $extras[0]), $spec.defaultRuntime)
    foreach ($name in $extras) {
        if ($stream.Sizes.ContainsKey($name)) { throw "Unexpected upstream file '$name'." }
        $stream.Materialized.Add($name)
    }
    $stream.Materialized.Sort([StringComparer]::Ordinal)
    $actual = Get-PayloadFiles $root
    if (![Linq.Enumerable]::SequenceEqual($stream.Materialized, $actual, [StringComparer]::Ordinal)) {
        throw 'Unexpected WinLibs build inputs.'
    }
    # Independently re-hash the files that GCC will execute or read.
    foreach ($file in (Get-PayloadInventory $root $actual).Files) {
        if ($file.path -cin $extras) {
            $stream.Records.Add($file.path, $file)
            $stream.Sizes.Add($file.path, $file.size)
        } elseif ($stream.Records[$file.path].sha256 -cne $file.sha256) {
            throw "Changed WinLibs build input '$($file.path)'."
        }
    }
    $names = [string[]]$stream.Sizes.Keys
    [array]::Sort($names, [StringComparer]::Ordinal)
    $total = 0L
    $files = @(foreach ($name in $names) {
        $total += $stream.Sizes[$name]
        $stream.Records[$name]
    })
    $stream.Inventory = @{ Files = $files; TotalBytes = $total }
    $manifest = New-PayloadManifest $Release $kit $root -Stream $stream
    $null = New-Item -ItemType Directory -Path $record
    [IO.File]::WriteAllText("$record/manifest.json", (ConvertTo-PayloadJson $manifest))
    Write-Host "[OK] Verified $($names.Count) compiler files, materialized $($actual.Count) build inputs."
    @{ Manifest = $manifest; Payload = $root; Paths = $names; Materialized = $actual }
}

function Get-PayloadInventory([string]$Root, $Paths, [ValidateRange('Positive')][int]$BatchSize = 500) {
    # Each batch owns separate slots so completion order cannot change the manifest.
    $files = [object[]]::new($Paths.Count)
    $starts = @(for ($i = 0; $i -lt $Paths.Count; $i += $BatchSize) { $i })
    $workers = [math]::Min(6, [Environment]::ProcessorCount)
    $total = 0L
    $checked = 0
    $nextReport = 5000
    if ($Paths.Count -ge $nextReport) { Write-Host "  Checking $($Paths.Count) compiler files in $Root" }
    $starts | ForEach-Object -ThrottleLimit $workers -Parallel {
        Set-StrictMode -Version 3.0
        $ErrorActionPreference = 'Stop'
        $names = $using:Paths
        $records = $using:files
        $first = $_
        $end = [math]::Min($first + $using:BatchSize, $names.Count)
        $bytes = 0L
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            for ($i = $first; $i -lt $end; $i++) {
                $relative = $names[$i]
                # Buffer sequential SHA-256 reads to reduce I/O calls on large compiler files.
                $stream = [IO.FileStream]::new([IO.Path]::Combine($using:Root, $relative),
                    [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read, 16KB)
                try {
                    $hash = [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant()
                    $size = $stream.Length
                    $records[$i] = [ordered]@{ path = $relative; size = $size; sha256 = $hash }
                    $bytes += $size
                } finally { $stream.Dispose() }
            }
        } finally { $sha.Dispose() }
        [pscustomobject]@{ Files = $end - $first; Bytes = $bytes }
    } | ForEach-Object {
        $total += $_.Bytes
        $checked += $_.Files
        if ($checked -ge $nextReport) {
            Write-Host "  Computed SHA-256 for $checked of $($Paths.Count) files"
            $nextReport += 5000
        }
    }
    if ($checked -ne $Paths.Count -or [array]::IndexOf($files, $null) -ge 0) {
        throw "Incomplete SHA-256 inventory in $Root."
    }
    return @{ Files = $files; TotalBytes = $total }
}

function ConvertTo-PayloadJson($Manifest) {
    # Normalize PowerShell metadata with the original serializer. The inventory
    # already consists of plain ordered .NET records, so PowerShell's JSON library
    # can write them directly without recursively copying every file record.
    $json = [ordered]@{}
    foreach ($key in $Manifest.Keys) {
        if ($key -eq 'files') {
            $json[$key] = $Manifest.files
        } else {
            $value = ConvertTo-Json -InputObject $Manifest[$key] -Depth 8 -Compress
            $json[$key] = [Newtonsoft.Json.Linq.JRaw]::new($value)
        }
    }
    return [Newtonsoft.Json.JsonConvert]::SerializeObject($json)
}

function Move-StageDirectory([string]$From, [string]$To) {
    # Windows scanners may briefly hold an executable after extraction.
    for ($attempt = 0; ; $attempt++) {
        try {
            [IO.Directory]::Move($From, $To)
            return
        } catch [IO.IOException], [UnauthorizedAccessException] {
            $code = $_.Exception.GetBaseException().HResult -band 0xffff
            if (!$IsWindows -or $code -notin 5,32,33 -or $attempt -ge 20) { throw }
            Start-Sleep -Milliseconds 250
        }
    }
}

function Merge-DirectoryAliases([string]$Root) {
    # Some Windows packages (notably w64devkit's NSIS tools) use both Bin/
    # and bin/. On case-sensitive hosts combine disjoint contents in the same
    # directory as on Windows. MoveTo refuses to overwrite a conflicting file.
    $names = [IO.Directory]::GetDirectories($Root)
    [array]::Sort($names, [StringComparer]::Ordinal)
    $dirs = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $names) {
        Assert-PlainPath $name
        if ($dirs.TryAdd($name, $name)) { continue }
        foreach ($item in [IO.DirectoryInfo]::new($name).GetFileSystemInfos()) {
            Assert-PlainPath $item.FullName
            $item.MoveTo([IO.Path]::Combine($dirs[$name], $item.Name))
        }
        [IO.Directory]::Delete($name)
    }
    foreach ($dir in $dirs.Values) { Merge-DirectoryAliases $dir }
}

function Expand-CompilerPayload($Kit, [string]$Downloads, [string]$Work, [string]$Root, [switch]$Offline) {
    if (!$Kit.Toolchains.Count) { return }
    $config = Get-ToolchainMetadata -Offline
    $reader = Get-ArchiveReader $config.sevenZip $Downloads $Work -Offline:$Offline
    foreach ($id in $Kit.Toolchains.Keys) {
        $spec = $Kit.Toolchains[$id]
        $cache = Join-Path $Downloads $id
        $expanded = Expand-ToolchainPackages $reader $id $spec.packages $cache $Work -Offline:$Offline
        foreach ($item in $expanded) {
            $pkg = $item.Package
            $target = Join-Path $Root $pkg.installDirectory
            $source = $item.Source
            Assert-PlainPath $source
            if (!$IsWindows) { Merge-DirectoryAliases $source }
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
            Move-StageDirectory $source $target
            if ($id -eq 'winlibs') { Set-WinLibsSpecs $spec $pkg $target }
        }
        if ($spec.Contains('runtimes')) {
            [IO.File]::WriteAllText((Join-Path $Root "toolchains/$id/default-runtime.txt"), $spec.defaultRuntime)
        }
    }
}

function Invoke-ToolchainStaging {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Release,
        [Parameter(Mandatory)][string]$Variant,
        [string]$Build = $buildRoot,
        [switch]$PassThru,
        [switch]$CheckOnly,
        [switch]$Offline,
        [switch]$Force
    )
    if ($CheckOnly -and $Force) { throw '-CheckOnly and -Force cannot be used together.' }
    if ($Variant -cnotin $Release.Installers.Keys) { throw "Unknown installer variant '$Variant'." }
    $Variant = $Release.Installers[$Variant].StageId
    $kit = $Release.Installers[$Variant]
    if ($kit.Id -cne $Variant -or $Variant -cnotmatch '\A[a-z0-9]+(-[a-z0-9]+)*\z') {
        throw "Invalid staging directory for '$Variant'."
    }
    # Fixtures can use an isolated child of build/ with their own archive cache.
    $Build = [IO.Path]::GetFullPath($Build)
    if ($Build -cne $buildRoot -and [IO.Path]::GetDirectoryName($Build) -cne $buildRoot) {
        throw "Expected a build directory under $buildRoot."
    }
    $parent = Join-Path $Build 'staging'
    $dest = Join-Path $parent $kit.Id
    $payload = Join-Path $dest 'payload'
    $record = Join-Path $dest 'manifest.json'
    foreach ($path in $buildRoot, $Build, $parent, $dest, $record, $payload) { Assert-PlainPath $path }

    $exists = Test-Path -LiteralPath $dest
    if ($exists) {
        if (![IO.File]::Exists($record) -or ![IO.Directory]::Exists($payload) -or
            [IO.Directory]::GetFileSystemEntries($dest).Length -ne 2) {
            throw "Refusing unmanaged staging directory $dest."
        }
        $saved = [IO.File]::ReadAllText($record)
        if (!$Force) {
            # Recompute the whole manifest, including current pins, from the tree.
            # Never open files based on paths read from a saved manifest.
            $manifest = New-PayloadManifest $Release $kit $payload
            $actual = ConvertTo-PayloadJson $manifest
            if (![string]::Equals($actual, $saved, [StringComparison]::Ordinal)) {
                throw "Stale metadata or changed payload for '$Variant'. Use -Force to rebuild."
            }
            Write-Host "[OK] $Variant verified $($manifest.fileCount) files, $($manifest.totalBytes) bytes."
            if ($PassThru) { return $manifest }
            return
        }
        $previous = ConvertFrom-Json -InputObject $saved -AsHashtable
        if ($previous.schemaVersion -notin 1,2 -or $previous.variant -cne $Variant) {
            throw "Refusing to replace an unrelated staging directory at $dest."
        }
        $null = Get-PayloadFiles $payload
    } elseif ($CheckOnly) {
        throw "Missing staged variant '$Variant'."
    }

    $work = Join-Path $Build ('.stage-' + [IO.Path]::GetRandomFileName())
    $candidate = Join-Path $work 'new'
    $backup = Join-Path $work 'previous'
    $root = Join-Path $candidate 'payload'
    $null = [IO.Directory]::CreateDirectory($root)
    try {
        Expand-CompilerPayload $kit (Join-Path $Build 'downloads') $work $root -Offline:$Offline
        $manifest = New-PayloadManifest $Release $kit $root
        $json = ConvertTo-PayloadJson $manifest
        [IO.File]::WriteAllText((Join-Path $candidate 'manifest.json'), $json)

        # Publish the inventory and its payload together only after all packages pass.
        $null = [IO.Directory]::CreateDirectory($parent)
        if ($exists) { Move-StageDirectory $dest $backup }
        try {
            Move-StageDirectory $candidate $dest
        } catch {
            if ([IO.Directory]::Exists($backup)) { Move-StageDirectory $backup $dest }
            throw
        }
        if ([IO.Directory]::Exists($backup)) { Move-StageDirectory $backup (Join-Path $work 'replaced') }
        Write-Host "[OK] Staged $($manifest.fileCount) files, $($manifest.totalBytes) bytes in $dest."
        if ($PassThru) { return $manifest }
    } finally {
        if ([IO.Directory]::Exists($backup)) {
            Write-Warning "Preserved previous stage for recovery at $backup."
        } else {
            Remove-BuildStage $work $Build
        }
    }
}

function Assert-PackagedToolchains($Release, [string]$Variant, [string]$Root, [string]$Build = $buildRoot) {
    if ($Variant -cnotin $Release.Installers.Keys) { throw "Unknown installer variant '$Variant'." }
    $Variant = $Release.Installers[$Variant].StageId
    $saved = [IO.File]::ReadAllText((Join-Path $Build "staging/$Variant/manifest.json"))
    $manifest = New-PayloadManifest $Release $Release.Installers[$Variant] $Root -Packaged
    $actual = ConvertTo-PayloadJson $manifest
    if (![string]::Equals($actual, $saved, [StringComparison]::Ordinal)) {
        throw "Packaged toolchains differ from the verified '$Variant' stage."
    }
    Write-Host "[OK] Verified $($manifest.fileCount) packaged compiler files against the staging manifest."
}

Export-ModuleMember -Function Invoke-ToolchainStaging, Assert-PackagedToolchains, New-WinLibsBenchmarkStage
