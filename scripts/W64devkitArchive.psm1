#requires -Version 7.0
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/ToolchainArchives.psm1" -Scope Local
Import-Module "$PSScriptRoot/ToolchainMetadata.psm1" -Scope Local

function Resolve-W64devkitArchive([string]$Variant, [Nullable[bool]]$Requested, [switch]$FastPackaging) {
    $eligible = !$FastPackaging -and $Variant -cin 'w64devkit-no-fonts','w64devkit-fonts'
    if ($Requested -and !$eligible) {
        throw '-W64devkitArchive requires a w64devkit kit without -FastPackaging.'
    }
    return $Requested ?? $eligible
}

# 7-Zip streams selected members in archive order. Bind that order to the
# verified repair rows at build time. Setup never uses an archive path to write.
function Get-W64devkitArchiveOrder($Manifest, $Entries) {
    # Staging merges directory aliases such as share/nsis/Bin and bin.
    # Keep the original repair paths and consume each Windows path exactly once.
    $rows = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::OrdinalIgnoreCase)
    for ($i = 0; $i -lt $Manifest.files.Count; $i++) {
        $name = $Manifest.files[$i].path
        if (!$rows.TryAdd($name, $i)) { throw "Duplicate w64devkit manifest path '$name'." }
    }
    foreach ($entry in $Entries) {
        $path = $entry.Groups[1].Value.Replace('\','/')
        $fields = $entry.Groups[2].Value
        if ($fields -match '(?m)^(Folder = \+|Attributes = D|Mode = d)') {
            if ($path -cnotmatch '^w64devkit(/|$)') { throw "Unexpected 7z directory '$path'." }
            continue
        }
        $name = "toolchains/$path"
        $row = 0
        if (!$path.StartsWith('w64devkit/', [StringComparison]::Ordinal) -or !$rows.Remove($name, [ref]$row) -or
            $fields -match '(?m)^Encrypted = \+' -or $fields -cnotmatch '(?m)^Size = ([0-9]+)\r?$' -or
            [long]$Matches[1] -ne $Manifest.files[$row].size) {
            throw "Unexpected w64devkit archive member '$path'."
        }
        $row
    }
    if ($rows.Count) { throw 'Incomplete w64devkit archive inventory.' }
}

function New-W64devkitInstallerInputs([string]$Stage, $Kit, $Manifest, [string]$Downloads) {
    $pkg = $Kit.Toolchains.w64devkit.packages[0]
    if ($Manifest.variant -cne 'w64devkit-no-fonts' -or $Manifest.packages.Count -ne 1 -or
        $pkg.format -cne '7z-sfx' -or $pkg.root -cne 'w64devkit' -or
        $pkg.installDirectory -cne 'toolchains/w64devkit' -or $pkg.host -cne 'x64' -or
        $Manifest.packages[0].url -cne $pkg.url -or $Manifest.packages[0].sha256 -cne $pkg.sha256) {
        throw 'Unexpected w64devkit archive identity.'
    }
    $source = Get-ReleaseArchive $pkg "$Downloads/w64devkit" -Offline
    $config = (Get-ToolchainMetadata -Offline).sevenZip
    $reader = Get-ArchiveReader $config $Downloads $Stage -Offline -ForWindowsInstaller
    $dir = Split-Path -Parent $reader
    $data = Join-Path $dir 'w64devkit.7z'
    [IO.File]::Copy($source, $data)
    $pins = [ordered]@{
        'ToolchainRepair.dat' = (Get-FileHash -LiteralPath "$Stage/installer/ToolchainRepair.dat").Hash
    }
    $header = @(
        'static const char index_pin[] = "' + $pins['ToolchainRepair.dat'] + '";'
        'static const struct { const WCHAR *name; DWORD size; const char *sha; } images[] = {'
        foreach ($name in '7z.exe','7z.dll','w64devkit.7z') {
            $file = Get-Item -LiteralPath "$dir/$name"
            $pins[$name] = (Get-FileHash -LiteralPath $file.FullName).Hash
            '    { L"' + $name + '", ' + $file.Length + ', "' + $pins[$name] + '" },'
        }
        '};'
    )
    if ($pins['w64devkit.7z'] -ne $pkg.sha256) { throw 'Changed w64devkit input.' }
    $entries = Get-CheckedArchiveEntries $reader '-t7z' $data ([Diagnostics.Stopwatch]::StartNew())
    $order = @(Get-W64devkitArchiveOrder $Manifest $entries)
    $header += 'static const unsigned archive_order[] = {'
    $header += $order -join ",`n"
    $header += '};'
    [IO.File]::WriteAllLines("$Stage/installer/W64devkitPins.h", [string[]]$header)

    # Present the original reader notices in setup. No reader is installed.
    $license = [IO.File]::ReadAllText("$dir/License.txt")
    if (!$license.Contains('7-Zip')) { throw 'Missing 7-Zip notices.' }
    $text = [IO.File]::ReadAllText("$Stage/COPYING.txt") +
        "`r`n`r`nSetup uses 7-Zip $($config.version). Source code at https://www.7-zip.org/`r`n`r`n" + $license
    [IO.File]::WriteAllText("$Stage/installer/W64devkitLicense.txt", $text, [Text.Encoding]::Unicode)
    [pscustomobject]@{ Directory = $dir; Digests = $pins; Package = $pkg }
}

function Expand-W64devkitInstaller([string]$Root, $Archive, [string]$Reader) {
    # Inspect the actual private NSIS files using the independent build reader.
    # Never execute an embedded reader, setup, or the upstream self-extractor.
    $files = @(Get-ChildItem -LiteralPath $Root -File -Recurse)
    $inputs = @{}
    foreach ($name in @($Archive.Digests.Keys) + 'ToolchainScan.dll') {
        $found = @($files | Where-Object Name -IEQ $name)
        $pin = if ($name -eq 'ToolchainScan.dll') { $Archive.ScannerHash } else { $Archive.Digests[$name] }
        if ($found.Count -ne 1 -or $found[0].Name -cne $name -or
            (Get-FileHash -LiteralPath $found[0].FullName).Hash -cne $pin) {
            throw "Missing or changed w64devkit installer input '$name'."
        }
        $inputs[$name] = $found[0]
    }
    $tools = Join-Path $Root 'toolchains'
    if (Test-Path -LiteralPath $tools) { throw 'Unexpected loose w64devkit payload.' }
    $null = Expand-ToolchainArchive $Reader $inputs['w64devkit.7z'].FullName $Archive.Package $tools
    # Build-Installer compares the complete result with the staged manifest.
}

Export-ModuleMember -Function Resolve-W64devkitArchive, New-W64devkitInstallerInputs, Expand-W64devkitInstaller
