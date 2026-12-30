# Invoked only for Build-Delphi.ps1 -TestDiscovery in a fresh build directory.
param([Parameter(Mandatory)][string]$Executable, [Parameter(Mandatory)][string]$Work)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../ToolchainMetadata.psm1" -Scope Local
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$config = Get-ToolchainMetadata -Offline
$fixture = (New-Item -ItemType Directory -Path "$Work\test app").FullName
$links = @()
try {
    $expected = foreach ($id in $config.toolchains.Keys) {
        $spec = $config.toolchains[$id]
        if (!$spec.enabled) { continue }
        $installed = "$repo\build\toolchains\$id\$($spec.version)"
        # Exercise staged, versioned and legacy layouts in a path with spaces.
        $base = "toolchains\$id"
        if ($id -eq 'mingw-builds') { $base += "\$($spec.version)" }
        if ($spec.Contains('runtimes')) {
            $null = [IO.Directory]::CreateDirectory("$fixture\$base")
            Copy-Item -LiteralPath "$installed\default-runtime.txt" -Destination "$fixture\$base"
        }
        foreach ($package in $spec.packages) {
            $target = Join-Path $installed $package.localDirectory
            $location = switch ($id) {
                'tdm-gcc' { 'TDM-GCC-64' }
                'mingw-builds' { Join-Path $base $package.localDirectory }
                default { $package.installDirectory }
            }
            $link = Join-Path $fixture $location
            $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $link))
            $links += New-Item -ItemType Junction -Path $link -Target $target
            foreach ($arch in $package.targets) {
                $bits = if ($arch -eq 'x86') { 32 } else { 64 }
                $label = if ($spec.name -like '*GCC') { $spec.name } else { "$($spec.name) GCC" }
                if ($spec.Contains('runtimes')) { $label += ' ' + $package.runtime.ToUpperInvariant() }
                foreach ($mode in 'Release', 'Debug', 'Profiling') {
                    "$label $($spec.compilerVersion) $bits-bit $mode"
                }
            }
        }
    }
    $expected | Set-Content -LiteralPath "$fixture\expected.txt" -Encoding ascii
    $fonts = New-Item -ItemType Directory -Path (Join-Path (Split-Path -Parent $Executable) 'TestFonts')
    Copy-Item -LiteralPath "$repo\Fonts\Heebo-Regular.ttf","$repo\Fonts\SourceCodePro-Regular.ttf" -Destination $fonts.FullName
    $process = Start-Process -FilePath $Executable -WorkingDirectory $fixture -WindowStyle Hidden -PassThru
    try {
        if (!$process.WaitForExit(180000)) { throw 'Compiler discovery tests timed out.' }
        $result = Get-Content -LiteralPath "$fixture\result.txt" -Raw
        if ($process.ExitCode -or !$result.StartsWith('[OK]')) { throw $result }
        Write-Host $result
        Write-Host '[OK] Portable paths, file arguments, console pause, exit status, launch failure and Stop.'
        Write-Host '[OK] IDE font enumeration, missing fonts and repeated private registration.'
    } finally {
        if (!$process.HasExited) { $process.Kill($true); $process.WaitForExit() }
        $process.Dispose()
    }
} finally {
    # Delete only junctions created here. Never recurse into the compiler installations.
    foreach ($link in $links) { $link.Delete() }
}
