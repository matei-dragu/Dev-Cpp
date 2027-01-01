#requires -Version 7.0
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/DistributionYaml.psm1" -Scope Local

Import-Module "$PSScriptRoot/ToolchainMetadata.psm1" -Scope Local

function Assert-ReleaseFields($Mapping, [string]$Section, [string[]]$Keys) {
    if ($Mapping -isnot [Collections.IDictionary] -or $Mapping.Count -ne $Keys.Count -or
        @($Mapping.Keys | Where-Object { $_ -cnotin $Keys }).Count) {
        throw "Expected these fields in $($Section): $($Keys -join ', ')."
    }
}

function Assert-ReleaseVersion($Version, [string]$Field) {
    # Each component must fit a Windows VERSIONINFO word.
    if ($Version -isnot [string] -or $Version -cnotmatch '\A(0|[1-9][0-9]{0,4})(\.(0|[1-9][0-9]{0,4})){2}\z' -or
        @($Version.Split('.') | Where-Object { [int]$_ -gt 65535 }).Count) {
        throw "Invalid $Field. Use major.minor.patch with components from 0 to 65535."
    }
}

function Get-InstallerVariants($Settings, $Catalog, [string]$Prefix) {
    Assert-ReleaseFields $Settings 'installers' @('default', 'formats', 'variants')
    $extensions = @{ nsis = 'exe'; msi = 'msi' }
    if ($Settings.formats -isnot [Collections.IList] -or 'nsis' -cnotin $Settings.formats -or
        $Settings.variants -isnot [Collections.IDictionary] -or !$Settings.variants.Count) {
        throw 'Invalid installer formats or variants.'
    }
    $formats = [ordered]@{}
    foreach ($format in $Settings.formats) {
        if ($format -isnot [string] -or $format -cnotin $extensions.Keys -or $formats.Contains($format)) {
            throw "Unknown or duplicate installer format '$format'."
        }
        $formats[$format] = $extensions[$format]
    }

    $variants = [ordered]@{}
    $names = @{}
    foreach ($id in ($Settings.variants.Keys | Sort-Object)) {
        if ($id -isnot [string] -or $id -cnotmatch '\A[a-z0-9]+(-[a-z0-9]+)*\z') {
            throw "Invalid installer ID '$id'."
        }
        $variant = $Settings.variants[$id]
        Assert-ReleaseFields $variant "installers.variants.$id" @('toolchains', 'fonts')
        if ($variant.fonts -isnot [bool] -or $variant.toolchains -isnot [Collections.IList]) {
            throw "Invalid fonts or toolchains for '$id'."
        }

        $members = [ordered]@{}
        foreach ($key in $variant.toolchains) {
            if ($key -isnot [string] -or $key -cnotin $Catalog.Keys -or !$Catalog[$key].enabled) {
                throw "Unknown or disabled toolchain '$key' in '$id'."
            }
            if ($members.Contains($key)) { throw "Duplicate toolchain '$key' in '$id'." }
            $spec = $Catalog[$key]
            if ($spec.hostOS -cne 'windows') { throw "Expected a Windows host for '$key' in '$id'." }
            $members[$key] = $spec
        }

        # A distribution update changes the output name but keeps the variant ID
        # and the IDE's toolchains/<id> directory stable.
        $tags = foreach ($key in ($members.Keys | Sort-Object)) { "$key-$($members[$key].version)" }
        $bundle = if (!$members.Count) { 'no-compiler' }
                  elseif ($members.Count -eq 1) { $tags }
                  else { 'all-compilers-' + ($tags -join '-') }
        $fonts = if ($variant.fonts) { 'fonts' } else { 'no-fonts' }
        $tag = "$bundle-$fonts"
        $files = [ordered]@{}
        foreach ($format in $formats.Keys) {
            $file = "$Prefix-$tag-Setup.$($formats[$format])"
            if ($file.Length -gt 248) { throw "Installer name too long for '$id' and its checksum." }
            if ($names.ContainsKey($file)) { throw "Duplicate installer filename '$file'." }
            $names[$file] = $id
            $files[$format] = $file
        }
        $variants[$id] = [pscustomobject]@{
            Id = $id
            StageId = $id
            Tag = $tag
            Fonts = $variant.fonts
            Toolchains = $members
            FileNames = $files
            FileName = $files.nsis
        }
    }
    # Fonts belong to the application. Share the existing compiler stage
    # between kits with the same distributions, irrespective of their IDs.
    foreach ($kit in $variants.Values) {
        if (!$kit.Fonts) { continue }
        $plainTag = $kit.Tag -creplace '-fonts$', '-no-fonts'
        foreach ($other in $variants.Values) {
            if (!$other.Fonts -and $other.Tag -ceq $plainTag) { $kit.StageId = $other.Id; break }
        }
    }
    if ($Settings.default -isnot [string] -or $Settings.default -cnotin $variants.Keys) {
        throw 'Unknown installers.default.'
    }
    return $variants
}

