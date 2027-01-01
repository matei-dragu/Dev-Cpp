#requires -Version 7.0
# Packaging experiment only. Never run the upstream self-extractor or the output.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/ToolchainArchives.psm1" -Scope Local

function New-W64devkitArchiveProbe([string]$Stage, $Manifest, $Packages, [string]$Cache, $Plan) {
    if ($Plan.Mode -cne 'solid-lzma' -or $Plan.Arguments -match '^/DDEVCPP_(FAST_PACKAGING|LARGE_PAYLOAD|WINLIBS_ARCHIVE)' -or
        $Manifest.variant -cne 'w64devkit-no-fonts' -or $Manifest.packages.Count -ne 1 -or $Packages.Count -ne 1) {
        throw 'Expected a solid LZMA plan and the shared w64devkit stage.'
    }
    $pkg = $Packages[0]
    $pin = $Manifest.packages[0]
    if ($pkg.format -cne '7z-sfx' -or $pkg.root -cne 'w64devkit' -or $pkg.installDirectory -cne 'toolchains/w64devkit' -or
        $pin.toolchain -cne 'w64devkit' -or $pin.url -cne $pkg.url -or $pin.sha256 -ne $pkg.sha256) {
        throw 'Unexpected w64devkit archive identity.'
    }
    $source = Get-ReleaseArchive $pkg $Cache -Offline
    $name = [IO.Path]::GetFileName($source)

    # Replace only the generated SetOutPath/File pairs. Keep ownership,
    # repair, directory checks and every uninstall command unchanged.
    $include = Join-Path $Stage 'installer/ToolchainFiles.nsh'
    $lines = [Collections.Generic.List[string]]::new([IO.File]::ReadAllLines($include))
    $start = $lines.IndexOf('!macro InstallBundledFiles') + 1
    $end = $lines.IndexOf('!macroend', $start)
    if (!$start -or $end -le $start -or ($end - $start) % 2 -or
        $lines[0] -cne '!define BUNDLE_DIR "toolchains\w64devkit"' -or
        $lines[$end + 1] -cne '!macro RemoveBundledFiles') {
        throw 'Unexpected w64devkit include boundaries.'
    }
    for ($i = $start; $i -lt $end; $i += 2) {
        if ($lines[$i] -cnotmatch '^  SetOutPath "\$INSTDIR\\(toolchains\\w64devkit(?:\\[^"]+)?)"$' -or
            $lines[$i + 1] -cne ('  File "${DEVCPP_PAYLOAD}\' + $Matches[1] + '\*"')) {
            throw "Unexpected w64devkit file group at line $($i + 1)."
        }
    }

    $directory = Join-Path $Stage 'W64devkitProbe'
    $null = New-Item -ItemType Directory -Path $directory
    [IO.File]::Copy($source, (Join-Path $directory $name))
    $commands = [string[]]@(
        '  SetOutPath "$INSTDIR\W64devkitProbe"'
        '  SetCompress off'
        ('  File "W64devkitProbe\' + $name + '"')
        '  SetCompress auto'
    )
    $lines.RemoveRange($start, $end - $start)
    $lines.InsertRange($start, $commands)
    [IO.File]::WriteAllLines($include, $lines, [Text.Encoding]::UTF8)
    # Solid streams ignore SetCompress off. Use the existing non-solid
    # zlib branch for the surrounding IDE assets and installer metadata.
    $Plan.Arguments = @('/DDEVCPP_LARGE_PAYLOAD') + $Plan.Arguments
    [pscustomobject]@{ Directory = $directory; Package = $pkg }
}

function Expand-W64devkitArchiveProbe([string]$Root, $Probe, [string]$Reader) {
    $directory = Join-Path $Root 'W64devkitProbe'
    $tools = Join-Path $Root 'toolchains'
    if ((Test-Path -LiteralPath $tools) -or [IO.Directory]::GetFileSystemEntries($directory).Length -ne 1) {
        throw 'Unexpected w64devkit probe contents.'
    }
    # Read only the copy that came back out of NSIS. Recheck the upstream
    # pin before passing the data to the same checked -t7z path as staging.
    $archive = Get-ReleaseArchive $Probe.Package $directory -Offline
    $null = Expand-ToolchainArchive $Reader $archive $Probe.Package $tools
}

Export-ModuleMember -Function New-W64devkitArchiveProbe, Expand-W64devkitArchiveProbe
