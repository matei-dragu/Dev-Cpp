#requires -Version 7.0
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot

function Get-DelphiSourceHash([string]$CopyTo) {
    # Use the working tree, including edits that have not been committed. Avoid
    # IDE state, old compiler output and stale resources in the isolated build.
    $paths = @('devcpp.ico', 'devcpp.exe.manifest', 'Lang\English.lng')
    $paths += Get-ChildItem -LiteralPath "$repo\Source" -File -Recurse |
        Where-Object {
            $_.Extension -in '.dproj', '.dpr', '.pas', '.dfm', '.inc', '.obj', '.rc', '.res', '.dcr',
                '.bmp', '.png', '.jpg', '.ico', '.svg', '.ttf', '.vsf', '.manifest' -and
            $_.Name -notin 'devcpp.res', 'Packman.res', 'DefaultFiles.res', 'Icons.res', 'AwesomeFont.res', 'PackmanIcons.res' -and
            $_.FullName -notmatch '\\__(history|recovery)\\'
        } | ForEach-Object { [IO.Path]::GetRelativePath($repo, $_.FullName) }

    $hash = [Security.Cryptography.IncrementalHash]::CreateHash('SHA256')
    try {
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

function Assert-DelphiOutput([string]$Directory, [string]$Name) {
    $project = if ($Name -eq 'Packman') { 'Tools\Packman\Packman.dproj' } else { 'devcpp.dproj' }
    [xml]$xml = Get-Content -LiteralPath "$repo\Source\$project" -Raw
    $release = $xml.Project.PropertyGroup | Where-Object { $_.GetAttribute('Condition') -eq "'`$(Cfg_1_Win32)'!=''" }
    if ($release.VerInfo_Keys -notmatch '(?:^|;)FileVersion=([^;]+)') {
        throw "Missing Win32 Release file version in $project."
    }
    $version = $Matches[1]
    $exe = Get-Item -LiteralPath "$Directory\$Name.exe"
    $product = if ($Name -eq 'Packman') { 'Packman' } else { 'Embarcadero Dev C++' }
    if ($exe.VersionInfo.ProductName -ne $product -or $exe.VersionInfo.FileVersion -ne $version) {
        throw "Expected $product $version at $exe."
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
    Write-Host "[OK] $Name.exe $version (Win32 Release) and $Name.map"
}

function Get-ApplicationRelease {
    $directory = Join-Path $repo 'build\delphi\Win32\Release'
    $sourceHash = Get-DelphiSourceHash
    foreach ($name in 'devcpp', 'Packman') {
        $record = "$Directory\$name.build.json"
        if (!(Test-Path -LiteralPath $record -PathType Leaf)) {
            throw "Missing $record. Run scripts\Build-Delphi.ps1 first."
        }
        $receipt = Get-Content -LiteralPath $record -Raw | ConvertFrom-Json
        if ($receipt.source -ne $sourceHash) { throw "Stale $name build. Run scripts\Build-Delphi.ps1 again." }
        Assert-DelphiOutput $Directory $name
        foreach ($ext in 'exe', 'map') {
            if ((Get-FileHash -LiteralPath "$Directory\$name.$ext").Hash -ne $receipt.$ext) {
                throw "$name.$ext has changed since the Delphi build."
            }
        }
    }
    return $directory
}

Export-ModuleMember -Function Get-DelphiSourceHash, Assert-DelphiOutput, Get-ApplicationRelease