function Get-ReleaseMetadata {
    [CmdletBinding()]
    param(
        [string]$Path = "$PSScriptRoot/../installer/release.yaml",
        [string]$Commit = $env:DEVCPP_BUILD_SHA,
        [string]$ToolchainsPath = "$PSScriptRoot/../installer/toolchains.yaml"
    )

    $config = Read-DistributionYaml -Path $Path -Offline
    Assert-ReleaseFields $config 'release.yaml' @('schemaVersion', 'product', 'components', 'installers')
    if ($config.schemaVersion -isnot [int] -or $config.schemaVersion -ne 2) { throw 'Unsupported release schemaVersion.' }
    $product = $config.product
    $productFields = @('name', 'slug', 'version', 'channel', 'revision')
    if ($product -is [Collections.IDictionary] -and $product.Contains('windowTitle')) {
        $productFields += 'windowTitle'
    }
    Assert-ReleaseFields $product 'product' $productFields
    Assert-ReleaseFields $config.components 'components' @('packman')
    Assert-ReleaseFields $config.components.packman 'components.packman' @('version')
    # Names are used literally in Pascal, Windows resources and NSIS.
    foreach ($key in 'name', 'windowTitle') {
        if ($product.Contains($key) -and ($product[$key] -isnot [string] -or
            $product[$key] -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9 .+-]{0,63}\z')) {
            throw "Invalid product.$key."
        }
    }
    # The name is also a Start Menu directory. Keep it a single Windows path component.
    if ($product.name -match '[ .]\z|\A(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|\z)') {
        throw 'Invalid product.name for Windows shortcuts.'
    }
    if ($product.slug -isnot [string] -or $product.slug.Length -gt 64 -or
        $product.slug -cnotmatch '\A[A-Za-z0-9]+(-[A-Za-z0-9]+)*\z') {
        throw 'Invalid product.slug. Use letters and digits separated by single hyphens.'
    }
    $packman = $config.components.packman.version
    Assert-ReleaseVersion $product.version 'product.version'
    Assert-ReleaseVersion $packman 'components.packman.version'
    $channel = $product.channel
    $revision = $product.revision
    if ($channel -isnot [string] -or $channel -cnotin 'dev', 'alpha', 'beta', 'rc', 'stable') {
        throw 'Invalid product.channel.'
    }
    if ($revision -isnot [int] -or $revision -lt 0 -or $revision -gt 65535 -or
        (($channel -in 'dev', 'stable') -ne ($revision -eq 0))) {
        throw 'Invalid product.revision. Use 0 for dev or stable and 1 to 65535 for alpha, beta or rc.'
    }

    $version = $product.version
    if ($channel -eq 'dev') {
        $version += '-dev'
        if ($Commit) {
            if ($Commit -cnotmatch '\A[0-9a-f]{40}\z') { throw 'Expected a full Git commit SHA.' }
            $version += '+g' + $Commit.Substring(0, 7)
        }
    } elseif ($channel -ne 'stable') {
        $version += "-$channel.$revision"
    }

    $catalog = Get-ToolchainMetadata -Path $ToolchainsPath -Offline
    $installers = Get-InstallerVariants $config.installers $catalog.toolchains "$($product.slug)-$version"
    [pscustomobject]@{
        Name = $product.name
        Slug = $product.slug
        WindowTitle = if ($product.Contains('windowTitle')) { $product.windowTitle } else { $product.name }
        Version = $version
        FileVersion = "$($product.version).$revision"
        PackmanVersion = $packman
        PackmanFileVersion = "$packman.0"
        Installers = $installers
        DefaultInstaller = $installers[$config.installers.default]
    }
}

