#requires -Version 7.0
# Private release trials only. Never run anything from a ZIP during inventory.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/ToolchainArchives.psm1" -Scope Local

function Assert-WinLibsPair($Spec) {
    $roots = @{ x86 = 'mingw32'; x64 = 'mingw64' }
    $pins = $Spec.packages
    if ($Spec.defaultRuntime -cne 'ucrt' -or $pins.Count -ne 2 -or
        ($pins.host | Sort-Object) -join ',' -cne 'x64,x86' -or
        $pins[0].url.Split('/')[-1] -eq $pins[1].url.Split('/')[-1]) {
        throw 'Expected two independent WinLibs UCRT downloads.'
    }
    foreach ($pkg in $pins) {
        Assert-ReleaseAsset $pkg
        if ($pkg.format -cne 'zip' -or $pkg.runtime -cne 'ucrt' -or $pkg.root -cne $roots[$pkg.host] -or
            $pkg.installDirectory -cne "toolchains/winlibs/ucrt/$($pkg.host)" -or
            $pkg.targets.Count -ne 1 -or $pkg.targets[0] -cne $pkg.host) { throw 'Unexpected WinLibs ZIP layout.' }
    }
}

# In the combined trial the two downloads overlap the normal Delphi import.
# Only pass the pins and cache directory into the workers. Join even on failure.
function Invoke-WinLibsParallelSetup($Spec, [string]$Cache, [scriptblock]$ImportApplications, [switch]$Offline) {
    Assert-WinLibsPair $Spec
    $jobs = @()
    try {
        foreach ($pkg in $Spec.packages) {
            $jobs += Start-ThreadJob -ArgumentList $PSScriptRoot,$pkg,$Cache,$Offline.IsPresent -ScriptBlock {
                param($scripts,$pin,$directory,$localOnly)
                $ErrorActionPreference = 'Stop'
                Import-Module "$scripts/ToolchainArchives.psm1"
                Get-ReleaseArchive $pin $directory -Offline:$localOnly
            }
        }
        & $ImportApplications
        $null = Wait-Job -Job $jobs
        foreach ($job in $jobs) {
            $result = @(Receive-Job -Job $job -ErrorAction Stop)
            if ($job.State -ne 'Completed' -or $result.Count -ne 1 -or ![IO.File]::Exists($result[0])) {
                throw 'Incomplete WinLibs download.'
            }
        }
    } finally {
        if ($jobs.Count) { Remove-Job -Job $jobs -Force }
    }
}

