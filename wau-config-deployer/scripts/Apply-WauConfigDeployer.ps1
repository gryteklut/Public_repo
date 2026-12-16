#Requires -Version 5.1
<#
.SYNOPSIS
  Write WAU-native config files onto an existing stock WAU install.
.DESCRIPTION
  Writes excluded_apps.txt, included_apps.txt, and mods\<AppID>-arguments.txt pins.
  excluded_apps.txt is excludedApps plus seriesMaps.fromId only; uninstall-list IDs stay updatable.
  Optionally adjusts the existing WAU scheduled-task trigger for patch weekdays.
  Enables WAU self-update (WAU_DisableAutoUpdate=0) so machines previously
  installed with self-update off pick up the package default.
  Writes WAU_UpdatesAtLogon from schedule.atLogon (sample true) so a missed
  weekly Sunday run can catch up at the next logon. Weekly does not roll to Monday.
  Does not modify winget-upgrade.ps1 or other WAU engine files.
  Re-run after editing config.json / removal_list.json.
  Uninstalls are sourced only from removal_list.json.
  After a WAU self-update, re-run this script if the weekday trigger or settings reset.
.NOTES
  Exit codes: 0 success, 1 failure, 2 config invalid
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$PackageRoot = '',
    [string]$WauInstallDir = ''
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

function Write-ApplyLog {
    param([string]$Message, [string]$Level = 'INFO', [string]$LogPath = '')
    $line = '[{0}] [{1}] {2}' -f ([DateTime]::UtcNow.ToString('o')), $Level, $Message
    Write-Output $line
    if ($LogPath) {
        try { Add-Content -LiteralPath $LogPath -Value $line } catch { }
    }
}

function Set-WauConfigDeployerWhitelistRegistry {
    param([bool]$UseWhiteList)
    $regPath = 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate'
    if (-not (Test-Path -LiteralPath $regPath)) { return }
    $value = if ($UseWhiteList) { 1 } else { 0 }
    try {
        New-ItemProperty -LiteralPath $regPath -Name 'WAU_UseWhiteList' -Value $value -PropertyType DWord -Force | Out-Null
    }
    catch {
        Write-ApplyLog "Could not set WAU_UseWhiteList: $($_.Exception.Message)" 'WARN'
    }
}

function Set-WauConfigDeployerSelfUpdateRegistry {
    <#
    .SYNOPSIS
      Keep WAU self-update on. DISABLEWAUAUTOUPDATE=0 maps to WAU_DisableAutoUpdate=0.
      Apply writes this so existing installs that used DISABLEWAUAUTOUPDATE=1 are updated without reinstalling the MSI.
    #>
    param([string]$LogPath = '')
    $regPath = 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate'
    if (-not (Test-Path -LiteralPath $regPath)) { return }
    try {
        New-ItemProperty -LiteralPath $regPath -Name 'WAU_DisableAutoUpdate' -Value 0 -PropertyType DWord -Force | Out-Null
        Write-ApplyLog 'Set WAU_DisableAutoUpdate=0 (WAU self-update on)' 'INFO' $LogPath
    }
    catch {
        Write-ApplyLog "Could not set WAU_DisableAutoUpdate: $($_.Exception.Message)" 'WARN' $LogPath
    }
}

function Set-WauConfigDeployerLogonRegistry {
    <#
    .SYNOPSIS
      Keep WAU at-logon in sync with schedule.atLogon.
      UPDATESATLOGON maps to WAU_UpdatesAtLogon. Apply writes this so a later
      WAU self-update recreates the logon trigger from registry.
    #>
    param([bool]$AtLogon, [string]$LogPath = '')
    $regPath = 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate'
    if (-not (Test-Path -LiteralPath $regPath)) { return }
    $value = if ($AtLogon) { 1 } else { 0 }
    try {
        New-ItemProperty -LiteralPath $regPath -Name 'WAU_UpdatesAtLogon' -Value $value -PropertyType DWord -Force | Out-Null
        Write-ApplyLog ("Set WAU_UpdatesAtLogon={0}" -f $value) 'INFO' $LogPath
    }
    catch {
        Write-ApplyLog "Could not set WAU_UpdatesAtLogon: $($_.Exception.Message)" 'WARN' $LogPath
    }
}

