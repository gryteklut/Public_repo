#Requires -Version 5.1
<#
.SYNOPSIS
  WAU postsys mod: record that SYSTEM upgrades finished.
.DESCRIPTION
  Official WAU hook after SYSTEM updates and before the user-context pass.
  The summary-toast watcher owns the finish toast so user-context upgrades are included.
#>

$ErrorActionPreference = 'Continue'

try {
    $programData = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    $shared = Join-Path $programData 'WauConfigDeployer\Shared\WauConfigDeployer.SummaryToast.ps1'
    if (Test-Path -LiteralPath $shared) {
        . $shared
        Write-WauConfigDeployerSummaryLog -Message 'postsys: SYSTEM updates finished'
    }
}
catch { }
