#Requires -Version 5.1
<#
.SYNOPSIS
  Redeploy config.json only (generate excluded_apps.txt). Use for policy updates and paused:true without reinstalling WAU.
.NOTES
  Exit 0 success, 1 failure, 2 invalid config
#>
[CmdletBinding()]
param(
    [string]$PackageRoot = $PSScriptRoot,
    [string]$ConfigSource
)

$ErrorActionPreference = 'Stop'

if (Test-Path -LiteralPath (Join-Path $PackageRoot 'version.json')) {
    $root = $PackageRoot
}
elseif (Test-Path -LiteralPath (Join-Path $PackageRoot '..\version.json')) {
    $root = (Resolve-Path (Join-Path $PackageRoot '..')).Path
}
else {
    $root = $PackageRoot
}

. (Join-Path $root 'Shared\WingetPatching.Paths.ps1')
. (Join-Path $root 'Shared\WingetPatching.Config.ps1')

if (-not $ConfigSource) {
    $ConfigSource = Join-Path $root 'config\config.json'
}

$paths = Get-WingetPatchingPathBag
try {
    if (-not (Test-Path -LiteralPath $ConfigSource)) {
        throw "Config source not found: $ConfigSource"
    }
    New-Item -ItemType Directory -Path $paths.PolicyRoot -Force | Out-Null
    Copy-Item -LiteralPath $ConfigSource -Destination $paths.ConfigPath -Force

    # Keep Shared modules in sync if present in package
    $sharedSrc = Join-Path $root 'Shared'
    if (Test-Path -LiteralPath $sharedSrc) {
        $sharedDest = Join-Path $paths.PolicyRoot 'Shared'
        New-Item -ItemType Directory -Path $sharedDest -Force | Out-Null
        Copy-Item -Path (Join-Path $sharedSrc '*') -Destination $sharedDest -Force
    }

    $prep = Invoke-WingetPatchingConfigPrep -ConfigPath $paths.ConfigPath -ExcludedAppsPath $paths.ExcludedAppsPath
    if (-not $prep.Ok) {
        Write-Output "CONFIG_INVALID: $($prep.Message)"
        exit 2
    }

    $status = Get-WingetPatchingStatusObject `
        -Config $prep.Config `
        -RunResult $(if ($prep.Paused) { 'Paused' } else { 'Success' }) `
        -Message 'Config redeployed' `
        -ConfigPath $paths.ConfigPath `
        -ExcludedAppsPath $paths.ExcludedAppsPath
    $null = Write-WingetPatchingStatusFile -Status $status -Path $paths.StatusPath

    Write-Output "OK configVersion=$($prep.Config.configVersion) paused=$($prep.Paused) excludedPath=$($paths.ExcludedAppsPath)"
    exit 0
}
catch {
    Write-Error $_
    exit 1
}
