#requires -Version 7.0
# Invoked inside the private text-only stage of Test-W64devkitArchiveBenchmark -Native.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Work,
    [Parameter(Mandatory)]$Release,
    [Parameter(Mandatory)]$Manifest,
    [Parameter(Mandatory)][string]$Reader,
    [switch]$Preprocess
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$bin = Join-Path $repo 'build/staging/w64devkit-no-fonts/payload/toolchains/w64devkit/bin'
if (!$IsWindows -or ![IO.File]::Exists("$bin/gcc.exe")) { throw 'Stage w64devkit before using -Native.' }
$hostPath = Join-Path $Work 'ScannerHost.exe'
function Invoke-FixtureTool([string]$Program, [string[]]$Arguments) {
    $start = [Diagnostics.ProcessStartInfo]::new($Program)
    $start.WorkingDirectory = $Work
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.Environment['PATH'] = "$env:SystemRoot\System32;$env:SystemRoot"
    if ($Program -ne $hostPath) { $start.Environment['PATH'] = "$bin;" + $start.Environment['PATH'] }
    foreach ($arg in $Arguments) { $start.ArgumentList.Add($arg) }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        if (!$process.WaitForExit(30000)) { $process.Kill($true); throw "$Program timed out." }
        if ($process.ExitCode) { throw "$Program exited with $($process.ExitCode)." }
        $output.Result.Trim()
    } finally { $process.Dispose() }
}
# The scanner ABI and the simulated backup/rollback operation are shared.
$null = Invoke-FixtureTool "$bin/gcc.exe" @('-m32','-Wall','-Wextra','-Werror','-municode',
    '-static-libgcc',"$PSScriptRoot/WinLibsInstallHost.c",'-o',$hostPath)
