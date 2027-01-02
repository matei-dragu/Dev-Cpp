#requires -Version 7.0
<#
.SYNOPSIS
Build Win32 Release applications with Delphi IDE AutoBuild in an isolated source copy.
.PARAMETER TransferDirectory
For Export-DelphiRelease.ps1, write the two executables, maps and receipts
to a new directory. Leave the normal installer inputs untouched.
.EXAMPLE
.\scripts\Build-Delphi.ps1 -Project Packman
.EXAMPLE
.\scripts\Build-Delphi.ps1 -Project DevCpp
.EXAMPLE
.\scripts\Build-Delphi.ps1 -TestDiscovery
#>
[CmdletBinding()]
param(
    [ValidateSet('DevCpp', 'Packman', 'All')][string]$Project = 'All',
    [string]$BdsRoot,
    [ValidateNotNullOrEmpty()][string]$TransferDirectory,
    [switch]$TestDiscovery
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw 'Delphi AutoBuild requires Windows and a configured Delphi IDE.' }
. "$PSScriptRoot/Import-BuildModules.ps1"
Import-Module "$PSScriptRoot\DelphiBuild.psm1" -Scope Local -Force
$metadata = Get-ReleaseMetadata
$repo = Split-Path -Parent $PSScriptRoot
$build = Join-Path $repo 'build'
$release = 'build\delphi\Win32\Release'
$output = Join-Path $repo $release
$logs = Join-Path $build 'delphi\logs'
if ($TransferDirectory) {
    if ($Project -ne 'All' -or $TestDiscovery -or (Test-Path -LiteralPath $TransferDirectory)) {
        throw 'A transfer requires both Release projects and a new output directory.'
    }
    $output = $TransferDirectory
}
if ($TestDiscovery) {
    if ($Project -eq 'Packman') { throw 'Discovery tests require DevCpp.' }
    $Project = 'DevCpp'
    & "$PSScriptRoot/Install-Toolchains.ps1" -All -CheckOnly
    if ($LASTEXITCODE) { throw 'Install all test toolchains before running discovery tests.' }
}
$names = @()
if ($Project -ne 'DevCpp') { $names += 'Packman' }
if ($Project -ne 'Packman') { $names += 'devcpp' }

function Get-BuildResult([string[]]$Lines, [string]$Target) {
    # A partially written log or the wrong configuration cannot confirm a build.
    if ($Lines.Count -lt 3 -or $Target -notin $Lines -or $Lines[-1] -notmatch '^Elapsed time:') { return }
    if ('Failed' -in $Lines) { return 'Failed' }
    if ($Lines[-2] -eq 'Success') { return 'Success' }
}

