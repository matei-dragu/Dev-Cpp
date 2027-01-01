#requires -Version 7.0
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local
$repo = Split-Path -Parent $PSScriptRoot
# Package the two regular faces used by the IDE, with distinct license files.
$fontSources = [ordered]@{
    'Heebo-Regular.ttf' = 'Fonts/Heebo-Regular.ttf'
    'SourceCodePro-Regular.ttf' = 'Fonts/SourceCodePro-Regular.ttf'
    'Heebo-OFL.txt' = 'Fonts/Heebo/OFL.txt'
    'SourceCodePro-OFL.txt' = 'Fonts/Source_Code_Pro/OFL.txt'
}

function Remove-BuildStage([string]$Path, [string]$Parent) {
    $resolved = (Resolve-Path -LiteralPath $Path).ProviderPath
    if ($resolved -ne $Path -or (Split-Path -Parent $resolved) -ne $Parent -or
        (Get-Item -LiteralPath $resolved).Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
        throw "Unexpected temporary directory $resolved."
    }
    # Build tools and antivirus scanners can briefly hold the directory open.
    for ($attempt = 1; ; $attempt++) {
        try {
            # Avoid PowerShell provider work for every file in large temporary kits.
            try { [IO.Directory]::Delete($resolved, $true) }
            catch [UnauthorizedAccessException] {
                # Archive entries can retain their read-only attribute.
                Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction Stop
            }
            return
        } catch [IO.IOException] {
            if ($attempt -ge 20) { throw }
            Start-Sleep -Milliseconds 250
        }
    }
}

function Set-InstallerRelease([string]$Root, $Metadata, [switch]$CheckOnly) {
    $definitions = @"
; Generated from installer/release.yaml by Sync-ReleaseMetadata.ps1.
!define DEVCPP_NAME "$($Metadata.Name)"
!define DEVCPP_SLUG "$($Metadata.Slug)"
!define DEVCPP_VERSION "$($Metadata.Version)"
!define DEVCPP_FILE_VERSION "$($Metadata.FileVersion)"
"@
    Set-ReleaseFile "$Root/installer/ReleaseVersion.nsh" $definitions -CheckOnly:$CheckOnly
}

# NSIS scripts include older manual variants that are independent of the
# current compiler matrix. Keep testing their own IDs and output names.
function Get-NsisScripts($Metadata) {
    $ids = @{}
    foreach ($script in Get-ChildItem -LiteralPath $repo -File -Filter 'devcpp*.nsi') {
        $match = @(Select-String -LiteralPath $script.FullName -Pattern '^!define DEVCPP_VARIANT "([a-z0-9.-]+)"\s*$')
        if ($match.Count -ne 1) { throw "Expected one variant ID in $script." }
        $id = $match[0].Matches[0].Groups[1].Value
        if ($ids.ContainsKey($id)) { throw "Duplicate NSIS script ID '$id'." }
        $ids[$id] = $script.Name
        [pscustomobject]@{
            Id = $id
            Script = $script.Name
            FileName = "$($Metadata.Slug)-$($Metadata.Version)-$id-Setup.exe"
        }
    }
}

function Get-InstallerOptions($Metadata) {
    foreach ($variant in $Metadata.Installers.Values) {
        foreach ($format in $variant.FileNames.Keys) {
            # Metadata may describe kits before a packaging backend exists.
            $available = $format -eq 'nsis' -and (!$variant.Toolchains.Count -or
                ($variant.Toolchains.Count -eq 1 -and
                    ($variant.Toolchains.Contains('w64devkit') -or $variant.Toolchains.Contains('winlibs'))))
            [pscustomobject]@{
                Variant = $variant.Id
                Format = $format
                Status = if ($available) { 'Available' } else { 'Planned' }
                FileName = $variant.FileNames[$format]
            }
        }
    }
}

