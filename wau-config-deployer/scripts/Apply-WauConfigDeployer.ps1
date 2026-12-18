#Requires -Version 5.1
<#
.SYNOPSIS
  Apply one or more WAU Config Deployer layers onto an existing stock WAU install.
.DESCRIPTION
  Layers (pass -Layer):
    Core           — Core with settings: lists, pins, schedule, pause, self-update. No Uninstall addon, no Toast Mod.
    ToastMod       — Toast Mod: summary-toast mods, toast-icons overlay, WAU_NotificationLevel (sample SuccessOnly).
    Simplistic     — Optional Simplistic presentation on Toast Mod (cleaner copy). Requires Toast Mod.
    UninstallAddon — Uninstall addon: ProgramData removal scripts + removal_list.json. Does not register or run removal.

  Default is Core only. Composition entrypoints (Deploy-*.ps1) select layers.
  Re-running one layer refreshes only that layer.
.NOTES
  Exit codes: 0 success, 1 failure, 2 config invalid
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$PackageRoot = '',
    [string]$WauInstallDir = '',
    [ValidateSet('Core', 'ToastMod', 'Simplistic', 'UninstallAddon')]
    [string[]]$Layer = @('Core')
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

function Get-WauConfigDeployerOrderedLayers {
    param([string[]]$Requested)
    $order = @('Core', 'ToastMod', 'Simplistic', 'UninstallAddon')
    $seen = @{}
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($name in $order) {
        foreach ($r in @($Requested)) {
            if ($r -eq $name -and -not $seen.ContainsKey($name)) {
                $seen[$name] = $true
                [void]$out.Add($name)
            }
        }
    }
    return @($out)
}

