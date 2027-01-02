#requires -Version 7.0
# Test-ReleaseReadinessFixtures.ps1 supplies the inert SDK, both projects and
# a disposable parent. Never query the real runner, repository or antivirus.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$FixtureRoot,
    [Parameter(Mandatory)][string]$BdsRoot,
    [Parameter(Mandatory)][string]$BdsCommonDir
)
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$checkout = (New-Item -ItemType Directory -Path "$FixtureRoot/source checkout").FullName
$runner = (New-Item -ItemType Directory -Path "$FixtureRoot/runner kit").FullName
Copy-Item -LiteralPath "$FixtureRoot/Source", "$FixtureRoot/scripts" -Destination $checkout -Recurse
Copy-Item -LiteralPath "$PSScriptRoot/../Test-DelphiRunner.ps1" -Destination "$checkout/scripts"
$probe = "$checkout/scripts/Test-DelphiRunner.ps1"
$sha = '0123456789abcdef0123456789abcdef01234567'
$options = @{ BdsRoot = $BdsRoot; BdsCommonDir = $BdsCommonDir; ExpectedCommit = $sha; RunnerRoot = $runner }
$null = [IO.Directory]::CreateDirectory("$runner/bin")
foreach ($file in 'config.cmd','run.cmd','bin/Runner.Listener.exe','bin/Runner.Worker.exe') {
    [IO.File]::WriteAllText("$runner/$file", 'inert runner fixture')
}

