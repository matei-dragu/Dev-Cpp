#requires -Version 5.1
# Download and unpack pinned release assets. Never launch a toolchain installer.
Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'
$downloadSeconds = 180
$extractSeconds = 120

function Assert-ReleaseAsset($Asset) {
    if ($Asset.url -cnotmatch '^https://[^/?#\s]+/(?:[^?#\s]+/)?[a-zA-Z0-9][a-zA-Z0-9_.+-]*$' -or
        $Asset.sha256 -notmatch '^[0-9a-f]{64}$') {
        throw "Invalid HTTPS release URL or SHA-256 for '$($Asset.url)'."
    }
}

function Save-ReleaseDownload([string]$Url, [string]$File, [string]$Name) {
    # Use one deadline for connection, redirects and streaming the entire body.
    Add-Type -AssemblyName System.Net.Http
    $client = [Net.Http.HttpClient]::new()
    try {
        $client.Timeout = [Threading.Timeout]::InfiniteTimeSpan
        $client.DefaultRequestHeaders.UserAgent.ParseAdd('Dev-Cpp-Toolchains/1.0')
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            Write-Host "  Downloading $Name (attempt $attempt/3, $downloadSeconds second limit)"
            $deadline = [Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds($downloadSeconds))
            $response = $null
            $output = $null
            try {
                $response = $client.GetAsync($Url, [Net.Http.HttpCompletionOption]::ResponseHeadersRead,
                    $deadline.Token).GetAwaiter().GetResult()
                $null = $response.EnsureSuccessStatusCode()
                $source = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
                $output = [IO.File]::Create($File)
                # .NET Framework streams can ignore cancellation during a blocked read.
                # Stop waiting at the deadline even if the copy has yet to complete.
                $copy = $source.CopyToAsync($output, 81920, $deadline.Token)
                $timeout = [Threading.Tasks.Task]::Delay(-1, $deadline.Token)
                $null = [Threading.Tasks.Task]::WhenAny($copy, $timeout).GetAwaiter().GetResult()
                $deadline.Token.ThrowIfCancellationRequested()
                $null = $copy.GetAwaiter().GetResult()
                return
            } catch [Net.Http.HttpRequestException], [OperationCanceledException], [IO.IOException] {
                if ($response -and !$response.IsSuccessStatusCode -and
                    [int]$response.StatusCode -notin 408, 429, 500, 502, 503, 504) { throw }
                $reason = if ($deadline.IsCancellationRequested) { "timed out after $downloadSeconds seconds" }
                          else { $_.Exception.Message }
                if ($attempt -eq 3) { throw "Download of $Name failed after $attempt attempts. $reason" }
                Write-Warning "Download of $Name failed. $reason Retrying."
            } finally {
                if ($response) { $response.Dispose() }
                if ($output) { $output.Dispose() }
                $deadline.Dispose()
            }
            Start-Sleep -Seconds (2 * $attempt)
        }
    } finally {
        $client.Dispose()
    }
}

function Get-ReleaseArchive($Asset, [string]$Cache, [switch]$Offline) {
    Assert-ReleaseAsset $Asset
    $name = $Asset.url.Split('/')[-1]
    $path = Join-Path $Cache $name
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $Asset.sha256) {
            Write-Verbose "Verified cached $name"
            return $path
        }
        if ($Offline) { throw "SHA-256 mismatch for cached $path." }
        Write-Warning "Invalid cached $name. Downloading a replacement."
    }
    if ($Offline) { throw "Missing offline archive $path." }

    [IO.Directory]::CreateDirectory($Cache) | Out-Null
    $partial = Join-Path $Cache ([IO.Path]::GetRandomFileName())
    try {
        $timer = [Diagnostics.Stopwatch]::StartNew()
        Save-ReleaseDownload $Asset.url $partial $name
        if ((Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash -ne $Asset.sha256) {
            throw "SHA-256 mismatch for downloaded $name."
        }
        Move-Item -LiteralPath $partial -Destination $path -Force
        Write-Host ('  [OK] Downloaded and verified {0} in {1:N1}s' -f $name, $timer.Elapsed.TotalSeconds)
    } finally {
        if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force }
    }
    return $path
}

