#requires -Version 5.1
# Shared by the cross-platform archive installer and the release metadata reader.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/DistributionYaml.psm1" -Scope Local
Import-Module "$PSScriptRoot/ToolchainArchives.psm1" -Scope Local

function Resolve-CompilerTools($Families, $Spec, [string]$Id) {
    if ($Spec.compiler -isnot [string] -or $Spec.compiler -cnotin $Families.Keys) {
        throw "Unknown compiler family for '$Id'."
    }
    $family = $Families[$Spec.compiler]
    $tools = @{}
    $maps = @($family.tools)
    if ($Spec.Contains('tools')) { $maps += $Spec.tools }
    $suffix = if ($Spec.hostOS -ceq 'windows') { '.exe' } else { '' }
    foreach ($map in $maps) {
        if ($map -isnot [Collections.IDictionary]) { throw "Invalid tools for '$Id'." }
        foreach ($role in $map.Keys) {
            $name = $map[$role]
            if ($role -cnotin 'c','cpp','preprocessor','debugger','resourceCompiler','buildTool','profiler','objectInspector' -or
                $name -isnot [string] -or $name -cnotmatch '\A[a-zA-Z0-9][a-zA-Z0-9_+.-]*\z') {
                throw "Invalid tool '$role' for '$Id'."
            }
            $tools[$role] = "bin/$name$suffix"
        }
    }
    foreach ($role in 'c','cpp','preprocessor') {
        if (!$tools[$role]) { throw "Missing tool '$role' for '$Id'." }
    }
    return $tools
}

function Resolve-ToolchainPackages($Spec, [string]$Id) {
    # A runtimes map keeps paths runtime-qualified even when only one CRT ships.
    $split = $Spec.Contains('runtimes')
    if ($split) {
        if ($Spec.Contains('packages') -or $Spec.Contains('runtime') -or
            $Spec.runtimes -isnot [Collections.IDictionary] -or $Spec.runtimes.Count -eq 0 -or
            !$Spec.Contains('defaultRuntime') -or $Spec.defaultRuntime -isnot [string] -or
            $Spec.defaultRuntime -cnotin $Spec.runtimes.Keys) {
            throw "Invalid runtime selection for '$Id'."
        }
        $runtimes = @($Spec.runtimes.Keys | Sort-Object)
    } else {
        if ($Spec.Contains('defaultRuntime')) { throw "Unexpected default runtime for '$Id'." }
        # Compiler families without a Windows CRT can omit runtime.
        $runtimes = @($Spec['runtime'])
    }

    $expectedTargets = $null
    foreach ($runtime in $runtimes) {
        if (($split -or $Spec.Contains('runtime')) -and
            ($runtime -isnot [string] -or $runtime -cnotin 'ucrt','msvcrt')) {
            throw "Invalid runtime for '$Id'."
        }
        $group = if ($split) { $Spec.runtimes[$runtime] } else { $Spec }
        if ($group -isnot [Collections.IDictionary] -or !$group.Contains('packages') -or
            $group.packages -isnot [Collections.IList] -or !$group.packages.Count) {
            throw "Missing packages for '$Id' runtime '$runtime'."
        }
        Assert-ToolchainPackages $Spec $Id $group.packages
        if ($split) {
            $targets = @($group.packages | ForEach-Object {
                "$($_.host):$(($_.targets | Sort-Object) -join ',')"
            } | Sort-Object)
            if ($expectedTargets -and (Compare-Object $expectedTargets $targets)) {
                throw "Inconsistent runtime architectures for '$Id'."
            }
            $expectedTargets = $targets
        }
        foreach ($pkg in $group.packages) {
            $pkg['runtime'] = $runtime
            $pkg['localDirectory'] = $pkg.host
            $pkg['installDirectory'] = "toolchains/$Id"
            if ($split) {
                $pkg['localDirectory'] = "$runtime/$($pkg.host)"
                $pkg['installDirectory'] += "/$runtime"
            }
            if ($group.packages.Count -gt 1) { $pkg['installDirectory'] += "/$($pkg.host)" }
            $pkg
        }
    }
}

