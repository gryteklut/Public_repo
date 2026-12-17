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
  Copies mods\toast-icons PNG files over the stock WAU icons folder.
  Does not modify winget-upgrade.ps1 or other WAU engine files.
  Re-run after editing config.json / removal_list.json.
  Uninstalls are sourced only from removal_list.json.
  The removal scheduled task also re-syncs WAU weekday and logon settings from config.json.
.NOTES
  Exit codes: 0 success, 1 failure, 2 config invalid
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$PackageRoot = '',
    [string]$WauInstallDir = ''
)

$ErrorActionPreference = 'Stop'

function Set-WauConfigDeployerWhitelistRegistry {
    param([bool]$UseWhiteList)
    $regPath = 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate'
    if (-not (Test-Path -LiteralPath $regPath)) { return }
    $value = if ($UseWhiteList) { 1 } else { 0 }
    try {
        New-ItemProperty -LiteralPath $regPath -Name 'WAU_UseWhiteList' -Value $value -PropertyType DWord -Force | Out-Null
    }
    catch {
        Write-WauConfigDeployerLog "Could not set WAU_UseWhiteList: $($_.Exception.Message)" -Level 'WARN'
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
        Write-WauConfigDeployerLog 'Set WAU_DisableAutoUpdate=0 (WAU self-update on)' -Level 'INFO' -LogPath $LogPath
    }
    catch {
        Write-WauConfigDeployerLog "Could not set WAU_DisableAutoUpdate: $($_.Exception.Message)" -Level 'WARN' -LogPath $LogPath
    }
}

function Set-WauConfigDeployerPausedState {
    param([bool]$Paused, [string]$LogPath)
    foreach ($name in @('Winget-AutoUpdate', 'Winget-AutoUpdate-UserContext')) {
        $task = Get-ScheduledTask -TaskName $name -TaskPath '\WAU\' -ErrorAction SilentlyContinue
        if (-not $task) { continue }
        if ($Paused) {
            Disable-ScheduledTask -TaskName $name -TaskPath '\WAU\' | Out-Null
            Write-WauConfigDeployerLog "Disabled WAU task \WAU\$name (paused=true)" -Level 'INFO' -LogPath $LogPath
        }
        else {
            Enable-ScheduledTask -TaskName $name -TaskPath '\WAU\' | Out-Null
        }
    }
}

