#Requires -Version 5.1
<#
.SYNOPSIS
  Deploy Core with settings + Toast Mod + Simplistic (no Uninstall addon).
.DESCRIPTION
  Installs stock WAU, applies lists/pins/schedule, Toast Mod, then Simplistic (minimalist
  summary/removal toasts). Does not register or run the uninstall scheduled task.
  For Core + notifications + Uninstall addon, use Deploy-All / Bootstrap.
  Deploy-ToastMod.ps1 alone still applies Toast Mod only (no Simplistic).
  Idempotent. Run elevated / SYSTEM.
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
        -ScriptFileName 'Deploy-CoreAndToastMod.ps1' `
        -FinishedLog 'Deploy-CoreAndToastMod finished' `
        -InstallStockWau ToastMod `
        -ApplyLayers @('Core', 'ToastMod', 'Simplistic')
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
