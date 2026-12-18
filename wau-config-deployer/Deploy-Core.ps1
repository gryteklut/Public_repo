#Requires -Version 5.1
<#
.SYNOPSIS
  Deploy Core with settings: stock WAU MSI + lists/pins/schedule (no Uninstall addon, no Toast Mod).
.DESCRIPTION
  Idempotent. Does not register or run the uninstall task. Does not install summary-toast mods
  or change stock WAU notification level. Run elevated / SYSTEM.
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
        -ScriptFileName 'Deploy-Core.ps1' `
        -FinishedLog 'Deploy-Core finished' `
        -InstallStockWau Stock `
        -ApplyLayers @('Core')
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