try {
    $hintRoot = if ($PackageRoot) { $PackageRoot } else { Split-Path -Parent $PSScriptRoot }

    . (Join-Path $hintRoot 'Shared\WauConfigDeployer.Paths.ps1')
    . (Join-Path $hintRoot 'Shared\WauConfigDeployer.Config.ps1')
    . (Join-Path $hintRoot 'Shared\WauConfigDeployer.WauTasks.ps1')
    . (Join-Path $hintRoot 'Shared\WauConfigDeployer.SummaryToast.ps1')
    . (Join-Path $hintRoot 'Shared\WauConfigDeployer.ToastIcons.ps1')

    $root = Resolve-WauConfigDeployerPackageRoot -PackageRoot $PackageRoot -ScriptRoot $PSScriptRoot
    $paths = Get-WauConfigDeployerPathBag
    if ($root.TrimEnd('\') -eq $paths.PolicyRoot.TrimEnd('\')) { throw "PackageRoot must not be $($paths.PolicyRoot). Run Apply from the package folder." }
    New-WauConfigDeployerSecureDirectory -Path $paths.PolicyRoot
    New-WauConfigDeployerSecureDirectory -Path $paths.LogDirectory
    $logPath = Join-Path $paths.LogDirectory 'deploy.log'

    $config = Read-WauConfigDeployerConfig -Path (Join-Path $root 'config\config.json')
    $validation = Test-WauConfigDeployerConfig -Config $config
    if (-not $validation.IsValid) {
        Write-WauConfigDeployerLog ("Config invalid: " + ($validation.Errors -join '; ')) -Level 'ERROR' -LogPath $logPath
        exit 2
    }

    $removal = $null
    $removalSrc = Join-Path $root 'config\removal_list.json'
    if (Test-Path -LiteralPath $removalSrc) {
        $removal = Read-WauConfigDeployerJsonFile -Path $removalSrc
        $rv = Test-WauConfigDeployerRemovalList -RemovalList $removal
        if (-not $rv.IsValid) {
            Write-WauConfigDeployerLog ("removal_list invalid: " + ($rv.Errors -join '; ')) -Level 'ERROR' -LogPath $logPath
            exit 2
        }
    }

    $wauDir = if ($WauInstallDir) { $WauInstallDir } else { Resolve-WauConfigDeployerWauInstallDir -Preferred $paths.WauInstallDir }
    if (-not (Test-WauConfigDeployerWauInstallDir -Path $wauDir)) {
        throw "Stock WAU is not installed (winget-upgrade.ps1 missing under $wauDir). Run Install-StockWau.ps1 first."
    }
    Write-WauConfigDeployerLog "WAU install dir=$wauDir" -Level 'INFO' -LogPath $logPath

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
    foreach ($name in @('WauConfigDeployer.Paths.ps1', 'WauConfigDeployer.Config.ps1', 'WauConfigDeployer.WauTasks.ps1', 'WauConfigDeployer.SilentUninstall.ps1', 'WauConfigDeployer.Notify.ps1', 'WauConfigDeployer.SummaryToast.ps1', 'WauConfigDeployer.ToastIcons.ps1')) {
        Copy-Item -LiteralPath (Join-Path $root "Shared\$name") -Destination (Join-Path $paths.SharedDirectory $name)
    }
    Copy-Item -LiteralPath (Join-Path $root 'scripts\Remove-UnwantedApps.ps1') -Destination (Join-Path $paths.ScriptsDirectory 'Remove-UnwantedApps.ps1')
    Copy-Item -LiteralPath (Join-Path $root 'scripts\Watch-WauSummaryToast.ps1') -Destination (Join-Path $paths.ScriptsDirectory 'Watch-WauSummaryToast.ps1')
    $policyMods = Join-Path $paths.PolicyRoot 'mods'
    New-Item -ItemType Directory -Path $policyMods -Force | Out-Null
    foreach ($modName in @('_WAU-mods.ps1', '_WAU-mods-postsys.ps1')) {
        Copy-Item -LiteralPath (Join-Path $root "mods\$modName") -Destination (Join-Path $policyMods $modName) -Force
    }
    $policyToastIcons = Join-Path $policyMods 'toast-icons'
    New-Item -ItemType Directory -Path $policyToastIcons -Force | Out-Null
    foreach ($iconName in @(Get-WauConfigDeployerToastIconNames)) {
        $iconSrc = Join-Path $root "mods\toast-icons\$iconName"
        if (Test-Path -LiteralPath $iconSrc) {
            Copy-Item -LiteralPath $iconSrc -Destination (Join-Path $policyToastIcons $iconName) -Force
        }
    }

    $excluded = @(Get-WauConfigDeployerExcludedIds -Config $config)
    $included = @(Get-WauConfigDeployerIncludedIds -Config $config)
    $excludedPath = Join-Path $wauDir 'excluded_apps.txt'
    $includedPath = Join-Path $wauDir 'included_apps.txt'
    $null = Write-WauConfigDeployerListFile -Path $excludedPath -Ids $excluded
    Write-WauConfigDeployerLog ("Wrote {0} ({1} ids)" -f $excludedPath, $excluded.Count) -Level 'INFO' -LogPath $logPath

    if ("$($config.updateMode)" -eq 'selected') {
        $null = Write-WauConfigDeployerListFile -Path $includedPath -Ids $included
        Write-WauConfigDeployerLog ("Wrote {0} ({1} ids)" -f $includedPath, $included.Count) -Level 'INFO' -LogPath $logPath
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
    Write-WauConfigDeployerLog ("Wrote {0} pin argument mod(s)" -f $written.Count) -Level 'INFO' -LogPath $logPath
    Install-WauConfigDeployerSummaryMods -PackageRoot $root -WauInstallDir $wauDir -LogPath $logPath
    Install-WauConfigDeployerToastIcons -PackageRoot $root -WauInstallDir $wauDir -LogPath $logPath

    Set-WauConfigDeployerSelfUpdateRegistry -LogPath $logPath
    $notifyLevel = [string]$config.notificationLevel
    if ([string]::IsNullOrWhiteSpace($notifyLevel)) { $notifyLevel = 'None' }
    Set-WauConfigDeployerNotificationLevelRegistry -Level $notifyLevel -LogPath $logPath

    $intent = Get-WauConfigDeployerScheduleIntent -Config $config
    Set-WauConfigDeployerLogonRegistry -AtLogon:([bool]$intent.AtLogon) -LogPath $logPath
    Set-WauConfigDeployerPatchWeekdays -Intent $intent -LogPath $logPath
    Set-WauConfigDeployerPausedState -Paused:([bool]$config.paused) -LogPath $logPath

    Write-WauConfigDeployerLog 'WAU Config Deployer applied' -Level 'INFO' -LogPath $logPath
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-WauConfigDeployerLog $msg -Level 'ERROR'
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
