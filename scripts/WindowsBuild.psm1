#requires -Version 7.0
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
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

function Get-InstallerLayout {
    [pscustomobject]@{
        Script = 'devcppnocompilerNoFonts.nsi'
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
    Copy-Item -LiteralPath "$repo\installer\Uninstall.nsh" -Destination "$Stage\installer"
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

function Invoke-InstallerCompiler([string]$Stage, [string]$ScriptName, [string]$Compiler) {
    & $Compiler /V2 (Join-Path $Stage $ScriptName) | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "NSIS compilation failed with exit code $LASTEXITCODE." }
    $packages = @(Get-ChildItem -LiteralPath $Stage -File -Filter '*_Setup.exe')
    if ($packages.Count -ne 1 -or !$packages[0].Length) { throw 'Expected one non-empty installer.' }
    return $packages[0].FullName
}

Export-ModuleMember -Function Remove-BuildStage, Get-InstallerLayout, Copy-InstallerInputs, Get-InstallerPayload, Invoke-InstallerCompiler