function Get-InstallerLayout($Metadata, [string]$Variant) {
    $id = if ($Variant) { $Variant } else { $Metadata.DefaultInstaller.Id }
    if ($id -cnotin $Metadata.Installers.Keys) { throw "Unknown installer variant '$id'. Use -List." }
    $selected = Get-InstallerOptions $Metadata | Where-Object { $_.Variant -eq $id -and $_.Format -eq 'nsis' }
    if ($selected.Status -ne 'Available') { throw "Packaging '$id' is planned only." }
    [pscustomobject]@{
        Kit = $Metadata.Installers[$id]
        Script = 'devcppnocompilerNoFonts.nsi'
        FileName = $selected.FileName
        Metadata = $Metadata
        Includes = 'installer\Uninstall.nsh', 'installer\Release.nsh', 'installer\Shortcuts.nsh',
            'installer\Toolchains.nsh', 'installer\ToolchainRepair.nsh', 'installer\ToolchainScan.c', 'installer\Fonts.nsh'
        Assets = 'Lang', 'Templates', 'Help', 'Icons', 'AStyle'
        Files = 'devcpp.ico', 'devcpp.exe.manifest', 'COPYING.txt', 'NEWS.txt'
        Applications = 'devcpp.exe', 'devcpp.map', 'Packman.exe', 'Packman.map'
    }
}

function Copy-InstallerFonts([string]$Stage) {
    $null = [IO.Directory]::CreateDirectory("$Stage\BundledFonts")
    foreach ($name in $fontSources.Keys) {
        Copy-Item -LiteralPath (Join-Path $repo $fontSources[$name]) -Destination "$Stage\BundledFonts\$name"
    }
}

function Copy-InstallerInputs([string]$Stage, $Layout) {
    if ($Layout.Kit.Fonts) { Copy-InstallerFonts $Stage }
    foreach ($name in @($Layout.Script) + $Layout.Files + $Layout.Assets) {
        Copy-Item -LiteralPath "$repo\$name" -Destination $Stage -Recurse
    }
    $null = New-Item -ItemType Directory -Path "$Stage\installer"
    foreach ($include in $Layout.Includes) {
        Copy-Item -LiteralPath "$repo\$include" -Destination "$Stage\installer"
    }
    Set-InstallerRelease $Stage $Layout.Metadata
}

function New-InstallerTestInputs([string]$Stage, $Layout, [string]$MakeNsis) {
    Copy-InstallerInputs $Stage $Layout

    # Build a harmless Win32 stand-in with the same NSIS already used by the kit.
    # Never package local Delphi binaries or put fixtures in the checkout.
    $source = Join-Path $Stage 'fixture.nsi'
    @'
OutFile "devcpp.exe"
RequestExecutionLevel user
SilentInstall silent
Section
  Quit
SectionEnd
'@ | Set-Content -LiteralPath $source -Encoding utf8
    & $MakeNsis /V2 $source | Out-Host
    if ($LASTEXITCODE) { throw "Fixture compilation failed with exit code $LASTEXITCODE." }
    Copy-Item -LiteralPath "$Stage\devcpp.exe" -Destination "$Stage\Packman.exe"
    foreach ($name in 'devcpp', 'Packman') {
        [IO.File]::WriteAllText((Join-Path $Stage "$name.map"), "Test fixture for $name")
    }
}

function Assert-NoLegacyLaunchers([string]$Directory) {
    foreach ($name in 'ConsolePauser.exe', 'devcppPortable.exe') {
        if (Test-Path -LiteralPath (Join-Path $Directory $name)) { throw "Obsolete executable in package: $name" }
    }
}

function Get-InstallerPayload([string]$Stage, $Layout) {
    $Layout.Files + $Layout.Applications
    if ($Layout.Kit.Fonts) {
        foreach ($name in $fontSources.Keys) {
            if (!(Get-Item -LiteralPath (Join-Path $repo $fontSources[$name])).Length) { throw "Empty font input $name." }
            "BundledFonts\$name"
        }
    }
    foreach ($folder in $Layout.Assets) {
        $items = @(Get-ChildItem -LiteralPath "$Stage\$folder" -File -Recurse)
        if (!$items.Count) { throw "Empty asset folder $folder." }
        foreach ($item in $items) { [IO.Path]::GetRelativePath($Stage, $item.FullName) }
    }
}

