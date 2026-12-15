#Requires -Version 5.1
<#
.SYNOPSIS
  Resume after emergency pause: enable Winget-AutoUpdate scheduled tasks.
#>
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'
$names = @('Winget-AutoUpdate', 'Winget-AutoUpdate-UserContext')

try {
    foreach ($name in $names) {
        $task = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
        if ($task) {
            Enable-ScheduledTask -TaskName $name | Out-Null
            Write-Output "Enabled: $name"
        }
        else {
            Write-Output "Not found: $name"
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
