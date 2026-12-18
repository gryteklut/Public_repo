#Requires -Version 5.1
<#
.SYNOPSIS
  Deploy all layers: core + uninstall + notifications.
.DESCRIPTION
  Stock WAU MSI, lists/pins/schedule, uninstall task registration, summary-toast mods and SuccessOnly policy.
  Registers the uninstall scheduled task only; does not run uninstalls in this script.
  Idempotent. Run elevated / SYSTEM. Bootstrap uses this entrypoint.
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
        throw 'Deploy-All.ps1 must run elevated (Administrator / SYSTEM).'
    }

    . (Join-Path $PackageRoot 'Shared\WauConfigDeployer.Paths.ps1')
    . (Join-Path $PackageRoot 'Shared\WauConfigDeployer.Layers.ps1')

    $root = Resolve-WauConfigDeployerPackageRoot -PackageRoot $PackageRoot -ScriptRoot $PSScriptRoot
    Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Install-StockWau.ps1') -PackageRoot $root -ExtraArgs @('-MuteNotifications') -LogLabel 'Install-StockWau.ps1'
    Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Apply-WauConfigDeployer.ps1') -PackageRoot $root -ExtraArgs @('-Layer', 'Core') -LogLabel 'Apply Core'
    Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Apply-WauConfigDeployer.ps1') -PackageRoot $root -ExtraArgs @('-Layer', 'Uninstall') -LogLabel 'Apply Uninstall'
    Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Register-RemovalTask.ps1') -PackageRoot $root -LogLabel 'Register-RemovalTask.ps1'
    Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Apply-WauConfigDeployer.ps1') -PackageRoot $root -ExtraArgs @('-Layer', 'Notifications') -LogLabel 'Apply Notifications'
    Write-WauConfigDeployerLog 'Deploy-All finished'
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
