#Requires -Version 5.1
<#
.SYNOPSIS
  Deploy Simplistic: cleaner Toast Mod presentation (minimalist progress toasts).
.DESCRIPTION
  Idempotent layer refresh. Requires Toast Mod already applied (Deploy-ToastMod or Deploy-CoreAndToastMod).
  Deploy-All / Bootstrap already apply Simplistic after Toast Mod; use this script to refresh Simplistic alone.
  Does not touch Core lists, toast icons (beyond presentation), or the Uninstall addon. Run elevated / SYSTEM.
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
        -ScriptFileName 'Deploy-Simplistic.ps1' `
        -FinishedLog 'Deploy-Simplistic finished' `
        -RequireWauInstalled `
        -RequireToastModPresent `
        -ApplyLayers @('Simplistic')
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