function Get-PayloadFiles([string]$Root) {
    # Inspect each directory before descending, including empty directories.
    $directory = [IO.DirectoryInfo]::new($Root)
    if ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Link in compiler payload: $Root" }
    $prefix = $directory.FullName.Length
    if (![IO.Path]::EndsInDirectorySeparator($directory.FullName)) { $prefix++ }
    $pending = [Collections.Generic.Stack[IO.DirectoryInfo]]::new()
    $pending.Push($directory)
    $paths = [Collections.Generic.List[string]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    while ($pending.Count) {
        foreach ($entry in $pending.Pop().EnumerateFileSystemInfos()) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Link in compiler payload: $($entry.FullName)"
            }
            $relative = $entry.FullName.Substring($prefix).Replace('\', '/')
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

function Write-ToolchainRepairIndex([string]$Path, $Manifest, [string]$Digest, [string]$Prefix) {
    # The caller has matched the paths to the sorted, case-unique payload.
    # Reuse its verified hashes. Keep paths relative to BUNDLE_DIR and use
    # tab-separated ASCII with explicit LF so the index is stable across hosts.
    $index = [Text.StringBuilder]::new()
    $null = $index.Append("DevCppRepair`t1`t$($Manifest.variant)`t$Digest`t$($Manifest.fileCount)`t$($Manifest.totalBytes)`n")
    $bytes = 0L
    foreach ($file in $Manifest.files) {
        if (($file.size -isnot [long] -and $file.size -isnot [int]) -or $file.size -lt 0 -or
            $file.sha256 -isnot [string] -or $file.sha256 -cnotmatch '\A[0-9a-f]{64}\z') {
            throw "Invalid repair size or SHA-256 for '$($file.path)'."
        }
        $bytes += $file.size
        $relative = $file.path.Substring($Prefix.Length)
        $null = $index.Append("$($file.sha256)`t$($file.size)`t$relative`n")
    }
    if (($Manifest.totalBytes -isnot [long] -and $Manifest.totalBytes -isnot [int]) -or
        $bytes -ne $Manifest.totalBytes) {
        throw "Incorrect repair byte count for '$($Manifest.variant)'."
    }
    [IO.File]::WriteAllText($Path, $index.ToString(), [Text.Encoding]::ASCII)
}

function Write-ToolchainInclude([string]$Stage, $Kit, $Manifest, [string]$Payload) {
    # Compile the verified list into the uninstaller. Never interpret a list
    # of paths from the installed machine or recursively delete toolchains.
    if (!$Manifest -or $Manifest.schemaVersion -ne 2 -or $Manifest.variant -cne $Kit.StageId -or
        $Kit.Toolchains.Count -ne 1 -or ($Manifest.fileCount -isnot [int] -and $Manifest.fileCount -isnot [long]) -or
        !$Manifest.fileCount -or $Manifest.files.Count -ne $Manifest.fileCount) {
        throw "Missing or incompatible staging manifest for '$($Kit.Id)'."
    }
    $id = @($Kit.Toolchains.Keys)[0]
    $prefix = "toolchains/$id/"
    $spec = $Kit.Toolchains[$id]
    if ($Manifest.packages.Count -ne $spec.packages.Count) { throw "Incomplete package set for $id." }
    $identity = for ($i = 0; $i -lt $spec.packages.Count; $i++) {
        $pin = $spec.packages[$i]
        $pkg = $Manifest.packages[$i]
        if ($pkg.toolchain -cne $id -or $pkg.version -cne $spec.version -or
            $pkg.installDirectory -cne $pin.installDirectory -or $pkg.sha256 -cne $pin.sha256 -or
            $pkg.host -cne $pin.host -or $pkg.runtime -cne $pin.runtime) {
            throw "Unexpected package in '$($Kit.Id)'."
        }
        "$($pin.installDirectory)=$($pin.sha256)"
    }
    if ($id -eq 'w64devkit') {
        # Preserve the ownership token of previously installed w64devkit kits.
        $digest = $spec.packages[0].sha256
        $notices = 'COPYING.MinGW-w64-runtime.txt', 'README.md', 'Dockerfile'
        $required = $notices | ForEach-Object { "toolchains/$id/$_" }
    } else {
        $required = @("toolchains/$id/default-runtime.txt")
        foreach ($pin in $spec.packages) { $required += "$($pin.installDirectory)/version_info.txt" }
        # Include the staged GCC overrides in the bundle ownership token.
        # An older uninstaller knows only the original archive contents.
        if ($id -eq 'winlibs') {
            foreach ($file in $Manifest.files) {
                if ($file.path.EndsWith('/specs', [StringComparison]::Ordinal)) {
                    $identity += "$($file.path)=$($file.sha256)"
                }
            }
        }
        $bytes = [Text.Encoding]::UTF8.GetBytes($spec.defaultRuntime + '|' + ($identity -join '|'))
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $digest = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
    }
    $paths = $Manifest.files.path
    foreach ($notice in $required) {
        if ($notice -cnotin $paths) { throw "Missing $id distribution file '$notice'." }
    }
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('!define BUNDLE_DIR "toolchains\' + $id + '"')
    $lines.Add('!define BUNDLE_NAME "' + $id + ' ' + $spec.version + '"')
    $lines.Add('!define BUNDLE_SHA256 "' + $digest + '"')
    $lines.Add('Var BundleParent')
    $lines.Add('!macro InstallBundledFiles')
    $remove = [Collections.Generic.List[string]]::new()
    $previousParent = $null
    # NSIS scans the source directory for every File command. Visit each
    # directory once, even if a subdirectory splits its files in path order.
    $sources = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $dirs = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($file in $Manifest.files) {
        # Reject wildcard, traversal and NSIS expansion characters in directives.
        if (!$file.path.StartsWith($prefix, [StringComparison]::Ordinal) -or
            $file.path -cnotmatch '\A[A-Za-z0-9._+@/ \[\]()-]+\z' -or $file.path -match '/(\.{0,2}/|[^/]*[. ](/|$))') {
            throw "Unsafe NSIS payload path '$($file.path)'."
        }
        $parent = [IO.Path]::GetDirectoryName($file.path)
        if ($sources.Add($parent)) {
            $dir = $parent.Replace('/', '\')
            $lines.Add('  SetOutPath "$INSTDIR\' + $dir + '"')
            $lines.Add('  File "${DEVCPP_PAYLOAD}\' + $dir + '\*"')
        }
        # Let NSIS reuse identical filenames across the x86 and x64 trees.
        # Restore the parent after a nested directory in manifest order.
        if ($parent -cne $previousParent) {
            $remove.Add('  StrCpy $BundleParent "$INSTDIR\' + $parent.Replace('/', '\') + '"')
            $previousParent = $parent
        }
        $remove.Add('  Delete "$BundleParent\' + [IO.Path]::GetFileName($file.path) + '"')
        while ($parent -and $dirs.Add($parent.Replace('/', '\'))) { $parent = [IO.Path]::GetDirectoryName($parent) }
    }
    # Only use nonrecursive wildcards on the exact verified inventory.
    # Compare names in ordinal manifest order without hashing the files again.
    $actual = Get-PayloadFiles $Payload
    if (![Linq.Enumerable]::SequenceEqual([string[]]$paths, $actual, [StringComparer]::Ordinal)) {
        throw "Compiler payload file list differs from the verified '$($Kit.Id)' manifest."
    }
    # Validate the repair records and byte total before writing either NSIS file.
    $index = Join-Path $Stage 'installer/ToolchainRepair.dat'
    Write-ToolchainRepairIndex $index $Manifest $digest $prefix
    $lines.Add('!macroend')
    $lines.Add('!macro RemoveBundledFiles')
    if ($id -eq 'winlibs') {
        # Read the large list once at macro expansion instead of storing every
        # command in the macro definition. Only the compiler reads this file.
        [IO.File]::WriteAllLines("$Stage\installer\WinLibsUninstall.nsh", $remove, [Text.Encoding]::UTF8)
        $lines.Add('!include "installer\WinLibsUninstall.nsh"')
    } else {
        $lines.AddRange($remove)
    }
    $lines.Add('  IfErrors bundle_locked')
    foreach ($dir in ($dirs | Sort-Object -Descending)) { $lines.Add('  RMDir "$INSTDIR\' + $dir + '"') }
    $lines.Add('!macroend')
    $lines.Add('!macro CheckBundleDirectories prefix')
    $lines.Add('  Push "$INSTDIR"')
    $lines.Add('  Call ${prefix}CheckBundleDirectory')
    foreach ($dir in ($dirs | Sort-Object)) {
        $lines.Add('  Push "$INSTDIR\' + $dir + '"')
        $lines.Add('  Call ${prefix}CheckBundleDirectory')
    }
    $lines.Add('!macroend')
    # Bind the exact validated paths and hashes to the installer. The bundle
    # ownership token alone identifies a kit, not the contents of its index.
    $lines.Add('!define REPAIR_SHA256 "' + (Get-FileHash -LiteralPath $index -Algorithm SHA256).Hash + '"')
    $lines.Add('!define REPAIR_COUNT ' + $Manifest.fileCount)
    $lines.Add('!define REPAIR_STAGE "' + $Manifest.variant + '"')
    $lines.Add('!define REPAIR_BYTES ' + $Manifest.totalBytes)
    [IO.File]::WriteAllLines("$Stage\installer\ToolchainFiles.nsh", $lines, [Text.Encoding]::UTF8)
}

function Get-InstallerCompression([long]$ToolchainBytes, [long]$OtherBytes, [switch]$FastPackaging) {
    if ($FastPackaging) {
        # Reserve 128 MiB below the NSIS 2 GiB limit for headers, file tables
        # and the uninstaller. Count the actual test inputs before storing them.
        if ($ToolchainBytes + $OtherBytes -le (2GB - 128MB)) { return 'store' }
        return 'zlib'
    }
    # Release builds reserve 256 MiB for the IDE, assets and solid stream overhead.
    if ($ToolchainBytes -gt (2GB - 256MB)) { return 'zlib' }
    return 'solid-lzma'
}

function Build-ToolchainScanner([string]$Stage, $Manifest) {
    # NSIS runs as a 32-bit process even on x64 hosts. Use the compiler from
    # the verified stage, including w64devkit's multilib target.
    $package = $Manifest.packages | Where-Object { 'x86' -in $_.targets } | Select-Object -First 1
    if (!$package) { throw 'No staged x86 compiler for the NSIS repair scanner.' }
    $bin = Join-Path $repo "build/staging/$($Manifest.variant)/payload/$($package.installDirectory)/bin"
    $start = [Diagnostics.ProcessStartInfo]::new((Join-Path $bin 'gcc.exe'))
    $start.WorkingDirectory = Join-Path $Stage 'installer'
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.Environment['PATH'] = "$bin;$env:SystemRoot\System32;$env:SystemRoot"
    foreach ($arg in '-m32', '-std=c11', '-Os', '-Wall', '-Wextra', '-Werror', '-shared', '-s',
        '-static-libgcc', '-Wl,--kill-at,--no-insert-timestamp', 'ToolchainScan.c',
        '-lbcrypt', '-lcrypt32', '-o', 'ToolchainScan.dll') {
        $start.ArgumentList.Add($arg)
    }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $process.WaitForExit()
        if ($process.ExitCode) { throw "Repair scanner compilation failed with exit code $($process.ExitCode)." }
    } finally { $process.Dispose() }
}

function Get-InstallerCompilerPlan([string]$Stage, $Layout, $Manifest, [switch]$FastPackaging) {
    $options = @('/V2', "/DDEVCPP_VARIANT=$($Layout.Kit.Tag)")
    if ($Layout.Kit.Fonts) { $options += '/DDEVCPP_FONTS' }
    $toolchainBytes = 0L
    if ($Layout.Kit.Toolchains.Count) {
        $payload = Join-Path $repo "build/staging/$($Layout.Kit.StageId)/payload"
        Write-ToolchainInclude $Stage $Layout.Kit $Manifest $payload
        Build-ToolchainScanner $Stage $Manifest
        $options += "/DDEVCPP_PAYLOAD=$payload"
        $toolchainBytes = $Manifest.totalBytes + (Get-Item -LiteralPath "$Stage\installer\ToolchainRepair.dat").Length
        $toolchainBytes += (Get-Item -LiteralPath "$Stage\installer\ToolchainScan.dll").Length
    }
    $otherBytes = 0L
    if ($FastPackaging) {
        foreach ($file in Get-InstallerPayload $Stage $Layout) {
            $otherBytes += (Get-Item -LiteralPath (Join-Path $Stage $file)).Length
        }
    }
    $mode = Get-InstallerCompression $toolchainBytes $otherBytes -FastPackaging:$FastPackaging
    if ($mode -eq 'store') { $options += '/DDEVCPP_FAST_PACKAGING' }
    if ($mode -eq 'zlib') {
        if ($FastPackaging) { Write-Host 'Uncompressed test payload too close to the NSIS size limit. Using zlib.' }
        $options += '/DDEVCPP_LARGE_PAYLOAD'
    }
    [pscustomobject]@{
        Mode = $mode
        ToolchainBytes = $toolchainBytes
        Arguments = $options + (Join-Path $Stage $Layout.Script)
    }
}

function Measure-InstallerPackagingStep([hashtable]$Metrics, [string]$Operation, [scriptblock]$Action) {
    # Pass the action's output and errors through unchanged. Only started steps
    # get a timing, including partial time when an operation throws.
    $result = 'failure'
    $timer = [Diagnostics.Stopwatch]::StartNew()
    try {
        & $Action
        $result = 'success'
    } finally {
        $timer.Stop()
        if ($null -ne $Metrics) {
            $Metrics['Timings'] ??= [ordered]@{}
            $Metrics.Timings[$Operation] = [pscustomobject]@{ Result = $result; Duration = $timer.Elapsed }
        }
    }
}

function Invoke-InstallerCompiler([string]$Stage, $Layout, [string]$Compiler, $Manifest,
    [switch]$FastPackaging, [hashtable]$Metrics,
    [ValidateSet('Default','PowerShell','Resource')][string]$BenchmarkVersionReader = 'Default') {
    $Metrics ??= @{}
    $plan = Measure-InstallerPackagingStep $Metrics 'Prepare NSIS inputs' {
        Get-InstallerCompilerPlan $Stage $Layout $Manifest -FastPackaging:$FastPackaging
    }
    $options = $plan.Arguments
    $mode = $plan.Mode
    Write-Host "Compiling $($Layout.FileName) with NSIS ($mode)"
    Measure-InstallerPackagingStep $Metrics 'Compile installer' {
        & $Compiler @options | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "NSIS compilation failed with exit code $LASTEXITCODE." }
    }
    $metadata = $Layout.Metadata
    $package = Measure-InstallerPackagingStep $Metrics 'Verify installer size and version' {
        $file = Get-Item -LiteralPath (Join-Path $Stage $Layout.FileName)
        if (!$file.Length) { throw "Empty installer $file." }
        if ($BenchmarkVersionReader -eq 'Default') {
            Assert-ReleaseBinary $file.FullName $metadata.Name $metadata.FileVersion $metadata.Version
        } else {
            # Measure exactly one read of the fresh bundle. Both readers enforce the same five checks.
            $Metrics.VersionProfile = Measure-ReleaseBinaryVersion $file $metadata -Reader $BenchmarkVersionReader
        }
        $file
    }
    # Keep the existing summary's seconds scoped to NSIS alone.
    $seconds = [math]::Round($Metrics.Timings['Compile installer'].Duration.TotalSeconds, 1)
    $Metrics.Mode = $mode
    $Metrics.Bytes = $package.Length
    $Metrics.Seconds = $seconds
    Write-Host "[OK] $($package.Name) version $($metadata.Version), $($package.Length) bytes, NSIS ${seconds}s ($mode)"
    return $package.FullName
}

Export-ModuleMember -Function Remove-BuildStage, Set-InstallerRelease, Get-NsisScripts, Get-InstallerOptions, Get-InstallerLayout, Copy-InstallerInputs, Copy-InstallerFonts, New-InstallerTestInputs, Assert-NoLegacyLaunchers, Get-InstallerPayload, Get-PayloadFiles, Get-InstallerCompression, Get-InstallerCompilerPlan, Measure-InstallerPackagingStep, Invoke-InstallerCompiler
