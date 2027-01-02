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

Export-ModuleMember -Function Set-DelphiRelease, Get-DelphiSourceHash, Assert-DelphiOutput, Get-ApplicationRelease
