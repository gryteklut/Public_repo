#Requires -Version 5.1
<#
.SYNOPSIS
  Scheduled-task and registry helpers for stock WAU patch schedule.
#>

function Set-WauConfigDeployerLogonRegistry {
    <#
    .SYNOPSIS
      Keep WAU at-logon in sync with schedule.atLogon.
      UPDATESATLOGON maps to WAU_UpdatesAtLogon so a WAU self-update recreates the logon trigger from registry.
    #>
    param([bool]$AtLogon, [string]$LogPath = '')
    $regPath = 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate'
    if (-not (Test-Path -LiteralPath $regPath)) { return }
    $value = if ($AtLogon) { 1 } else { 0 }
    try {
        New-ItemProperty -LiteralPath $regPath -Name 'WAU_UpdatesAtLogon' -Value $value -PropertyType DWord -Force | Out-Null
        Write-WauConfigDeployerLog ("Set WAU_UpdatesAtLogon={0}" -f $value) -Level 'INFO' -LogPath $LogPath
    }
    catch {
        Write-WauConfigDeployerLog "Could not set WAU_UpdatesAtLogon: $($_.Exception.Message)" -Level 'WARN' -LogPath $LogPath
    }
}

function Set-WauConfigDeployerPatchWeekdays {
    <#
    .SYNOPSIS
      Keep the stock WAU task action; replace only the calendar trigger when weekdays are set.
      Stock WAU Weekly/BiWeekly/Monthly uses Tuesday. The package retargets to configured patch days.
      Weekly stays on the chosen weekday. A missed Sunday does not move to Monday.
      When schedule.atLogon is true, the same task also starts at logon so a missed weekly run can catch up.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param($Intent, [string]$LogPath)

    $taskName = 'Winget-AutoUpdate'
    $taskPath = '\WAU\'
    $task = Get-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction SilentlyContinue
    if (-not $task) {
        Write-WauConfigDeployerLog "WAU task $taskPath$taskName not found; skip weekday retarget" -Level 'WARN' -LogPath $LogPath
        return
    }

    if ($Intent.Frequency -in @('daily', 'bidaily', 'never')) {
        Write-WauConfigDeployerLog "Frequency $($Intent.Frequency) has no weekday retarget" -Level 'INFO' -LogPath $LogPath
        return
    }

    $days = @($Intent.Weekday)
    if ($days.Count -eq 0) { $days = @('Sunday') }

    $keepLogon = $false
    foreach ($t in @($task.Triggers)) {
        $cimName = $null
        if ($t.PSObject.Properties['CimClass'] -and $t.CimClass) { $cimName = [string]$t.CimClass.CimClassName }
        if ($cimName -match 'Logon') { $keepLogon = $true; break }
    }
    if ($Intent.AtLogon) { $keepLogon = $true }

    $at = $Intent.LocalTime
    try {
        $parsed = [DateTime]::Parse($Intent.LocalTime)
        $at = $parsed
    }
    catch { $at = '11:00' }

    $weeks = [int]$Intent.WeeksInterval
    if ($weeks -lt 1) { $weeks = 1 }

    $triggers = New-Object System.Collections.Generic.List[object]
    $delaySpan = ConvertTo-WauConfigDeployerTimeSpan -Value $Intent.RandomDelay
    $delayIso = ConvertTo-WauConfigDeployerTaskDuration -Value $Intent.RandomDelay
    if ($delaySpan.TotalSeconds -gt 0) {
        $weekly = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $days -At $at -WeeksInterval $weeks -RandomDelay $delaySpan
        try { $weekly.RandomDelay = $delayIso } catch {
            Write-WauConfigDeployerLog "Could not set RandomDelay=$delayIso : $($_.Exception.Message)" -Level 'WARN' -LogPath $LogPath
        }
    }
    else {
        $weekly = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $days -At $at -WeeksInterval $weeks
    }
    [void]$triggers.Add($weekly)
    if ($keepLogon) { [void]$triggers.Add((New-ScheduledTaskTrigger -AtLogOn)) }

    $settings = $task.Settings
    try {
        $settings.StartWhenAvailable = $true
    }
    catch { }

    if ($PSCmdlet.ShouldProcess("$taskPath$taskName", "Set patch days $($days -join ',')")) {
        Set-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Trigger $triggers.ToArray() -Settings $settings | Out-Null
        Write-WauConfigDeployerLog ("Retargeted WAU task to {0} {1} days={2} weeksInterval={3} logon={4}" -f $Intent.Frequency, $Intent.LocalTime, ($days -join ','), $weeks, $keepLogon) -Level 'INFO' -LogPath $LogPath
    }
}