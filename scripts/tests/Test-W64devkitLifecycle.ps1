#requires -Version 7.0
# Offline fixtures only. Never invoke an installer, compiler or workflow.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$module = Import-Module "$PSScriptRoot/../InstallerLifecycle.psm1" -Scope Local -PassThru
$installer = Get-Command "$PSScriptRoot/../Test-Installer.ps1"
& $module {
    param($InstallerParameters)
    # Exercise the public workflow command with its runner replaced in this scope.
    function Invoke-LifecycleBenchmark([hashtable]$Comparison) { Get-LifecycleSchedule @Comparison }

    function Assert-Rejected([scriptblock]$Action, [string]$Reason) {
        try { $null = & $Action }
        catch {
            if (!$_.Exception.Message.Contains($Reason)) { throw }
            return
        }
        throw "Expected rejection for '$Reason'."
    }

    Assert-Rejected { Invoke-W64devkitLifecycleBenchmark -Variant both } 'Variant'
    Assert-Rejected { Invoke-W64devkitLifecycleBenchmark -Variant w64devkit-fonts -Rounds 2 } 'Rounds'
    $packaging = @{ Timings = @{} }
    foreach ($key in 'Prepare test fixtures','Prepare NSIS inputs','Compile installer','Verify installer size and version') {
        $packaging.Timings[$key] = @{ Result = 'success'; Duration = [timespan]::FromSeconds(8) }
    }
    $packaging.Timings['Prepare NSIS inputs'].Duration = [timespan]::FromSeconds(3)
    $packaging.Timings['Verify installer size and version'].Duration = [timespan]::FromSeconds(2)
    $live = @(foreach ($step in @(
        'Clean compiler bundle installation'
        'Compiler tests including pre- and post-test integrity checks'
        'Reject compiler-free downgrade'
        'Remove clean compiler bundle'
        'Install compiler-free baseline'
        'Upgrade to compiler bundle'
        'Check compiler integrity after upgrade'
        'Roll back interrupted repair'
        'Repair compiler bundle'
        'Check compiler integrity after repair'
        'Remove repaired bundle and preserve user files'
        'Reject unmanaged compiler directory'
        'Total lifecycle'
    )) {
        [pscustomobject]@{ Operation = $step; Result = 'success'; Duration = '00:00:00.10' }
    })
    $live[-1].Duration = '00:00:04.00'
    $elapsed = [timespan]::FromSeconds(150)
    foreach ($kit in 'w64devkit-no-fonts','w64devkit-fonts') {
        $trials = @(Invoke-W64devkitLifecycleBenchmark -Variant $kit -Rounds '3')
        if (($trials.Mode -join ',') -cne 'solid-lzma,w64devkit-7z,w64devkit-7z,solid-lzma,solid-lzma,w64devkit-7z' -or
            ($trials.Iteration -join ',') -cne '1,1,2,2,3,3' -or ($trials.Variant -cne $kit) -or
            @(Invoke-W64devkitLifecycleBenchmark -Variant $kit).Count -ne 2) {
            throw "Wrong lifecycle trial order for $kit."
        }
        $rows = @(foreach ($trial in $trials) {
            $candidate = $trial.Mode -ceq 'w64devkit-7z'
            $options = Get-LifecycleInstallerOptions $trial
            foreach ($key in $options.Keys) {
                if (!$InstallerParameters.ContainsKey($key)) { throw "Unknown installer parameter $key." }
            }
            if ($options.Variant -cne $kit -or !$options.BundleOnly -or !$options.RunInstaller -or
                $options.BundleScenario -cne 'Full' -or !$options.CheckRepairRollback -or
                $options.W64devkitArchive -ne $candidate -or $options.ContainsKey('FastPackaging') -or
                $options.ContainsKey('WinLibsArchive') -or $options.ContainsKey('BenchmarkVersionReader')) {
                throw 'Expected the full w64devkit lifecycle with release settings and rollback.'
            }
            $i = $trial.Iteration - 1
            $packaging.Mode = $trial.Mode
            $packaging.Bytes = if ($candidate) { @(105MB,208MB,318MB)[$i] } else { @(100MB,200MB,300MB)[$i] }
            $compile = if ($candidate) { @(54,51,55)[$i] } else { @(65,79,94)[$i] }
            $packaging.Timings['Compile installer'].Duration = [timespan]::FromSeconds($compile)
            $live[8].Duration = if ($candidate) { '00:00:00.25' } else { '00:00:00.10' }
            Get-LifecycleSample $trial $packaging $live $elapsed
        })
        $report = { Format-LifecycleReport $rows 3 -W64devkitVariant $kit }
        $summary = & $report
        if ($summary -cnotcontains "### $kit" -or @($summary -match '^### ').Count -ne 1 -or
            $summary -cnotcontains '| Packaging | 84 | 59 | -11 | -28 | -39 | -28 |' -or
            $summary -cnotcontains '| Interrupted repair rollback | 0.1 | 0.1 | 0 | 0 | 0 | 0 |' -or
            !($summary -match 'paired size change 5%.*targets met') -or
            !($summary -match 'slower selective repair') -or @($summary -match 'slower').Count -ne 1) {
            throw "Incorrect matched medians, targets or regression reports for $kit."
        }
        $smoke = Format-LifecycleReport $rows[0..1] 1 -W64devkitVariant $kit
        if (!($smoke -match 'smoke test') -or ($smoke -match 'median|targets') -or
            $smoke -cnotcontains '| Metric | Solid LZMA | Native 7z | Difference |' -or
            $smoke -cnotcontains '| Packaging | 70 | 59 | -11 |') { throw 'Incorrect smoke report.' }

        $rows[1].RemoveRepaired = $rows[2].RemoveRepaired = 0.2
        if (!((& $report) -match 'slower uninstall after repair')) { throw 'Missed slower removal.' }
        $rows[1].Packaging = 60
        if (!((& $report) -match 'targets missed')) { throw 'Packaging must be strictly below 60 seconds.' }
        $rows[1].Packaging = 59
        $rows[1].Bytes = 106MB
        if (!((& $report) -match 'targets missed')) { throw 'Median paired size growth exceeded 5%.' }
        Assert-Rejected { Format-LifecycleReport $rows[0..4] 3 -W64devkitVariant $kit } 'Incomplete'
        $rows[0],$rows[1] = $rows[1],$rows[0]
        Assert-Rejected $report 'Mismatched'
        $rows[0],$rows[1] = $rows[1],$rows[0]
        $rows[0].Variant = 'winlibs-fonts'
        Assert-Rejected $report 'Mismatched'
        $rows[0].Variant = $kit
        $rows[0].Rollback = [double]::NaN
        Assert-Rejected $report 'Invalid w64devkit lifecycle metric'
    }
    $sample = { Get-LifecycleSample $trials[-1] $packaging $live $elapsed }
    Assert-Rejected { Get-LifecycleSample $trials[-1] $packaging $live[0..6+8..12] $elapsed } 'successful full'
    foreach ($index in 1,6,7,9) {
        $live[$index].Result = 'verification failed'
        Assert-Rejected $sample 'successful full'
        $live[$index].Result = 'success'
    }
    $packaging.Mode = 'solid-lzma'
    Assert-Rejected $sample 'Expected w64devkit-7z'
    $packaging.Mode = 'w64devkit-7z'
    $live[-1].Duration = '00:00:00.01'
    Assert-Rejected $sample 'Inconsistent'
} $installer.Parameters
Write-Host '[OK] w64devkit lifecycle schedules, full checks, smoke results, paired medians and targets for both kits.'

