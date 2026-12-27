#requires -Version 7.0
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/DistributionYaml.psm1" -Scope Local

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

function Get-ReleaseMetadata {
    [CmdletBinding()]
    param(
        [string]$Path = "$PSScriptRoot/../installer/release.yaml",
        [string]$Commit = $env:DEVCPP_BUILD_SHA
    )

    $config = Read-DistributionYaml -Path $Path -Offline
    Assert-ReleaseFields $config 'release.yaml' @('schemaVersion', 'product', 'components', 'installers')
    if ($config.schemaVersion -isnot [int] -or $config.schemaVersion -ne 1) { throw 'Unsupported release schemaVersion.' }
    $product = $config.product
    $productFields = @('name', 'slug', 'version', 'channel', 'revision')
    if ($product -is [Collections.IDictionary] -and $product.Contains('windowTitle')) {
        $productFields += 'windowTitle'
    }
    Assert-ReleaseFields $product 'product' $productFields
    Assert-ReleaseFields $config.components 'components' @('packman')
    Assert-ReleaseFields $config.components.packman 'components.packman' @('version')
    Assert-ReleaseFields $config.installers 'installers' @('default')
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

    # Only the no-compiler, no-fonts payload is currently staged by Build-Installer.
    $variants = [ordered]@{
        'no-compiler-no-fonts' = 'devcppnocompilerNoFonts.nsi'
        'no-compiler-fonts' = 'devcppnocompiler.nsi'
        'tdmgcc-9.2-no-fonts' = 'devcpptdmgcc64NoFonts.nsi'
        'tdmgcc-9.2-fonts' = 'devcpptdmgcc64.nsi'
        'mingw64-legacy' = 'devcppmingw64.nsi'
    }
    if ($config.installers.default -isnot [string] -or $config.installers.default -cne 'no-compiler-no-fonts') {
        throw 'Unsupported installers.default. Only no-compiler-no-fonts is automated.'
    }
    $installers = [ordered]@{}
    foreach ($id in $variants.Keys) {
        $installers[$id] = [pscustomobject]@{
            Id = $id
            Script = $variants[$id]
            FileName = "$($product.slug)-$version-$id-Setup.exe"
        }
    }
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
    $numeric = $info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart, $info.FilePrivatePart -join '.'
    $numericProduct = $info.ProductMajorPart, $info.ProductMinorPart, $info.ProductBuildPart, $info.ProductPrivatePart -join '.'
    if ($info.ProductName -cne $Name -or $info.FileVersion -cne $FileVersion -or
        $numeric -cne $FileVersion -or $numericProduct -cne $FileVersion -or $info.ProductVersion -cne $ProductVersion) {
        throw "Expected $Name $ProductVersion (file $FileVersion) at $Path. Found '$($info.ProductName)' '$($info.ProductVersion)' (file '$($info.FileVersion)', numeric $numeric, product $numericProduct)."
    }
}

function Set-ReleaseFile([string]$Path, [string]$Content, [switch]$CheckOnly) {
    # A checkout can use either LF or CRLF. Compare content without rewriting it.
    $expected = ($Content.TrimEnd() + "`n").Replace("`r`n", "`n")
    if ([IO.File]::Exists($Path) -and [IO.File]::ReadAllText($Path).Replace("`r`n", "`n") -ceq $expected) { return }
    if ($CheckOnly) { throw "Stale or missing $Path. Run scripts/Sync-ReleaseMetadata.ps1." }
    [IO.File]::WriteAllText($Path, $expected.Replace("`n", [Environment]::NewLine))
}

Export-ModuleMember -Function Get-ReleaseMetadata, Assert-ReleaseBinary, Set-ReleaseFile