function Invoke-RunnerFixtureGit {
    $global:LASTEXITCODE = 0
    if ($args[0] -cne '--no-optional-locks' -or $args[1] -cne '-C' -or $args[2] -cne $checkout) {
        throw 'Unexpected or writable Git invocation.'
    }
    switch -CaseSensitive ($args[3..($args.Count - 1)] -join ' ') {
        'rev-parse --show-toplevel' {
            if ($case -eq 'other-root') { return $FixtureRoot }
            return $checkout.Replace('\','/')
        }
        'rev-parse --verify HEAD' {
            if ($case -eq 'wrong-head') { return 'b' * 40 }
            return $sha
        }
        '-c core.fsmonitor=false status --porcelain=v1 --untracked-files=all' {
            if ($case -eq 'dirty') { '?? untracked.txt' }
            if ($case -eq 'git-error') { $global:LASTEXITCODE = 1 }
        }
        default { throw 'Unexpected runner Git command.' }
    }
}
function Get-FixtureProtection {
    if ($case -eq 'no-status') { throw 'No fixture provider.' }
    if ($case -eq 'empty-status') { return }
    if ($case -eq 'partial-status') { return [pscustomobject]@{ AMServiceEnabled = $true } }
    [pscustomobject]@{
        AMServiceEnabled = $case -ne 'service-off'
        AntivirusEnabled = $case -ne 'antivirus-off'
        RealTimeProtectionEnabled = $case -ne 'realtime-off'
    }
}
Set-Alias -Name git -Value Invoke-RunnerFixtureGit -Scope Local
Set-Alias -Name Get-MpComputerStatus -Value Get-FixtureProtection -Scope Local

function Assert-RunnerResult([string]$Case, [string]$Expected, [switch]$Success) {
    $messages = [Collections.Generic.List[string]]::new()
    $failed = $false
    try {
        & $probe @options 3>&1 6>&1 | ForEach-Object { $messages.Add([string]$_) }
    } catch {
        $failed = $true
        $messages.Add($_.Exception.Message)
    }
    $text = $messages -join ' '
    if ($failed -eq $Success.IsPresent -or !$text.Contains($Expected) -or
        ($Success -and (!$text.Contains('2 VCL styles and 6 resource scripts') -or !$text.Contains($sha)))) {
        throw "Unexpected result for $Case. $text"
    }
}

$previousExit = Get-Variable -Name LASTEXITCODE -Scope Global -ErrorAction Ignore -ValueOnly
$previous = @{}
try {
    foreach ($key in 'APPDATA','LOCALAPPDATA','TEMP') {
        $previous[$key] = [Environment]::GetEnvironmentVariable($key)
        [Environment]::SetEnvironmentVariable($key, $FixtureRoot)
    }
    $before = Get-FixtureState
    Assert-RunnerResult ready 'Runner layout checked' -Success
    # Check account discovery as the future workflow would see it, without
    # passing explicit locations or relying on Delphi on the test machine.
    $previous.BDS = $env:BDS
    $previous.BDSCOMMONDIR = $env:BDSCOMMONDIR
    $env:BDS = (Get-Item -LiteralPath $BdsRoot).FullName
    $env:BDSCOMMONDIR = $BdsCommonDir
    $options.Remove('BdsRoot')
    $options.Remove('BdsCommonDir')
    Assert-RunnerResult account-discovery 'Runner layout checked' -Success
    Assert-RunnerResult other-root 'dedicated Dev-Cpp Git checkout'
    Assert-RunnerResult wrong-head 'expected source commit'
    Assert-RunnerResult dirty 'fresh, clean checkout'
    Assert-RunnerResult git-error 'fresh, clean checkout'
    Assert-RunnerResult no-status 'Cannot read Microsoft Defender status'
    Assert-RunnerResult empty-status 'single Microsoft Defender status report'
    Assert-RunnerResult partial-status 'did not confirm AntivirusEnabled'
    Assert-RunnerResult service-off 'AMServiceEnabled'
    Assert-RunnerResult antivirus-off 'AntivirusEnabled'
    Assert-RunnerResult realtime-off 'RealTimeProtectionEnabled'
    $env:LOCALAPPDATA = "$FixtureRoot/missing"
    Assert-RunnerResult missing-profile 'Missing LOCALAPPDATA'
    $env:LOCALAPPDATA = $FixtureRoot
    $options.Remove('RunnerRoot')
    Assert-RunnerResult before-extraction '[SKIP]' -Success
    $options.Remove('ExpectedCommit')
    Assert-RunnerResult inventory-only 'No approved source commit supplied' -Success
    $options.ExpectedCommit = $sha
    $options.RunnerRoot = $checkout
    Assert-RunnerResult nested 'standalone runner directory'
    $options.RunnerRoot = $runner
    if (Compare-Object $before (Get-FixtureState)) { throw 'Runner preflight changed files.' }

    [IO.File]::WriteAllText("$runner/.credentials", 'fixture')
    $lock = [IO.File]::Open("$runner/.credentials", 'Open', 'Read', 'None')
    try { Assert-RunnerResult existing 'Existing runner state' }
    finally { $lock.Dispose() }
    [IO.File]::Delete("$runner/.credentials")
    [IO.File]::WriteAllText("$runner/.runner", 'fixture')
    Assert-RunnerResult registered 'Existing runner state'
    [IO.File]::Delete("$runner/.runner")
    [IO.File]::WriteAllText("$runner/bin/Runner.Worker.exe", '')
    Assert-RunnerResult incomplete 'Missing or invalid runner file bin/Runner.Worker.exe'
    $options.Remove('RunnerRoot')
    [IO.File]::WriteAllText("$checkout/Source/Icons.rc", '')
    Assert-RunnerResult missing-resource 'Missing or empty build input Icons.rc'
    $null = [IO.Directory]::CreateDirectory("$checkout/build")
    Assert-RunnerResult stale 'fresh, clean checkout'
    Write-Host '[OK] Offline Delphi runner checkout, profile, Defender, unpacked runner and shared readiness checks.'
} finally {
    # PowerShell can coerce a null .NET string argument to an empty string.
    # Preserve the difference between an absent and an empty account setting.
    foreach ($key in $previous.Keys) {
        if ($null -eq $previous[$key]) { Remove-Item -LiteralPath "Env:$key" -ErrorAction Ignore }
        else { [Environment]::SetEnvironmentVariable($key, $previous[$key]) }
    }
    $global:LASTEXITCODE = $previousExit
}
