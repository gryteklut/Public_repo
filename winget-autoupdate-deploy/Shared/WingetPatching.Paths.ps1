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
