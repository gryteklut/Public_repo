#Requires -Version 5.1
<#
.SYNOPSIS
  Deploy the notifications layer: summary-toast mods, toast icons, SuccessOnly stock toast policy.
.DESCRIPTION
  Idempotent. Requires stock WAU already installed (Deploy-Core first). Does not touch the
  uninstall list or uninstall scheduled task. Run elevated / SYSTEM.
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
        throw 'Deploy-Notifications.ps1 must run elevated (Administrator / SYSTEM).'
    }

    . (Join-Path $PackageRoot 'Shared\WauConfigDeployer.Paths.ps1')
    . (Join-Path $PackageRoot 'Shared\WauConfigDeployer.Layers.ps1')

    $root = Resolve-WauConfigDeployerPackageRoot -PackageRoot $PackageRoot -ScriptRoot $PSScriptRoot
    $paths = Get-WauConfigDeployerPathBag
    $wauDir = Resolve-WauConfigDeployerWauInstallDir -Preferred $paths.WauInstallDir
    if (-not (Test-WauConfigDeployerWauInstallDir -Path $wauDir)) {
        throw "Stock WAU is not installed under $wauDir. Run Deploy-Core.ps1 first."
    }

    Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Apply-WauConfigDeployer.ps1') -PackageRoot $root -ExtraArgs @('-Layer', 'Notifications') -LogLabel 'Apply Notifications'
    Write-WauConfigDeployerLog 'Deploy-Notifications finished'
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
