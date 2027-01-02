#requires -Version 7.0
# Called by Test-DelphiRelease.ps1 with its disposable source tree, inert PE
# headers, stub parser and fake AutoBuild. Never call the real Delphi builder.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$FixtureRoot,
    [Parameter(Mandatory)][string]$ApprovedCommit
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$scripts = "$FixtureRoot/scripts"
foreach ($file in 'Export-DelphiRelease.ps1','WindowsBuild.psm1','WinLibsArchive.psm1',
    'W64devkitArchive.psm1','ToolchainArchives.psm1','ToolchainMetadata.psm1') {
    Copy-Item -LiteralPath "$PSScriptRoot/../$file" -Destination $scripts
}
$entryPoint = "$scripts/Export-DelphiRelease.ps1"
$exports = "$FixtureRoot/build/delphi-exports"
$final = "$exports/$ApprovedCommit"
$name = "delphi-win32-$ApprovedCommit.zip"
$archive = "$final/$name"
$existing = "$FixtureRoot/build/delphi/Win32/Release/devcpp.exe"
$null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($existing))
[IO.File]::WriteAllText($existing, 'prior local output')

function Invoke-ExportFixtureGit {
    $global:LASTEXITCODE = 0
    if ($args[0] -cne '--no-optional-locks' -or $args[1] -cne '-C' -or $args[2] -cne $FixtureRoot) {
        throw 'Unexpected Git invocation.'
    }
    switch ($args[3..($args.Count - 1)] -join ' ') {
        'rev-parse --show-toplevel' {
            if ($case -eq 'nested') { return (Split-Path -Parent $FixtureRoot) }
            return $FixtureRoot.Replace('\','/')
        }
        'symbolic-ref --quiet HEAD' {
            if ($case -eq 'branch') { return 'refs/heads/topic' }
            return 'refs/heads/master'
        }
        'rev-parse --verify HEAD' {
            if ($case -eq 'wrong-head' -or ($case -eq 'switched' -and (Test-Path -LiteralPath $trace))) {
                return 'f' * 40
            }
            return $ApprovedCommit
        }
        'status --porcelain=v1 --untracked-files=all' {
            if ($case -eq 'dirty' -or ($case -eq 'changed' -and (Test-Path -LiteralPath $trace))) { ' M Source/main.pas' }
        }
        default { throw 'Unexpected Git command.' }
    }
}
Set-Alias -Name git -Value Invoke-ExportFixtureGit -Scope Local

function Test-Export([string]$Case, [string]$Failure, [string]$Calls = 'ready,parser,All', [switch]$CheckOnly) {
    $trace = "$FixtureRoot/export-$Case.log"
    Set-Content -LiteralPath "$FixtureRoot/case.txt" -Value "export-$Case"
    $prior = $env:DEVCPP_BUILD_SHA
    $message = ''
    $result = $null
    try { $result = & $entryPoint -ExpectedCommit $ApprovedCommit -CheckOnly:$CheckOnly 6>$null }
    catch { $message = $_.Exception.Message }
    $actual = if (Test-Path -LiteralPath $trace) { (Get-Content -LiteralPath $trace) -join ',' } else { '' }
    if ($actual -cne $Calls -or ($Failure -and !$message.Contains($Failure)) -or (!$Failure -and $message)) {
        throw "Unexpected export result for $Case ($actual). $message"
    }
    if (![object]::Equals($prior, $env:DEVCPP_BUILD_SHA) -or [IO.File]::ReadAllText($existing) -cne 'prior local output') {
        throw "Local state changed during $Case."
    }
    if (Test-Path -LiteralPath $exports) {
        $leftovers = @(Get-ChildItem -LiteralPath $exports -Force | Where-Object Name -CNE $ApprovedCommit)
        if ($leftovers.Count -or ($Failure -and !$CheckOnly -and $Case -ne 'collision' -and (Test-Path -LiteralPath $final))) {
            throw "Partial export left after $Case."
        }
    }
    if (!$Failure -and ($result.Commit -cne $ApprovedCommit -or $result.Version -cne '7.0.0-dev+g0123456' -or
        $result.Archive -cne [IO.Path]::GetFullPath($archive) -or $result.Sha256 -ne (Get-FileHash -LiteralPath $archive).Hash)) {
        throw "Incorrect export identity for $Case."
    }
}

function Set-FixtureChecksum {
    $hash = (Get-FileHash -LiteralPath $archive).Hash.ToLowerInvariant()
    "$hash  $name" | Set-Content -LiteralPath "$archive.sha256" -Encoding utf8
}

$oldActions, $oldSha = $env:GITHUB_ACTIONS, $env:DEVCPP_BUILD_SHA
try {
    Test-Export ci 'outside GitHub Actions' ''
    $env:GITHUB_ACTIONS = $null
    $env:DEVCPP_BUILD_SHA = 'prior shell value'
    Test-Export nested 'root of its Git checkout' ''
    Test-Export branch 'master branch' ''
    Test-Export wrong-head 'approved source commit' ''
    Test-Export dirty 'clean release checkout' ''
    Test-Export absent 'No Delphi export' '' -CheckOnly
    Test-Export not-ready 'readiness failed' 'ready'
    Test-Export compile 'release build failed'
    Test-Export switched 'approved source commit'
    Test-Export changed 'clean release checkout'
    Test-Export extra 'exactly six'
    Test-Export missing 'exactly six'
    Test-Export stale 'Stale Packman build'
    Test-Export version 'Wrong fixture version'
    Test-Export cpu 'Win32 x86 executable'
    Test-Export exe 'devcpp.exe has changed'
    Test-Export map 'Packman.map has changed'
    Test-Export success
    $before = (Get-FileHash -LiteralPath $archive).Hash
    Test-Export collision 'already exists' ''
    $env:DEVCPP_BUILD_SHA = $null
    Test-Export verify '' 'parser' -CheckOnly
    if ((Get-FileHash -LiteralPath $archive).Hash -cne $before -or
        @(Get-ChildItem -LiteralPath $final -Force).Count -ne 2) { throw 'Export replaced or unexpected output.' }
    $zip = [IO.Compression.ZipFile]::OpenRead($archive)
    try {
        $expected = foreach ($app in 'devcpp','Packman') {
            foreach ($ext in 'exe','map','build.json') { "$ApprovedCommit/$app.$ext" }
        }
        if (Compare-Object $expected $zip.Entries.FullName -CaseSensitive) { throw 'Unexpected transfer contents.' }
    } finally { $zip.Dispose() }
    Write-Host '[OK] One local Delphi build, six ZIP inputs, checkout gates, hash, collision and verification without rebuilding.'
    & "$PSScriptRoot/Test-DelphiTransfer.ps1" -FixtureRoot $FixtureRoot -ApprovedCommit $ApprovedCommit
    & "$PSScriptRoot/Test-HybridRelease.ps1" -FixtureRoot $FixtureRoot -ApprovedCommit $ApprovedCommit

    [IO.File]::WriteAllText("$archive.sha256", '')
    Test-Export empty-sidecar 'regular Delphi ZIP' 'parser' -CheckOnly
    'bad checksum' | Set-Content -LiteralPath "$archive.sha256"
    Test-Export checksum 'SHA-256 or filename mismatch' 'parser' -CheckOnly
    Set-FixtureChecksum
    $zip = [IO.Compression.ZipFile]::Open($archive, [IO.Compression.ZipArchiveMode]::Update)
    try {
        $entry = $zip.GetEntry("$ApprovedCommit/devcpp.exe")
        $stream = $entry.Open()
        try { $stream.Position = $stream.Length; $stream.WriteByte(0) } finally { $stream.Dispose() }
    } finally { $zip.Dispose() }
    Test-Export changed-zip 'SHA-256 or filename mismatch' 'parser' -CheckOnly
    Set-FixtureChecksum
    Test-Export changed-bytes 'devcpp.exe has changed' 'parser' -CheckOnly
    $zip = [IO.Compression.ZipFile]::Open($archive, [IO.Compression.ZipArchiveMode]::Update)
    try {
        $zip.GetEntry("$ApprovedCommit/Packman.map").Delete()
        $null = $zip.CreateEntry('../outside.map')
    } finally { $zip.Dispose() }
    Set-FixtureChecksum
    Test-Export unsafe 'Missing or empty Delphi ZIP entry' 'parser' -CheckOnly
    Write-Host '[OK] Damaged sidecar, changed ZIP, invalid receipt and unexpected archive paths rejected.'
} finally {
    $env:GITHUB_ACTIONS = $oldActions
    $env:DEVCPP_BUILD_SHA = $oldSha
}
