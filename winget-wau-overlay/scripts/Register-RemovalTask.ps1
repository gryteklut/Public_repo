#Requires -Version 5.1
<#
.SYNOPSIS
  Register a scheduled task that uninstalls apps from removal_list.json.
.DESCRIPTION
  Independent of WAU's update cycle. Default: weekly Sunday 12:00 local + StartWhenAvailable.
  Override with config.removalSchedule. Does not modify WAU tasks or scripts.
.NOTES
  Exit codes: 0 success, 1 failure
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$PackageRoot = '',
    [switch]$Unregister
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

function Write-RegLog {
    param([string]$Message, [string]$Level = 'INFO')
    Write-Output ('[{0}] [{1}] {2}' -f ([DateTime]::UtcNow.ToString('o')), $Level, $Message)
}

try {
    $hintRoot = $PackageRoot
    if ([string]::IsNullOrWhiteSpace($hintRoot) -and $script:CapturedScriptRoot) {
        $hintRoot = Split-Path -Parent $script:CapturedScriptRoot
    }
    . (Join-Path (Join-Path $hintRoot 'Shared') 'WauOverlay.Paths.ps1')
    . (Join-Path (Join-Path $hintRoot 'Shared') 'WauOverlay.Config.ps1')

    $root = Resolve-WauOverlayPackageRoot -PackageRoot $PackageRoot -ScriptRoot $script:CapturedScriptRoot -InvocationPath $script:InvocationPath -CommandPath $script:CommandPath
    $paths = Get-WauOverlayPathBag
    $taskName = [string]$paths.RemovalTaskName
    $taskPath = [string]$paths.RemovalTaskPath
    if ($taskPath -notmatch '\\$') { $taskPath += '\' }
    $full = "$taskPath$taskName"

    if ($Unregister) {
        if ($PSCmdlet.ShouldProcess($full, 'Unregister removal task')) {
            Unregister-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Confirm:$false -ErrorAction SilentlyContinue
            Write-RegLog "Unregistered $full"
        }
        exit 0
    }

    $removeScript = Join-Path $paths.ScriptsDirectory 'Remove-UnwantedApps.ps1'
    if (-not (Test-Path -LiteralPath $removeScript)) {
        $removeScript = Join-Path $root 'scripts\Remove-UnwantedApps.ps1'
    }
    if (-not (Test-Path -LiteralPath $removeScript)) {
        throw "Remove-UnwantedApps.ps1 not found"
    }

    $weekday = 'Sunday'
    $localTime = '12:00:00'
    $frequency = 'weekly'
    $cfgPath = if (Test-Path -LiteralPath $paths.ConfigPath) { $paths.ConfigPath } else { Join-Path $root 'config\config.json' }
    if (Test-Path -LiteralPath $cfgPath) {
        $cfg = Read-WauOverlayConfig -Path $cfgPath
        if ($cfg.ContainsKey('removalSchedule') -and $cfg.removalSchedule) {
            $rs = ConvertTo-WauOverlayHashtable $cfg.removalSchedule
            if ($rs.weekday) { $weekday = @(Get-WauOverlayWeekdayList $rs.weekday)[0] }
            if ($rs.localTime) { $localTime = [string]$rs.localTime }
            if ($rs.frequency) { $frequency = ([string]$rs.frequency).ToLowerInvariant() }
        }
    }

    if (-not $PSCmdlet.ShouldProcess($full, 'Register independent removal task')) {
        exit 0
    }

    $arg = "-NoProfile -ExecutionPolicy Bypass -File `"$removeScript`" -PackageRoot `"$($paths.PolicyRoot)`""
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
    $at = $localTime
    try { $at = [DateTime]::Parse($localTime) } catch { }

    if ($frequency -eq 'daily') {
        $trigger = New-ScheduledTaskTrigger -Daily -At $at
    }
    else {
        $weeks = if ($frequency -eq 'biweekly') { 2 } elseif ($frequency -eq 'monthly') { 4 } else { 1 }
        $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $weekday -At $at -WeeksInterval $weeks
    }

    $principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -Compatibility Win8 -StartWhenAvailable `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit (New-TimeSpan -Hours 2)

    $inputObject = New-ScheduledTask -Action $action -Trigger $trigger -Principal $principal -Settings $settings
    Register-ScheduledTask -TaskName $taskName -TaskPath $taskPath -InputObject $inputObject -Force | Out-Null
    Write-RegLog "Registered $full (SYSTEM, $frequency $weekday $localTime) -> $removeScript"
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-RegLog $msg 'ERROR'
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
