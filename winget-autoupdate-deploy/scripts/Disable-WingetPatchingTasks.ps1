#Requires -Version 5.1
<#
.SYNOPSIS
  Emergency pause: disable Winget-AutoUpdate scheduled tasks (SYSTEM + UserContext).
#>
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'
$names = @('Winget-AutoUpdate', 'Winget-AutoUpdate-UserContext')

try {
    foreach ($name in $names) {
        $task = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
        if ($task) {
            Disable-ScheduledTask -TaskName $name | Out-Null
            Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
            Write-Output "Disabled: $name"
        }
        else {
            Write-Output "Not found: $name"
        }
    }
    exit 0
}
catch {
    Write-Error $_
    exit 1
}