function Invoke-ArchiveCommand([string]$Program, [string[]]$Arguments, [Diagnostics.Stopwatch]$Timer) {
    # Listing and extraction share the same budget for each archive.
    $remaining = $extractSeconds * 1000 - $Timer.ElapsedMilliseconds
    if ($remaining -le 0) { throw "Archive processing exceeded $extractSeconds seconds." }
    $start = [Diagnostics.ProcessStartInfo]::new($Program)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    if ($PSVersionTable.PSVersion.Major -ge 7) {
        foreach ($arg in $Arguments) { $start.ArgumentList.Add($arg) }
    } else {
        # Windows PowerShell 5.1 lacks ArgumentList. Paths cannot contain quotes.
        $start.Arguments = '"' + ($Arguments -join '" "') + '"'
    }
    $process = [Diagnostics.Process]::Start($start)
    try {
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit([int]$remaining)) {
            throw "Timed out after $extractSeconds seconds running $Program $Arguments."
        }
        if (!$stdout.Wait(5000) -or !$stderr.Wait(5000)) { throw "Timed out reading output from $Program." }
        if ($process.ExitCode -ne 0) {
            throw "$Program $Arguments exited with $($process.ExitCode). $($stderr.Result)"
        }
        return $stdout.Result
    } finally {
        if (!$process.HasExited) {
            if ($PSVersionTable.PSVersion.Major -ge 7) { $process.Kill($true) }
            else { $process.Kill() }
            $null = $process.WaitForExit(5000)
        }
        $process.Dispose()
    }
}

function Get-ArchiveReader($Config, [string]$Downloads, [string]$Workspace, [switch]$Offline, [switch]$ForWindowsInstaller) {
    $arch = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString().ToLowerInvariant()
    if ($env:OS -eq 'Windows_NT') { $os = 'windows' }
    elseif ($IsLinux) { $os = 'linux' }
    elseif ($IsMacOS) { $os = 'macos' }
    else { throw 'Unsupported extraction platform.' }
    $platform = "$os-$arch"
    if ($ForWindowsInstaller) {
        if ($os -ne 'windows') { throw 'The bundled w64devkit reader requires Windows.' }
        # Ship the same x64 reader on every build host.
        $platform = 'windows-x64'
    }
    $asset = $Config.packages[$platform]
    if (!$asset) { throw "No 7-Zip release configured for $platform." }
    $archive = Get-ReleaseArchive $asset (Join-Path $Downloads '7zip') -Offline:$Offline

    # Always extract the pinned reader without launching its installer.
    $dir = Join-Path $Workspace '7zip'
    [IO.Directory]::CreateDirectory($dir) | Out-Null
    $timer = [Diagnostics.Stopwatch]::StartNew()
    if ($os -eq 'windows') {
        $reader = Join-Path $dir '7z.exe'
        $members = @('7z.exe', '7z.dll')
        if ($ForWindowsInstaller) { $members += 'License.txt' }
        # Windows Server 2022 ships tar without LZMA support. Use an installed
        # 7-Zip only to unpack the verified reader used for all toolchains.
        $bootstrap = Join-Path $env:ProgramFiles '7-Zip\7z.exe'
        if (!(Test-Path -LiteralPath $bootstrap -PathType Leaf)) {
            $bootstrap = Get-Command 7z.exe -CommandType Application -ErrorAction SilentlyContinue |
                Select-Object -First 1 -ExpandProperty Source
        }
        if ($bootstrap) {
            Write-Host "  Unpacking 7-Zip $($Config.version) with $bootstrap"
            $null = Invoke-ArchiveCommand $bootstrap (@('e', '-t7z', '-y', '-bso0', "-o$dir", $archive) + $members) $timer
        } else {
            Write-Host "  Unpacking 7-Zip $($Config.version) with tar.exe"
            $null = Invoke-ArchiveCommand 'tar.exe' (@('-xf', $archive, '-C', $dir) + $members) $timer
        }
        if (!(Test-Path -LiteralPath $reader -PathType Leaf) -or
            !(Test-Path -LiteralPath (Join-Path $dir '7z.dll') -PathType Leaf)) {
            throw "Could not unpack 7-Zip $($Config.version) on $platform. Install 7-Zip or use tar.exe with LZMA support."
        }
    } else {
        $reader = Join-Path $dir '7zz'
        $null = Invoke-ArchiveCommand 'tar' @('-xf', $archive, '-C', $dir) $timer
        if (!(Test-Path -LiteralPath $reader -PathType Leaf)) {
            throw "Could not unpack 7-Zip $($Config.version) with tar on $platform."
        }
    }
    return $reader
}