# Load only the two functions under test. Replace setup with a file-lock probe.
$ast = $installer.ScriptBlock.Ast
foreach ($name in 'Measure-LifecycleStep','Test-W64devkitRepairRollback') {
    $node = $ast.Find({
        param($item)
        $item -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $item.Name -ceq $name
    }, $true)
    . ([scriptblock]::Create($node.Extent.Text))
}
function Invoke-Setup([string]$Path, [string]$Arguments, [switch]$ExpectRejection) {
    if (!$ExpectRejection -or $Path -cne 'fixture' -or $Arguments -cne "/S /D=$install") {
        throw 'Expected an interrupted silent repair.'
    }
    $reader = [IO.File]::Open($header, 'Open', 'Read', 'Read')
    $reader.Dispose()
    try {
        $writer = [IO.File]::Open($header, 'Open', 'Write', 'ReadWrite')
        $writer.Dispose()
        throw 'The damaged header was not locked.'
    } catch [IO.IOException] {}
    if ($breakRollback) { [IO.File]::WriteAllText("$install/README.md", 'unexpected replacement') }
}
$parent = [IO.Path]::GetFullPath("$PSScriptRoot/../../build")
$install = Join-Path $parent ('.rollback-test-' + [IO.Path]::GetRandomFileName())
$bundled = @{ Setup = 'fixture' }
$header = Join-Path $install 'windows.h'
$LifecycleMetrics = [Collections.Generic.List[object]]::new()
$null = New-Item -ItemType Directory -Path $install
try {
    $null = New-Item -ItemType Directory -Path "$install/bin"
    [IO.File]::WriteAllText("$install/bin/user.txt", 'user data')
    [IO.File]::WriteAllText($header, 'damaged')
    $breakRollback = $false
    Test-W64devkitRepairRollback $install $header
    $breakRollback = $true
    try {
        Test-W64devkitRepairRollback $install $header
        throw 'The failed rollback went undetected.'
    } catch {
        if (!$_.Exception.Message.Contains('failed to preserve')) { throw }
    }
    if (($LifecycleMetrics.Result -join ',') -cne 'success,verification failed' -or
        $LifecycleMetrics[0].Operation -cne 'Roll back interrupted repair') { throw 'Missing rollback timings.' }
    [IO.File]::Open($header, 'Open', 'ReadWrite', 'None').Dispose()
} finally {
    if ([IO.Path]::GetDirectoryName($install) -ceq $parent) { Remove-Item -LiteralPath $install -Recurse -Force }
}
Write-Host '[OK] Interrupted repair fixture checks the lock, detects changed backups and releases the file.'
