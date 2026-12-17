#Requires -Version 5.1
<#
.SYNOPSIS
  Copy package toast icons over the stock WAU icons folder.
.DESCRIPTION
  Overlay only. Does not patch WAU scripts. Toast XML still loads
  {InstallLocation}\icons\<MessageType>.png. Apply writes the files;
  the removal task recopies them after a WAU self-update restores stock icons.
#>

function Get-WauConfigDeployerToastIconNames {
    return @('success.png', 'error.png', 'info.png', 'warning.png')
}

function Get-WauConfigDeployerToastIconSourceDir {
    param([string]$PackageRoot = '')
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($PackageRoot)) {
        [void]$candidates.Add((Join-Path (Join-Path $PackageRoot 'mods') 'toast-icons'))
    }
    $programData = $env:ProgramData
    if ([string]::IsNullOrWhiteSpace($programData) -and $env:OS -eq 'Windows_NT') {
        $programData = 'C:\ProgramData'
    }
    if (-not [string]::IsNullOrWhiteSpace($programData)) {
        $policyToastIcons = Join-Path (Join-Path (Join-Path $programData 'WauConfigDeployer') 'mods') 'toast-icons'
        if (-not $candidates.Contains($policyToastIcons)) {
            [void]$candidates.Add($policyToastIcons)
        }
    }
    foreach ($candidate in $candidates) {
        $probe = Join-Path $candidate 'success.png'
        if (Test-Path -LiteralPath $probe) { return $candidate }
    }
    return $null
}

function Install-WauConfigDeployerToastIcons {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageRoot,
        [string]$WauInstallDir = '',
        [string]$LogPath = ''
    )
    if ([string]::IsNullOrWhiteSpace($WauInstallDir)) {
        $WauInstallDir = Resolve-WauConfigDeployerWauInstallDir
    }
    $srcDir = Get-WauConfigDeployerToastIconSourceDir -PackageRoot $PackageRoot
    if (-not $srcDir) {
        if (Get-Command Write-WauConfigDeployerLog -ErrorAction SilentlyContinue) {
            Write-WauConfigDeployerLog 'Toast icon source folder missing' -Level 'WARN' -LogPath $LogPath
        }
        return
    }
    $dstDir = Join-Path $WauInstallDir 'icons'
    if (-not (Test-Path -LiteralPath $dstDir)) {
        New-Item -ItemType Directory -Path $dstDir -Force | Out-Null
    }
    foreach ($name in @(Get-WauConfigDeployerToastIconNames)) {
        $src = Join-Path $srcDir $name
        if (-not (Test-Path -LiteralPath $src)) {
            if (Get-Command Write-WauConfigDeployerLog -ErrorAction SilentlyContinue) {
                Write-WauConfigDeployerLog "Toast icon missing: $name" -Level 'WARN' -LogPath $LogPath
            }
            continue
        }
        Copy-Item -LiteralPath $src -Destination (Join-Path $dstDir $name) -Force
        if (Get-Command Write-WauConfigDeployerLog -ErrorAction SilentlyContinue) {
            Write-WauConfigDeployerLog "Installed toast icon $name" -Level 'INFO' -LogPath $LogPath
        }
    }
}
