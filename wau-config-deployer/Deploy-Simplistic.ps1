#Requires -Version 5.1
<#
.SYNOPSIS
  Deploy Simplistic: optional cleaner Toast Mod presentation (titles + name / version lines).
.DESCRIPTION
  Idempotent. Requires Toast Mod already applied (Deploy-ToastMod / Deploy-All / Deploy-CoreAndToastMod).
  Does not change default Toast Mod copy until this layer is applied. Does not touch Core lists,
  toast icons, notification level, or the Uninstall addon. Run elevated / SYSTEM.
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
        throw 'Deploy-Simplistic.ps1 must run elevated (Administrator / SYSTEM).'
    }

    . (Join-Path $PackageRoot 'Shared\WauConfigDeployer.Paths.ps1')
    . (Join-Path $PackageRoot 'Shared\WauConfigDeployer.Layers.ps1')

    $root = Resolve-WauConfigDeployerPackageRoot -PackageRoot $PackageRoot -ScriptRoot $PSScriptRoot
    $paths = Get-WauConfigDeployerPathBag
    $wauDir = Resolve-WauConfigDeployerWauInstallDir -Preferred $paths.WauInstallDir
    if (-not (Test-WauConfigDeployerWauInstallDir -Path $wauDir)) {
        throw "Stock WAU is not installed under $wauDir. Run Deploy-Core.ps1 first."
    }

    $layers = Read-WauConfigDeployerLayers
    $toastModPresent = -not [string]::IsNullOrWhiteSpace([string]$layers.toastMod)
    $modsHook = Join-Path $wauDir 'mods\_WAU-mods.ps1'
    if (-not $toastModPresent -and -not (Test-Path -LiteralPath $modsHook)) {
        throw 'Toast Mod is not applied. Run Deploy-ToastMod.ps1 (or Deploy-CoreAndToastMod / Deploy-All) before Deploy-Simplistic.ps1.'
    }

    Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Apply-WauConfigDeployer.ps1') -PackageRoot $root -ExtraArgs @('-Layer', 'Simplistic') -LogLabel 'Apply Simplistic'
    Write-WauConfigDeployerLog 'Deploy-Simplistic finished'
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
