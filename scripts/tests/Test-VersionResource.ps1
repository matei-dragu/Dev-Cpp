#requires -Version 7.0
# In-memory resource records only. Use the running PowerShell assembly for PE header coverage.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$resourceModule = Import-Module "$PSScriptRoot/../VersionResource.psm1" -Scope Local -PassThru
$metadataModule = Import-Module "$PSScriptRoot/../ReleaseMetadata.psm1" -Scope Local -PassThru

function Assert-ResourceError([scriptblock]$Action, [string]$Reason) {
    try { & $Action }
    catch {
        if (!$_.Exception.Message.Contains($Reason)) { throw }
        return
    }
    throw "Expected failure containing '$Reason'."
}

$file = Get-Item -LiteralPath ([psobject].Assembly.Location)
$reference = $file.VersionInfo
$actual = Read-VersionResource $file.FullName
foreach ($field in 'FileMajorPart','FileMinorPart','FileBuildPart','FilePrivatePart',
    'ProductMajorPart','ProductMinorPart','ProductBuildPart','ProductPrivatePart',
    'ProductName','FileVersion','ProductVersion') {
    if ($actual[$field] -cne $reference.$field) { throw "Resource reader disagrees on $field." }
}
$wrong = @{ Name = 'Wrong name'; FileVersion = $reference.FileVersion; Version = $reference.ProductVersion }
Assert-ResourceError { Measure-ReleaseBinaryVersion $file $wrong -Reader Resource } 'Expected Wrong name'

function New-VersionBlock([string]$Key, [byte[]]$Value = @(), [byte[]]$Children = @(), [switch]$Text) {
    $keyBytes = [Text.Encoding]::Unicode.GetBytes("$Key`0")
    $start = (6 + $keyBytes.Length + 3) -band -4
    $length = $start + $Value.Length
    if ($Children.Length) { $length = ($length + 3) -band -4 }
    $block = [byte[]]::new($length + $Children.Length)
    $size = if ($Text) { $Value.Length / 2 } else { $Value.Length }
    [BitConverter]::GetBytes([uint16]$block.Length).CopyTo($block, 0)
    [BitConverter]::GetBytes([uint16]$size).CopyTo($block, 2)
    $block[4] = [byte]$Text.IsPresent
    $keyBytes.CopyTo($block, 6)
    $Value.CopyTo($block, $start)
    $Children.CopyTo($block, $length)
    return ,$block
}

function New-VersionFixture([string[]]$Fields) {
    $fixed = [byte[]]::new(52)
    [BitConverter]::GetBytes(0xFEEF04BDu).CopyTo($fixed, 0)
    foreach ($pos in 8,16) {
        [BitConverter]::GetBytes(0x00010002u).CopyTo($fixed, $pos)
        [BitConverter]::GetBytes(0x0003FFFFu).CopyTo($fixed, $pos + 4)
    }
    $values = @{ ProductName = 'Dev-C++ Ω'; FileVersion = '1.2.3.65535'; ProductVersion = '1.2.3-dev' }
    $entries = [Collections.Generic.List[byte]]::new()
    foreach ($field in $Fields) {
        while ($entries.Count % 4) { $entries.Add(0) }
        $text = [Text.Encoding]::Unicode.GetBytes($values[$field] + "`0")
        $entries.AddRange((New-VersionBlock $field $text -Text))
    }
    $table = New-VersionBlock '040904b0' -Children $entries.ToArray()
    $strings = New-VersionBlock 'StringFileInfo' -Children $table
    $data = New-VersionBlock 'VS_VERSION_INFO' $fixed $strings
    # Three directories with one entry each, followed by a data entry and the version block.
    $bytes = [byte[]]::new(88 + $data.Length)
    $bytes[14] = $bytes[38] = $bytes[62] = 1
    $bytes[16] = 16
    $bytes[40] = 1
    $bytes[64] = 9
    $bytes[65] = 4
    $bytes[20] = 24
    $bytes[44] = 48
    $bytes[23] = $bytes[47] = 128
    $bytes[68] = 72
    [BitConverter]::GetBytes(4096 + 88).CopyTo($bytes, 72)
    [BitConverter]::GetBytes($data.Length).CopyTo($bytes, 76)
    $data.CopyTo($bytes, 88)
    return ,$bytes
}

function Read-Fixture([byte[]]$Bytes) {
    $reader = [IO.BinaryReader]::new([IO.MemoryStream]::new($Bytes, $false))
    try { & $resourceModule { param($inputReader) Read-VersionDirectory $inputReader 0 $inputReader.BaseStream.Length 4096 } $reader }
    finally { $reader.Dispose() }
}

$fields = 'ProductName','ProductVersion','FileVersion'
$fixture = New-VersionFixture $fields
$validate = { param($info) Assert-ReleaseVersionInfo $info 'fixture' 'Dev-C++ Ω' '1.2.3.65535' '1.2.3-dev' }
& $metadataModule $validate (Read-Fixture $fixture)
foreach ($pos in 136,144) {
    $bad = $fixture.Clone()
    $bad[$pos]++ # change only the numeric file or product version
    Assert-ResourceError { & $metadataModule $validate (Read-Fixture $bad) } 'Expected Dev-C++'
}
Assert-ResourceError { Read-Fixture (New-VersionFixture $fields[0,1]) } 'Missing version string FileVersion'
Assert-ResourceError { Read-Fixture (New-VersionFixture ($fields + 'ProductName')) } 'duplicate version string'
foreach ($case in @(
    @(16, 0, 'invalid version resource'),
    @(23, 0, 'invalid version resource'),
    @(62, 2, 'ambiguous version directory'),
    @(75, 1, 'Invalid version resource bounds'),
    @(79, 1, 'Invalid version resource bounds'),
    @(89, 255, 'Invalid version block'),
    @(128, 0, 'Invalid VS_FIXEDFILEINFO'),
    @(180, 0, 'Invalid version key'),
    @(($fixture.Length - 1), 1, 'Invalid or duplicate version string')
)) {
    $bad = $fixture.Clone()
    $bad[$case[0]] = $case[1]
    Assert-ResourceError { Read-Fixture $bad } $case[2]
}
Write-Host '[OK] PE version fields match PowerShell. Invalid resources, strings and numeric mismatches rejected.'
