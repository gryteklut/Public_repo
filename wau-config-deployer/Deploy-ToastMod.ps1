#Requires -Version 5.1
<#
.SYNOPSIS
  Deploy Toast Mod: summary-toast mods, toast icons, SuccessOnly stock toast policy.
.DESCRIPTION
  Idempotent. Requires stock WAU already installed (Deploy-Core first). Does not touch the
  Uninstall addon list or scheduled task. Run elevated / SYSTEM.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$PackageRoot = $PSScriptRoot
)

$ErrorActionPreference = 'Stop'

try {
    . (Join-Path $PackageRoot 'Shared\WauConfigDeployer.Paths.ps1')
    . (Join-Path $PackageRoot 'Shared\WauConfigDeployer.Layers.ps1')
    Invoke-WauConfigDeployerComposition `
        -PackageRoot $PackageRoot `
        -ScriptRoot $PSScriptRoot `
        -ScriptFileName 'Deploy-ToastMod.ps1' `
        -FinishedLog 'Deploy-ToastMod finished' `
        -RequireWauInstalled `
        -ApplyLayers @('ToastMod')
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
