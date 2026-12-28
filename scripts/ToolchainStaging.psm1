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

function Get-PayloadFiles([string]$Root) {
    # Enumerate one level at a time so we can reject links before following them.
    $pending = [Collections.Generic.Stack[IO.DirectoryInfo]]::new()
    $pending.Push([IO.DirectoryInfo]::new($Root))
    $paths = [Collections.Generic.List[string]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    while ($pending.Count) {
        foreach ($entry in $pending.Pop().EnumerateFileSystemInfos()) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Link in compiler payload: $($entry.FullName)"
            }
            $relative = $entry.FullName.Substring($Root.Length + 1).Replace('\','/')
            if (!$seen.Add($relative)) { throw "Conflicting Windows payload path '$relative'." }
            if ($entry -is [IO.DirectoryInfo]) {
                $pending.Push($entry)
            } else {
                $paths.Add($relative)
            }
        }
    }
    $paths.Sort([StringComparer]::Ordinal)
    return ,$paths
}

# WinLibs 16.2.0-r3 wraps default-manifest.o%s in %:if-exists, which splits
# the resolved path at spaces. Use GCC's ordinary object lookup for executables.
# Keep the reviewed *endfile rule portable without running gcc during staging.
function Set-WinLibsSpecs($Spec, $Package, [string]$Directory, [switch]$CheckOnly) {
    if ($Spec.compiler -cne 'gcc' -or $Spec.version -cne '16.2.0-r3' -or $Spec.compilerVersion -cne '16.2.0' -or
        $Package.targets.Count -ne 1 -or $Package.targets[0] -cnotin 'x86','x64') {
        throw 'Review the WinLibs GCC *endfile rule before staging this compiler or target.'
    }
    $triple = if ($Package.targets[0] -eq 'x86') { 'i686-w64-mingw32' } else { 'x86_64-w64-mingw32' }
    $object = [IO.FileInfo]::new((Join-Path $Directory "$triple/lib/default-manifest.o"))
    if (!$object.Exists -or !$object.Length) { throw "Missing or empty WinLibs object $($object.FullName)." }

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
        $stream = [IO.File]::Open($file, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
        try {
            $bytes = [Text.Encoding]::ASCII.GetBytes($content)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally { $stream.Dispose() }
    }
}

function New-PayloadManifest($Release, $Kit, [string]$Root, [switch]$Packaged) {
    if ($Packaged) {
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
                if ($id -eq 'winlibs') { Set-WinLibsSpecs $spec $pkg $directory -CheckOnly }
                foreach ($file in @($spec.tools.Values) + $pkg.requiredFiles) {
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

    # Hash streams directly. A full combined kit contains tens of thousands
    # of files, including licenses, runtime DLLs and headers outside bin/.
    $total = 0L
    $files = [Collections.Generic.List[object]]::new($paths.Count)
    if ($paths.Count -ge 5000) { Write-Host "  Checking $($paths.Count) compiler files in $Root" }
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        foreach ($relative in $paths) {
            $stream = [IO.File]::OpenRead([IO.Path]::Combine($Root, $relative))
            try {
                $hash = [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant()
                $files.Add([ordered]@{ path = $relative; size = $stream.Length; sha256 = $hash })
                $total += $stream.Length
            } finally { $stream.Dispose() }
            if (($files.Count % 5000) -eq 0) {
                Write-Host "  Computed SHA-256 for $($files.Count) of $($paths.Count) files"
            }
        }
    } finally { $sha.Dispose() }
    return [ordered]@{
        schemaVersion = 2
        product = $Release.Name
        version = $Release.Version
        variant = $Kit.Id
        packages = $packages
        fileCount = $files.Count
        totalBytes = $total
        files = $files.ToArray()
    }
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
        foreach ($pkg in $spec.packages) {
            $archive = Get-ReleaseArchive $pkg (Join-Path $Downloads $id) -Offline:$Offline
            $target = Join-Path $Root $pkg.installDirectory
            $scratch = Join-Path $Work "$id-$($pkg.runtime)-$($pkg.host)"
            Write-Host "  Extracting $id ($($pkg.host)) to $($pkg.installDirectory)"
            $source = Expand-ToolchainArchive $reader $archive $pkg $scratch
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
            $actual = ConvertTo-Json -InputObject $manifest -Depth 8 -Compress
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
        $json = ConvertTo-Json -InputObject $manifest -Depth 8 -Compress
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
    $actual = ConvertTo-Json -InputObject $manifest -Depth 8 -Compress
    if (![string]::Equals($actual, $saved, [StringComparison]::Ordinal)) {
        throw "Packaged toolchains differ from the verified '$Variant' stage."
    }
    Write-Host "[OK] Verified $($manifest.fileCount) packaged compiler files against the staging manifest."
}

Export-ModuleMember -Function Invoke-ToolchainStaging, Assert-PackagedToolchains
