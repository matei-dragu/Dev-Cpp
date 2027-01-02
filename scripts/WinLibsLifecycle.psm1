#requires -Version 7.0
# Keep the existing manual WinLibs workflow entry point.
Import-Module "$PSScriptRoot/InstallerLifecycle.psm1" -Scope Local -Function Invoke-WinLibsLifecycleBenchmark
Export-ModuleMember -Function Invoke-WinLibsLifecycleBenchmark
