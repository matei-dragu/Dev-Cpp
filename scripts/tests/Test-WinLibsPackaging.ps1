#requires -Version 7.0
# Exercise the manual benchmark schedule and summary with synthetic measurements.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../WinLibsPackaging.psm1" -Scope Local
$metadataModule = Import-Module "$PSScriptRoot/../ReleaseMetadata.psm1" -Scope Local -PassThru

function Assert-Rejected([scriptblock]$Action, [string]$Reason) {
    try { & $Action }
    catch {
        if ($_.Exception.Message -notlike "*$Reason*") { throw }
        return
    }
    throw "Expected rejection for '$Reason'."
}

# Size is part of the binary check. The unassigned time must count neither
# size nor version twice, even when the individual times round upwards.
$intervals = @{
    Total = [timespan]::FromMilliseconds(1500)
    Markers = [timespan]::FromMilliseconds(125)
    SizeCheck = [timespan]::FromMilliseconds(250)
    BinaryCheck = [timespan]::FromMilliseconds(1000)
    OutputProfile = [timespan]::FromMilliseconds(250)
}
$profile = Get-WinLibsPreExtractionProfile @intervals
if ($profile.MarkerReadSeconds -ne 0.125 -or $profile.SizeCheckSeconds -ne 0.25 -or
    $profile.VersionCheckSeconds -ne 0.75 -or $profile.OutputProfileSeconds -ne 0.25 -or
    $profile.OtherPreExtractionSeconds -ne 0.125 -or $profile.ExitToExtractionSeconds -ne 1.5) {
    throw 'Incorrect breakdown between NSIS exit and extraction.'
}
$withRepeats = Get-WinLibsPreExtractionProfile @intervals -RepeatChecks ([timespan]::FromMilliseconds(100))
if ($withRepeats.VersionCheckSeconds -ne 0.75 -or $withRepeats.OtherPreExtractionSeconds -ne 0.025 -or
    $withRepeats.ExitToExtractionSeconds -ne 1.5) {
    throw 'The extra validations must count only toward repeat checks and total wall time.'
}
foreach ($ms in -1,126) {
    Assert-Rejected { Get-WinLibsPreExtractionProfile @intervals -RepeatChecks ([timespan]::FromMilliseconds($ms)) } 'Inconsistent NSIS'
}
$tiny = Get-WinLibsPreExtractionProfile -Total ([timespan]::FromTicks(18000)) -Markers ([timespan]::Zero) `
    -SizeCheck ([timespan]::FromTicks(6000)) -BinaryCheck ([timespan]::FromTicks(12000)) -OutputProfile ([timespan]::Zero)
if ($tiny.VersionCheckSeconds -ne 0.001 -or $tiny.OtherPreExtractionSeconds -ne 0.001 -or $tiny.MarkerReadSeconds -ne 0) {
    throw 'Subtract pre-extraction timings before rounding and keep measured zeros.'
}
foreach ($key in 'SizeCheck','OutputProfile') {
    $invalid = $intervals.Clone()
    $invalid[$key] = $intervals.Total
    Assert-Rejected { Get-WinLibsPreExtractionProfile @invalid } 'Inconsistent NSIS pre-extraction timings'
}
Write-Host '[OK] NSIS exit to extraction, binary check subtotal, precision and inconsistent timings.'

$plain = 'winlibs-no-fonts'
$fonts = 'winlibs-fonts'
$trials = @(Get-WinLibsPackagingTrials 3 $plain,$fonts)
if (($trials.Variant -join ',') -cne "$plain,$fonts,$fonts,$plain,$plain,$fonts" -or
    ($trials.Iteration -join ',') -cne '1,1,2,2,3,3' -or ($trials.Strategy -cne 'Grouped') -or
    ($trials.InlineUninstall -contains $true)) {
    throw 'Expected alternating pairs of Grouped builds.'
}
foreach ($variant in $plain, $fonts) {
    if ((Get-WinLibsPackagingTrials 3 $variant).InlineUninstall -contains $true) {
        throw "Both packaging strategies must use the production uninstall include for $variant."
    }
}
Assert-Rejected { Get-WinLibsPackagingTrials 3 $plain,$plain } 'Choose one WinLibs variant'
Assert-Rejected { Get-WinLibsPackagingTrials 1 $plain,'w64devkit-no-fonts' } 'Choose one WinLibs variant'
$uninstall = @(Get-WinLibsPackagingTrials 3 $plain -CompareUninstall)
if (($uninstall.Strategy -join ',') -cne 'Grouped,DirectInclude,DirectInclude,Grouped,Grouped,DirectInclude' -or
    ($uninstall.InlineUninstall -join ',') -cne 'True,False,False,True,True,False' -or
    ($uninstall.Iteration -join ',') -cne '1,1,2,2,3,3' -or ($uninstall.Variant -cne $plain)) {
    throw 'Expected alternating uninstall strategies on one kit.'
}
Assert-Rejected { Get-WinLibsPackagingTrials 1 $plain,$fonts -CompareUninstall } 'requires only winlibs-no-fonts'
Assert-Rejected { Get-WinLibsPackagingTrials 1 $fonts -CompareUninstall } 'requires only winlibs-no-fonts'

# Without fonts 10, 14, 20. With fonts 15, 13, 22. The median paired
# difference is 2 seconds, while the difference of the two medians is 1.
$samples = @(foreach ($trial in $trials) {
    $i = $trial.Iteration - 1
    $withFonts = $trial.Variant -ceq $fonts
    $compile = if ($withFonts) { @(15,13,22)[$i] } else { @(10,14,20)[$i] }
    $file = if ($withFonts) { 4 } else { 3 }
    $row = [pscustomobject]@{
        Variant = $trial.Variant; Iteration = $trial.Iteration; Strategy = 'Grouped'; Mode = 'store'
        CompilerFiles = 4; InputBytes = 100 + $file; InstallerBytes = 200 + $file
        BinaryCheckSeconds = $intervals.BinaryCheck.TotalSeconds
        CompileSeconds = $compile; IterationSeconds = $compile + 3
        FileSeconds = $file; DeleteSeconds = 2; OtherCompileSeconds = 1
        AfterScriptSeconds = $compile - $file - 3
        OutputFirstSeenSeconds = 1; OutputGrowthSeconds = $compile - $file - 4
        OutputFinalSizeToExitSeconds = $null; OutputLastWriteToExitSeconds = 0
        OutputFirstBytes = 0; OutputLastBytes = 200; OutputIncreases = 1
        GrowthCpuSeconds = 1; GrowthCpuPercent = 50; GrowthMiBPerSecond = 1
    }
    $row | Add-Member -NotePropertyMembers $profile -PassThru
})
$writes = @(foreach ($i in 1..3) {
    [pscustomobject]@{ Iteration = $i; Bytes = 203; WriteSeconds = 1; FlushSeconds = 0
        BufferedMiBPerSecond = 1; FlushedMiBPerSecond = 1 }
})
$writeMedian = $writes[0] | Select-Object * -ExcludeProperty Iteration
$medians = @($samples[3,1] | Select-Object * -ExcludeProperty Iteration)
$report = { Format-WinLibsPackagingReport $samples $medians 3 $writes $writeMedian -CompareFonts }
$summary = & $report
if ($summary -cnotcontains '| 2 | 1 | 0 | -2 | -2 | 0 | -1 | -1 |' -or
    $summary -cnotcontains '| Median | 1 | 0 | 1 | 1 | 0 | 2 | 2 |' -or
    !($summary -cmatch '^winlibs-fonts missed ') -or !($summary -cmatch '^winlibs-no-fonts met ') -or
    @($summary -cmatch '^\| Round \| Variant \|').Count -ne 4 -or ($summary -cmatch 'Recursive')) {
    throw 'Incorrect paired differences, column labels or per-variant compile targets.'
}

# Reuse the same compile times, fixing the kit and changing only the uninstall strategy.
$removal = @(foreach ($sample in $samples) {
    $row = $sample.PSObject.Copy()
    $row.Variant = $plain
    $row.InputBytes = 103
    $row.InstallerBytes = 203
    $row | Add-Member PlanSeconds 1
    if ($sample.Variant -ceq $fonts) {
        $row.Strategy = 'DirectInclude'
        $row.DeleteSeconds--
        $row.OtherCompileSeconds++
        $row.PlanSeconds++
    }
    $row
})
$removalMedians = @($removal[3,1] | Select-Object * -ExcludeProperty Iteration)
$compareRemoval = { Format-WinLibsPackagingReport $removal $removalMedians 3 $writes $writeMedian -CompareUninstall }
$summary = & $compareRemoval
if ($summary -cnotcontains '| Median | 1 | -1 | 1 | 1 | 1 | 2 | 2 | 1 |' -or
    !($summary -cmatch 'DirectInclude minus Grouped') -or ($summary -cmatch 'Recursive') -or
    !($summary -cmatch '^Grouped met ') -or !($summary -cmatch '^DirectInclude missed ')) {
    throw 'Expected separate compile, input preparation and Delete differences for the uninstall comparison.'
}
$removal[1].Strategy = 'Recursive'
Assert-Rejected $compareRemoval 'Mismatched WinLibs packaging'
$removal[1].Strategy = 'DirectInclude'
$smoke = Format-WinLibsPackagingReport $removal[0,1] ($removal[0,1] | Select-Object * -ExcludeProperty Iteration) 1 $writes[0] $writeMedian -CompareUninstall
if (!($smoke -match 'single round is a smoke test') -or ($smoke -match 'the target')) {
    throw 'A single uninstall comparison must only report a smoke test.'
}
Write-Host '[OK] Paired uninstall strategy order, differences, target reporting and incompatible comparisons.'

# Check the same release assertions used by both readers, including numeric
# versions that disagree with otherwise correct version strings.
$info = @{
    ProductName = 'Fixture'; FileVersion = '1.2.3.4'; ProductVersion = '1.2.3-dev'
    FileMajorPart = 1; FileMinorPart = 2; FileBuildPart = 3; FilePrivatePart = 4
    ProductMajorPart = 1; ProductMinorPart = 2; ProductBuildPart = 3; ProductPrivatePart = 4
}
$checkInfo = { param($data) Assert-ReleaseVersionInfo $data 'fixture' 'Fixture' '1.2.3.4' '1.2.3-dev' }
& $metadataModule $checkInfo $info
foreach ($field in $info.Keys) {
    $wrong = $info.Clone()
    $wrong[$field] = '99'
    Assert-Rejected { & $metadataModule $checkInfo $wrong } 'Expected Fixture'
}
$textFile = Get-Item -LiteralPath $PSCommandPath
$metadata = @{ Name = 'Fixture'; FileVersion = '1.2.3.4'; Version = '1.2.3-dev' }
foreach ($reader in 'PowerShell','Direct') {
    Assert-Rejected { Measure-ReleaseBinaryVersion $textFile $metadata -Reader $reader } 'Expected Fixture'
}

$readers = @(Get-WinLibsPackagingTrials 3 $plain -CompareVersionReaders)
if (($readers.VersionReader -join ',') -cne 'PowerShell,Direct,Direct,PowerShell,PowerShell,Direct' -or
    ($readers.Iteration -join ',') -cne '1,1,2,2,3,3' -or ($readers.Strategy -cne 'DirectInclude') -or
    ($readers.Variant -cne $plain) -or ($readers.BufferMiB -ne 32) -or ($readers.InlineUninstall -contains $true)) {
    throw 'Expected alternating version readers on fresh builds with identical packaging.'
}
Assert-Rejected { Get-WinLibsPackagingTrials 1 $fonts -CompareVersionReaders } 'requires only winlibs-no-fonts'
Assert-Rejected { Get-WinLibsPackagingTrials 1 $plain,$fonts -CompareVersionReaders } 'requires only winlibs-no-fonts'
Assert-Rejected { Get-WinLibsPackagingTrials 1 -CompareVersionReaders -CompareBuffers } 'cannot be combined'
Assert-Rejected { Get-WinLibsPackagingTrials 1 -CompareVersionReaders -CompareUninstall } 'cannot be combined'

# The paired median read difference is 0.2 s, while the two read medians
# differ by 0.1 s. Keep sub-millisecond lookup and comparison differences.
$readerRows = @(foreach ($trial in $readers) {
    $i = $trial.Iteration - 1
    $direct = $trial.VersionReader -ceq 'Direct'
    $read = if ($direct) { @(1.5,1.3,2.2)[$i] } else { @(1,1.4,2)[$i] }
    $row = $samples[0].PSObject.Copy()
    $row.Iteration = $trial.Iteration
    $row.Strategy = $trial.Strategy
    $row | Add-Member BufferMiB $trial.BufferMiB
    $row | Add-Member VersionReader $trial.VersionReader
    $row | Add-Member VersionLookupSeconds $(if ($direct) { 0 } else { 0.000021 })
    $row | Add-Member VersionReadSeconds $read
    $row | Add-Member VersionCompareSeconds $(if ($direct) { 0.000004 } else { 0.000003 })
    $row.VersionCheckSeconds = $read + 0.001
    $row.BinaryCheckSeconds = $row.VersionCheckSeconds + $row.SizeCheckSeconds
    $row.ExitToExtractionSeconds = $row.BinaryCheckSeconds + 0.5
    $row.IterationSeconds = $row.CompileSeconds + $row.ExitToExtractionSeconds + 3
    $row
})
$readerMedians = @($readerRows[3,1] | Select-Object * -ExcludeProperty Iteration)
$readerReport = { Format-WinLibsPackagingReport $readerRows $readerMedians 3 $writes $writeMedian -CompareVersionReaders }
$summary = & $readerReport
if (!($summary -cmatch 'Direct minus PowerShell') -or ($summary -cmatch 'Recursive|qualifies for confirmation') -or
    $summary -cnotcontains '| Median | -0.000021 | 0.2 | 0.000001 | 0.2 | 0.2 | 0 | 0.2 |' -or
    $summary -cnotcontains '| Median | Direct | 0 | 1.5 | 0.000004 | 1.501 |') {
    throw 'Incorrect version reader timings or paired differences.'
}
$single = $readerRows[0,1]
$smoke = Format-WinLibsPackagingReport $single ($single | Select-Object * -ExcludeProperty Iteration) 1 $writes[0] $writeMedian -CompareVersionReaders
if (!($smoke -match 'single round is a smoke test') -or ($smoke -match 'the target')) {
    throw 'A single version reader comparison must only report a smoke test.'
}
foreach ($field in 'InstallerBytes','BufferMiB','VersionReader') {
    $saved = $readerRows[1].$field
    $readerRows[1].$field = if ($field -eq 'VersionReader') { 'PowerShell' } else { $saved + 1 }
    Assert-Rejected $readerReport 'Mismatched version reader'
    $readerRows[1].$field = $saved
}
Write-Host '[OK] Version assertions, reader order, fixed inputs, paired medians and sub-millisecond timings.'

if ($summary -match 'Same-file version reads|Repeat checks') { throw 'Single reads must keep the original report.' }
$repeated = @(Get-WinLibsPackagingTrials 3 $plain -RepeatVersionReads)
if (($repeated | ConvertTo-Json) -cne ($readers | ConvertTo-Json)) {
    throw 'Repeating validation must preserve the original reader schedule and build count.'
}
Assert-Rejected { Get-WinLibsPackagingTrials 1 -RepeatVersionReads -CompareVersionReaders } 'either single or repeated'
Assert-Rejected { Get-WinLibsPackagingTrials 1 -RepeatVersionReads -CompareBuffers } 'cannot be combined'
Assert-Rejected { Get-WinLibsPackagingTrials 1 -RepeatVersionReads -CompareUninstall } 'cannot be combined'
Assert-Rejected { Get-WinLibsPackagingTrials 1 $plain,$fonts -RepeatVersionReads } 'requires only winlibs-no-fonts'

# A measured zero, a sub-millisecond repeat and a slower repeat all carry information.
$repeatRows = @(foreach ($sample in $readerRows) {
    $row = $sample.PSObject.Copy()
    $second = @(0.000012,0,0.000003)[$row.Iteration - 1]
    $row | Add-Member SecondReadSeconds $second
    $row | Add-Member ThirdReadSeconds ($row.VersionReadSeconds + 0.000004)
    $row | Add-Member SecondMinusFirstSeconds ([math]::Round($second - $row.VersionReadSeconds, 6))
    $row | Add-Member ThirdMinusFirstSeconds 0.000004
    $row | Add-Member RepeatChecksSeconds ($row.VersionReadSeconds + 0.001)
    $row.ExitToExtractionSeconds += $row.RepeatChecksSeconds
    $row.IterationSeconds += $row.RepeatChecksSeconds
    $row
})
$repeatMedians = @($repeatRows[3,1] | Select-Object * -ExcludeProperty Iteration)
foreach ($median in $repeatMedians) { $median.SecondReadSeconds = 0.000003 }
$repeatReport = { Format-WinLibsPackagingReport $repeatRows $repeatMedians 3 $writes $writeMedian -RepeatVersionReads }
$summary = & $repeatReport
if ($summary -cnotcontains '| 1 | PowerShell | 1 | 0.000012 | 1.000004 | -0.999988 | 0.000004 |' -or
    $summary -cnotcontains '| 2 | Direct | 1.3 | 0 | 1.300004 | -1.3 | 0.000004 |' -or
    $summary -cnotcontains '| Median | Direct | 1.5 | 0.000003 | 1.500004 | -1.499988 | 0.000004 |' -or
    $summary -cnotcontains '| 1 | PowerShell | 0.125 | 0.25 | 1.001 | 1.251 | 1.001 | 0.25 | 0.125 | 2.752 |' -or
    !($summary -match 'Size \+ version \| Repeat checks \| Output analysis') -or !($summary -match 'Direct minus PowerShell')) {
    throw 'Incorrect same-file read timings, differences or repeat check subtotal.'
}
$single = $repeatRows[0,1]
$smoke = Format-WinLibsPackagingReport $single ($single | Select-Object * -ExcludeProperty Iteration) 1 $writes[0] $writeMedian -RepeatVersionReads
if (!($smoke -match 'single round is a smoke test') -or !($smoke -match 'Same-file version reads') -or ($smoke -match 'the target')) {
    throw 'A single repeated-read round must only report a smoke test.'
}
foreach ($field in 'SecondReadSeconds','ThirdReadSeconds','RepeatChecksSeconds') {
    $saved = $repeatRows[0].$field
    $repeatRows[0].$field = $null
    Assert-Rejected $repeatReport 'Invalid repeated read timing'
    $repeatRows[0].$field = $saved
}
$repeatRows[0].SecondMinusFirstSeconds = 0
Assert-Rejected $repeatReport 'Mismatched same-file read differences'
Write-Host '[OK] Repeated version reads, paired differences, separate overhead and missing observations.'

$resources = @(Get-WinLibsPackagingTrials 3 $plain -CompareVersionResource)
if (($resources.VersionReader -join ',') -cne 'PowerShell,Resource,Resource,PowerShell,PowerShell,Resource' -or
    ($resources.Iteration -join ',') -cne '1,1,2,2,3,3' -or ($resources.Strategy -cne 'DirectInclude') -or
    ($resources.Variant -cne $plain) -or ($resources.BufferMiB -ne 32) -or ($resources.InlineUninstall -contains $true)) {
    throw 'Expected alternating PowerShell and resource reads on independent, identically packaged files.'
}
foreach ($option in 'CompareVersionReaders','RepeatVersionReads','CompareBuffers','CompareUninstall') {
    $conflict = @{ $option = $true }
    Assert-Rejected { Get-WinLibsPackagingTrials 1 -CompareVersionResource @conflict } 'cannot be combined'
    Assert-Rejected { Get-WinLibsPackagingTrials 1 $plain,$fonts -CompareVersionResource @conflict } 'cannot be combined'
}
foreach ($invalid in @($fonts), ($fonts,$plain), ($plain,$plain), ($plain,'w64devkit-fonts')) {
    Assert-Rejected { Get-WinLibsPackagingTrials 1 $invalid -CompareVersionResource } 'requires only winlibs-no-fonts'
}

# Simulate a faster metadata read with all the saved time shifting to 7-Zip.
$resourceRows = @(foreach ($sample in $readerRows) {
    $row = $sample.PSObject.Copy()
    $row | Add-Member ExtractSeconds 3.0
    if ($row.VersionReader -ceq 'Direct') {
        $row.VersionReader = 'Resource'
        $row.VersionReadSeconds = 0.01
        $row.VersionCheckSeconds = 0.011
        $row.BinaryCheckSeconds = 0.261
        $row.ExitToExtractionSeconds = 0.761
        $row.ExtractSeconds += @(0.99,1.39,1.99)[$row.Iteration - 1]
    }
    $row | Add-Member ExitThroughExtractionSeconds ([math]::Round($row.ExitToExtractionSeconds + $row.ExtractSeconds, 3))
    $row.IterationSeconds = $row.CompileSeconds + $row.ExitThroughExtractionSeconds + 1
    $row
})
$resourceMedians = @($resourceRows[3,2] | Select-Object * -ExcludeProperty Iteration)
$resourceReport = { Format-WinLibsPackagingReport $resourceRows $resourceMedians 3 $writes $writeMedian -CompareVersionResource }
$summary = & $resourceReport
if (!($summary -match 'Resource minus PowerShell') -or ($summary -match 'Direct reuses|Same-file version reads') -or
    $summary -cnotcontains '| Median | Resource | 0.761 | 4.39 | 5.151 | 16.151 |' -or
    $summary -cnotcontains '| Median | -0.000021 | -1.39 | 0.000001 | -1.39 | -1.39 | 1.39 | 0 | 0 | 0 |') {
    throw 'Resource comparison must distinguish read changes from end-to-end savings.'
}
$single = $resourceRows[0,1]
$smoke = Format-WinLibsPackagingReport $single ($single | Select-Object * -ExcludeProperty Iteration) 1 $writes[0] $writeMedian -CompareVersionResource
if (!($smoke -match 'single round is a smoke test') -or ($smoke -match 'the target')) { throw 'Expected a resource smoke test.' }
$resourceRows[1].VersionReader = 'Direct'
Assert-Rejected $resourceReport 'Mismatched version reader'
$resourceRows[1].VersionReader = 'Resource'
$saved = $resourceRows[1].ExtractSeconds
$resourceRows[1].ExtractSeconds = $null
Assert-Rejected $resourceReport 'Invalid resource comparison timing'
$resourceRows[1].ExtractSeconds = $saved
Write-Host '[OK] Resource reader order, incompatible options and paired extraction timings.'

# Every pair stays adjacent, with both kit and reader order reversed in round two.
$kits = [string[]]@($plain,$fonts)
$both = @(Get-WinLibsPackagingTrials 3 $kits -CompareVersionResource)
$first = "$plain/PowerShell,$plain/Resource,$fonts/PowerShell,$fonts/Resource"
$second = "$fonts/Resource,$fonts/PowerShell,$plain/Resource,$plain/PowerShell"
$order = $both | ForEach-Object { "$($_.Variant)/$($_.VersionReader)" }
if (($kits -join ',') -cne "$plain,$fonts" -or
    ($order -join ',') -cne "$first,$second,$first" -or
    ($both.Iteration -join ',') -cne '1,1,1,1,2,2,2,2,3,3,3,3' -or
    ($both.Strategy -cne 'DirectInclude') -or ($both.BufferMiB -ne 32) -or ($both.InlineUninstall -contains $true)) {
    throw 'Expected two alternating reader pairs per round on the shared WinLibs stage.'
}
# The larger kit saves 0.5 s in the median pair. Its separate iteration medians differ by 0.15 s.
$bothRows = @(foreach ($trial in $both) {
    $source = $resourceRows | Where-Object { $_.Iteration -eq $trial.Iteration -and $_.VersionReader -ceq $trial.VersionReader }
    $row = $source.PSObject.Copy()
    if ($trial.Variant -ceq $fonts) {
        $row.Variant = $fonts
        $row.InputBytes++
        $row.InstallerBytes++
        if ($trial.VersionReader -ceq 'Resource') {
            $delta = @(0.25,-1,-0.5)[$row.Iteration - 1]
            $row.ExtractSeconds += $delta
            $row.ExitThroughExtractionSeconds += $delta
            $row.IterationSeconds += $delta
        }
    }
    $row
})
$bothMedians = @($bothRows[3,5,6,7] | Select-Object * -ExcludeProperty Iteration)
$bothReport = { Format-WinLibsPackagingReport $bothRows $bothMedians 3 $writes $writeMedian -CompareFonts -CompareVersionResource }
$summary = & $bothReport
$sections = ($summary -join "`n") -split '(?m)^## WinLibs packaging '
if ($sections.Count -ne 3 -or !$sections[1].Contains("($plain)") -or !$sections[2].Contains("($fonts)") -or
    !$sections[1].Contains('| Median | -0.000021 | -1.39 | 0.000001 | -1.39 | -1.39 | 1.39 | 0 | 0 | 0 |') -or
    !$sections[2].Contains('| Median | -0.000021 | -1.39 | 0.000001 | -1.39 | -1.39 | 1.24 | -0.5 | 0 | -0.5 |') -or
    @($summary -cmatch 'Resource minus PowerShell').Count -ne 2 -or
    @($summary -cmatch '^### Sequential write reference').Count -ne 1) {
    throw 'Expected independent paired medians for each kit and a single write reference table.'
}
$smoke = Format-WinLibsPackagingReport $bothRows[0..3] ($bothRows[0..3] | Select-Object * -ExcludeProperty Iteration) 1 `
    $writes[0] $writeMedian -CompareFonts -CompareVersionResource
if (@($smoke -match 'single round is a smoke test').Count -ne 2 -or ($smoke -match 'the target')) {
    throw 'A single round must be a smoke test for each kit.'
}
Assert-Rejected { Format-WinLibsPackagingReport $bothRows[0..10] $bothMedians 3 $writes $writeMedian -CompareFonts -CompareVersionResource } 'Incomplete'
$bothMedians[0].Variant = $plain
Assert-Rejected $bothReport 'Expected one median per version reader'
$bothMedians[0].Variant = $fonts
$bothRows[4].InstallerBytes--
Assert-Rejected $bothReport 'Mismatched version reader'
$bothRows[4].InstallerBytes++
$bothRows[2],$bothRows[3] = $bothRows[3],$bothRows[2]
Assert-Rejected $bothReport 'Mismatched version reader'
$bothRows[2],$bothRows[3] = $bothRows[3],$bothRows[2]
$writes[1].Bytes++
Assert-Rejected $bothReport 'Mismatched WinLibs sequential write'
$writes[1].Bytes--
Write-Host '[OK] Both WinLibs variants retain their own reader pairs, sizes and medians on one runner.'

$buffers = @(Get-WinLibsPackagingTrials 3 $plain -CompareBuffers)
if (($buffers.BufferMiB -join ',') -cne '32,4,64,16,4,16,32,64,16,64,4,32' -or
    ($buffers.Iteration -join ',') -cne '1,1,1,1,2,2,2,2,3,3,3,3' -or
    ($buffers.Variant -cne $plain) -or ($buffers.Strategy -cne 'DirectInclude') -or
    ($buffers.InlineUninstall -contains $true)) {
    throw 'Expected four rotating DirectInclude buffer sizes on the no-fonts kit.'
}
Assert-Rejected { Get-WinLibsPackagingTrials 1 $fonts -CompareBuffers } 'requires only winlibs-no-fonts'
Assert-Rejected { Get-WinLibsPackagingTrials 1 $plain,$fonts -CompareBuffers } 'requires only winlibs-no-fonts'
Assert-Rejected { Get-WinLibsPackagingTrials 1 $plain -CompareBuffers -CompareUninstall } 'cannot be combined'

# The 4 MiB paired median differs from the difference of medians. 16 MiB
# meets both thresholds exactly. 64 MiB compiles faster but takes longer overall.
$bufferRows = @(foreach ($trial in $buffers) {
    $i = $trial.Iteration - 1
    $row = $samples[0].PSObject.Copy()
    $row.Iteration = $trial.Iteration
    $row.Strategy = 'DirectInclude'
    $row | Add-Member BufferMiB $trial.BufferMiB
    $row | Add-Member PeakWorkingSetBytes (100MB + $trial.BufferMiB * 1MB)
    $base = @(10,14,20)[$i]
    $delta = switch ($trial.BufferMiB) {
        32 { 0 }
        4  { @(5,-1,2)[$i] }
        16 { -0.5 }
        64 { -1 }
    }
    $row.CompileSeconds = $base + $delta
    $row.AfterScriptSeconds = $row.CompileSeconds - 6
    if ($trial.BufferMiB -eq 4) {
        $row.SizeCheckSeconds += 0.125
        $row.VersionCheckSeconds += 0.5
        $row.BinaryCheckSeconds += 0.625
        $row.ExitToExtractionSeconds += 0.625
    }
    $row.IterationSeconds = $base + 3
    if ($trial.BufferMiB -eq 64) { $row.IterationSeconds += 0.1 }
    $row
})
$bufferMedians = @($bufferRows[1,5,6,7] | Select-Object * -ExcludeProperty Iteration)
$bufferReport = { Format-WinLibsPackagingReport $bufferRows $bufferMedians 3 $writes $writeMedian -CompareBuffers }
$summary = & $bufferReport
if (@($summary -cmatch '^### (4|16|64) MiB minus 32 MiB').Count -ne 3 -or
    $summary -cnotcontains '| Median | 0 | 0 | 2 | 0 | 0 | 2 | 0 | 0.125 | 0.5 | 0.625 |' -or
    $summary -cnotcontains '| Median | 0 | 0 | -1 | 0 | 0 | -1 | 0.1 | 0 | 0 | 0 |' -or
    $summary -cnotcontains '| 1 | 4 | 0.125 | 0.375 | 1.25 | 1.625 | 0.25 | 0.125 | 2.125 |' -or
    $summary -cnotcontains '| Median | 32 | 0.125 | 0.25 | 0.75 | 1 | 0.25 | 0.125 | 1.5 |' -or
    @($summary -cmatch 'qualifies for confirmation').Count -ne 1 -or
    !($summary -cmatch '^16 MiB qualifies') -or !($summary -cmatch '^4 MiB missed the target') -or
    !($summary -cmatch '^32 MiB met the target') -or !($summary -cmatch 'Peak working set') -or
    $summary -cnotcontains '| Median | 32 | 3 | 1 | 50 | 1 | 132 |') {
    throw 'Incorrect per-buffer summaries, paired timings, peak memory or confirmation criteria.'
}
$smoke = Format-WinLibsPackagingReport $bufferRows[0..3] ($bufferRows[0..3] | Select-Object * -ExcludeProperty Iteration) 1 $writes[0] $writeMedian -CompareBuffers
if (!($smoke -match 'single round is a smoke test') -or ($smoke -match 'the target|qualifies for confirmation')) {
    throw 'A single buffer round must only report a smoke test.'
}
Assert-Rejected { Format-WinLibsPackagingReport $bufferRows[0..10] $bufferMedians 3 $writes $writeMedian -CompareBuffers } 'Incomplete'
$bufferRows[3].OutputGrowthSeconds = $null
if ((& $bufferReport) -cnotcontains '| Median | 0 | 0 | -0.5 | — | 0 | -0.5 | 0 | 0 | 0 | 0 |') {
    throw 'A missed growth observation must leave the paired compilation times available.'
}
foreach ($row in $bufferRows + $bufferMedians) { $row.OutputGrowthSeconds = $null }
if ((& $bufferReport) -cnotcontains '| Median | 0 | 0 | 2 | — | 0 | 2 | 0 | 0.125 | 0.5 | 0.625 |') {
    throw 'Missing growth in all rounds must preserve the measured exit-to-extraction differences.'
}
$bufferRows[3].IterationSeconds = $null
if ((& $bufferReport) -cmatch 'qualifies for confirmation') {
    throw 'Missing verified iteration time must prevent qualification.'
}
$bufferRows[1].InstallerBytes++
Assert-Rejected $bufferReport 'Mismatched NSIS buffer'
$bufferRows[1].InstallerBytes--
$bufferRows[0], $bufferRows[1] = $bufferRows[1], $bufferRows[0]
Assert-Rejected $bufferReport 'Mismatched NSIS buffer'
Write-Host '[OK] Rotating output buffers, paired medians, compiler memory and full-iteration timing criteria.'

$samples[5].OutputGrowthSeconds = $null
if ((& $report) -cnotcontains '| Median | 1 | 0 | 1 | — | 0 | 2 | 2 |') {
    throw 'Missing growth should affect only its own median.'
}
$writes[1].Bytes = 204
Assert-Rejected $report 'Mismatched WinLibs sequential write'
$writes[1].Bytes = 203
$samples[2].InputBytes++
Assert-Rejected $report 'Mismatched WinLibs packaging'
$samples[2].InputBytes--
$samples[2], $samples[3] = $samples[3], $samples[2]
Assert-Rejected $report 'Mismatched WinLibs packaging'

$pair = $samples[0,1]
$smoke = Format-WinLibsPackagingReport $pair ($pair | Select-Object * -ExcludeProperty Iteration) 1 $writes[0] $writeMedian -CompareFonts
if (!($smoke -match 'single round is a smoke test') -or ($smoke -match 'the target')) {
    throw 'A single paired round must only report a smoke test.'
}
$pair[1].Variant = $plain
$pair[1].Strategy = 'Recursive'
$pair[1].InputBytes = $pair[0].InputBytes
$normal = Format-WinLibsPackagingReport $pair ($pair | Select-Object * -ExcludeProperty Iteration) 1 $writes[0] $writeMedian
if (!($normal -match 'Recursive packaging increased median compilation time by 5 s') -or
    @($normal -cmatch '^\| Round \| Strategy \|').Count -ne 4 -or ($normal -match 'Paired differences')) {
    throw 'The default packaging comparison must still compare both strategies.'
}
Write-Host '[OK] WinLibs strategy and font comparisons, paired medians, missing observations and write sizes.'
