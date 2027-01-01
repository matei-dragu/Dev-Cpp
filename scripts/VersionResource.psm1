#requires -Version 7.0
# Experimental reader for the WinLibs benchmark. Only the single-table layout
# used by installer/Release.nsh is supported. Never load the image as code.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

function Read-VersionResource([string]$Path) {
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        $headers = [Reflection.PortableExecutable.PEHeaders]::new($reader.BaseStream)
        $directory = $headers.PEHeader.ResourceTableDirectory
        $rva = $directory.RelativeVirtualAddress
        $base = 0
        if ($rva -le 0 -or $directory.Size -lt 16 -or !$headers.TryGetDirectoryOffset($directory, [ref]$base)) {
            throw 'Missing PE resource directory.'
        }
        $section = $headers.SectionHeaders[$headers.GetContainingSectionIndex($rva)]
        $end = [long]$base + $directory.Size
        if ($base -lt $section.PointerToRawData -or $end -gt $reader.BaseStream.Length -or
            $end -gt [long]$section.PointerToRawData + $section.SizeOfRawData) {
            throw 'PE resources exceed the file-backed section.'
        }

        Read-VersionDirectory $reader $base $end $rva
    } finally { $reader.Dispose() }
}

# Directory offsets are relative to the resource root. Follow only
# RT_VERSION (16), ID 1, then the sole language entry.
function Read-VersionDirectory([IO.BinaryReader]$Reader, [long]$Base, [long]$End, [int]$Rva) {
    $offset = 0
    foreach ($level in 0..2) {
        $entry = $Base + $offset
        if ($entry + 16 -gt $End) { throw 'Invalid version directory offset.' }
        $Reader.BaseStream.Position = $entry + 12
        $named = $Reader.ReadUInt16()
        $count = $Reader.ReadUInt16()
        if ($entry + 16 + 8 * ($named + $count) -gt $End -or
            ($level -gt 0 -and ($named -or $count -ne 1))) {
            throw 'Invalid or ambiguous version directory.'
        }
        $Reader.BaseStream.Position += 8 * $named
        $target = $null
        for ($i = 0; $i -lt $count; $i++) {
            $id = $Reader.ReadUInt32()
            $pointer = $Reader.ReadUInt32()
            if ($level -eq 0 -and $id -ne 16) { continue }
            if ($null -ne $target -or ($level -eq 1 -and $id -ne 1) -or $id -gt 65535) {
                throw 'Unexpected version resource identifier.'
            }
            $target = $pointer
        }
        if ($null -eq $target -or [bool]($target -shr 31) -ne ($level -lt 2)) {
            throw 'Missing or invalid version resource.'
        }
        $offset = $target -band 0x7fffffff
    }
    if ($Base + $offset + 16 -gt $End) { throw 'Invalid version data entry.' }
    $Reader.BaseStream.Position = $Base + $offset
    # The leaf stores an RVA, unlike the directory offsets above.
    $start = $Base + $Reader.ReadUInt32() - $Rva
    $length = $Reader.ReadUInt32()
    if ($start -lt $Base -or $length -lt 92 -or $length -gt 65536 -or $start + $length -gt $End) {
        throw 'Invalid version resource bounds.'
    }
    $Reader.BaseStream.Position = $start
    $data = $Reader.ReadBytes($length)
    if ($data.Length -ne $length) { throw 'Truncated version resource.' }
    ConvertFrom-VersionData $data
}

# VERSIONINFO blocks use byte lengths, UTF-16 keys and DWORD alignment.
# Text value lengths count UTF-16 code units, binary lengths count bytes.
function Read-VersionBlock([byte[]]$Data, [int]$Start, [int]$Limit) {
    if ($Start + 8 -gt $Limit) { throw 'Truncated version block.' }
    $end = $Start + [BitConverter]::ToUInt16($Data, $Start)
    $size = [BitConverter]::ToUInt16($Data, $Start + 2)
    $type = [BitConverter]::ToUInt16($Data, $Start + 4)
    if ($end -gt $Limit -or $type -gt 1) { throw 'Invalid version block.' }
    $key = $Start + 6
    $cursor = $key
    while ($cursor + 2 -le $end -and [BitConverter]::ToUInt16($Data, $cursor)) { $cursor += 2 }
    if ($cursor -eq $key -or $cursor + 2 -gt $end) { throw 'Invalid version key.' }
    $value = ($cursor + 2 + 3) -band -4
    $bytes = [int]$size * (1 + $type)
    if ($value + $bytes -gt $end) { throw 'Version value exceeds its block.' }
    @{
        Key = [Text.Encoding]::Unicode.GetString($Data, $key, $cursor - $key)
        Type = $type
        Value = $value
        Bytes = $bytes
        Children = ($value + $bytes + 3) -band -4
        End = $end
    }
}

function Get-VersionChildren([byte[]]$Data, $Parent) {
    $cursor = $Parent.Children
    while ($cursor -lt $Parent.End) {
        $block = Read-VersionBlock $Data $cursor $Parent.End
        $block
        $cursor = ($block.End + 3) -band -4
    }
}

function ConvertFrom-VersionData([byte[]]$Data) {
    $root = Read-VersionBlock $Data 0 $Data.Length
    if ($root.Key -cne 'VS_VERSION_INFO' -or $root.Type -ne 0 -or $root.Bytes -ne 52 -or
        [BitConverter]::ToUInt32($Data, $root.Value) -ne 0xFEEF04BDL) {
        throw 'Invalid VS_FIXEDFILEINFO.'
    }
    # Each version is two little-endian DWORDs, major and build in the high words.
    $info = @{}
    $pos = $root.Value + 8
    foreach ($prefix in 'File', 'Product') {
        $info[$prefix + 'MajorPart'] = [BitConverter]::ToUInt16($Data, $pos + 2)
        $info[$prefix + 'MinorPart'] = [BitConverter]::ToUInt16($Data, $pos)
        $info[$prefix + 'BuildPart'] = [BitConverter]::ToUInt16($Data, $pos + 6)
        $info[$prefix + 'PrivatePart'] = [BitConverter]::ToUInt16($Data, $pos + 4)
        $pos += 8
    }
    $strings = @(Get-VersionChildren $Data $root | Where-Object { $_.Key -ceq 'StringFileInfo' })
    if ($strings.Count -ne 1 -or $strings[0].Bytes) { throw 'Expected one StringFileInfo block.' }
    $tables = @(Get-VersionChildren $Data $strings[0])
    if ($tables.Count -ne 1 -or $tables[0].Bytes -or $tables[0].Key -notmatch '^[0-9a-f]{8}$') {
        throw 'Expected one version string table.'
    }
    $required = 'ProductName', 'ProductVersion', 'FileVersion'
    $utf16 = [Text.UnicodeEncoding]::new($false, $false, $true)
    foreach ($block in Get-VersionChildren $Data $tables[0]) {
        if ($block.Key -cnotin $required) { continue }
        if ($info.ContainsKey($block.Key) -or $block.Type -ne 1 -or $block.Bytes -lt 2 -or
            [BitConverter]::ToUInt16($Data, $block.Value + $block.Bytes - 2) -ne 0) {
            throw "Invalid or duplicate version string $($block.Key)."
        }
        $text = $utf16.GetString($Data, $block.Value, $block.Bytes - 2)
        if ($text.Contains([char]0)) { throw 'Embedded null in version string.' }
        $info[$block.Key] = $text
    }
    foreach ($key in $required) {
        if (!$info.ContainsKey($key)) { throw "Missing version string $key." }
    }
    return $info
}

Export-ModuleMember -Function Read-VersionResource
