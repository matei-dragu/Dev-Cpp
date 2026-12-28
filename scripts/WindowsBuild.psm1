#requires -Version 7.0
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local
$repo = Split-Path -Parent $PSScriptRoot

function Remove-BuildStage([string]$Path, [string]$Parent) {
    $resolved = (Resolve-Path -LiteralPath $Path).ProviderPath
    if ($resolved -ne $Path -or (Split-Path -Parent $resolved) -ne $Parent -or
        (Get-Item -LiteralPath $resolved).Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
        throw "Unexpected temporary directory $resolved."
    }
    # Build tools and antivirus scanners can briefly hold the directory open.
    for ($attempt = 1; ; $attempt++) {
        try {
            Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction Stop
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
            $available = $format -eq 'nsis' -and $variant.Id -eq 'no-compiler-no-fonts' -and
                !$variant.Fonts -and !$variant.Toolchains.Count
            [pscustomobject]@{
                Variant = $variant.Id
                Format = $format
                Status = if ($available) { 'Available' } else { 'Planned' }
                FileName = $variant.FileNames[$format]
            }
        }
    }
}

function Get-InstallerLayout($Metadata) {
    $id = $Metadata.DefaultInstaller.Id
    $selected = Get-InstallerOptions $Metadata | Where-Object { $_.Variant -eq $id -and $_.Format -eq 'nsis' }
    if ($selected.Status -ne 'Available') { throw "Packaging '$id' is planned only." }
    [pscustomobject]@{
        Script = 'devcppnocompilerNoFonts.nsi'
        FileName = $selected.FileName
        Metadata = $Metadata
        Includes = 'installer\Uninstall.nsh', 'installer\Release.nsh', 'installer\Shortcuts.nsh'
        Assets = 'Lang', 'Templates', 'Help', 'Icons', 'AStyle'
        Files = 'devcpp.ico', 'devcpp.exe.manifest', 'COPYING.txt', 'NEWS.txt'
        Helpers = 'ConsolePauser.exe', 'devcppPortable.exe'
        Applications = 'devcpp.exe', 'devcpp.map', 'Packman.exe', 'Packman.map'
    }
}

function Copy-InstallerInputs([string]$Stage, $Layout) {
    foreach ($name in @($Layout.Script) + $Layout.Files + $Layout.Assets) {
        Copy-Item -LiteralPath "$repo\$name" -Destination $Stage -Recurse
    }
    $null = New-Item -ItemType Directory -Path "$Stage\installer"
    foreach ($include in $Layout.Includes) {
        Copy-Item -LiteralPath "$repo\$include" -Destination "$Stage\installer"
    }
    Set-InstallerRelease $Stage $Layout.Metadata
    foreach ($name in $Layout.Helpers) {
        Copy-Item -LiteralPath "$repo\build\helpers\Win32\$name" -Destination $Stage
    }
}

function Get-InstallerPayload([string]$Stage, $Layout) {
    $Layout.Files + $Layout.Helpers + $Layout.Applications
    foreach ($folder in $Layout.Assets) {
        $items = @(Get-ChildItem -LiteralPath "$Stage\$folder" -File -Recurse)
        if (!$items.Count) { throw "Empty asset folder $folder." }
        foreach ($item in $items) { [IO.Path]::GetRelativePath($Stage, $item.FullName) }
    }
}

function Invoke-InstallerCompiler([string]$Stage, $Layout, [string]$Compiler) {
    & $Compiler /V2 (Join-Path $Stage $Layout.Script) | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "NSIS compilation failed with exit code $LASTEXITCODE." }
    $metadata = $Layout.Metadata
    $package = Get-Item -LiteralPath (Join-Path $Stage $Layout.FileName)
    if (!$package.Length) { throw "Empty installer $package." }
    Assert-ReleaseBinary $package.FullName $metadata.Name $metadata.FileVersion $metadata.Version
    Write-Host "[OK] $($package.Name) version $($metadata.Version)"
    return $package.FullName
}

Export-ModuleMember -Function Remove-BuildStage, Set-InstallerRelease, Get-NsisScripts, Get-InstallerOptions, Get-InstallerLayout, Copy-InstallerInputs, Get-InstallerPayload, Invoke-InstallerCompiler
