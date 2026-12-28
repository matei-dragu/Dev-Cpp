# Invoked only for Build-Delphi.ps1 -TestDiscovery in a fresh build directory.
param([Parameter(Mandatory)][string]$Executable, [Parameter(Mandatory)][string]$Work)

$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../DistributionYaml.psm1" -Scope Local
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$config = Read-DistributionYaml -Path "$repo/installer/toolchains.yaml" -Offline
$fixture = (New-Item -ItemType Directory -Path "$Work\test app").FullName
$links = @()
try {
    $expected = foreach ($id in $config.toolchains.Keys) {
        $spec = $config.toolchains[$id]
        if (!$spec.enabled) { continue }
        foreach ($package in $spec.packages) {
            $target = "$repo\build\toolchains\$id\$($spec.version)\$($package.host)"
            # Exercise single-root, split-host, versioned and legacy layouts.
            $location = switch ($id) {
                'tdm-gcc' { 'TDM-GCC-64' }
                'w64devkit' { "toolchains\$id" }
                'winlibs' { "toolchains\$id\$($package.host)" }
                default { "toolchains\$id\$($spec.version)\$($package.host)" }
            }
            $link = Join-Path $fixture $location
            $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $link))
            $links += New-Item -ItemType Junction -Path $link -Target $target
            foreach ($arch in $package.targets) {
                $bits = if ($arch -eq 'x86') { 32 } else { 64 }
                $label = if ($spec.name -like '*GCC') { $spec.name } else { "$($spec.name) GCC" }
                foreach ($mode in 'Release', 'Debug', 'Profiling') {
                    "$label $($spec.compilerVersion) $bits-bit $mode"
                }
            }
        }
    }
    $expected | Set-Content -LiteralPath "$fixture\expected.txt" -Encoding ascii
    $process = Start-Process -FilePath $Executable -WorkingDirectory $fixture -WindowStyle Hidden -PassThru
    try {
        if (!$process.WaitForExit(180000)) { throw 'Compiler discovery tests timed out.' }
        $result = Get-Content -LiteralPath "$fixture\result.txt" -Raw
        if ($process.ExitCode -or !$result.StartsWith('[OK]')) { throw $result }
        Write-Host $result
    } finally {
        if (!$process.HasExited) { $process.Kill($true); $process.WaitForExit() }
        $process.Dispose()
    }
} finally {
    # Delete only junctions created here. Never recurse into the compiler installations.
    foreach ($link in $links) { $link.Delete() }
}
