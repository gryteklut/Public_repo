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
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Deploy-CoreAndToastMod.ps1 must run elevated (Administrator / SYSTEM).'
    }

    . (Join-Path $PackageRoot 'Shared\WauConfigDeployer.Paths.ps1')
    . (Join-Path $PackageRoot 'Shared\WauConfigDeployer.Layers.ps1')

    $root = Resolve-WauConfigDeployerPackageRoot -PackageRoot $PackageRoot -ScriptRoot $PSScriptRoot
    Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Install-StockWau.ps1') -PackageRoot $root -ExtraArgs @('-ToastMod') -LogLabel 'Install-StockWau.ps1'
    Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Apply-WauConfigDeployer.ps1') -PackageRoot $root -ExtraArgs @('-Layer', 'Core') -LogLabel 'Apply Core with settings'
    Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Apply-WauConfigDeployer.ps1') -PackageRoot $root -ExtraArgs @('-Layer', 'ToastMod') -LogLabel 'Apply Toast Mod'
    Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Apply-WauConfigDeployer.ps1') -PackageRoot $root -ExtraArgs @('-Layer', 'Simplistic') -LogLabel 'Apply Simplistic'
    Write-WauConfigDeployerLog 'Deploy-CoreAndToastMod finished'
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
