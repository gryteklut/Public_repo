#Requires -Version 5.1
<#
.SYNOPSIS
  Deploy Core with settings + Toast Mod (no Simplistic, no Uninstall addon).
.DESCRIPTION
  Installs stock WAU, applies lists/pins/schedule, then Toast Mod (summary toasts + SuccessOnly).
  Does not apply Simplistic presentation. Does not register or run the uninstall scheduled task.
  For the full standalone path (including Simplistic), use Deploy-All / Bootstrap instead.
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
        -ApplyLayers @('Core', 'ToastMod')
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
