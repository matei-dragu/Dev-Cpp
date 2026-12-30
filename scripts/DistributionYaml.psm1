#requires -Version 5.1

Set-StrictMode -Version 3.0

function Install-DistributionYamlArchive([string]$Version, [string]$ModuleDir, [switch]$Offline) {
    # Bootstrap before any YAML can be read. Cache only the original Gallery
    # package and verify it before extracting or importing any code.
    $package = @{
        url = "https://cdn.powershellgallery.com/packages/powershell-yaml.$Version.nupkg"
        sha256 = 'd4602bc7a4a093766520422d53ca8b09acde162286fae11e2ee6c8edfea07810'
    }
    Import-Module "$PSScriptRoot/ToolchainArchives.psm1" -Scope Local
    $downloads = Join-Path (Split-Path -Parent $PSScriptRoot) 'build/downloads/powershell-yaml'
    $archive = Get-ReleaseArchive $package $downloads -Offline:$Offline
    $parent = Split-Path -Parent $ModuleDir
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $null = [IO.Directory]::CreateDirectory($parent)
    $stage = New-Item -ItemType Directory -Path (Join-Path $parent ('.stage-' + [IO.Path]::GetRandomFileName()))
    try {
        [IO.Compression.ZipFile]::ExtractToDirectory($archive, $stage.FullName)
        # Publish the complete module atomically and never overwrite a local directory.
        [IO.Directory]::Move($stage.FullName, $ModuleDir)
    } finally {
        if ([IO.Directory]::Exists($stage.FullName) -and $stage.Parent.FullName -eq $parent) {
            [IO.Directory]::Delete($stage.FullName, $true)
        }
    }
}

function Import-DistributionYamlParser {
    [CmdletBinding()]
    param([switch]$CheckOnly, [switch]$UseArchive, [switch]$Offline)

    $ErrorActionPreference = 'Stop'
    $version = '0.4.12'
    $cache = Join-Path (Split-Path -Parent $PSScriptRoot) 'build/dependencies'
    $moduleDir = Join-Path $cache "powershell-yaml/$version"
    $manifest = Join-Path $moduleDir 'powershell-yaml.psd1'

    if (!(Test-Path -LiteralPath $manifest -PathType Leaf)) {
        if ($CheckOnly -or ($Offline -and !$UseArchive)) {
            throw "Missing $manifest. Run scripts\Install-DistributionDependencies.ps1."
        }

        if ($UseArchive) {
            Install-DistributionYamlArchive $version $moduleDir -Offline:$Offline
        } else {
            [IO.Directory]::CreateDirectory($cache) | Out-Null
            Write-Verbose "Saving powershell-yaml $version from PSGallery to $cache"
            Save-Module -Name powershell-yaml -RequiredVersion $version -Repository PSGallery -LiteralPath $cache
        }
    }

    # Import by absolute path so a user-installed module cannot override the pin.
    $module = Import-Module -Name $manifest -RequiredVersion $version -Scope Local -PassThru
    if ($module.ModuleBase -ne $moduleDir -or !$module.ExportedCommands.ContainsKey('ConvertFrom-Yaml')) {
        throw "Expected ConvertFrom-Yaml in $manifest."
    }
    return $module
}

function Read-DistributionYaml {
    <#
    .SYNOPSIS
    Reads a single UTF-8 YAML configuration, preparing the local parser on first use.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Offline
    )

    $ErrorActionPreference = 'Stop'
    $yaml = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    $module = Import-DistributionYamlParser -CheckOnly:$Offline
    $convert = $module.ExportedCommands['ConvertFrom-Yaml']
    try {
        $config = & $convert -Yaml $yaml -AllDocuments
    } catch {
        throw "Cannot parse '$Path'. $($_.Exception.Message)"
    }
    if ($config -isnot [System.Collections.IDictionary]) {
        throw "Expected one YAML mapping in '$Path'."
    }
    return $config
}

Export-ModuleMember -Function Import-DistributionYamlParser, Read-DistributionYaml
