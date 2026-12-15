#Requires -Version 5.1
<#
.SYNOPSIS
  WAU postsys mod: write Winget Patching status.json after SYSTEM upgrades.
#>

$ErrorActionPreference = 'Continue'

$policyRoot = Join-Path $env:ProgramData 'Winget-Patching'
$sharedCandidate = Join-Path $policyRoot 'Shared'
if (-not (Test-Path -LiteralPath (Join-Path $sharedCandidate 'WingetPatching.Config.ps1'))) {
    $sharedCandidate = Join-Path $PSScriptRoot '..\Shared'
}

. (Join-Path $sharedCandidate 'WingetPatching.Paths.ps1')
. (Join-Path $sharedCandidate 'WingetPatching.Config.ps1')

$paths = Get-WingetPatchingPathBag
$versionPath = Join-Path $policyRoot 'version.json'
$packageVersion = ''
$wauVersion = '2.12.0'
if (Test-Path -LiteralPath $versionPath) {
    try {
        $ver = Get-Content -LiteralPath $versionPath -Raw | ConvertFrom-Json
        $packageVersion = [string]$ver.packageVersion
        if ($ver.wau.version) { $wauVersion = [string]$ver.wau.version }
    }
    catch {
        Write-Verbose "version.json read skipped: $($_.Exception.Message)"
    }
}

try {
    $config = Read-WingetPatchingConfig -Path $paths.ConfigPath
    $paused = Get-WingetPatchingPaused -Config $config
    $runResult = if ($paused) { 'Paused' } else { 'Success' }
    $status = Get-WingetPatchingStatusObject `
        -Config $config `
        -RunResult $runResult `
        -Message 'postsys status write' `
        -PackageVersion $packageVersion `
        -WauVersion $wauVersion `
        -ScriptVersion $packageVersion `
        -ConfigPath $paths.ConfigPath `
        -ExcludedAppsPath $paths.ExcludedAppsPath
    $null = Write-WingetPatchingStatusFile -Status $status -Path $paths.StatusPath
}
catch {
    Write-Verbose "status.json write skipped: $($_.Exception.Message)"
}
