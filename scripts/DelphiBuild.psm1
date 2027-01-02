#requires -Version 7.0
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local
$repo = Split-Path -Parent $PSScriptRoot

function Set-DelphiRelease([string]$Root, $Metadata, [switch]$CheckOnly) {
    $constants = @"
// Generated from installer/release.yaml by Sync-ReleaseMetadata.ps1.
  DEVCPP = '$($Metadata.Name)';
  DEVCPP_VERSION = '$($Metadata.Version)';
  DEVCPP_TITLE = '$($Metadata.WindowTitle) ' + DEVCPP_VERSION;
  PACKMAN_VERSION = '$($Metadata.PackmanVersion)';
"@
    Set-ReleaseFile "$Root/Source/Release.inc" $constants -CheckOnly:$CheckOnly

    # Delphi feeds ProductVersion into the numeric PRODUCTVERSION directive.
    # Standard Windows resources let the display string include a SemVer suffix.
    foreach ($app in 'devcpp', 'Packman') {
        if ($app -eq 'devcpp') {
            $path = 'Source/DevCppVersion.rc'
            $name = $Metadata.Name
            $file = $Metadata.FileVersion
            $version = $Metadata.Version
            $company = 'Embarcadero Technologies, Inc.'
        } else {
            $path = 'Source/Tools/Packman/PackmanVersion.rc'
            $name = 'Packman'
            $file = $Metadata.PackmanFileVersion
            $version = $Metadata.PackmanVersion
            $company = ''
        }
        $numeric = $file.Replace('.', ',')
        $resource = @"
// Generated from installer/release.yaml by Sync-ReleaseMetadata.ps1.
1 VERSIONINFO
 FILEVERSION $numeric
 PRODUCTVERSION $numeric
 FILETYPE 1
 BEGIN
   BLOCK "StringFileInfo"
   BEGIN
     BLOCK "040904E4"
     BEGIN
       VALUE "CompanyName", "$company\0"
       VALUE "FileDescription", "$name\0"
       VALUE "FileVersion", "$file\0"
       VALUE "OriginalFilename", "$app.exe\0"
       VALUE "ProductName", "$name\0"
       VALUE "ProductVersion", "$version\0"
     END
   END
   BLOCK "VarFileInfo"
   BEGIN
     VALUE "Translation", 0x0409, 1252
   END
 END
"@
        Set-ReleaseFile (Join-Path $Root $path) $resource -CheckOnly:$CheckOnly
    }
}

function Get-DelphiSourceHash($Metadata, [string]$CopyTo) {
    # Use the working tree, including edits that have not been committed. Avoid
    # IDE state, old compiler output and stale resources in the isolated build.
    $paths = @('devcpp.ico', 'devcpp.exe.manifest', 'Lang\English.lng', 'installer\release.yaml')
    $paths += Get-ChildItem -LiteralPath "$repo\Source" -File -Recurse |
        Where-Object {
            $_.Extension -in '.dproj', '.dpr', '.pas', '.dfm', '.inc', '.obj', '.rc', '.res', '.dcr',
                '.bmp', '.png', '.jpg', '.ico', '.svg', '.ttf', '.vsf', '.manifest' -and
            $_.Name -notin 'devcpp.res', 'Packman.res', 'DefaultFiles.res', 'Icons.res', 'AwesomeFont.res', 'PackmanIcons.res',
                'DevCppVersion.res', 'PackmanVersion.res' -and
            $_.FullName -notmatch '\\__(history|recovery)\\'
        } | ForEach-Object { [IO.Path]::GetRelativePath($repo, $_.FullName) }

    $hash = [Security.Cryptography.IncrementalHash]::CreateHash('SHA256')
    try {
        # CI can add a commit identifier without modifying release.yaml.
        $hash.AppendData([Text.Encoding]::UTF8.GetBytes($Metadata.Version))
        [array]::Sort($paths, [StringComparer]::Ordinal)
        foreach ($relative in $paths) {
            $bytes = [IO.File]::ReadAllBytes("$repo\$relative")
            $hash.AppendData([Text.Encoding]::UTF8.GetBytes($relative))
            $hash.AppendData([BitConverter]::GetBytes($bytes.Length))
            $hash.AppendData($bytes)
            if ($CopyTo) {
                $target = Join-Path $CopyTo $relative
                $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
                [IO.File]::WriteAllBytes($target, $bytes)
            }
        }
        return [BitConverter]::ToString($hash.GetHashAndReset()).Replace('-', '')
    } finally {
        $hash.Dispose()
    }
}