Copy-Item -LiteralPath "$Work/downloads" -Destination "$Work/build" -Recurse
$null = [IO.Directory]::CreateDirectory("$Work/installer")
[IO.File]::Copy("$repo/installer/W64devkitArchive.h", "$Work/installer/W64devkitArchive.h")
function Assert-Install([string]$Expected, [int]$Existing = 1) {
    $actual = Invoke-FixtureTool $hostPath @($scanner,$source,$root,$indexPin,$Manifest.fileCount,$Existing,"$Work/backup")
    if ($actual -cne $Expected -or (Test-Path -LiteralPath "$Work/backup") -or
        (Test-Path -LiteralPath "$source/pending.txt")) {
        throw "Expected pending/damaged/result '$Expected', received '$actual'."
    }
}
foreach ($invalid in 'winlibs-no-fonts','no-compiler-no-fonts','winlibs-fonts') {
    Assert-Rejected { Get-InstallerCompilerPlan $Work (Get-InstallerLayout $Release $invalid) $Manifest -W64devkitArchive } 'requires a w64devkit kit'
}
foreach ($id in 'w64devkit-no-fonts','w64devkit-fonts') {
    $layout = Get-InstallerLayout $Release $id
    Assert-Rejected { Get-InstallerCompilerPlan $Work $layout $Manifest -W64devkitArchive -FastPackaging } 'without -FastPackaging'
    Assert-Rejected { Get-InstallerCompilerPlan $Work $layout $Manifest -W64devkitArchive -WinLibsArchive } 'requires a WinLibs kit'
    $stage = Join-Path $Work "native $id"
    $null = [IO.Directory]::CreateDirectory("$stage/installer")
    [IO.File]::Copy("$repo/installer/ToolchainScan.c", "$stage/installer/ToolchainScan.c")
    [IO.File]::WriteAllText("$stage/COPYING.txt", 'test license')
    $plan = & (Get-Module WindowsBuild) {
        param($repo,$stage,$layout,$manifest,$compilerBin)
        function Get-ScannerBin { $compilerBin }
        Get-InstallerCompilerPlan $stage $layout $manifest -W64devkitArchive
    } $Work $stage $layout $Manifest $bin
    $indexPin = $plan.Archive.Digests['ToolchainRepair.dat']
    $before = [IO.File]::ReadAllText("$Work/$id/installer/ToolchainFiles.nsh")
    $after = [IO.File]::ReadAllText("$stage/installer/ToolchainFiles.nsh")
    $body = '(?s)!macro InstallBundledFiles.*?!macroend'
    if ($plan.Mode -cne 'w64devkit-7z' -or '/DDEVCPP_W64DEVKIT_ARCHIVE' -cnotin $plan.Arguments -or
        '/DDEVCPP_LARGE_PAYLOAD' -cnotin $plan.Arguments -or
        ('/DDEVCPP_FONTS' -cin $plan.Arguments) -ne $layout.Kit.Fonts -or
        ($before -creplace $body,'') -cne ($after -creplace $body,'') -or
        !$after.Contains('!insertmacro RestoreW64devkitArchive') -or $after.Contains('File "${DEVCPP_PAYLOAD}') -or
        (Get-FileHash -LiteralPath "$Work/$id/installer/ToolchainRepair.dat").Hash -cne $indexPin -or
        [IO.File]::ReadAllText("$stage/installer/W64devkitLicense.txt") -notmatch '(?s)test license.*7-Zip.*LGPL') {
        throw "Incorrect archive plan or changed ownership, repair or removal for $id."
    }
    if ($Preprocess) {
        $nsis = (Read-DistributionYaml -Path "$repo/installer/dependencies.yaml" -Offline).dependencies.nsis
        $compiler = "$repo/build/dependencies/nsis/$($nsis.version)/$($nsis.executable)"
        foreach ($name in @($layout.Script) + $layout.Includes + 'installer/ReleaseVersion.nsh') {
            [IO.File]::Copy("$repo/$name","$stage/$name",$true)
        }
        # SAFEPPO only expands macros and emits text. No NSIS binaries.
        $expanded = Invoke-FixtureTool $compiler (@('/SAFEPPO') + $plan.Arguments)
        if (!$expanded.Contains('W64devkit\ToolchainRepair.dat') -or
            !$expanded.Contains('::RestoreCompiler(') -or !$expanded.Contains('7zip\w64devkit.7z') -or
            !$expanded.Contains('W64devkitLicense.txt') -or $expanded.Contains('WinLibs\x86.zip') -or
            [IO.File]::Exists("$stage/$($layout.FileName)")) { throw "Wrong preprocessed setup for $id." }
        Write-Host "[OK] $id NSIS safe preprocessing."
    }
    $raw = Join-Path $stage 'inspected'
    $plugins = Join-Path $raw '$PLUGINSDIR'
    $source = [IO.Directory]::CreateDirectory("$plugins/W64devkit").FullName
    $scanner = Join-Path $plugins 'ToolchainScan.dll'
    [IO.File]::Copy("$stage/installer/ToolchainScan.dll", $scanner)
    [IO.File]::Copy("$stage/installer/ToolchainRepair.dat", "$source/ToolchainRepair.dat")
    $repair = [IO.File]::ReadAllText("$repo/installer/ToolchainRepair.nsh")
    $macro = [regex]::Match($repair, '(?s)!macro RestoreW64devkitArchive\b(.*?)!macroend').Groups[1].Value
    if ($macro -cnotmatch 'SetCompress off\s+File "7zip\\w64devkit\.7z"\s+SetCompress auto' -or
        !$macro.Contains('::RestoreCompiler(p $RepairPlan, w "$PLUGINSDIR\W64devkit")') -or $macro -match '\bExec') {
        throw 'Unexpected 7z storage or scanner invocation.'
    }
    foreach ($line in $macro -split '\r?\n') {
        if ($line -cmatch '^\s*File "7zip\\([a-zA-Z0-9_.-]+)"$') {
            [IO.File]::Copy("$stage/7zip/$($Matches[1])", "$source/$($Matches[1])")
        }
    }
    $expand = { Expand-W64devkitInstaller $raw $plan.Archive $Reader }
    [IO.File]::AppendAllText("$source/w64devkit.7z",'bad')
    Assert-Rejected $expand 'changed w64devkit installer input'
    [IO.File]::Copy("$stage/7zip/w64devkit.7z","$source/w64devkit.7z",$true)
    & $expand
    Assert-PackagedToolchains $Release $id $raw $Work
    Assert-Rejected $expand 'Unexpected loose'
    $kit = Join-Path $stage 'native kit Ă'
    $parent = [IO.Directory]::CreateDirectory("$kit/toolchains").FullName
    $root = Join-Path $parent 'w64devkit'
    $null = [IO.Directory]::CreateDirectory("$source/Codecs")
    Assert-Install "$($Manifest.fileCount) 0 -3" 0
    [IO.Directory]::Delete("$source/Codecs")
    if ([IO.Directory]::Exists($root)) { throw 'Unexpected private files must fail before writing.' }
    Assert-Install "$($Manifest.fileCount) 0 1" 0
    Assert-PackagedToolchains $Release $id $kit $Work
    $marker = [datetime]::new(2001, 8, 2, 1, 1, 0, [DateTimeKind]::Utc)
    $healthy = "$root/README.md"
    [IO.File]::SetLastWriteTimeUtc($healthy, $marker)
    [IO.File]::WriteAllText("$root/user.txt", 'preserve')
    Assert-Install '0 0 0'
    # The repair index uses the staged directory spelling. Request only
    # the member stored under the other spelling in the original 7z.
    $alias = "$root/share/nsis/Bin/makensis.exe"
    $sibling = "$root/share/nsis/Bin/RegTool-amd64.bin"
    [IO.File]::SetLastWriteTimeUtc($sibling, $marker)
    [IO.File]::Delete($alias)
    Assert-Install '1 0 1'
    if ([IO.File]::ReadAllText($alias) -cne 'second text member' -or
        [IO.File]::GetLastWriteTimeUtc($sibling) -ne $marker) {
        throw 'Selective repair did not respect the mixed-case directory.'
    }
    [IO.File]::Delete("$root/include/empty.h")
    Assert-Install '1 0 1'
    if ([IO.FileInfo]::new("$root/include/empty.h").Length -ne 0) { throw 'Empty member was not restored.' }
    $missing = "$root/include/large [1].h"
    $damaged = "$root/include/with spaces.h"
    [IO.File]::Delete($missing)
    [IO.File]::WriteAllText($damaged, 'bad data')
    foreach ($name in '7z.exe','7z.dll','w64devkit.7z') {
        [IO.File]::AppendAllText("$source/$name", 'changed')
        Assert-Install '2 1 -3'
        if ([IO.File]::Exists($missing) -or [IO.File]::ReadAllText($damaged) -cne 'bad data') {
            throw "Failed to roll back after changed $name."
        }
        [IO.File]::Copy("$stage/7zip/$name", "$source/$name", $true)
    }
    Assert-Install '2 1 1'
    if ([IO.File]::GetLastWriteTimeUtc($healthy) -ne $marker -or
        [IO.File]::ReadAllText("$root/user.txt") -cne 'preserve') { throw 'Rewrote healthy or user files.' }
    [IO.File]::Delete("$root/user.txt")
    Assert-PackagedToolchains $Release $id $kit $Work
    Write-Host "[OK] $id inspected private inputs, native restore, intact scan, tamper rejection, rollback and selective repair."

    # Pin a deliberately wrong expected digest for the last streamed member.
    # This exercises a failure after earlier files have actually been written.
    $entries = Get-CheckedArchiveEntries $Reader '-t7z' "$source/w64devkit.7z" ([Diagnostics.Stopwatch]::StartNew())
    $order = & (Get-Module W64devkitArchive) { Get-W64devkitArchiveOrder @args } $Manifest $entries
    $invalid = @{ files = @($Manifest.files | Select-Object -Skip 1) }
    Assert-Rejected {
        & (Get-Module W64devkitArchive) { Get-W64devkitArchiveOrder @args } $invalid $entries
    } 'Unexpected w64devkit archive member'
    $invalid.files = @($Manifest.files) + @{ path = 'toolchains/w64devkit/absent.h'; size = 1 }
    Assert-Rejected {
        & (Get-Module W64devkitArchive) { Get-W64devkitArchiveOrder @args } $invalid $entries
    } 'Incomplete w64devkit archive inventory'
    $last = $Manifest.files[$order[-1]]
    $index = "$source/ToolchainRepair.dat"
    $data = [IO.File]::ReadAllText($index).Replace($last.sha256, ('0' * 64))
    [IO.File]::WriteAllText($index, $data)
    $pins = "$stage/installer/W64devkitPins.h"
    $changedPin = (Get-FileHash -LiteralPath $index).Hash
    [IO.File]::WriteAllText($pins, [IO.File]::ReadAllText($pins).Replace($indexPin,$changedPin))
    $indexPin = $changedPin
    & (Get-Module WindowsBuild) { Build-ToolchainScanner $args[0] $args[1] -W64devkitArchive } $stage $Manifest
    [IO.File]::Copy("$stage/installer/ToolchainScan.dll", $scanner, $true)
    $early = Join-Path $kit $Manifest.files[$order[0]].path
    $late = Join-Path $kit $last.path
    [IO.File]::Delete($early)
    [IO.File]::WriteAllText($late,'original')
    Assert-Install '2 1 -4'
    if ([IO.File]::Exists($early) -or [IO.File]::ReadAllText($late) -cne 'original') { throw 'Partial repair remained.' }
    $root = Join-Path $parent 'fresh'
    Assert-Install "$($Manifest.fileCount) 0 -4" 0
    if ([IO.Directory]::Exists($root)) { throw 'Partial clean restore remained.' }
    Write-Host "[OK] $id failed final hash rolled back both partial repair and fresh restoration."
}