function Get-CheckedArchiveEntries($Reader, $Type, $Archive, $Timer) {
    $listing = Invoke-ArchiveCommand $Reader @('l', $Type, '-ba', '-slt', '-sccUTF-8', $Archive) $Timer
    $entries = [regex]::Matches($listing, '(?m)^Path = ([^\r\n]+)((?:\r?\n[^\r\n]+)*)')
    if (!$entries.Count) { throw "No entries found in $Archive." }
    # Detect collisions before 7-Zip can silently overwrite files on Windows.
    # Some archives have both Bin/ and bin/ with disjoint contents. TDM also
    # deliberately overlays separate TAR components in manifest order.
    $files = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $dirs = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $entries) {
        $name = $entry.Groups[1].Value.Replace('\','/')
        if ($name -match '(^/|[:*?"<>|\x00-\x1f]|[. ](/|$)|//|(^|/)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|/|$))') {
            throw "Unsafe archive path '$name'."
        }
        if ($entry.Groups[2].Value -match '(?m)^(Folder = \+|Attributes = D|Mode = d)') {
            $null = $dirs.Add($name.TrimEnd('/'))
        } elseif (!$files.Add($name)) {
            throw "Duplicate archive file '$name'."
        }
        # ZIP archives can omit directory entries. Include implicit parents.
        while (($slash = $name.LastIndexOf('/')) -gt 0) {
            $name = $name.Substring(0, $slash)
            if (!$dirs.Add($name)) { break }
        }
    }
    if ($files.Overlaps($dirs)) {
        throw "Conflicting file and directory paths in $Archive."
    }
    if ($listing -match '(?m)^(Symbolic Link|Hard Link) = [^\r\n]|^Attributes = .* l[rwx-]') {
        throw "Link entries are not allowed in $Archive."
    }
    # TAR payloads may only contain regular files and directories.
    if ($Type -eq '-ttar' -and [regex]::Matches($listing, '(?m)^Mode = [-d]').Count -ne $entries.Count) {
        throw "Unexpected entry type in $Archive."
    }
    return ,$entries
}

function Expand-CheckedArchive($Reader, $Type, $Archive, $Destination, $Timer) {
    $null = Get-CheckedArchiveEntries $Reader $Type $Archive $Timer
    $null = Invoke-ArchiveCommand $Reader @('x', $Type, '-y', '-bso0', "-o$Destination", $Archive) $Timer
}

function Expand-TdmArchive([string]$Reader, [string]$Archive, $Package, [string]$Stage) {
    # The NSIS payload includes the ordered component manifest and all of
    # its tarballs. Ignore the download URLs and NSIS plugins completely.
    $parts = Join-Path $Stage 'components'
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $null = Invoke-ArchiveCommand $Reader @('e', '-tNsis', '-y', '-bso0', "-o$parts", $Archive,
        '-ir!*.tar.*', '-ir!inner-manifest-tdm64.txt') $timer
    [xml]$manifest = Get-Content -LiteralPath (Join-Path $parts 'inner-manifest-tdm64.txt') -Raw
    $root = Join-Path $Stage 'payload'
    [IO.Directory]::CreateDirectory($root) | Out-Null
    $components = $manifest.SelectNodes('//Archive')
    if (!$components.Count) { throw "Missing component list in $Archive." }
    $index = 0
    foreach ($component in $components) {
        $name = ([uri]$component.path).Segments[-1]
        if ($name -notmatch '^[a-z0-9_+.-]+\.tar\.(xz|lzma)$') { throw "Invalid TDM component $name." }
        $type = '-t' + $Matches[1]
        $index++
        Write-Host ('  [{0:D2}/{1:D2}] Extracting {2}' -f $index, $components.Count, $name)
        $timer.Restart()
        $file = Join-Path $parts $name
        if ($Package.Contains('componentHashes') -and $Package.componentHashes.Contains($name)) {
            if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $Package.componentHashes[$name]) {
                throw "SHA-256 mismatch for embedded $name."
            }
        } elseif ((Get-Item -LiteralPath $file).Length -ne [long]$component.arcsize) {
            throw "Unexpected size of $name."
        }
        # Decompress once, then validate and extract the same TAR with the pinned reader.
        # Keep binary data out of PowerShell pipelines, including on Windows PowerShell 5.1.
        $tar = Join-Path $parts ([IO.Path]::GetFileNameWithoutExtension($name))
        try {
            $null = Invoke-ArchiveCommand $Reader @('e', $type, '-y', '-bso0', "-o$parts", $file) $timer
            Expand-CheckedArchive $Reader '-ttar' $tar $root $timer
        } finally {
            if (Test-Path -LiteralPath $tar -PathType Leaf) { Remove-Item -LiteralPath $tar -Force }
        }
        Write-Host ('  [OK] {0} in {1:N1}s' -f $name, $timer.Elapsed.TotalSeconds)
    }
    return $root
}