function Set-WauConfigDeployerPatchWeekdays {
    <#
    .SYNOPSIS
      Keep the stock WAU task action; replace only the calendar trigger when weekdays are set.
      Stock WAU Weekly/BiWeekly/Monthly uses Tuesday. Apply can retarget to configured patch days.
      Weekly stays on the chosen weekday. A missed Sunday does not move to Monday.
      When schedule.atLogon is true, the same task also starts at logon so a missed weekly run can catch up.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param($Intent, [string]$LogPath)

    $taskName = 'Winget-AutoUpdate'
    $taskPath = '\WAU\'
    $task = Get-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction SilentlyContinue
    if (-not $task) {
        Write-ApplyLog "WAU task $taskPath$taskName not found; skip weekday retarget" 'WARN' $LogPath
        return
    }

    if ($Intent.Frequency -in @('daily', 'bidaily', 'never')) {
        Write-ApplyLog "Frequency $($Intent.Frequency) has no weekday retarget" 'INFO' $LogPath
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

    $weeks = 1
    if ($Intent.Frequency -eq 'biweekly') { $weeks = 2 }
    elseif ($Intent.Frequency -eq 'monthly') { $weeks = 4 }

    $triggers = New-Object System.Collections.Generic.List[object]
    $delaySpan = ConvertTo-WauConfigDeployerTimeSpan -Value $Intent.RandomDelay
    $delayIso = ConvertTo-WauConfigDeployerTaskDuration -Value $Intent.RandomDelay
    if ($delaySpan.TotalSeconds -gt 0) {
        $weekly = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $days -At $at -WeeksInterval $weeks -RandomDelay $delaySpan
        # Task Scheduler CIM requires ISO duration (PT2H). Never write HH:MM:SS.
        try { $weekly.RandomDelay = $delayIso } catch {
            Write-ApplyLog "Could not set RandomDelay=$delayIso : $($_.Exception.Message)" 'WARN' $LogPath
        }
    }
    else {
        $weekly = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $days -At $at -WeeksInterval $weeks
    }
    [void]$triggers.Add($weekly)
    if ($keepLogon) { [void]$triggers.Add((New-ScheduledTaskTrigger -AtLogOn)) }

    # Keep the existing WAU action and principal; only retarget triggers + StartWhenAvailable.
    $settings = $task.Settings
    try {
        $settings.StartWhenAvailable = $true
    }
    catch { }

    if ($PSCmdlet.ShouldProcess("$taskPath$taskName", "Set patch days $($days -join ',')")) {
        Set-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Trigger $triggers.ToArray() -Settings $settings | Out-Null
        Write-ApplyLog ("Retargeted WAU task to {0} {1} days={2} weeksInterval={3} logon={4}" -f $Intent.Frequency, $Intent.LocalTime, ($days -join ','), $weeks, $keepLogon) 'INFO' $LogPath
    }
}

function Set-WauConfigDeployerPausedState {
    param([bool]$Paused, [string]$LogPath)
    foreach ($name in @('Winget-AutoUpdate', 'Winget-AutoUpdate-UserContext')) {
        $task = Get-ScheduledTask -TaskName $name -TaskPath '\WAU\' -ErrorAction SilentlyContinue
        if (-not $task) { continue }
        if ($Paused) {
            Disable-ScheduledTask -TaskName $name -TaskPath '\WAU\' | Out-Null
            Write-ApplyLog "Disabled WAU task \WAU\$name (paused=true)" 'INFO' $LogPath
        }
        else {
            Enable-ScheduledTask -TaskName $name -TaskPath '\WAU\' | Out-Null
        }
    }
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
    if ($root.TrimEnd('\') -eq $paths.PolicyRoot.TrimEnd('\')) { throw "PackageRoot must not be $($paths.PolicyRoot). Run Apply from the package folder." }
    New-WauConfigDeployerSecureDirectory -Path $paths.PolicyRoot
    New-WauConfigDeployerSecureDirectory -Path $paths.LogDirectory
    $logPath = Join-Path $paths.LogDirectory 'deploy.log'

    $config = Read-WauConfigDeployerConfig -Path (Join-Path $root 'config\config.json')
    $validation = Test-WauConfigDeployerConfig -Config $config
    if (-not $validation.IsValid) {
        Write-ApplyLog ("Config invalid: " + ($validation.Errors -join '; ')) 'ERROR' $logPath
        exit 2
    }

    $removal = $null
    $removalSrc = Join-Path $root 'config\removal_list.json'
    if (Test-Path -LiteralPath $removalSrc) {
        $removal = Read-WauConfigDeployerJsonFile -Path $removalSrc
        $rv = Test-WauConfigDeployerRemovalList -RemovalList $removal
        if (-not $rv.IsValid) {
            Write-ApplyLog ("removal_list invalid: " + ($rv.Errors -join '; ')) 'ERROR' $logPath
            exit 2
        }
    }

    $wauDir = if ($WauInstallDir) { $WauInstallDir } else { Resolve-WauConfigDeployerWauInstallDir -Preferred $paths.WauInstallDir }
    if (-not (Test-WauConfigDeployerWauInstallDir -Path $wauDir)) {
        throw "Stock WAU is not installed (winget-upgrade.ps1 missing under $wauDir). Run Install-StockWau.ps1 first."
    }
    Write-ApplyLog "WAU install dir=$wauDir" 'INFO' $logPath

    # Persist package copies for later apply / removal runs. Delete before copy so a user-planted file
    # does not keep its owner and ACL.
    $rootFiles = @(
        @((Join-Path $root 'config\config.json'), $paths.ConfigPath),
        @($removalSrc, $paths.RemovalListPath),
        @((Join-Path $root 'version.json'), (Join-Path $paths.PolicyRoot 'version.json'))
    )
    foreach ($f in $rootFiles) {
        if (-not (Test-Path -LiteralPath $f[0])) { continue }
        Remove-Item -LiteralPath $f[1] -Force -ErrorAction SilentlyContinue
        Copy-Item -LiteralPath $f[0] -Destination $f[1]
    }
    New-WauConfigDeployerSecureDirectory -Path $paths.SharedDirectory -Empty
    New-WauConfigDeployerSecureDirectory -Path $paths.ScriptsDirectory -Empty
    foreach ($name in @('WauConfigDeployer.Paths.ps1', 'WauConfigDeployer.Config.ps1', 'WauConfigDeployer.SilentUninstall.ps1', 'WauConfigDeployer.Notify.ps1')) {
        Copy-Item -LiteralPath (Join-Path $root "Shared\$name") -Destination (Join-Path $paths.SharedDirectory $name)
    }
    Copy-Item -LiteralPath (Join-Path $root 'scripts\Remove-UnwantedApps.ps1') -Destination (Join-Path $paths.ScriptsDirectory 'Remove-UnwantedApps.ps1')

    $excluded = @(Get-WauConfigDeployerExcludedIds -Config $config)
    $included = @(Get-WauConfigDeployerIncludedIds -Config $config)
    $excludedPath = Join-Path $wauDir 'excluded_apps.txt'
    $includedPath = Join-Path $wauDir 'included_apps.txt'
    $null = Write-WauConfigDeployerListFile -Path $excludedPath -Ids $excluded
    Write-ApplyLog ("Wrote {0} ({1} ids)" -f $excludedPath, $excluded.Count) 'INFO' $logPath

    if ("$($config.updateMode)" -eq 'selected') {
        $null = Write-WauConfigDeployerListFile -Path $includedPath -Ids $included
        Write-ApplyLog ("Wrote {0} ({1} ids)" -f $includedPath, $included.Count) 'INFO' $logPath
        Set-WauConfigDeployerWhitelistRegistry -UseWhiteList $true
    }
    else {
        if (Test-Path -LiteralPath $includedPath) {
            Remove-Item -LiteralPath $includedPath -Force -ErrorAction SilentlyContinue
        }
        Set-WauConfigDeployerWhitelistRegistry -UseWhiteList $false
    }

    $modsDir = Join-Path $wauDir 'mods'
    $pins = @(Get-WauConfigDeployerPinEntries -Config $config)
    $written = @(Write-WauConfigDeployerPinMods -ModsDirectory $modsDir -Pins $pins)
    Write-ApplyLog ("Wrote {0} pin argument mod(s)" -f $written.Count) 'INFO' $logPath

    $sampleMods = Join-Path $root 'config\mods'
    if (Test-Path -LiteralPath $sampleMods) {
        Get-ChildItem -LiteralPath $sampleMods -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ne 'README.md' } |
            ForEach-Object {
                Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $modsDir $_.Name) -Force
                Write-ApplyLog "Copied sample mod $($_.Name)" 'INFO' $logPath
            }
    }

    Set-WauConfigDeployerSelfUpdateRegistry -LogPath $logPath

    $intent = Get-WauConfigDeployerScheduleIntent -Config $config
    Set-WauConfigDeployerLogonRegistry -AtLogon:([bool]$intent.AtLogon) -LogPath $logPath
    Set-WauConfigDeployerPatchWeekdays -Intent $intent -LogPath $logPath
    Set-WauConfigDeployerPausedState -Paused:([bool]$config.paused) -LogPath $logPath

    Write-ApplyLog 'WAU Config Deployer applied' 'INFO' $logPath
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-ApplyLog $msg 'ERROR'
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
