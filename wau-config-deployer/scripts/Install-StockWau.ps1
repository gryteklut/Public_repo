#Requires -Version 5.1
<#
.SYNOPSIS
  Install official Winget-AutoUpdate (WAU) from the upstream MSI.
.DESCRIPTION
  Downloads the official WAU.msi pinned in version.json (SHA256), stages excluded_apps.txt / included_apps.txt
  next to the MSI (upstream install copies them), runs msiexec with documented properties
  (including DISABLEWAUAUTOUPDATE=0 so WAU self-update stays on). After the MSI / App Installer
  prereq path, probes winget and repairs App Installer if needed (Windows App Runtime 1.8 quietly only
  when registration fails for a missing dependency). Does not apply package layers and does not register
  the removal task — use Deploy-*.ps1 (or Apply + Register) for that.
  Run as SYSTEM / elevated.
.NOTES
  Exit codes: 0 success, 1 failure, 2 config invalid
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$PackageRoot = '',
    [switch]$SkipWauInstall,
    # When set (Toast Mod path), MSI NOTIFICATIONLEVEL follows config (sample SuccessOnly). Core-only installs omit this so stock toasts stay Full.
    [switch]$ToastMod
)

$ErrorActionPreference = 'Stop'

if ($env:OS -eq 'Windows_NT' -and [Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    $nativePs = Join-Path $env:SystemRoot 'Sysnative\WindowsPowerShell\v1.0\powershell.exe'
    if (Test-Path -LiteralPath $nativePs) {
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
        if (-not [string]::IsNullOrWhiteSpace($PackageRoot)) {
            $argList += @('-PackageRoot', $PackageRoot)
        }
        if ($SkipWauInstall.IsPresent) { $argList += '-SkipWauInstall' }
        if ($ToastMod.IsPresent) { $argList += '-ToastMod' }
        foreach ($a in $argList) {
            if ($null -eq $a -or ([string]$a).Length -eq 0) {
                throw 'Sysnative relaunch ArgumentList contained an empty element.'
            }
        }
        $child = Start-Process -FilePath $nativePs -ArgumentList $argList -Wait -PassThru -NoNewWindow
        exit $child.ExitCode
    }
}

try {
    $hintRoot = if ($PackageRoot) { $PackageRoot } else { Split-Path -Parent $PSScriptRoot }

    . (Join-Path $hintRoot 'Shared\WauConfigDeployer.Paths.ps1')
    . (Join-Path $hintRoot 'Shared\WauConfigDeployer.Config.ps1')
    . (Join-Path $hintRoot 'Shared\WauConfigDeployer.Winget.ps1')

    $root = Resolve-WauConfigDeployerPackageRoot -PackageRoot $PackageRoot -ScriptRoot $PSScriptRoot
    $configPath = Join-Path $root 'config\config.json'
    $config = Read-WauConfigDeployerConfig -Path $configPath
    $validation = Test-WauConfigDeployerConfig -Config $config
    if (-not $validation.IsValid) {
        Write-WauConfigDeployerLog ("Config invalid: " + ($validation.Errors -join '; ')) -Level 'ERROR'
        exit 2
    }

    $removalPath = Join-Path $root 'config\removal_list.json'
    if (Test-Path -LiteralPath $removalPath) {
        $removal = Read-WauConfigDeployerJsonFile -Path $removalPath
        $rv = Test-WauConfigDeployerRemovalList -RemovalList $removal
        if (-not $rv.IsValid) {
            Write-WauConfigDeployerLog ("removal_list invalid: " + ($rv.Errors -join '; ')) -Level 'ERROR'
            exit 2
        }
    }

    if (-not $SkipWauInstall) {
        $ver = Get-Content -LiteralPath (Join-Path $root 'version.json') -Raw | ConvertFrom-Json
        $wau = $ver.wau
        $installedWau = Get-WauConfigDeployerInstalledWauVersion
        $skipMsi = Test-WauConfigDeployerWauVersionAtLeast -Installed $installedWau -Required ([string]$wau.version)
        if ($skipMsi) {
            Write-WauConfigDeployerLog "WAU $installedWau is already at or above package pin $($wau.version); skipping MSI"
        }
        else {
            $policyRoot = (Get-WauConfigDeployerPathBag).PolicyRoot
            New-WauConfigDeployerSecureDirectory -Path $policyRoot
            New-WauConfigDeployerSecureDirectory -Path (Join-Path $policyRoot 'staging') -Empty
            $stageDir = Join-Path $policyRoot ('staging\' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $stageDir | Out-Null
            $msiPath = Join-Path $stageDir 'WAU.msi'

            if ($PSCmdlet.ShouldProcess($wau.msiUrl, 'Download official WAU MSI')) {
                Write-WauConfigDeployerLog "Downloading WAU $($wau.version) from $($wau.msiUrl)"
                Invoke-WebRequest -Uri $wau.msiUrl -OutFile $msiPath -UseBasicParsing
                $hash = (Get-FileHash -LiteralPath $msiPath -Algorithm SHA256).Hash.ToLowerInvariant()
                $expected = ([string]$wau.msiSha256).ToLowerInvariant()
                if ($hash -ne $expected) {
                    throw "WAU MSI SHA256 mismatch. Expected $expected, got $hash"
                }
                Write-WauConfigDeployerLog "SHA256 OK: $hash"
            }

            $excluded = @(Get-WauConfigDeployerExcludedIds -Config $config)
            $included = @(Get-WauConfigDeployerIncludedIds -Config $config)
            $null = Write-WauConfigDeployerListFile -Path (Join-Path $stageDir 'excluded_apps.txt') -Ids $excluded
            if ($included.Count -gt 0) {
                $null = Write-WauConfigDeployerListFile -Path (Join-Path $stageDir 'included_apps.txt') -Ids $included
            }

            $props = Get-WauConfigDeployerMsiPropertyMap -Config $config
            if (-not $ToastMod) {
                # Core-only: do not apply Toast Mod policy unless -ToastMod is set.
                $props['NOTIFICATIONLEVEL'] = 'Full'
                Write-WauConfigDeployerLog 'MSI NOTIFICATIONLEVEL=Full (Toast Mod not requested)'
            }
            $msiArgs = @('/i', "`"$msiPath`"", '/qn')
            foreach ($k in $props.Keys) {
                $msiArgs += ('{0}={1}' -f $k, $props[$k])
            }
            Write-WauConfigDeployerLog ("msiexec " + ($msiArgs -join ' '))
            if ($PSCmdlet.ShouldProcess($msiPath, 'Install official WAU MSI')) {
                $p = Start-Process -FilePath 'msiexec.exe' -ArgumentList $msiArgs -Wait -PassThru -WorkingDirectory $stageDir
                if ($p.ExitCode -eq 1638) {
                    Write-WauConfigDeployerLog 'msiexec exit 1638 (product already installed)'
                }
                elseif ($p.ExitCode -notin @(0, 3010)) {
                    throw "msiexec failed with exit code $($p.ExitCode)"
                }
                else {
                    Write-WauConfigDeployerLog "msiexec exit $($p.ExitCode)"
                }
            }
        }
    }
    else {
        Write-WauConfigDeployerLog 'SkipWauInstall set — MSI step skipped'
    }

    # After stock WAU / App Installer prereqs: probe winget; repair App Installer (WAR 1.8 only if needed).
    if (-not (Test-WauConfigDeployerWingetHealthy)) {
        Write-WauConfigDeployerLog 'Winget unhealthy after prereqs; repairing App Installer' -Level 'WARN'
        $null = Repair-WauConfigDeployerWinget
        if (-not (Test-WauConfigDeployerWingetHealthy)) {
            Write-WauConfigDeployerLog 'Winget still unhealthy after App Installer repair' -Level 'WARN'
        }
    }
    else {
        Write-WauConfigDeployerLog 'Winget healthy after stock WAU / App Installer prereqs'
    }

    Write-WauConfigDeployerLog 'Stock WAU MSI install step finished (Apply / Register via Deploy-*.ps1)'
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-WauConfigDeployerLog $msg -Level 'ERROR'
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
