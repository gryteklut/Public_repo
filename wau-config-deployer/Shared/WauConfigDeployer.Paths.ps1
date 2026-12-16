#Requires -Version 5.1
<#
.SYNOPSIS
  Path helpers for WAU Config Deployer.
#>

function Write-WauConfigDeployerLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Message,
        [string]$Level = 'INFO',
        [string]$LogPath = ''
    )
    $line = '[{0}] [{1}] {2}' -f ([DateTime]::UtcNow.ToString('o')), $Level, $Message
    Write-Output $line
    if ($LogPath) {
        try { Add-Content -LiteralPath $LogPath -Value $line } catch { }
    }
}

function Get-WauConfigDeployerInstalledWauVersion {
    <#
    .SYNOPSIS
      Read the installed Winget-AutoUpdate MSI version from registry or ARP (Windows only).
    #>
    [CmdletBinding()]
    param()
    if ($env:OS -ne 'Windows_NT') { return $null }
    try {
        $reg = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate' -ErrorAction SilentlyContinue
        if ($reg -and $reg.Version -and -not [string]::IsNullOrWhiteSpace([string]$reg.Version)) {
            return [string]$reg.Version
        }
    }
    catch { }
    $uninstallRoots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($pattern in $uninstallRoots) {
        $keys = Get-ItemProperty -Path $pattern -ErrorAction SilentlyContinue
        foreach ($k in @($keys)) {
            $name = [string]$k.DisplayName
            if ([string]::IsNullOrWhiteSpace($name)) { continue }
            if ($name -notmatch '(?i)Winget-AutoUpdate') { continue }
            $ver = [string]$k.DisplayVersion
            if (-not [string]::IsNullOrWhiteSpace($ver)) { return $ver }
        }
    }
    return $null
}

function Test-WauConfigDeployerWauVersionAtLeast {
    [CmdletBinding()]
    param(
        [AllowNull()][string]$Installed,
        [Parameter(Mandatory)][string]$Required
    )
    if ([string]::IsNullOrWhiteSpace($Installed)) { return $false }
    try {
        $i = [version]$Installed
        $r = [version]$Required
        return ($i -ge $r)
    }
    catch {
        return $false
    }
}

function Test-WauConfigDeployerWauInstallDir {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    return (Test-Path -LiteralPath (Join-Path $Path 'winget-upgrade.ps1'))
}

function Resolve-WauConfigDeployerWauInstallDir {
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

    $programFiles = if (${env:ProgramFiles}) { ${env:ProgramFiles} } else { 'C:\Program Files' }
    $programData = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    Add-Dir (Join-Path $programFiles 'Winget-AutoUpdate')
    Add-Dir (Join-Path $programData 'Winget-AutoUpdate')

    foreach ($c in $candidates) {
        if (Test-WauConfigDeployerWauInstallDir -Path $c) { return $c }
    }
    return (Join-Path $programFiles 'Winget-AutoUpdate')
}

function Get-WauConfigDeployerDefaultPathBag {
    [CmdletBinding()]
    param()
    $programData = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    $policyRoot = Join-Path $programData 'WauConfigDeployer'
    $wauRoot = Resolve-WauConfigDeployerWauInstallDir
    [pscustomobject]@{
        PolicyRoot         = $policyRoot
        ConfigPath         = Join-Path $policyRoot 'config.json'
        RemovalListPath    = Join-Path $policyRoot 'removal_list.json'
        LogDirectory       = Join-Path $policyRoot 'logs'
        ScriptsDirectory   = Join-Path $policyRoot 'scripts'
        SharedDirectory    = Join-Path $policyRoot 'Shared'
        WauInstallDir      = $wauRoot
        RemovalTaskPath    = '\WauConfigDeployer\'
        RemovalTaskName    = 'Remove-UnwantedApps'
    }
}

function Get-WauConfigDeployerPathBag {
    [CmdletBinding()]
    param()
    return Get-WauConfigDeployerDefaultPathBag
}

function New-WauConfigDeployerSecureDirectory {
    <#
    .SYNOPSIS
      Create or reset a folder that only SYSTEM and Administrators can change. Users get read and execute.
      A planted junction is removed (not followed). -Empty also removes existing content.
      icacls never runs with /T because /T follows junctions.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [switch]$Empty)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($item) {
        $isLink = [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
        if ($isLink -or $Empty) { [IO.Directory]::Delete($Path, -not $isLink) }
    }
    New-Item -ItemType Directory -Path $Path -Force | Out-Null
    & icacls.exe $Path /setowner '*S-1-5-32-544' /C /Q | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls /setowner failed on $Path (exit $LASTEXITCODE)" }
    & icacls.exe $Path /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' /C /Q | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls /grant failed on $Path (exit $LASTEXITCODE)" }
}

function Resolve-WauConfigDeployerPackageRoot {
    [CmdletBinding()]
    param(
        [string]$PackageRoot = '',
        [string]$ScriptRoot = ''
    )
    function Test-PackageRoot([string]$Path) {
        if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
        try { $full = [System.IO.Path]::GetFullPath($Path) } catch { $full = $Path.TrimEnd('\', '/') }
        if (Test-Path -LiteralPath (Join-Path $full 'version.json')) {
            return (Resolve-Path -LiteralPath $full).Path
        }
        return $null
    }

    if (-not [string]::IsNullOrWhiteSpace($PackageRoot)) {
        $resolved = Test-PackageRoot $PackageRoot
        if ($resolved) { return $resolved }
        throw "Could not locate package root (version.json not found under $PackageRoot). Pass -PackageRoot."
    }

    if (-not [string]::IsNullOrWhiteSpace($ScriptRoot)) {
        $parent = Split-Path -Parent $ScriptRoot
        $resolved = Test-PackageRoot $parent
        if ($resolved) { return $resolved }
        throw "Could not locate package root (version.json not found above script dir $ScriptRoot). Pass -PackageRoot."
    }

    throw 'Could not locate package root. Pass -PackageRoot or run with -File from scripts\ under the package.'
}