function Expand-ToolchainArchive([string]$Reader, [string]$Archive, $Package, [string]$Stage) {
    $name = Split-Path -Leaf $Archive
    Write-Host "  Extracting $name"
    $timer = [Diagnostics.Stopwatch]::StartNew()
    if ($Package.format -eq 'nsis-tar') {
        $source = Expand-TdmArchive $Reader $Archive $Package $Stage
    } else {
        $type = if ($Package.format -eq 'zip') { '-tzip' } else { '-t7z' }
        Expand-CheckedArchive $Reader $type $Archive $Stage $timer
        $source = Join-Path $Stage $Package.root
    }
    Write-Host ('  [OK] Extracted {0} in {1:N1}s' -f $name, $timer.Elapsed.TotalSeconds)
    return $source
}

function Expand-ToolchainPackages([string]$Reader, [string]$Id, $Packages, [string]$Cache,
    [string]$Work, [switch]$Offline) {
    # Downloads share a filename cache. Only defer extraction when the two
    # verified archives cannot overwrite one another. PowerShell 5.1 stays serial.
    $parallel = $Id -eq 'winlibs' -and $PSVersionTable.PSVersion.Major -ge 7 -and
        $Packages.Count -eq 2 -and $Packages[0].url.Split('/')[-1] -ne $Packages[1].url.Split('/')[-1]
    $items = for ($i = 0; $i -lt $Packages.Count; $i++) {
        $pkg = $Packages[$i]
        $archive = Get-ReleaseArchive $pkg $Cache -Offline:$Offline
        $scratch = Join-Path $Work "$Id-$($pkg.runtime)-$($pkg.host)"
        $item = [pscustomobject]@{
            Index = $i; Package = $pkg; Archive = $archive; Scratch = $scratch
            Source = $null; Failure = $null
        }
        if (!$parallel) { $item.Source = Expand-ToolchainArchive $Reader $archive $pkg $scratch }
        $item
    }
    if (!$parallel) { return $items }

    # Each worker owns one scratch directory. Wait for both, including on
    # failure, before the caller moves any files or cleans up the workspace.
    $modulePath = $PSCommandPath
    $results = @($items | ForEach-Object -Parallel {
        $ErrorActionPreference = 'Stop'
        $item = $_
        try {
            Import-Module $using:modulePath -Scope Local
            $item.Source = Expand-ToolchainArchive $using:Reader $item.Archive $item.Package $item.Scratch
        } catch {
            $item.Failure = $_.Exception.Message
        }
        $item
    } -ThrottleLimit 2)
    if ($results.Count -ne $items.Count) { throw "Incomplete extraction results for $Id." }
    foreach ($item in $results) {
        if ($item.Failure) { throw "$Id ($($item.Package.host)) extraction failed. $($item.Failure)" }
    }
    $results | Sort-Object Index
}

Export-ModuleMember -Function Assert-ReleaseAsset, Get-ReleaseArchive, Get-ArchiveReader, Get-CheckedArchiveEntries, Expand-ToolchainArchive, Expand-ToolchainPackages