function Assert-ToolchainPackages($Spec, [string]$Id, $Packages) {
    $architectures = 'x86','x64','arm64'
    $hosts = @()
    foreach ($pkg in $Packages) {
        if ($pkg -isnot [Collections.IDictionary] -or $pkg.host -isnot [string] -or
            $pkg.host -cnotin $architectures -or $pkg.host -in $hosts -or
            $pkg.format -cnotin 'zip','7z','7z-sfx','nsis-tar' -or
            $pkg.root -isnot [string] -or ($pkg.format -ne 'nsis-tar' -and
            $pkg.root -cnotmatch '\A[a-zA-Z0-9][a-zA-Z0-9._-]*\z')) {
            throw "Invalid or duplicate package for '$Id'."
        }
        $hosts += $pkg.host
        # A single compiler host can build multiple targets. For example,
        # TDM-GCC uses a 32-bit compiler to produce both x86 and x64 programs.
        if ($pkg.targets -isnot [Collections.IList] -or !$pkg.targets.Count -or
            (!$Spec.multilib -and $pkg.targets.Count -gt 1) -or
            @($pkg.targets | Sort-Object -Unique).Count -ne $pkg.targets.Count) {
            throw "Invalid target mapping for '$Id' on $($pkg.host)."
        }
        foreach ($target in $pkg.targets) {
            if ($target -isnot [string] -or $target -cnotin $architectures) {
                throw "Invalid target '$target' for '$Id'."
            }
        }
        if ($pkg.url -isnot [string] -or $pkg.sha256 -isnot [string]) { throw "Invalid asset for '$Id'." }
        Assert-ReleaseAsset $pkg
        if ($pkg.Contains('componentHashes')) {
            foreach ($hash in $pkg.componentHashes.Values) {
                if ($hash -isnot [string] -or $hash -notmatch '\A[0-9a-f]{64}\z') {
                    throw "Invalid component checksum for '$Id'."
                }
            }
        }
        if ($pkg.requiredFiles -isnot [Collections.IList]) { throw "Invalid requiredFiles for '$Id'." }
        foreach ($file in $pkg.requiredFiles) {
            if ($file -isnot [string] -or $file -notmatch '\A[a-z0-9_+.-]+(/[a-z0-9_+.-]+)*\z' -or
                $file -match '(^|/)\.\.?(/|$)') {
                throw "Invalid required file '$file' for '$Id'."
            }
        }
    }
}

function Get-ToolchainMetadata {
    [CmdletBinding()]
    param(
        [string]$Path = "$PSScriptRoot/../installer/toolchains.yaml",
        [switch]$Offline
    )
    $config = Read-DistributionYaml -Path $Path -Offline:$Offline
    if ($config.schemaVersion -isnot [int] -or $config.schemaVersion -ne 3 -or
        $config.compilerFamilies -isnot [Collections.IDictionary] -or
        $config.toolchains -isnot [Collections.IDictionary] -or !$config.toolchains.Count) {
        throw "Invalid or unsupported toolchain metadata in $Path."
    }
    foreach ($id in $config.toolchains.Keys) {
        $spec = $config.toolchains[$id]
        if ($id -isnot [string] -or $id -cnotmatch '\A[a-z0-9]+(-[a-z0-9]+)*\z' -or
            $spec -isnot [Collections.IDictionary] -or $spec.enabled -isnot [bool] -or
            $spec.name -isnot [string] -or !$spec.name -or $spec.multilib -isnot [bool] -or
            $spec.version -isnot [string] -or $spec.version -cnotmatch '\A[0-9][a-zA-Z0-9._-]*\z' -or
            $spec.compilerVersion -isnot [string] -or $spec.compilerVersion -cnotmatch '\A[0-9]+(\.[0-9]+){1,3}\z' -or
            $spec.hostOS -isnot [string] -or $spec.hostOS -cnotin 'windows','linux','macos' -or
            $spec.targetOS -isnot [string] -or $spec.targetOS -cnotin 'windows','linux','macos') {
            throw "Invalid toolchain definition for '$id'."
        }
        $spec['tools'] = Resolve-CompilerTools $config.compilerFamilies $spec $id
        $spec['packages'] = @(Resolve-ToolchainPackages $spec $id)
    }
    return $config
}

Export-ModuleMember -Function Get-ToolchainMetadata