function Read-WinLibsBenchmarkArchives($Spec, [string]$Cache, [string]$Root, [string]$Reader, [switch]$Offline) {
    Assert-WinLibsPair $Spec
    $sizes = [Collections.Generic.Dictionary[string,long]]::new([StringComparer]::Ordinal)
    $sources = foreach ($pkg in $Spec.packages) {
        $archive = Get-ReleaseArchive $pkg $Cache -Offline:$Offline
        # Run the same independent 7-Zip preflight as full staging, including
        # Windows name collisions, links and file/directory conflicts.
        $listing = Get-CheckedArchiveEntries $Reader '-tzip' $archive ([Diagnostics.Stopwatch]::StartNew())
        $prefix = "$($pkg.root)/"
        foreach ($item in $listing) {
            $name = $item.Groups[1].Value.Replace('\','/')
            $details = $item.Groups[2].Value
            $directory = $details -match '(?m)^(Folder = \+|Attributes = D|Mode = d)'
            if ($directory -and $name.TrimEnd('/') -ceq $pkg.root) { continue }
            if (!$name.StartsWith($prefix,[StringComparison]::Ordinal) -or
                $name -cnotmatch '\A[A-Za-z0-9._+@/ \[\]()-]+\z' -or $name -match '/(\.{0,2}/|[^/]*[. ](/|$))') {
                throw "Unexpected WinLibs ZIP path '$name'."
            }
            if ($directory) { continue }
            if ($details -notmatch '(?m)^Size = ([0-9]+)\r?$') { throw "Unknown size for '$name'." }
            $sizes.Add("$($pkg.installDirectory)/" + $name.Substring($prefix.Length), [long]$Matches[1])
        }
        @{ Package = $pkg; Archive = $archive }
    }
    # NSIS embeds x86 DLLs built with GCC. Keep only their C build inputs and
    # runtime DLLs. No x64 compiler, debugger, C++ headers, examples or docs.
    $compilerInput = '(?ix)\A(?:
        (?:i686-w64-mingw32/)?bin/(?:[^/]+\.dll|(?:i686-w64-mingw32-)?(?:gcc|as|ld|ld\.bfd)\.exe)
        |(?:libexec|lib)/gcc/i686-w64-mingw32/[^/]+/
          (?:include(?:-fixed)?/.+|(?:cc1|collect2|lto-wrapper|lto1)\.exe|[^/]+\.(?:o|a|dll))
        |(?:i686-w64-mingw32/)?include/(?!c\+\+/).+\.(?:h|inl|inc|def)
        |(?:i686-w64-mingw32/)?lib/(?:[^/]+\.o|lib(?:mingw32|mingwex|moldname|ucrt[^/]*|msvcrt[^/]*|
          kernel32|user32|advapi32|shell32|bcrypt|crypt32|pthread|winpthread|gcc[^/]*)\.a)
    )\z'
    $results = @($sources | ForEach-Object -ThrottleLimit 2 -Parallel {
        Set-StrictMode -Version 3.0
        $ErrorActionPreference = 'Stop'
        $pkg = $_.Package
        $prefix = "$($pkg.root)/"
        $expected = $using:sizes
        $files = [Collections.Generic.List[object]]::new()
        $selected = [Collections.Generic.List[string]]::new()
        try {
            $zip = [IO.Compression.ZipFile]::OpenRead($_.Archive)
            try {
                $sha = [Security.Cryptography.IncrementalHash]::CreateHash('SHA256')
                $buffer = [byte[]]::new(128KB)
                $materialize = [regex]::new($using:compilerInput)
                try {
                    foreach ($entry in $zip.Entries) {
                        if (!$entry.FullName.StartsWith($prefix,[StringComparison]::Ordinal)) {
                            throw "Unexpected ZIP root in '$($entry.FullName)'."
                        }
                        if (!$entry.Name -and !$entry.Length) { continue }
                        $relative = $entry.FullName.Substring($prefix.Length)
                        $name = "$($pkg.installDirectory)/$relative"
                        if (!$expected.ContainsKey($name) -or $entry.Length -ne $expected[$name]) {
                            throw "ZIP entry differs from the checked listing: '$name'."
                        }
                        # Decompress once. Measure the actual byte count even
                        # for entries that will never touch the build disk.
                        $inputStream = $entry.Open()
                        $output = $null
                        try {
                            if ($pkg.host -ceq 'x86' -and $materialize.IsMatch($relative)) {
                                $target = [IO.Path]::Combine($using:Root, $name)
                                $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
                                $output = [IO.File]::Open($target, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
                                $selected.Add($name)
                            }
                            $size = 0L
                            while (($n = $inputStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                                $size += $n
                                if ($size -gt $entry.Length) { throw "Oversized ZIP entry '$name'." }
                                $sha.AppendData($buffer, 0, $n)
                                if ($output) { $output.Write($buffer, 0, $n) }
                            }
                            if ($size -ne $entry.Length) { throw "Incomplete ZIP entry '$name'." }
                        } finally {
                            $inputStream.Dispose()
                            if ($output) { $output.Dispose() }
                        }
                        $hash = [BitConverter]::ToString($sha.GetHashAndReset()).Replace('-','').ToLowerInvariant()
                        $files.Add([ordered]@{ path = $name; size = $size; sha256 = $hash })
                    }
                } finally { $sha.Dispose() }
            } finally { $zip.Dispose() }
            @{ Files = $files; Selected = $selected; Failure = $null }
        } catch { @{ Failure = $_.Exception.Message } }
    })
    if ($results.Count -ne 2) { throw 'Incomplete WinLibs ZIP scan.' }
    $records = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $materialized = [Collections.Generic.List[string]]::new()
    foreach ($result in $results) {
        if ($result.Failure) { throw $result.Failure }
        foreach ($file in $result.Files) { $records.Add($file.path, $file) }
        $materialized.AddRange($result.Selected)
    }
    if ($records.Count -ne $sizes.Count) { throw 'Incomplete WinLibs inventory.' }
    @{ Records = $records; Sizes = $sizes; Materialized = $materialized }
}

Export-ModuleMember -Function Invoke-WinLibsParallelSetup, Read-WinLibsBenchmarkArchives
