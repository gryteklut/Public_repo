#Requires -Version 5.1
<#
.SYNOPSIS
  Uninstall apps listed in removal_list.json (independent of WAU).
  removal_list.json is the only uninstall source.
.DESCRIPTION
  Silent uninstall with an optional English user toast for success or failure.
  Package ids that start with Microsoft or Windows stay silent. Other apps toast on both outcomes.
  Skips silently when the app is already gone (ARP, winget list including MSIX, and Appx).
  Resolves winget.exe from the App Installer package so the SYSTEM task does not need a user alias.
  Finds installed packages by display-name search on winget list and uninstalls every matching ID
  (including MSIX\... Store packages). Appx/MSIX fallback covers packages winget still lists after ARP is gone.
  After removal, WAU excluded_apps.txt is rewritten from excludedApps and seriesMaps only.
  Re-syncs WAU patch weekday and logon registry from config.json (covers WAU self-update reset).
  Recopies package toast icons over the WAU icons folder after a WAU self-update.
  Removal-list IDs are not added to the WAU blocklist, so stock WAU can still update those
  apps until this task uninstalls them.
.NOTES
  Exit codes: 0 success, 1 failure, 2 invalid list
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$PackageRoot = '',
    [string]$RemovalListPath = ''
)

$ErrorActionPreference = 'Stop'

