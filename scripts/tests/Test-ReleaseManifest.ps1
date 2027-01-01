#requires -Version 7.0
# Offline fixtures only. The files with installer names contain plain text.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$scripts = Split-Path -Parent $PSScriptRoot
. "$scripts/Import-BuildModules.ps1"
$commit = '0123456789abcdef0123456789abcdef01234567'
$artifactId = '12345678901'
$release = Get-ReleaseMetadata -Commit $commit
$kits = @(Get-InstallerOptions $release | Where-Object { $_.Format -eq 'nsis' -and $_.Status -eq 'Available' } |
    Sort-Object Variant)
$temp = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())
$name = 'DevCpp release ' + [guid]::NewGuid().ToString('N')
$root = (New-Item -ItemType Directory -Path (Join-Path $temp $name)).FullName

function Test-RejectedSet([string]$Case, [string]$ExpectedError, [scriptblock]$Change) {
    $sample = "$root/$Case"
    Copy-Item -LiteralPath $source -Destination $sample -Recurse
    $kit = "$sample/nsis-$artifactId-$($kits[0].Variant)"
    $file = "$kit/$($kits[0].FileName)"
    $options = $parameters.Clone()
    $options.ArtifactRoot = $sample
    $options.OutputDirectory = "$root/rejected"
    $options.SummaryPath = "$root/rejected.md"
    & $Change
    $message = ''
    try { & "$scripts/New-ReleaseManifest.ps1" @options }
    catch { $message = $_.Exception.Message }
    if (!$message.Contains($ExpectedError) -or (Test-Path -LiteralPath $options.OutputDirectory) -or
        (Test-Path -LiteralPath $options.SummaryPath)) {
        throw "Unexpected result for $Case. Expected '$ExpectedError'. $message"
    }
}

try {
    $source = "$root/samples"
    $parameters = @{
        Commit = $commit
        DelphiArtifactId = $artifactId
        ArtifactRoot = $source
        OutputDirectory = "$root/report"
        SummaryPath = "$root/summary.md"
    }
    # Create in reverse order. Both Windows and Unix checksum line endings are valid.
    $expected = @{}
    for ($i = $kits.Count - 1; $i -ge 0; $i--) {
        $kit = $kits[$i]
        $folder = "$source/nsis-$artifactId-$($kit.Variant)"
        $null = [IO.Directory]::CreateDirectory($folder)
        $file = "$folder/$($kit.FileName)"
        [IO.File]::WriteAllText($file, "text sample for $($kit.Variant)")
        $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
        $expected[$kit.Variant] = @{ hash = $hash; bytes = (Get-Item -LiteralPath $file).Length }
        $eol = if ($i % 2) { "`r`n" } else { "`n" }
        [IO.File]::WriteAllText("$file.sha256", "$hash  $($kit.FileName)$eol")
    }
    & "$scripts/New-ReleaseManifest.ps1" @parameters
    $json = [IO.File]::ReadAllText("$root/report/release-manifest.json")
    $manifest = $json | ConvertFrom-Json
    $summary = [IO.File]::ReadAllText($parameters.SummaryPath)
    if ($manifest.schemaVersion -ne 1 -or $manifest.commit -cne $commit -or
        $manifest.delphiArtifactId -cne $artifactId -or $manifest.product -cne $release.Name -or
        $manifest.version -cne $release.Version -or $manifest.packmanVersion -cne $release.PackmanVersion -or
        $manifest.installers.Count -ne 6 -or !$summary.Contains($commit) -or !$summary.Contains($release.Version) -or
        !$summary.Contains($release.PackmanVersion) -or $summary.Contains($root) -or $json.Contains($name)) {
        throw 'Incorrect release identity, installer count or summary.'
    }
    $lines = for ($i = 0; $i -lt $kits.Count; $i++) {
        $kit = $kits[$i]
        $item = $manifest.installers[$i]
        $sample = $expected[$kit.Variant]
        $row = '| `{0}` | {1} | `{2}` |' -f $kit.FileName, $sample.bytes, $sample.hash
        if ($item.variant -cne $kit.Variant -or $item.artifact -cne "nsis-$artifactId-$($kit.Variant)" -or
            $item.fileName -cne $kit.FileName -or $item.bytes -ne $sample.bytes -or
            $item.sha256 -cne $sample.hash -or !$summary.Contains($row)) {
            throw "Invalid manifest entry or summary for $($kit.Variant)."
        }
        "$($sample.hash)  $($kit.FileName)"
    }
    if ([IO.File]::ReadAllText("$root/report/SHA256SUMS.txt") -cne (($lines -join "`n") + "`n")) {
        throw 'Expected one ordered checksum per installer.'
    }

    Test-RejectedSet 'commit' 'full release commit' { $options.Commit = '0123456' }
    Test-RejectedSet 'other-build' 'Unexpected release entry' { $options.DelphiArtifactId = '999' }
    Test-RejectedSet 'missing-kit' 'Missing release entry' { $options.ArtifactRoot = [IO.Directory]::CreateDirectory("$root/empty-set").FullName }
    Test-RejectedSet 'extra-kit' 'Unexpected release entry' { $null = [IO.Directory]::CreateDirectory("$sample/extra") }
    Test-RejectedSet 'missing-setup' 'Missing release entry' { Move-Item -LiteralPath $file -Destination "$root/withheld.exe" }
    Test-RejectedSet 'wrong-setup' 'Unexpected release entry' { Rename-Item -LiteralPath $file -NewName 'incorrect.exe' }
    Test-RejectedSet 'missing-checksum' 'Missing release entry' { Move-Item -LiteralPath "$file.sha256" -Destination "$root/withheld.sha256" }
    Test-RejectedSet 'extra-file' 'Unexpected release entry' { Set-Content -LiteralPath "$kit/.extra" -Value 'hidden' }
    Test-RejectedSet 'empty' 'Empty installer' { [IO.File]::WriteAllText($file, '') }
    Test-RejectedSet 'corrupt' 'Invalid SHA-256 record' { Add-Content -LiteralPath $file -Value 'corrupt' }
    Test-RejectedSet 'extra-line' 'Invalid SHA-256 record' { Add-Content -LiteralPath "$file.sha256" -Value $lines[1] }
    Test-RejectedSet 'wrong-name' 'Invalid SHA-256 record' {
        Set-Content -LiteralPath "$file.sha256" -Value "$($expected[$kits[0].Variant].hash)  ../other.exe"
    }
    Test-RejectedSet 'duplicate' 'Duplicate installer contents' {
        $other = $kits[1]
        Copy-Item -LiteralPath "$sample/nsis-$artifactId-$($other.Variant)/$($other.FileName)" -Destination $file -Force
        Set-Content -LiteralPath "$file.sha256" -Value "$($expected[$other.Variant].hash)  $($kits[0].FileName)"
    }
    Write-Host '[OK] Manifest, checksums, summary and rejection of incomplete, mixed, unexpected, duplicate or altered kits.'
    & "$PSScriptRoot/Test-DraftRelease.ps1" -FixtureRoot $root
} finally {
    $folder = Get-Item -LiteralPath $root
    if ($folder.Parent.FullName -ne $temp -or $folder.Name -cne $name -or $folder.LinkType) {
        throw "Unexpected fixture directory $root."
    }
    Remove-Item -LiteralPath $folder.FullName -Recurse -Force
}
