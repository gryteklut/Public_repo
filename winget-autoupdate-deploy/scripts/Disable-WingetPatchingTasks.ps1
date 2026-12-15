#Requires -Version 5.1
<#
.SYNOPSIS
  Emergency pause: disable Winget-AutoUpdate scheduled tasks (SYSTEM + UserContext).
#>
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'
# WAU 2.12 registers under TaskPath \WAU\ (see WAU-MSI_Actions.ps1).
$taskPath = '\WAU\'
$names = @('Winget-AutoUpdate', 'Winget-AutoUpdate-UserContext')

try {
    foreach ($name in $names) {
        $task = Get-ScheduledTask -TaskName $name -TaskPath $taskPath -ErrorAction SilentlyContinue
        if (-not $task) {
            $task = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue | Select-Object -First 1
        }
        if ($task) {
            Disable-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath | Out-Null
            Stop-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction SilentlyContinue
            Write-Output "Disabled: $($task.TaskPath)$($task.TaskName)"
        }
        else {
            Write-Output "Not found: ${taskPath}${name}"
        }
    }
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Output ("[{0}] [ERROR] {1}" -f ([DateTime]::UtcNow.ToString('o')), $msg)
    if ($_.ScriptStackTrace) {
        Write-Output ("[{0}] [ERROR] ScriptStackTrace: {1}" -f ([DateTime]::UtcNow.ToString('o')), ($_.ScriptStackTrace -replace '\r?\n', ' <- '))
    }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