try {
    $hintRoot = if ($PackageRoot) { $PackageRoot } else { Split-Path -Parent $PSScriptRoot }
    $shared = Join-Path $hintRoot 'Shared'
    if (-not (Test-Path -LiteralPath (Join-Path $shared 'WauConfigDeployer.Paths.ps1'))) {
        $parentShared = Join-Path (Split-Path -Parent $hintRoot) 'Shared'
        if (Test-Path -LiteralPath (Join-Path $parentShared 'WauConfigDeployer.Paths.ps1')) {
            $shared = $parentShared
        }
    }
    . (Join-Path $shared 'WauConfigDeployer.Paths.ps1')
    . (Join-Path $shared 'WauConfigDeployer.Config.ps1')
    . (Join-Path $shared 'WauConfigDeployer.WauTasks.ps1')
    . (Join-Path $shared 'WauConfigDeployer.SilentUninstall.ps1')
    $summaryToast = Join-Path $shared 'WauConfigDeployer.SummaryToast.ps1'
    if (Test-Path -LiteralPath $summaryToast) { . $summaryToast }
    $toastIcons = Join-Path $shared 'WauConfigDeployer.ToastIcons.ps1'
    if (Test-Path -LiteralPath $toastIcons) { . $toastIcons }

    $root = Resolve-WauConfigDeployerPackageRoot -PackageRoot $PackageRoot -ScriptRoot $PSScriptRoot
    $notifyScript = Join-Path $shared 'WauConfigDeployer.Notify.ps1'
    if (Test-Path -LiteralPath $notifyScript) { . $notifyScript }

    $paths = Get-WauConfigDeployerPathBag
    New-Item -ItemType Directory -Path $paths.LogDirectory -Force | Out-Null
    $logPath = Join-Path $paths.LogDirectory 'removal.log'

    if (-not $RemovalListPath) {
        foreach ($c in @(
                $paths.RemovalListPath,
                (Join-Path $root 'removal_list.json'),
                (Join-Path $root 'config\removal_list.json')
            )) {
            if ($c -and (Test-Path -LiteralPath $c)) { $RemovalListPath = $c; break }
        }
    }
    if (-not $RemovalListPath -or -not (Test-Path -LiteralPath $RemovalListPath)) {
        Write-WauConfigDeployerLog 'removal_list.json not found' -Level 'ERROR' -LogPath $logPath
        exit 2
    }

    $listObj = Read-WauConfigDeployerJsonFile -Path $RemovalListPath
    $lv = Test-WauConfigDeployerRemovalList -RemovalList $listObj
    if (-not $lv.IsValid) {
        Write-WauConfigDeployerLog ("removal list invalid: " + ($lv.Errors -join '; ')) -Level 'ERROR' -LogPath $logPath
        exit 2
    }
    $apps = @($listObj.apps)
    if ($apps.Count -eq 0) {
        Write-WauConfigDeployerLog 'removal list empty; nothing to do' -Level 'INFO' -LogPath $logPath
        exit 0
    }

    $cfg = $null
    $cfgPath = if (Test-Path -LiteralPath $paths.ConfigPath) { $paths.ConfigPath } elseif (Test-Path -LiteralPath (Join-Path $root 'config\config.json')) { Join-Path $root 'config\config.json' } else { $null }
    if ($cfgPath) { $cfg = Read-WauConfigDeployerConfig -Path $cfgPath }

    # Keep WAU exclude list in sync with explicit excludes + seriesMaps; do not add removal IDs
    if ($cfg) {
        $excluded = @(Get-WauConfigDeployerExcludedIds -Config $cfg)
        $wauDir = Resolve-WauConfigDeployerWauInstallDir
        if (Test-Path -LiteralPath $wauDir) {
            $null = Write-WauConfigDeployerListFile -Path (Join-Path $wauDir 'excluded_apps.txt') -Ids $excluded
            Write-WauConfigDeployerLog "Refreshed excluded_apps.txt from excludedApps and seriesMaps" -Level 'INFO' -LogPath $logPath
        }

        $intent = Get-WauConfigDeployerScheduleIntent -Config $cfg
        Set-WauConfigDeployerLogonRegistry -AtLogon:([bool]$intent.AtLogon) -LogPath $logPath
        Set-WauConfigDeployerPatchWeekdays -Intent $intent -LogPath $logPath
        if (Get-Command Set-WauConfigDeployerNotificationLevelRegistry -ErrorAction SilentlyContinue) {
            $notifyLevel = [string]$cfg.notificationLevel
            if ([string]::IsNullOrWhiteSpace($notifyLevel)) { $notifyLevel = 'None' }
            Set-WauConfigDeployerNotificationLevelRegistry -Level $notifyLevel -LogPath $logPath
            Install-WauConfigDeployerSummaryMods -PackageRoot $root -WauInstallDir $wauDir -LogPath $logPath
        }
    }

    if (Get-Command Install-WauConfigDeployerToastIcons -ErrorAction SilentlyContinue) {
        $toastWauDir = if ($wauDir) { $wauDir } else { Resolve-WauConfigDeployerWauInstallDir }
        if ($toastWauDir -and (Test-Path -LiteralPath $toastWauDir)) {
            Install-WauConfigDeployerToastIcons -PackageRoot $root -WauInstallDir $toastWauDir -LogPath $logPath
        }
    }

    $failures = 0
    $notifiedProducts = @{}
    foreach ($app in $apps) {
      $id = ''
      try {
        $entry = ConvertTo-WauConfigDeployerHashtable $app
        $id = [string]$entry.id
        $result = Invoke-WauConfigDeployerRemovalEntry -Entry $entry -Config $cfg -NotifiedProducts $notifiedProducts -ShouldProcess {
            param($targetId)
            $PSCmdlet.ShouldProcess($targetId, 'Silent uninstall')
        }
        foreach ($line in @($result.Logs)) {
            Write-WauConfigDeployerLog $line.Message -Level $line.Level -LogPath $logPath
        }
        if ($result.Status -eq 'failed') { $failures++ }
      }
      catch {
        $failures++
        $label = if ($id) { $id } else { 'removal entry' }
        Write-WauConfigDeployerLog "${label}: $($_.Exception.Message)" -Level 'ERROR' -LogPath $logPath
      }
    }

    Write-WauConfigDeployerLog "Done failures=$failures" -Level 'INFO' -LogPath $logPath
    if ($failures -gt 0) { exit 1 }
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-WauConfigDeployerLog $msg -Level 'ERROR'
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
