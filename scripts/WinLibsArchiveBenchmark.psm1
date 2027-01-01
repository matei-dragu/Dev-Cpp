#requires -Version 7.0
# Disposable packaging experiment. No setup integration in the benchmark.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/ArchiveBenchmark.psm1" -Scope Local
Import-Module "$PSScriptRoot/WinLibsArchive.psm1" -Scope Local
Import-Module "$PSScriptRoot/WinLibsPackaging.psm1" -Scope Local

function Get-WinLibsArchiveTrials([ValidateSet(1,3)][int]$Rounds) {
    Get-ArchiveBenchmarkTrials $Rounds WinLibs
}

function New-WinLibsArchiveProbe([string]$Stage, $Manifest, $Packages, [string]$Cache) {
    $group = Get-WinLibsProbeInclude $Stage $Manifest
    $archive = New-WinLibsArchiveInputs (Join-Path $Stage 'WinLibsProbe') $Manifest $Packages $Cache

    # Change only the generated file groups in the disposable include. The
    # application, fonts, index, scanner and uninstall list keep release zlib.
    $commands = [string[]]@(
        '  SetOutPath "$INSTDIR\WinLibsProbe"'
        '  SetCompress off'
        '  File "WinLibsProbe\x86.zip"'
        '  File "WinLibsProbe\x64.zip"'
        '  SetCompress auto'
        '  File "WinLibsProbe\copies.tsv"'
        foreach ($extra in $archive.Extras.Values) {
            $relative = $extra.Replace('/', '\')
            '  SetOutPath "$INSTDIR\' + $relative.Substring(0, $relative.LastIndexOf('\')) + '"'
            '  File "${DEVCPP_PAYLOAD}\' + $relative + '"'
        }
    )
    $group.Lines.RemoveRange($group.Start, $group.End - $group.Start)
    $group.Lines.InsertRange($group.Start, $commands)
    [IO.File]::WriteAllLines($group.Path, $group.Lines, [Text.Encoding]::UTF8)
    return $archive
}

function Expand-WinLibsArchiveProbe([string]$Root, $Probe) {
    Expand-WinLibsArchiveInputs $Root (Join-Path $Root 'WinLibsProbe') $Probe
}

function Format-WinLibsArchiveReport([object[]]$Samples, [ValidateSet(1,3)][int]$Rounds) {
    Format-ArchiveBenchmarkReport $Samples $Rounds WinLibs
}

Export-ModuleMember -Function Get-WinLibsArchiveTrials, New-WinLibsArchiveProbe, Expand-WinLibsArchiveProbe, Format-WinLibsArchiveReport
