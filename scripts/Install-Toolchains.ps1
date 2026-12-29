#requires -Version 5.1
<#
.SYNOPSIS
Install versioned compiler distributions under build/toolchains without running them.
.EXAMPLE
.\scripts\Install-Toolchains.ps1 -Toolchain w64devkit,winlibs
.EXAMPLE
.\scripts\Install-Toolchains.ps1 -All -Offline
.EXAMPLE
.\scripts\Install-Toolchains.ps1 -All -CheckOnly
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName='List')]
param(
    [Parameter(ParameterSetName='List')][switch]$List,
    [Parameter(Mandatory, ParameterSetName='Selected')][string[]]$Toolchain,
    [Parameter(Mandatory, ParameterSetName='All')][switch]$All,
    [Parameter(ParameterSetName='Selected')][Parameter(ParameterSetName='All')][switch]$CheckOnly,
    [Parameter(ParameterSetName='Selected')][Parameter(ParameterSetName='All')][switch]$Force,
    [switch]$Offline
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$build = Join-Path $repo 'build'
$downloads = Join-Path $build 'downloads'
$installs = Join-Path $build 'toolchains'
$receiptName = '.devcpp-install.json'
$work = $null
$reader = $null

function Get-FileInventory($Spec, [string]$Directory) {
    $files = @{}
    foreach ($pkg in $Spec.packages) {
        foreach ($path in (@($Spec.tools.Values) + $pkg.requiredFiles | Sort-Object -Unique)) {
            $relative = "$($pkg.localDirectory)/$path"
            $file = Join-Path $Directory $relative
            if (!(Test-Path -LiteralPath $file -PathType Leaf) -or (Get-Item -LiteralPath $file).Length -eq 0) {
                throw "Missing or empty $relative."
            }
            $files[$relative] = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
        }
    }
    return $files
}

function Get-InstallProblem($Spec, [string]$Directory) {
    if (!(Test-Path -LiteralPath $Directory -PathType Container)) { return 'Missing installation.' }
    try {
        $receipt = Get-Content -LiteralPath (Join-Path $Directory $receiptName) -Raw | ConvertFrom-Json
        if (@($receipt.archives.PSObject.Properties).Count -ne $Spec.packages.Count) {
            return 'Package set changed. Run Install-Toolchains.ps1 again without -CheckOnly.'
        }
        if ($Spec.Contains('runtimes')) {
            $marker = Join-Path $Directory 'default-runtime.txt'
            if (![IO.File]::Exists($marker) -or [IO.File]::ReadAllText($marker) -cne $Spec.defaultRuntime) {
                return 'Missing or changed runtime layout. Run Install-Toolchains.ps1 again without -CheckOnly.'
            }
        }
        foreach ($pkg in $Spec.packages) {
            if ($receipt.archives.($pkg.localDirectory) -ne $pkg.sha256) { return "Changed archive for $($pkg.localDirectory)." }
        }
        $files = Get-FileInventory $Spec $Directory
        foreach ($path in $files.Keys) {
            if (!$receipt.files.PSObject.Properties[$path] -or $receipt.files.$path -ne $files[$path]) {
                return "Missing or changed installation record for $path. Reinstall this distribution."
            }
        }
    } catch {
        return $_.Exception.Message
    }
}

function Move-ToolchainDirectory([string]$Source, [string]$Destination) {
    $sourcePath = (Resolve-Path -LiteralPath $Source).ProviderPath
    $destPath = [IO.Path]::GetFullPath($Destination)
    $prefix = $installs + [IO.Path]::DirectorySeparatorChar
    if (!$sourcePath.StartsWith($prefix, [StringComparison]::Ordinal) -or
        !$destPath.StartsWith($prefix, [StringComparison]::Ordinal)) {
        throw "Unexpected toolchain move from $sourcePath to $destPath."
    }
    # Windows scanners can briefly hold a newly extracted directory open.
    for ($attempt = 0; ; $attempt++) {
        try {
            [IO.Directory]::Move($sourcePath, $destPath)
            return
        } catch [IO.IOException], [UnauthorizedAccessException] {
            $code = $_.Exception.GetBaseException().HResult -band 0xffff
            if ($env:OS -ne 'Windows_NT' -or $code -notin 5, 32, 33 -or $attempt -ge 20) { throw }
            if (!$attempt) { Write-Host "  Retrying move of $sourcePath (Windows error $code)" }
            Start-Sleep -Milliseconds 250
        }
    }
}

function Install-Distribution([string]$Id, $Spec, [string]$Destination) {
    $candidate = Join-Path $work "$Id-new"
    $previous = Join-Path $work "$Id-old"
    $cache = Join-Path $downloads $Id
    $archives = @{}
    [IO.Directory]::CreateDirectory($candidate) | Out-Null
    foreach ($pkg in $Spec.packages) {
        $archive = Get-ReleaseArchive $pkg $cache -Offline:$Offline
        $stage = Join-Path $work "$Id-$($pkg.runtime)-$($pkg.host)"
        Write-Host "  Extracting $Id $($pkg.localDirectory) for $($pkg.targets -join ', ')"
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $payload = Expand-ToolchainArchive $reader $archive $pkg $stage
        $target = Join-Path $candidate $pkg.localDirectory
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $target))
        Move-ToolchainDirectory $payload $target
        Write-Host ('  [OK] Extracted {0} in {1:N1}s' -f (Split-Path -Leaf $archive), $timer.Elapsed.TotalSeconds)
        $archives[$pkg.localDirectory] = $pkg.sha256
    }
    if ($Spec.Contains('runtimes')) {
        [IO.File]::WriteAllText((Join-Path $candidate 'default-runtime.txt'), $Spec.defaultRuntime)
    }

    # Check both architectures before replacing any part of the current version.
    $receipt = @{ archives = $archives; files = Get-FileInventory $Spec $candidate }
    $receipt | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $candidate $receiptName) -Encoding UTF8
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Destination)) | Out-Null
    if (Test-Path -LiteralPath $Destination) {
        if (!(Test-Path -LiteralPath (Join-Path $Destination $receiptName) -PathType Leaf)) {
            throw "Refusing to replace an unmanaged directory at $Destination."
        }
        Move-ToolchainDirectory $Destination $previous
    }
    try {
        Move-ToolchainDirectory $candidate $Destination
    } catch {
        if (Test-Path -LiteralPath $previous) {
            Move-ToolchainDirectory $previous $Destination
        }
        throw
    }
    if (Test-Path -LiteralPath $previous) {
        Move-ToolchainDirectory $previous (Join-Path $work "$Id-replaced")
    }
}

