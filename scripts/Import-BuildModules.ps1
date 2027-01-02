#requires -Version 7.0
# Dot-source this file in the entry script's scope. PowerShell caches modules
# by path across branch changes. Refresh dependencies before the modules that
# import them, since -Force on a parent alone leaves nested modules cached.
#
# Child scripts inherit this script-scoped marker for just this invocation.
# Forcing the same module twice removes commands from the calling script.
$reloadBuildModules = (Get-Variable DevCppBuildModuleRoot -ValueOnly -ErrorAction Ignore) -ne $PSScriptRoot
$DevCppBuildModuleRoot = $PSScriptRoot
Import-Module "$PSScriptRoot/DistributionYaml.psm1" -Scope Local -Force:$reloadBuildModules
Import-Module "$PSScriptRoot/ToolchainArchives.psm1" -Scope Local -Force:$reloadBuildModules
Import-Module "$PSScriptRoot/ToolchainMetadata.psm1" -Scope Local -Force:$reloadBuildModules
Import-Module "$PSScriptRoot/ReleaseMetadata.psm1" -Scope Local -Force:$reloadBuildModules
Import-Module "$PSScriptRoot/WinLibsArchive.psm1" -Scope Local -Force:$reloadBuildModules
Import-Module "$PSScriptRoot/W64devkitArchive.psm1" -Scope Local -Force:$reloadBuildModules
Import-Module "$PSScriptRoot/WindowsBuild.psm1" -Scope Local -Force:$reloadBuildModules
Import-Module "$PSScriptRoot/ToolchainStaging.psm1" -Scope Local -Force:$reloadBuildModules
