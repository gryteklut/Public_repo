#Requires -Version 5.1
<#
.SYNOPSIS
  Path helpers for the stock WAU overlay. Tests may override via Set-WauOverlayPathBag.
#>

$script:WauOverlayPathBag = $null

function Test-WauOverlayWauInstallDir {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    return (Test-Path -LiteralPath (Join-Path $Path 'winget-upgrade.ps1'))
}

function Resolve-WauOverlayWauInstallDir {
    [CmdletBinding()]
    param([string]$Preferred = '')

    $candidates = New-Object System.Collections.Generic.List[string]
    function Add-Dir([string]$Path) {
        if ([string]::IsNullOrWhiteSpace($Path)) { return }
        $trimmed = $Path.TrimEnd('\', '/')
        if (-not [string]::IsNullOrWhiteSpace($trimmed) -and -not $candidates.Contains($trimmed)) {
            [void]$candidates.Add($trimmed)
        }
    }

    Add-Dir $Preferred
    try {
        $reg = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate' -ErrorAction SilentlyContinue
        if ($reg -and $reg.InstallLocation) { Add-Dir ([string]$reg.InstallLocation) }
    }
    catch { }

    $programFiles = if (${env:ProgramFiles}) { ${env:ProgramFiles} } else { '/tmp/ProgramFiles' }
    $programData = if ($env:ProgramData) { $env:ProgramData } else { '/tmp/ProgramData' }
    Add-Dir (Join-Path $programFiles 'Winget-AutoUpdate')
    Add-Dir (Join-Path $programData 'Winget-AutoUpdate')

    foreach ($c in $candidates) {
        if (Test-WauOverlayWauInstallDir -Path $c) { return $c }
    }
    return (Join-Path $programFiles 'Winget-AutoUpdate')
}

function Get-WauOverlayDefaultPathBag {
    [CmdletBinding()]
    param()
    $programData = if ($env:ProgramData) { $env:ProgramData } else { '/tmp/ProgramData' }
    $policyRoot = Join-Path $programData 'WauOverlay'
    $wauRoot = Resolve-WauOverlayWauInstallDir
    [pscustomobject]@{
        PolicyRoot         = $policyRoot
        ConfigPath         = Join-Path $policyRoot 'config.json'
        RemovalListPath    = Join-Path $policyRoot 'removal_list.json'
        LogDirectory       = Join-Path $policyRoot 'logs'
        ScriptsDirectory   = Join-Path $policyRoot 'scripts'
        SharedDirectory    = Join-Path $policyRoot 'Shared'
        WauInstallDir      = $wauRoot
        ExcludedAppsPath   = Join-Path $wauRoot 'excluded_apps.txt'
        IncludedAppsPath   = Join-Path $wauRoot 'included_apps.txt'
        ModsDirectory      = Join-Path $wauRoot 'mods'
        WauTaskPath        = '\WAU\'
        WauTaskName        = 'Winget-AutoUpdate'
        WauUserTaskName    = 'Winget-AutoUpdate-UserContext'
        RemovalTaskPath    = '\WauOverlay\'
        RemovalTaskName    = 'Remove-UnwantedApps'
    }
}

function Set-WauOverlayPathBag {
    [CmdletBinding()]
    param([Parameter(Mandatory)][psobject]$PathBag)
    $script:WauOverlayPathBag = $PathBag
}

function Reset-WauOverlayPathBag {
    [CmdletBinding()]
    param()
    $script:WauOverlayPathBag = $null
}

function Get-WauOverlayPathBag {
    [CmdletBinding()]
    param()
    if ($null -eq $script:WauOverlayPathBag) {
        return Get-WauOverlayDefaultPathBag
    }
    return $script:WauOverlayPathBag
}

function Resolve-WauOverlayPackageRoot {
    [CmdletBinding()]
    param(
        [string]$PackageRoot = '',
        [string]$ScriptRoot = '',
        [string]$InvocationPath = '',
        [string]$CommandPath = '',
        [string]$CurrentDirectory = ''
    )
    $candidates = New-Object System.Collections.Generic.List[string]
    function Add-Candidate([string]$Path) {
        if ([string]::IsNullOrWhiteSpace($Path)) { return }
        try { $full = [System.IO.Path]::GetFullPath($Path) } catch { $full = $Path.TrimEnd('\', '/') }
        if (-not [string]::IsNullOrWhiteSpace($full) -and -not $candidates.Contains($full)) {
            [void]$candidates.Add($full)
        }
    }
    Add-Candidate $PackageRoot
    $scriptDir = $null
    if (-not [string]::IsNullOrWhiteSpace($ScriptRoot)) { $scriptDir = $ScriptRoot }
    elseif (-not [string]::IsNullOrWhiteSpace($InvocationPath)) { $scriptDir = Split-Path -Parent $InvocationPath }
    elseif (-not [string]::IsNullOrWhiteSpace($CommandPath)) { $scriptDir = Split-Path -Parent $CommandPath }
    elseif (-not [string]::IsNullOrWhiteSpace($CurrentDirectory)) { $scriptDir = $CurrentDirectory }
    else { $scriptDir = (Get-Location).Path }
    Add-Candidate $scriptDir
    if ($scriptDir) { Add-Candidate (Split-Path -Parent $scriptDir) }
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $c 'version.json')) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }
    $tried = if ($candidates.Count -gt 0) { $candidates -join '; ' } else { '(none)' }
    throw "Could not locate package root (version.json not found). Tried: $tried. Pass -PackageRoot."
}
