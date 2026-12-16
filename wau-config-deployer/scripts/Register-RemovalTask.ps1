#Requires -Version 5.1
<#
.SYNOPSIS
  Register a scheduled task that uninstalls apps from removal_list.json.
.DESCRIPTION
  Independent of WAU's update cycle. Default: weekly Sunday 12:00 local + StartWhenAvailable.
  Override with config.removalSchedule. When removalSchedule.atLogon is true, the task
  also starts at logon (sample: weekly Sunday 11:00 plus logon). Does not modify WAU tasks or scripts.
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
    . (Join-Path (Join-Path $hintRoot 'Shared') 'WauConfigDeployer.Paths.ps1')
    . (Join-Path (Join-Path $hintRoot 'Shared') 'WauConfigDeployer.Config.ps1')

    $root = Resolve-WauConfigDeployerPackageRoot -PackageRoot $PackageRoot -ScriptRoot $script:CapturedScriptRoot -InvocationPath $script:InvocationPath -CommandPath $script:CommandPath
    $paths = Get-WauConfigDeployerPathBag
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

    $cfg = @{ }
    $cfgPath = if (Test-Path -LiteralPath $paths.ConfigPath) { $paths.ConfigPath } else { Join-Path $root 'config\config.json' }
    if (Test-Path -LiteralPath $cfgPath) {
        $cfg = Read-WauConfigDeployerConfig -Path $cfgPath
    }
    $intent = Get-WauConfigDeployerRemovalScheduleIntent -Config $cfg
    $weekday = [string]$intent.Weekday
    $localTime = [string]$intent.LocalTime
    $frequency = [string]$intent.Frequency
    $atLogon = [bool]$intent.AtLogon

    if (-not $PSCmdlet.ShouldProcess($full, 'Register independent removal task')) {
        exit 0
    }

    $arg = "-NoProfile -ExecutionPolicy Bypass -File `"$removeScript`" -PackageRoot `"$($paths.PolicyRoot)`""
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
    $at = $localTime
    try { $at = [DateTime]::Parse($localTime) } catch { }

    $triggers = New-Object System.Collections.Generic.List[object]
    if ($frequency -eq 'daily') {
        [void]$triggers.Add((New-ScheduledTaskTrigger -Daily -At $at))
    }
    else {
        $weeks = [int]$intent.WeeksInterval
        [void]$triggers.Add((New-ScheduledTaskTrigger -Weekly -DaysOfWeek $weekday -At $at -WeeksInterval $weeks))
    }
    if ($atLogon) {
        [void]$triggers.Add((New-ScheduledTaskTrigger -AtLogOn))
    }

    $principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -Compatibility Win8 -StartWhenAvailable `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit (New-TimeSpan -Hours 2) `
        -MultipleInstances IgnoreNew

    $inputObject = New-ScheduledTask -Action $action -Trigger $triggers.ToArray() -Principal $principal -Settings $settings
    Register-ScheduledTask -TaskName $taskName -TaskPath $taskPath -InputObject $inputObject -Force | Out-Null
    $when = if ($frequency -eq 'daily') { "daily $localTime" } else { "$frequency $weekday $localTime" }
    if ($atLogon) { $when = "$when + logon" }
    Write-RegLog "Registered $full (SYSTEM, $when) -> $removeScript"
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-RegLog $msg 'ERROR'
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
