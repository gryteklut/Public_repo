#Requires -Version 5.1
<#
.SYNOPSIS
  Remove Winget Patching policy files and optionally uninstall WAU MSI.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$RemoveWau,
    # Default empty: $PSScriptRoot can be '' on Windows PowerShell 5.1 (-File), which breaks Join-Path.
    [string]$PackageRoot = ''
)

$ErrorActionPreference = 'Stop'

$script:InvocationPath = $null
if ($MyInvocation -and $MyInvocation.MyCommand -and $MyInvocation.MyCommand.Path) {
    $script:InvocationPath = [string]$MyInvocation.MyCommand.Path
}
$script:CommandPath = ''
if ($PSCommandPath) { $script:CommandPath = [string]$PSCommandPath }
$script:CapturedScriptRoot = ''
if ($PSScriptRoot) { $script:CapturedScriptRoot = [string]$PSScriptRoot }

function Resolve-WPBootstrapRoot {
    param([string]$Hint)

    $candidates = New-Object System.Collections.Generic.List[string]
    function Add-Candidate([string]$Path) {
        if ([string]::IsNullOrWhiteSpace($Path)) { return }
        try { $full = [System.IO.Path]::GetFullPath($Path) } catch { $full = $Path.TrimEnd('\', '/') }
        if (-not [string]::IsNullOrWhiteSpace($full) -and -not $candidates.Contains($full)) {
            [void]$candidates.Add($full)
        }
    }

    Add-Candidate $Hint

    $scriptDir = $null
    if (-not [string]::IsNullOrWhiteSpace($script:CapturedScriptRoot)) {
        $scriptDir = $script:CapturedScriptRoot
    }
    elseif (-not [string]::IsNullOrWhiteSpace($script:InvocationPath)) {
        $scriptDir = Split-Path -Parent $script:InvocationPath
    }
    elseif (-not [string]::IsNullOrWhiteSpace($script:CommandPath)) {
        $scriptDir = Split-Path -Parent $script:CommandPath
    }
    else {
        $scriptDir = (Get-Location).Path
    }

    Add-Candidate $scriptDir
    if (-not [string]::IsNullOrWhiteSpace($scriptDir)) {
        Add-Candidate (Split-Path -Parent $scriptDir)
    }

    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $c 'version.json')) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }

    $tried = if ($candidates.Count -gt 0) { $candidates -join '; ' } else { '(none)' }
    throw "Could not locate package root (version.json not found). Tried: $tried. Pass -PackageRoot to the package folder that contains version.json."
}

try {
    $root = Resolve-WPBootstrapRoot -Hint $PackageRoot
    . (Join-Path $root 'Shared\WingetPatching.Paths.ps1')

    & (Join-Path $root 'scripts\Disable-WingetPatchingTasks.ps1')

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
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Output ("[{0}] [ERROR] {1}" -f ([DateTime]::UtcNow.ToString('o')), $msg)
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