function Assert-ReleaseBinary([string]$Path, [string]$Name, [string]$FileVersion, [string]$ProductVersion) {
    $info = (Get-Item -LiteralPath $Path).VersionInfo
    Assert-ReleaseVersionInfo $info $Path $Name $FileVersion $ProductVersion
}

function Assert-ReleaseVersionInfo($Info, [string]$Path, [string]$Name, [string]$FileVersion, [string]$ProductVersion) {
    $numeric = $info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart, $info.FilePrivatePart -join '.'
    $numericProduct = $info.ProductMajorPart, $info.ProductMinorPart, $info.ProductBuildPart, $info.ProductPrivatePart -join '.'
    if ($info.ProductName -cne $Name -or $info.FileVersion -cne $FileVersion -or
        $numeric -cne $FileVersion -or $numericProduct -cne $FileVersion -or $info.ProductVersion -cne $ProductVersion) {
        throw "Expected $Name $ProductVersion (file $FileVersion) at $Path. Found '$($info.ProductName)' '$($info.ProductVersion)' (file '$($info.FileVersion)', numeric $numeric, product $numericProduct)."
    }
}

# Only the manual benchmark calls this. Read and validate the file independently on each call.
function Measure-ReleaseBinaryVersion([IO.FileInfo]$File, $Metadata,
    [Parameter(Mandatory)][ValidateSet('PowerShell','Direct','Resource')][string]$Reader) {
    $path = $File.FullName
    if ($Reader -eq 'Resource') { Import-Module "$PSScriptRoot/VersionResource.psm1" -Scope Local }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    if ($Reader -eq 'PowerShell') {
        $item = Get-Item -LiteralPath $path
        $lookup = $timer.Elapsed
        $info = $item.VersionInfo
    } elseif ($Reader -eq 'Resource') {
        $lookup = [timespan]::Zero
        $info = Read-VersionResource $path
    } else {
        # Reuse the absolute path from the size check. No second Get-Item.
        $lookup = [timespan]::Zero
        $info = [Diagnostics.FileVersionInfo]::GetVersionInfo($path)
    }
    $readEnd = $timer.Elapsed
    Assert-ReleaseVersionInfo $info $path $Metadata.Name $Metadata.FileVersion $Metadata.Version
    $timer.Stop()
    [ordered]@{
        VersionLookupSeconds = [math]::Round($lookup.TotalSeconds, 6)
        VersionReadSeconds = [math]::Round(($readEnd - $lookup).TotalSeconds, 6)
        VersionCompareSeconds = [math]::Round(($timer.Elapsed - $readEnd).TotalSeconds, 6)
    }
}

function Set-ReleaseFile([string]$Path, [string]$Content, [switch]$CheckOnly) {
    # A checkout can use either LF or CRLF. Compare content without rewriting it.
    $expected = ($Content.TrimEnd() + "`n").Replace("`r`n", "`n")
    if ([IO.File]::Exists($Path) -and [IO.File]::ReadAllText($Path).Replace("`r`n", "`n") -ceq $expected) { return }
    if ($CheckOnly) { throw "Stale or missing $Path. Run scripts/Sync-ReleaseMetadata.ps1." }
    [IO.File]::WriteAllText($Path, $expected.Replace("`n", [Environment]::NewLine))
}

Export-ModuleMember -Function Get-ReleaseMetadata, Assert-ReleaseBinary, Measure-ReleaseBinaryVersion, Set-ReleaseFile