$failed = 0
try {
    if ($Force -and $CheckOnly) { throw '-Force cannot be used with -CheckOnly.' }
    Import-Module (Join-Path $PSScriptRoot 'ToolchainMetadata.psm1') -Scope Local -Force
    Import-Module (Join-Path $PSScriptRoot 'ToolchainArchives.psm1') -Scope Local
    $manifest = Join-Path $repo 'installer/toolchains.yaml'
    # The YAML parser defines module-local aliases. Keep these out of the
    # preview and never bootstrap a missing module during a dry run.
    $preview = $WhatIfPreference
    try {
        $WhatIfPreference = $false
        $config = Get-ToolchainMetadata -Path $manifest -Offline:($Offline -or $CheckOnly -or $preview)
    } finally {
        $WhatIfPreference = $preview
    }
    $specs = $config.toolchains
    $names = @($specs.Keys | Sort-Object)

    if ($PSCmdlet.ParameterSetName -eq 'List') {
        foreach ($id in $names) {
            $spec = $specs[$id]
            $targets = ($spec.packages.targets | Sort-Object -Unique) -join ','
            $runtimes = ($spec.packages.runtime | Sort-Object -Unique) -join ','
            $state = if ($spec.enabled) { 'enabled' } else { 'disabled' }
            Write-Host "$id $($spec.version)  $($spec.compiler) $($spec.compilerVersion)  $($spec.targetOS) $targets  $runtimes  $state"
        }
        Write-Host 'Select -Toolchain <name>[,<name>] or -All. Add -CheckOnly, -Offline, -Force or -WhatIf.'
        exit 0
    }

    $enabled = @($names | Where-Object { $specs[$_].enabled })
    if ($Toolchain) { $Toolchain = $Toolchain -split ',' }
    foreach ($requested in $Toolchain) {
        if ($requested -notin $enabled) { throw "Unknown or disabled toolchain '$requested'. Use -List." }
    }
    $selected = @($enabled | Where-Object { $All -or $_ -in $Toolchain })
    if (!$selected.Count) { throw 'No toolchains selected.' }

    foreach ($id in $selected) {
        $spec = $specs[$id]
        $dest = Join-Path $installs "$id/$($spec.version)"
        try {
            $problem = Get-InstallProblem $spec $dest
            if (!$problem -and !$Force) {
                Write-Host "[OK] $id $($spec.version) in $dest"
                continue
            }
            if ($CheckOnly) { throw $problem }
            if (!$PSCmdlet.ShouldProcess($dest, "Install $id $($spec.version)")) { continue }
            if (!$work) {
                $work = Join-Path $installs ('.stage-' + [IO.Path]::GetRandomFileName())
                [IO.Directory]::CreateDirectory($work) | Out-Null
            }
            if (!$reader) {
                $reader = Get-ArchiveReader $config.sevenZip $downloads $work -Offline:$Offline
            }
            Install-Distribution $id $spec $dest
            Write-Host "[Installed] $id $($spec.version) in $dest"
        } catch {
            Write-Warning "[$id] $($_.Exception.Message)"
            $failed++
        }
    }
    Write-Host "Selected $($selected.Count), failed $failed"
} catch {
    Write-Warning $_.Exception.Message
    $failed++
} finally {
    if ($work -and (Test-Path -LiteralPath $work)) {
        # Keep backups recoverable even if both replacement and rollback failed.
        $resolved = (Resolve-Path -LiteralPath $work).ProviderPath
        if ((Split-Path -Parent $resolved) -eq $installs -and
            (Split-Path -Leaf $resolved) -match '^\.stage-[a-z0-9]{8}\.[a-z0-9]{3}$' -and
            !(Get-ChildItem -LiteralPath $resolved -Directory -Filter '*-old')) {
            # A staged GCC header can exceed MAX_PATH on Windows PowerShell 5.1.
            if ($PSVersionTable.PSVersion.Major -eq 5) {
                if ($resolved.StartsWith('\\')) { $resolved = '\\?\UNC\' + $resolved.Substring(2) }
                else { $resolved = '\\?\' + $resolved }
            }
            Remove-Item -LiteralPath $resolved -Recurse -Force
        } else {
            Write-Warning "Preserved staging directory for recovery at $work."
        }
    }
}
if ($failed) { exit 1 }
exit 0
