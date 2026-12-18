#Requires -Version 5.1
<#
.SYNOPSIS
  Deploy all layers: Core with settings + Toast Mod + Simplistic + Uninstall addon.
.DESCRIPTION
  Stock WAU MSI, lists/pins/schedule, Toast Mod, Simplistic (minimalist summary toasts), then Uninstall addon task registration.
  Registers the uninstall scheduled task only; does not run uninstalls in this script.
  Order matches the product shape. Idempotent. Run elevated / SYSTEM. Bootstrap uses this entrypoint.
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
        -ScriptFileName 'Deploy-All.ps1' `
        -FinishedLog 'Deploy-All finished' `
        -InstallStockWau ToastMod `
        -ApplyLayers @('Core', 'ToastMod', 'Simplistic', 'UninstallAddon') `
        -RegisterRemovalTask
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
