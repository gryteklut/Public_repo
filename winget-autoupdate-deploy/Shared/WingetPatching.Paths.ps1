#Requires -Version 5.1
<#
.SYNOPSIS
  Path helpers for Winget Patching Phase 1.
  Defaults target Windows; tests may override via Set-WingetPatchingPathBag.
#>

$script:WingetPatchingPathBag = $null

function Get-WingetPatchingDefaultPathBag {
    [CmdletBinding()]
    param()

    $programData = if ($env:ProgramData) { $env:ProgramData } else { '/tmp/ProgramData' }
    $programFiles = if (${env:ProgramFiles}) { ${env:ProgramFiles} } else { '/tmp/ProgramFiles' }

    $policyRoot = Join-Path $programData 'Winget-Patching'
    $wauRoot = Join-Path $programFiles 'Winget-AutoUpdate'

    [pscustomobject]@{
        PolicyRoot       = $policyRoot
        ConfigPath       = Join-Path $policyRoot 'config.json'
        StatusPath       = Join-Path $policyRoot 'status.json'
        LogDirectory     = Join-Path $policyRoot 'logs'
        WauInstallDir    = $wauRoot
        ExcludedAppsPath = Join-Path $wauRoot 'excluded_apps.txt'
        ModsDirectory    = Join-Path $wauRoot 'mods'
        WauTaskName      = 'Winget-AutoUpdate'
        WauUserTaskName  = 'Winget-AutoUpdate-UserContext'
    }
}

function Set-WingetPatchingPathBag {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [psobject]$PathBag
    )
    if ($PSCmdlet.ShouldProcess('WingetPatchingPathBag', 'Set in-memory path bag')) {
        $script:WingetPatchingPathBag = $PathBag
    }
}

function Reset-WingetPatchingPathBag {
    [CmdletBinding(SupportsShouldProcess)]
    param()
    if ($PSCmdlet.ShouldProcess('WingetPatchingPathBag', 'Reset in-memory path bag')) {
        $script:WingetPatchingPathBag = $null
    }
}

function Get-WingetPatchingPathBag {
    [CmdletBinding()]
    param()
    if ($null -eq $script:WingetPatchingPathBag) {
        return Get-WingetPatchingDefaultPathBag
    }
    return $script:WingetPatchingPathBag
}

function Resolve-WingetPatchingPackageRoot {
    <#
    .SYNOPSIS
      Locate the package root that contains version.json.
    .DESCRIPTION
      Windows PowerShell 5.1 can leave $PSScriptRoot empty when launched via
      powershell.exe -File. Prefer an explicit -PackageRoot, then fall back to
      script-directory candidates (PSScriptRoot, MyInvocation path, PSCommandPath,
      current directory) and each candidate's parent.
    #>
    [CmdletBinding()]
    param(
        [string]$PackageRoot = '',
        [string]$ScriptRoot = '',
        [string]$InvocationPath = '',
        [string]$CommandPath = '',
        [string]$CurrentDirectory = ''
    )

    $candidates = New-Object System.Collections.Generic.List[string]

    function Add-Candidate {
        param([string]$Path)
        if ([string]::IsNullOrWhiteSpace($Path)) { return }
        try {
            $full = [System.IO.Path]::GetFullPath($Path)
        }
        catch {
            $full = $Path.TrimEnd('\', '/')
        }
        if (-not [string]::IsNullOrWhiteSpace($full) -and -not $candidates.Contains($full)) {
            [void]$candidates.Add($full)
        }
    }

    Add-Candidate -Path $PackageRoot

    $scriptDir = $null
    if (-not [string]::IsNullOrWhiteSpace($ScriptRoot)) {
        $scriptDir = $ScriptRoot
    }
    elseif (-not [string]::IsNullOrWhiteSpace($InvocationPath)) {
        $scriptDir = Split-Path -Parent $InvocationPath
    }
    elseif (-not [string]::IsNullOrWhiteSpace($CommandPath)) {
        $scriptDir = Split-Path -Parent $CommandPath
    }
    elseif (-not [string]::IsNullOrWhiteSpace($CurrentDirectory)) {
        $scriptDir = $CurrentDirectory
    }
    else {
        $scriptDir = (Get-Location).Path
    }

    Add-Candidate -Path $scriptDir
    if (-not [string]::IsNullOrWhiteSpace($scriptDir)) {
        $parent = Split-Path -Parent $scriptDir
        Add-Candidate -Path $parent
    }

    foreach ($c in $candidates) {
        $versionPath = Join-Path $c 'version.json'
        if (Test-Path -LiteralPath $versionPath) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }

    $tried = if ($candidates.Count -gt 0) { $candidates -join '; ' } else { '(none)' }
    throw "Could not locate package root (version.json not found). Tried: $tried. Pass -PackageRoot to the package folder that contains version.json."
}