function Invoke-DelphiBuild([string]$Name, [string]$ProfileSwitch) {
    $folder = if ($Name -eq 'Packman') { "$work\Source\Tools\Packman" } else { "$work\Source" }
    $projectFile = Join-Path $folder "$Name.dproj"
    $log = Join-Path $folder "$Name.err"
    # Delphi 13 upgrades the project and deployment formats separately. Leaving
    # Deployment at 3 triggers a save prompt on exit even with ProjectVersion 20.3.
    # Only adapt the isolated Win32 build copy, never the source projects.
    if ((Get-Item -LiteralPath $ide).VersionInfo.FileMajorPart -eq 37) {
        [xml]$definition = Get-Content -LiteralPath $projectFile -Raw
        $base = $definition.Project.PropertyGroup[0]
        $base.ProjectVersion = '20.3'
        if (!$base.SelectSingleNode("*[local-name()='ProjectName']")) {
            $projectName = $definition.CreateElement('ProjectName', $base.NamespaceURI)
            $projectName.SetAttribute('Condition', "'`$(ProjectName)'==''")
            $projectName.InnerText = $Name
            $null = $base.AppendChild($projectName)
        }
        $deployment = $definition.SelectSingleNode("//*[local-name()='Deployment' and @Version='3']")
        if ($deployment) { $deployment.SetAttribute('Version', '5') }
        $definition.Save($projectFile)
    }
    $null = [IO.Directory]::CreateDirectory("$work\$release\Units\$Name")
    Write-Host "Building $Name (Win32 Release) with $ide"
    $process = Start-Process -FilePath $ide -ArgumentList ('-ns {0} -b "{1}"' -f $ProfileSwitch, $projectFile) -WorkingDirectory $repo -WindowStyle Hidden -PassThru
    $target = "Building $Name.dproj (Release, Win32)"
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $nextUpdate = 15
    try {
        # A completed build can leave the IDE waiting on a project-save dialog.
        # This log lives in a new directory and belongs to this invocation only.
        while (!$process.WaitForExit(500)) {
            if ([IO.File]::Exists($log)) {
                try { $lines = [IO.File]::ReadAllLines($log) }
                catch [IO.IOException] { $lines = @() } # Still being written.
                $result = Get-BuildResult $lines $target
                if ($result) {
                    Write-Host "Delphi reported $result for $Name. Waiting for AutoBuild to exit."
                    if (!$process.WaitForExit(15000)) {
                        throw "AutoBuild did not exit within 15 seconds after reporting $result for $Name. Check $logs\$Name.err and any Delphi prompts."
                    }
                    break
                }
            }
            if ($timer.Elapsed.TotalSeconds -ge 300) {
                throw "Timed out after five minutes building $Name. Check Delphi for interactive prompts."
            }
            if ($timer.Elapsed.TotalSeconds -ge $nextUpdate) {
                Write-Host "Waiting for $Name compilation ($nextUpdate seconds). Log: $log"
                $nextUpdate += 15
            }
        }
        $code = $process.ExitCode
    } finally {
        # On timeout or cancellation, clean up only the instance we started.
        # A timed-out session must never be treated as a successful build.
        if (!$process.HasExited) {
            $process.Kill($true)
            $null = $process.WaitForExit(5000)
        }
        $process.Dispose()
        if (Test-Path -LiteralPath $log -PathType Leaf) {
            Copy-Item -LiteralPath $log -Destination $logs -Force
        }
    }

    # AutoBuild can return zero even after a compiler error and write a partial map.
    if (!(Test-Path -LiteralPath $log -PathType Leaf)) { throw "AutoBuild exited without a $Name build log (exit $code)." }
    $lines = [IO.File]::ReadAllLines($log)
    if ($code -ne 0 -or (Get-BuildResult $lines $target) -ne 'Success') {
        $lines | Select-Object -Last 12 | Out-Host
        throw "Delphi did not confirm a Win32 Release build. See $logs\$Name.err"
    }
    $resources = if ($Name -eq 'Packman') { 'PackmanIcons.res', 'PackmanVersion.res' } else { 'Icons.res', 'DefaultFiles.res', 'DevCppVersion.res' }
    foreach ($file in $resources) {
        if ((Get-Item -LiteralPath "$folder\$file").Length -le 32) {
            throw "Empty $file after AutoBuild. Try a shorter checkout path."
        }
    }
    Assert-DelphiOutput "$work\$release" $Name $metadata
    @{
        source = $sourceHash
        exe = (Get-FileHash -LiteralPath "$work\$release\$Name.exe").Hash
        map = (Get-FileHash -LiteralPath "$work\$release\$Name.map").Hash
    } | ConvertTo-Json | Set-Content -LiteralPath "$work\$release\$Name.build.json" -Encoding utf8
}

