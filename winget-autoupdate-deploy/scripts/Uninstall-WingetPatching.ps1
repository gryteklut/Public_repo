#Requires -Version 5.1
<#
.SYNOPSIS
  Remove Winget Patching policy files and optionally uninstall WAU MSI.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$RemoveWau
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Shared\WingetPatching.Paths.ps1')

try {
    & (Join-Path $PSScriptRoot 'Disable-WingetPatchingTasks.ps1')

    $paths = Get-WingetPatchingPathBag
    if (Test-Path -LiteralPath $paths.PolicyRoot) {
        Remove-Item -LiteralPath $paths.PolicyRoot -Recurse -Force
        Write-Output "Removed $($paths.PolicyRoot)"
    }

    if ($RemoveWau) {
        $product = Get-CimInstance -ClassName Win32_Product -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match 'Winget-AutoUpdate|Winget AutoUpdate' } |
            Select-Object -First 1
        if ($product) {
            $product.Uninstall() | Out-Null
            Write-Output "Uninstalled WAU product $($product.Name)"
        }
        else {
            Write-Output 'WAU product not found via Win32_Product (may need manual msiexec /x)'
        }
    }

    exit 0
}
catch {
    Write-Error $_
    exit 1
}