try {
    $hintRoot = if ($PackageRoot) { $PackageRoot } else { Split-Path -Parent $PSScriptRoot }

    . (Join-Path $hintRoot 'Shared\WauConfigDeployer.Paths.ps1')
    . (Join-Path $hintRoot 'Shared\WauConfigDeployer.Config.ps1')
    . (Join-Path $hintRoot 'Shared\WauConfigDeployer.Layers.ps1')

    $layers = @(Get-WauConfigDeployerOrderedLayers -Requested $Layer)
    if ($layers.Count -eq 0) { throw 'No Apply layers requested. Pass -Layer Core, ToastMod, Simplistic, and/or UninstallAddon.' }

    $needWauTasks = ($layers -contains 'Core')
    $needSummary = ($layers -contains 'ToastMod' -or $layers -contains 'Simplistic')
    $needToastIcons = ($layers -contains 'ToastMod')
    $needSimplistic = ($layers -contains 'Simplistic')
    if ($needWauTasks) {
        . (Join-Path $hintRoot 'Shared\WauConfigDeployer.WauTasks.ps1')
    }
    if ($needSummary) {
        . (Join-Path $hintRoot 'Shared\WauConfigDeployer.SummaryToast.ps1')
    }
    if ($needToastIcons) {
        . (Join-Path $hintRoot 'Shared\WauConfigDeployer.ToastIcons.ps1')
    }
    if ($needSimplistic) {
        . (Join-Path $hintRoot 'Shared\WauConfigDeployer.SimplisticToast.ps1')
    }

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

    $packageVersion = 'unknown'
    $verPath = Join-Path $root 'version.json'
    if (Test-Path -LiteralPath $verPath) {
        try {
            $verObj = Get-Content -LiteralPath $verPath -Raw | ConvertFrom-Json
            if ($verObj.packageVersion) { $packageVersion = [string]$verObj.packageVersion }
        }
        catch { }
    }

    $removalSrc = Join-Path $root 'config\removal_list.json'
    if ($layers -contains 'UninstallAddon') {
        if (-not (Test-Path -LiteralPath $removalSrc)) {
            Write-WauConfigDeployerLog 'removal_list.json missing; Uninstall addon requires it' -Level 'ERROR' -LogPath $logPath
            exit 2
        }
        $removal = Read-WauConfigDeployerJsonFile -Path $removalSrc
        $rv = Test-WauConfigDeployerRemovalList -RemovalList $removal
        if (-not $rv.IsValid) {
            Write-WauConfigDeployerLog ("removal_list invalid: " + ($rv.Errors -join '; ')) -Level 'ERROR' -LogPath $logPath
            exit 2
        }
    }

    $wauDir = $null
    if ($layers -contains 'Core' -or $layers -contains 'ToastMod' -or $layers -contains 'Simplistic') {
        $wauDir = if ($WauInstallDir) { $WauInstallDir } else { Resolve-WauConfigDeployerWauInstallDir -Preferred $paths.WauInstallDir }
        if (-not (Test-WauConfigDeployerWauInstallDir -Path $wauDir)) {
            throw "Stock WAU is not installed (winget-upgrade.ps1 missing under $wauDir). Run Deploy-Core.ps1 / Install-StockWau.ps1 first."
        }
        Write-WauConfigDeployerLog "WAU install dir=$wauDir" -Level 'INFO' -LogPath $logPath
    }

    Write-WauConfigDeployerLog ("Apply layers: " + ($layers -join ', ')) -Level 'INFO' -LogPath $logPath

    foreach ($layerName in $layers) {
        switch ($layerName) {
            'Core' {
                # Persist package config for later apply / removal runs. Delete before copy so a user-planted file
                # does not keep its owner and ACL.
                foreach ($f in @(
                        @((Join-Path $root 'config\config.json'), $paths.ConfigPath),
                        @((Join-Path $root 'version.json'), (Join-Path $paths.PolicyRoot 'version.json'))
                    )) {
                    if (-not (Test-Path -LiteralPath $f[0])) { continue }
                    Remove-Item -LiteralPath $f[1] -Force -ErrorAction SilentlyContinue
                    Copy-Item -LiteralPath $f[0] -Destination $f[1]
                }
                if (-not (Test-Path -LiteralPath $paths.SharedDirectory)) {
                    New-WauConfigDeployerSecureDirectory -Path $paths.SharedDirectory
                }
                foreach ($name in @('WauConfigDeployer.Paths.ps1', 'WauConfigDeployer.Config.ps1', 'WauConfigDeployer.WauTasks.ps1', 'WauConfigDeployer.Layers.ps1')) {
                    Copy-Item -LiteralPath (Join-Path $root "Shared\$name") -Destination (Join-Path $paths.SharedDirectory $name) -Force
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

                Set-WauConfigDeployerSelfUpdateRegistry -LogPath $logPath
                $intent = Get-WauConfigDeployerScheduleIntent -Config $config
                Set-WauConfigDeployerLogonRegistry -AtLogon:([bool]$intent.AtLogon) -LogPath $logPath
                Set-WauConfigDeployerPatchWeekdays -Intent $intent -LogPath $logPath
                Set-WauConfigDeployerPausedState -Paused:([bool]$config.paused) -LogPath $logPath

                Write-WauConfigDeployerLayerStamp -Layer core -PackageVersion $packageVersion -LogPath $logPath
                Write-WauConfigDeployerLog 'Core layer applied' -Level 'INFO' -LogPath $logPath
            }
            'UninstallAddon' {
                Remove-Item -LiteralPath $paths.RemovalListPath -Force -ErrorAction SilentlyContinue
                Copy-Item -LiteralPath $removalSrc -Destination $paths.RemovalListPath

                if (-not (Test-Path -LiteralPath $paths.SharedDirectory)) {
                    New-WauConfigDeployerSecureDirectory -Path $paths.SharedDirectory
                }
                foreach ($name in @(
                        'WauConfigDeployer.Paths.ps1',
                        'WauConfigDeployer.Config.ps1',
                        'WauConfigDeployer.WauTasks.ps1',
                        'WauConfigDeployer.SilentUninstall.ps1',
                        'WauConfigDeployer.Notify.ps1',
                        'WauConfigDeployer.Layers.ps1',
                        'WauConfigDeployer.SimplisticToast.ps1'
                    )) {
                    $srcShared = Join-Path $root "Shared\$name"
                    if (Test-Path -LiteralPath $srcShared) {
                        Copy-Item -LiteralPath $srcShared -Destination (Join-Path $paths.SharedDirectory $name) -Force
                    }
                }
                if (-not (Test-Path -LiteralPath $paths.ScriptsDirectory)) {
                    New-WauConfigDeployerSecureDirectory -Path $paths.ScriptsDirectory
                }
                Copy-Item -LiteralPath (Join-Path $root 'scripts\Remove-UnwantedApps.ps1') -Destination (Join-Path $paths.ScriptsDirectory 'Remove-UnwantedApps.ps1') -Force

                # Persist config.json when present so the removal task can refresh excludes / weekday.
                $cfgSrc = Join-Path $root 'config\config.json'
                if (Test-Path -LiteralPath $cfgSrc) {
                    Remove-Item -LiteralPath $paths.ConfigPath -Force -ErrorAction SilentlyContinue
                    Copy-Item -LiteralPath $cfgSrc -Destination $paths.ConfigPath
                }

                Write-WauConfigDeployerLayerStamp -Layer uninstallAddon -PackageVersion $packageVersion -LogPath $logPath
                Write-WauConfigDeployerLog 'Uninstall addon applied (task not registered; use Deploy-UninstallAddon or Register-RemovalTask)' -Level 'INFO' -LogPath $logPath
            }
            'ToastMod' {
                if (-not (Test-Path -LiteralPath $paths.SharedDirectory)) {
                    New-WauConfigDeployerSecureDirectory -Path $paths.SharedDirectory
                }
                foreach ($name in @(
                        'WauConfigDeployer.Paths.ps1',
                        'WauConfigDeployer.Config.ps1',
                        'WauConfigDeployer.SummaryToast.ps1',
                        'WauConfigDeployer.ToastIcons.ps1',
                        'WauConfigDeployer.Notify.ps1',
                        'WauConfigDeployer.Layers.ps1'
                    )) {
                    Copy-Item -LiteralPath (Join-Path $root "Shared\$name") -Destination (Join-Path $paths.SharedDirectory $name) -Force
                }
                if (-not (Test-Path -LiteralPath $paths.ScriptsDirectory)) {
                    New-WauConfigDeployerSecureDirectory -Path $paths.ScriptsDirectory
                }
                Copy-Item -LiteralPath (Join-Path $root 'scripts\Watch-WauSummaryToast.ps1') -Destination (Join-Path $paths.ScriptsDirectory 'Watch-WauSummaryToast.ps1') -Force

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

                Install-WauConfigDeployerSummaryMods -PackageRoot $root -WauInstallDir $wauDir -LogPath $logPath
                Install-WauConfigDeployerToastIcons -PackageRoot $root -WauInstallDir $wauDir -LogPath $logPath

                $notifyLevel = [string]$config.notificationLevel
                if ([string]::IsNullOrWhiteSpace($notifyLevel)) { $notifyLevel = 'SuccessOnly' }
                # If Simplistic is already on, keep stock per-app toasts muted (None).
                if (-not ($layers -contains 'Simplistic')) {
                    $presPath = Join-Path $paths.PolicyRoot 'presentation.json'
                    if (Test-Path -LiteralPath $presPath) {
                        try {
                            $pres = Get-Content -LiteralPath $presPath -Raw | ConvertFrom-Json
                            if ([string]$pres.style -eq 'simplistic') { $notifyLevel = 'None' }
                        }
                        catch { }
                    }
                }
                Set-WauConfigDeployerNotificationLevelRegistry -Level $notifyLevel -LogPath $logPath

                Write-WauConfigDeployerLayerStamp -Layer toastMod -PackageVersion $packageVersion -LogPath $logPath
                Write-WauConfigDeployerLog 'Toast Mod applied' -Level 'INFO' -LogPath $logPath
            }
            'Simplistic' {
                $layerStamps = Read-WauConfigDeployerLayers
                $toastModPresent = -not [string]::IsNullOrWhiteSpace([string]$layerStamps.toastMod)
                $modsHook = Join-Path $wauDir 'mods\_WAU-mods.ps1'
                if (-not $toastModPresent -and -not (Test-Path -LiteralPath $modsHook)) {
                    throw 'Simplistic requires Toast Mod. Run Deploy-ToastMod.ps1 (or Deploy-CoreAndToastMod / Deploy-All) first.'
                }

                if (-not (Test-Path -LiteralPath $paths.SharedDirectory)) {
                    New-WauConfigDeployerSecureDirectory -Path $paths.SharedDirectory
                }
                foreach ($name in @(
                        'WauConfigDeployer.Paths.ps1',
                        'WauConfigDeployer.Config.ps1',
                        'WauConfigDeployer.SummaryToast.ps1',
                        'WauConfigDeployer.SimplisticToast.ps1',
                        'WauConfigDeployer.Notify.ps1',
                        'WauConfigDeployer.Layers.ps1'
                    )) {
                    Copy-Item -LiteralPath (Join-Path $root "Shared\$name") -Destination (Join-Path $paths.SharedDirectory $name) -Force
                }
                if (-not (Test-Path -LiteralPath $paths.ScriptsDirectory)) {
                    New-WauConfigDeployerSecureDirectory -Path $paths.ScriptsDirectory
                }
                Copy-Item -LiteralPath (Join-Path $root 'scripts\Watch-WauSummaryToast.ps1') -Destination (Join-Path $paths.ScriptsDirectory 'Watch-WauSummaryToast.ps1') -Force

                $policyMods = Join-Path $paths.PolicyRoot 'mods'
                New-Item -ItemType Directory -Path $policyMods -Force | Out-Null
                foreach ($modName in @('_WAU-mods.ps1', '_WAU-mods-postsys.ps1')) {
                    Copy-Item -LiteralPath (Join-Path $root "mods\$modName") -Destination (Join-Path $policyMods $modName) -Force
                }
                Install-WauConfigDeployerSummaryMods -PackageRoot $root -WauInstallDir $wauDir -LogPath $logPath

                $showVersions = $false
                if ($config -is [hashtable] -or $config -is [System.Collections.IDictionary]) {
                    if ($config.ContainsKey('simplisticShowVersions')) { $showVersions = [bool]$config['simplisticShowVersions'] }
                }
                elseif ($config -and $config.PSObject -and $config.PSObject.Properties['simplisticShowVersions']) {
                    $showVersions = [bool]$config.simplisticShowVersions
                }
                Write-WauConfigDeployerPresentation -Style simplistic -ShowVersions:$showVersions -LogPath $logPath

                # Mute all stock WAU per-app toasts; Simplistic summary uses notif.xml Notify path instead.
                Set-WauConfigDeployerNotificationLevelRegistry -Level 'None' -LogPath $logPath

                Write-WauConfigDeployerLayerStamp -Layer simplistic -PackageVersion $packageVersion -LogPath $logPath
                Write-WauConfigDeployerLog 'Simplistic presentation applied (stock per-app toasts muted)' -Level 'INFO' -LogPath $logPath
            }
        }
    }

    Write-WauConfigDeployerLog 'WAU Config Deployer apply finished' -Level 'INFO' -LogPath $logPath
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-WauConfigDeployerLog $msg -Level 'ERROR'
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
