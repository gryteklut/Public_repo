#Requires -Version 5.1
<#
.SYNOPSIS
  Layer stamps and child-script runner for WAU Config Deployer composition.
.DESCRIPTION
  Tracks which logical layers are present under ProgramData\WauConfigDeployer\layers.json:
  core (Core with settings), toastMod (Toast Mod), simplistic (Simplistic presentation),
  uninstallAddon (Uninstall addon). Used by Apply and Deploy-*.ps1.
#>

function Get-WauConfigDeployerLayersPath {
    [CmdletBinding()]
    param()
    $programData = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    return (Join-Path $programData 'WauConfigDeployer\layers.json')
}

function Read-WauConfigDeployerLayers {
    [CmdletBinding()]
    param([string]$Path = '')
    if ([string]::IsNullOrWhiteSpace($Path)) { $Path = Get-WauConfigDeployerLayersPath }
    $empty = [ordered]@{
        core           = $null
        toastMod       = $null
        simplistic     = $null
        uninstallAddon = $null
        updatedUtc     = $null
    }
    if (-not (Test-Path -LiteralPath $Path)) {
        return [pscustomobject]$empty
    }
    try {
        $raw = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
        $obj = $raw | ConvertFrom-Json
        $updatedUtc = $null
        if ($obj.PSObject.Properties['updatedUtc'] -and $null -ne $obj.updatedUtc) {
            # ConvertFrom-Json may coerce ISO timestamps to DateTime; keep a string stamp for callers.
            if ($obj.updatedUtc -is [datetime]) {
                $updatedUtc = ([datetime]$obj.updatedUtc).ToUniversalTime().ToString('o')
            }
            else {
                $updatedUtc = [string]$obj.updatedUtc
            }
        }
        # Prefer new stamp keys; accept PR #61 preview keys (notifications / uninstall) when present.
        $toastMod = $null
        if ($obj.PSObject.Properties['toastMod'] -and $null -ne $obj.toastMod) {
            $toastMod = $obj.toastMod
        }
        elseif ($obj.PSObject.Properties['notifications'] -and $null -ne $obj.notifications) {
            $toastMod = $obj.notifications
        }
        $uninstallAddon = $null
        if ($obj.PSObject.Properties['uninstallAddon'] -and $null -ne $obj.uninstallAddon) {
            $uninstallAddon = $obj.uninstallAddon
        }
        elseif ($obj.PSObject.Properties['uninstall'] -and $null -ne $obj.uninstall) {
            $uninstallAddon = $obj.uninstall
        }
        $simplistic = $null
        if ($obj.PSObject.Properties['simplistic'] -and $null -ne $obj.simplistic) {
            $simplistic = $obj.simplistic
        }
        return [pscustomobject]@{
            core           = $(if ($obj.PSObject.Properties['core']) { $obj.core } else { $null })
            toastMod       = $toastMod
            simplistic     = $simplistic
            uninstallAddon = $uninstallAddon
            updatedUtc     = $updatedUtc
        }
    }
    catch {
        return [pscustomobject]$empty
    }
}

function Test-WauConfigDeployerSimplisticLayer {
    <#
    .SYNOPSIS
      True when layers.json has a non-blank simplistic stamp (Simplistic layer installed).
    #>
    [CmdletBinding()]
    param([string]$Path = '')
    try {
        $layers = Read-WauConfigDeployerLayers -Path $Path
        return -not [string]::IsNullOrWhiteSpace([string]$layers.simplistic)
    }
    catch {
        return $false
    }
}

function Write-WauConfigDeployerLayerStamp {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('core', 'toastMod', 'simplistic', 'uninstallAddon')]
        [string]$Layer,
        [Parameter(Mandatory)]
        [string]$PackageVersion,
        [string]$Path = '',
        [string]$LogPath = ''
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { $Path = Get-WauConfigDeployerLayersPath }
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $current = Read-WauConfigDeployerLayers -Path $Path
    $map = [ordered]@{
        core           = $current.core
        toastMod       = $current.toastMod
        simplistic     = $current.simplistic
        uninstallAddon = $current.uninstallAddon
        updatedUtc     = [DateTime]::UtcNow.ToString('o')
    }
    $map[$Layer] = $PackageVersion
    ($map | ConvertTo-Json -Depth 3) | Set-Content -LiteralPath $Path -Encoding UTF8
    if (Get-Command Write-WauConfigDeployerLog -ErrorAction SilentlyContinue) {
        Write-WauConfigDeployerLog ("Layer stamp {0}={1}" -f $Layer, $PackageVersion) -Level 'INFO' -LogPath $LogPath
    }
}