function Invoke-DelphiProjects {
    if ((Get-Item -LiteralPath $ide).VersionInfo.FileMajorPart -ne 37) {
        foreach ($name in $names) { Invoke-DelphiBuild $name }
        return
    }

    # Delphi 13 can fault in getithelper370.dll as AutoBuild shuts down.
    # -np also skips opening the project. Exclude just the GetIt feed via
    # a disposable -r profile, leaving the interactive IDE untouched.
    $profileName = 'DevCppBuild' + [guid]::NewGuid().ToString('N')
    $profileKey = "HKCU:\Software\Embarcadero\$profileName"
    $parents = foreach ($location in 'ApplicationData', 'LocalApplicationData') {
        $parent = Join-Path ([Environment]::GetFolderPath($location)) 'Embarcadero'
        if (Test-Path -LiteralPath "$parent\$profileName") { throw "Build profile already exists in $parent." }
        $parent
    }
    $null = New-Item -Path $profileKey -ErrorAction Stop
    try {
        $root = "$profileKey\37.0"
        $disabled = New-Item -Path "$root\Disabled IDE Packages" -Force
        $disabled.SetValue('$(BDS)\Bin\WelcomePage.Plugin.GetItFeed370.bpl', 'Disabled for AutoBuild')
        # Skip first-launch association prompts and background source indexing.
        $associations = New-Item -Path "$root\FileAssociation" -Force
        # Delphi records '1' after the user dismisses this initial check.
        $associations.SetValue('DefaultAssociation', '1')
        $editor = New-Item -Path "$root\Editor\Source Options\Borland.EditOptions.Pascal" -Force
        $editor.SetValue('Insight Manager', 'Borland.CodeInsight.Pascal')
        foreach ($name in $names) { Invoke-DelphiBuild $name "-r$profileName" }
    } finally {
        Remove-Item -LiteralPath $profileKey -Recurse -Force
        foreach ($parent in $parents) {
            $path = Join-Path $parent $profileName
            if (Test-Path -LiteralPath $path) { Remove-BuildStage $path $parent }
        }
    }
}

$null = [IO.Directory]::CreateDirectory($logs)
# Keep this path short. BRCC32 can silently emit empty resources under long paths.
$work = Join-Path $build ('d' + [guid]::NewGuid().ToString('N').Substring(0, 5))
$null = New-Item -ItemType Directory -Path $work
try {
    $sourceHash = Get-DelphiSourceHash $metadata -CopyTo $work
    Set-DelphiRelease $work $metadata
    $null = New-Item -ItemType Directory -Path "$work\scripts"
    Copy-Item -LiteralPath "$PSScriptRoot\Install-Dependencies.ps1" -Destination "$work\scripts"
    $delphi = & "$work\scripts\Install-Dependencies.ps1" -Project $Project -BdsRoot $BdsRoot -PassThru
    if ($LASTEXITCODE -ne 0 -or !$delphi) { throw 'Delphi dependency preparation failed.' }
    $ide = (Get-Item -LiteralPath "$delphi\bin\bds.exe").FullName
    if ($TestDiscovery) {
        # Change only the isolated copy. Test binaries never reach the release directory.
        Copy-Item -LiteralPath "$PSScriptRoot\tests\NativeLaunchTests.inc" -Destination "$work\Source"
        Copy-Item -LiteralPath "$PSScriptRoot\tests\CompilerDiscoveryTests.dpr" -Destination "$work\Source\devcpp.dpr" -Force
    }
    Invoke-DelphiProjects
    if ($TestDiscovery) {
        & "$PSScriptRoot\tests\Test-CompilerDiscovery.ps1" -Executable "$work\$release\devcpp.exe" -Work $work
        return
    }

    # Publish only after every requested project has passed its checks.
    if ($TransferDirectory) {
        $null = New-Item -ItemType Directory -Path $output
    } else {
        $null = [IO.Directory]::CreateDirectory($output)
    }
    if (!$TransferDirectory -and 'devcpp' -in $names) {
        # Older installer builds copied these generated executables beside the IDE.
        foreach ($name in 'ConsolePauser.exe', 'devcppPortable.exe') {
            [IO.File]::Delete((Join-Path $output $name))
        }
        $layout = Get-InstallerLayout $metadata
        foreach ($asset in $layout.Assets + $layout.Files + 'ClangFormat') {
            Copy-Item -LiteralPath "$repo\$asset" -Destination $output -Recurse -Force
        }
    }
    foreach ($name in $names) {
        foreach ($ext in 'exe', 'map', 'build.json') {
            Copy-Item -LiteralPath "$work\$release\$name.$ext" -Destination $output -Force
        }
    }
    Write-Host "[OK] Delphi outputs in $output"
} finally {
    Remove-BuildStage $work $build
}
