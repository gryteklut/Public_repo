#Requires -Version 5.1
<#
.SYNOPSIS
  Deploy Uninstall addon: ProgramData removal scripts + register the uninstall scheduled task.
.DESCRIPTION
  Idempotent. Does not install the WAU MSI, Toast Mod, or change WAU notification level.
  Registers the scheduled task only; does not run uninstalls in this script.
  Run elevated / SYSTEM.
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
        -ScriptFileName 'Deploy-UninstallAddon.ps1' `
        -FinishedLog 'Deploy-UninstallAddon finished' `
        -ApplyLayers @('UninstallAddon') `
        -RegisterRemovalTask
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