function Invoke-WauConfigDeployerChildScript {
    <#
    .SYNOPSIS
      Run a package PowerShell script with -PackageRoot and fail on non-zero exit.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ScriptPath,
        [Parameter(Mandatory)][string]$PackageRoot,
        [string[]]$ExtraArgs = @(),
        [string]$LogLabel = ''
    )
    if (-not (Test-Path -LiteralPath $ScriptPath)) {
        throw "Child script missing: $ScriptPath"
    }
    $label = if ($LogLabel) { $LogLabel } else { Split-Path -Leaf $ScriptPath }
    if (Get-Command Write-WauConfigDeployerLog -ErrorAction SilentlyContinue) {
        Write-WauConfigDeployerLog "Running $label"
    }
    else {
        Write-Output ("[{0}] [INFO] Running {1}" -f ([DateTime]::UtcNow.ToString('o')), $label)
    }
    $argList = @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-File', $ScriptPath,
        '-PackageRoot', $PackageRoot
    )
    if ($ExtraArgs -and $ExtraArgs.Count -gt 0) {
        $argList += $ExtraArgs
    }
    $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Wait -PassThru -NoNewWindow
    if ($p.ExitCode -ne 0) {
        throw ("{0} exit {1}" -f $label, $p.ExitCode)
    }
    return $p.ExitCode
}

function Assert-WauConfigDeployerAdministrator {
    <#
    .SYNOPSIS
      Throw unless the current process is elevated Administrator / SYSTEM.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ScriptFileName)
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw ("{0} must run elevated (Administrator / SYSTEM)." -f $ScriptFileName)
    }
}

function Invoke-WauConfigDeployerComposition {
    <#
    .SYNOPSIS
      Shared Deploy-*.ps1 body: resolve package root, optional MSI install, Apply layers, register removal.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageRoot,
        [Parameter(Mandatory)][string]$ScriptRoot,
        [Parameter(Mandatory)][string]$ScriptFileName,
        [Parameter(Mandatory)][string]$FinishedLog,
        [ValidateSet('None', 'Stock', 'ToastMod')]
        [string]$InstallStockWau = 'None',
        [switch]$RequireWauInstalled,
        [switch]$RequireToastModPresent,
        [string[]]$ApplyLayers = @(),
        [switch]$RegisterRemovalTask
    )
    Assert-WauConfigDeployerAdministrator -ScriptFileName $ScriptFileName
    if (-not (Get-Command Resolve-WauConfigDeployerPackageRoot -ErrorAction SilentlyContinue)) {
        throw 'Resolve-WauConfigDeployerPackageRoot missing. Dot-source WauConfigDeployer.Paths.ps1 first.'
    }
    $root = Resolve-WauConfigDeployerPackageRoot -PackageRoot $PackageRoot -ScriptRoot $ScriptRoot

    if ($RequireWauInstalled -or $RequireToastModPresent) {
        $paths = Get-WauConfigDeployerPathBag
        $wauDir = Resolve-WauConfigDeployerWauInstallDir -Preferred $paths.WauInstallDir
        if (-not (Test-WauConfigDeployerWauInstallDir -Path $wauDir)) {
            throw "Stock WAU is not installed under $wauDir. Run Deploy-Core.ps1 first."
        }
    }
    if ($RequireToastModPresent) {
        $layers = Read-WauConfigDeployerLayers
        $toastModPresent = -not [string]::IsNullOrWhiteSpace([string]$layers.toastMod)
        $modsHook = Join-Path (Resolve-WauConfigDeployerWauInstallDir) 'mods\_WAU-mods.ps1'
        if (-not $toastModPresent -and -not (Test-Path -LiteralPath $modsHook)) {
            throw 'Toast Mod is not applied. Run Deploy-ToastMod.ps1 (or Deploy-CoreAndToastMod / Deploy-All) before Deploy-Simplistic.ps1.'
        }
    }

    if ($InstallStockWau -eq 'Stock') {
        Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Install-StockWau.ps1') -PackageRoot $root -LogLabel 'Install-StockWau.ps1'
    }
    elseif ($InstallStockWau -eq 'ToastMod') {
        Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Install-StockWau.ps1') -PackageRoot $root -ExtraArgs @('-ToastMod') -LogLabel 'Install-StockWau.ps1'
    }

    $layerLabels = @{
        Core           = 'Apply Core with settings'
        ToastMod       = 'Apply Toast Mod'
        Simplistic     = 'Apply Simplistic'
        UninstallAddon = 'Apply Uninstall addon'
    }
    foreach ($layer in @($ApplyLayers)) {
        $label = if ($layerLabels.ContainsKey($layer)) { $layerLabels[$layer] } else { "Apply $layer" }
        Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Apply-WauConfigDeployer.ps1') -PackageRoot $root -ExtraArgs @('-Layer', $layer) -LogLabel $label
    }
    if ($RegisterRemovalTask) {
        Invoke-WauConfigDeployerChildScript -ScriptPath (Join-Path $root 'scripts\Register-RemovalTask.ps1') -PackageRoot $root -LogLabel 'Register-RemovalTask.ps1'
    }
    Write-WauConfigDeployerLog $FinishedLog
}