function Assert-DelphiOutput([string]$Directory, [string]$Name, $Metadata) {
    $exe = Get-Item -LiteralPath "$Directory\$Name.exe"
    if ($Name -eq 'Packman') {
        Assert-ReleaseBinary $exe.FullName 'Packman' $Metadata.PackmanFileVersion $Metadata.PackmanVersion
    } else {
        Assert-ReleaseBinary $exe.FullName $Metadata.Name $Metadata.FileVersion $Metadata.Version
    }
    $reader = [IO.BinaryReader]::new($exe.OpenRead())
    try {
        $reader.BaseStream.Position = 0x3c
        $reader.BaseStream.Position = $reader.ReadUInt32()
        if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne 0x14c) {
            throw "Expected a Win32 x86 executable at $exe."
        }
    } finally {
        $reader.Dispose()
    }
    $tail = Get-Content -LiteralPath "$Directory\$Name.map" -Tail 30
    if ("$Name.res" -notin $tail -or !($tail -match '^Program entry point at ')) {
        throw "Missing or invalid Delphi map for $Name."
    }
    Write-Host "[OK] $Name.exe $($exe.VersionInfo.ProductVersion) (Win32 Release) and $Name.map"
}

function Get-ApplicationRelease($Metadata, [string]$Directory = (Join-Path $repo 'build\delphi\Win32\Release')) {
    $sourceHash = Get-DelphiSourceHash $Metadata
    foreach ($name in 'devcpp', 'Packman') {
        $record = "$Directory\$name.build.json"
        if (!(Test-Path -LiteralPath $record -PathType Leaf)) {
            throw "Missing $record. Run scripts\Build-Delphi.ps1 first."
        }
        $receipt = Get-Content -LiteralPath $record -Raw | ConvertFrom-Json
        if ($receipt.source -ne $sourceHash) { throw "Stale $name build. Run scripts\Build-Delphi.ps1 again." }
        Assert-DelphiOutput $Directory $name $Metadata
        foreach ($ext in 'exe', 'map') {
            if ((Get-FileHash -LiteralPath "$Directory\$name.$ext").Hash -ne $receipt.$ext) {
                throw "$name.$ext has changed since the Delphi build."
            }
        }
    }
    return $directory
}

$transferFiles = foreach ($app in 'devcpp','Packman') {
    foreach ($ext in 'exe','map','build.json') { "$app.$ext" }
}

function New-DelphiReleaseArchive([string]$Directory, [string]$Path, [string]$Commit) {
    $folder = Get-Item -LiteralPath $Directory -Force
    if (!$folder.PSIsContainer -or $folder.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint) -or
        $folder.GetFileSystemInfos().Count -ne $transferFiles.Count) {
        throw 'Expected exactly six fresh Delphi transfer files.'
    }
    $zip = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($name in $transferFiles) {
            $file = Get-Item -LiteralPath "$Directory/$name" -Force
            if ($file.PSIsContainer -or $file.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint) -or !$file.Length) {
                throw "Expected a nonempty, regular transfer file $name."
            }
            # Bind all 40 characters of the source SHA to the archive bytes.
            $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $zip, $file.FullName, "$commit/$name", [IO.Compression.CompressionLevel]::Fastest)
        }
    } finally { $zip.Dispose() }
}

# Both export readback and hosted import must verify the same six entries.
function Expand-DelphiReleaseArchive {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)]$Metadata,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{40}\z')][string]$Commit,
        [ValidatePattern('\A[0-9a-f]{64}\z')][string]$ExpectedSha256
    )
    $filename = "delphi-win32-$Commit.zip"
    foreach ($file in $Path,"$Path.sha256") {
        $item = Get-Item -LiteralPath $file -Force -ErrorAction Ignore
        if (!$item -or $item.PSIsContainer -or $item.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint) -or !$item.Length) {
            throw 'Expected a regular Delphi ZIP and SHA-256 file.'
        }
    }
    $checksum = [IO.File]::ReadAllText("$Path.sha256")
    $stream = [IO.File]::OpenRead($Path)
    try {
        $digest = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($ExpectedSha256 -and $digest -ne $ExpectedSha256) { throw 'Delphi ZIP differs from the approved SHA-256.' }
        if ($checksum -cnotmatch ('\A' + [regex]::Escape("$digest  $filename") + '(?:\r?\n)?\z')) {
            throw 'Delphi transfer SHA-256 or filename mismatch.'
        }
        $stream.Position = 0
        $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Read)
        try {
            if ($zip.Entries.Count -ne $transferFiles.Count) { throw 'Unexpected Delphi ZIP entry count.' }
            $null = New-Item -ItemType Directory -Path $Directory
            # Only write known basenames. Never use a path supplied by the ZIP.
            foreach ($name in $transferFiles) {
                $entry = $zip.GetEntry("$commit/$name")
                if (!$entry -or !$entry.Length) { throw "Missing or empty Delphi ZIP entry for $commit/$name." }
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, "$Directory/$name", $false)
            }
        } finally { $zip.Dispose() }
    } finally { $stream.Dispose() }
    # Validate the bytes read back from the ZIP using the installer's verifier.
    $null = Get-ApplicationRelease $Metadata -Directory $Directory
    return $digest
}

Export-ModuleMember -Function Set-DelphiRelease, Get-DelphiSourceHash, Assert-DelphiOutput, Get-ApplicationRelease,
    New-DelphiReleaseArchive, Expand-DelphiReleaseArchive
