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

$script:InvocationPath = $null
if ($MyInvocation -and $MyInvocation.MyCommand -and $MyInvocation.MyCommand.Path) {
    $script:InvocationPath = [string]$MyInvocation.MyCommand.Path
}
$script:CommandPath = ''
if ($PSCommandPath) { $script:CommandPath = [string]$PSCommandPath }
$script:CapturedScriptRoot = ''
if ($PSScriptRoot) { $script:CapturedScriptRoot = [string]$PSScriptRoot }

function Write-RemovalLog {
    param([string]$Message, [string]$Level = 'INFO', [string]$LogPath)
    $line = '[{0}] [{1}] {2}' -f ([DateTime]::UtcNow.ToString('o')), $Level, $Message
    Write-Output $line
    if ($LogPath) {
        try { Add-Content -LiteralPath $LogPath -Value $line } catch { }
    }
}

function Resolve-RemovalPackageRoot {
    param([string]$Hint)
    $candidates = @()
    if ($Hint) { $candidates += $Hint }
    if ($script:CapturedScriptRoot) {
        $candidates += $script:CapturedScriptRoot
        $candidates += (Split-Path -Parent $script:CapturedScriptRoot)
    }
    $programData = if ($env:ProgramData) { $env:ProgramData } else { '/tmp/ProgramData' }
    $candidates += (Join-Path $programData 'WauConfigDeployer')
    foreach ($c in $candidates) {
        if ([string]::IsNullOrWhiteSpace($c)) { continue }
        if ((Test-Path -LiteralPath (Join-Path $c 'version.json')) -or
            (Test-Path -LiteralPath (Join-Path $c 'removal_list.json')) -or
            (Test-Path -LiteralPath (Join-Path $c 'Shared\WauConfigDeployer.Config.ps1'))) {
            return $c
        }
    }
    throw 'Could not locate WAU Config Deployer package root or ProgramData\WauConfigDeployer.'
}

try {
    $root = Resolve-RemovalPackageRoot -Hint $PackageRoot
    $shared = Join-Path $root 'Shared'
    if (-not (Test-Path -LiteralPath (Join-Path $shared 'WauConfigDeployer.Config.ps1'))) {
        $parent = Split-Path -Parent $root
        $shared = Join-Path $parent 'Shared'
        if (Test-Path -LiteralPath (Join-Path $shared 'WauConfigDeployer.Config.ps1')) { $root = $parent }
    }
    . (Join-Path $shared 'WauConfigDeployer.Paths.ps1')
    . (Join-Path $shared 'WauConfigDeployer.Config.ps1')
    . (Join-Path $shared 'WauConfigDeployer.SilentUninstall.ps1')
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
        Write-RemovalLog 'removal_list.json not found' 'ERROR' $logPath
        exit 2
    }

    $listObj = Read-WauConfigDeployerJsonFile -Path $RemovalListPath
    $lv = Test-WauConfigDeployerRemovalList -RemovalList $listObj
    if (-not $lv.IsValid) {
        Write-RemovalLog ("removal list invalid: " + ($lv.Errors -join '; ')) 'ERROR' $logPath
        exit 2
    }
    $apps = @($listObj.apps)
    if ($apps.Count -eq 0) {
        Write-RemovalLog 'removal list empty; nothing to do' 'INFO' $logPath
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
            Write-RemovalLog "Refreshed excluded_apps.txt from excludedApps and seriesMaps" 'INFO' $logPath
        }
    }

    $failures = 0
    $notifiedProducts = @{}
    foreach ($app in $apps) {
        $entry = ConvertTo-WauConfigDeployerHashtable $app
        $id = [string]$entry.id
        if ([string]::IsNullOrWhiteSpace($id)) { continue }
        $displayMatch = ''
        if ($entry.displayNameMatch) { $displayMatch = [string]$entry.displayNameMatch }
        $appxName = ''
        if ($entry.appxName) { $appxName = [string]$entry.appxName }
        $pkgFamily = ''
        if ($entry.packageFamilyName) { $pkgFamily = [string]$entry.packageFamilyName }
        $nameQuery = ''
        if ($entry.wingetNameQuery) { $nameQuery = [string]$entry.wingetNameQuery }
        elseif ($displayMatch) { $nameQuery = ConvertFrom-WauConfigDeployerDisplayNameQuery -DisplayNameMatch $displayMatch }

        $present = @(Get-WauConfigDeployerRemainingInstalls -Id $id -DisplayNameMatch $displayMatch -AppxName $appxName -PackageFamilyName $pkgFamily -NameQuery $nameQuery)
        if ($present.Count -eq 0) {
            Write-RemovalLog "$id not installed (ARP/winget/Appx); skip" 'INFO' $logPath
            continue
        }

        $appName = $id
        if ($displayMatch) {
            try {
                $hit = @(Get-WauConfigDeployerArpEntries -DisplayNameMatch $displayMatch | Select-Object -First 1)
                if ($hit -and $hit[0].DisplayName) { $appName = [string]$hit[0].DisplayName }
            }
            catch { }
        }

        Write-RemovalLog "Processing $id (silent); present: $($present -join ', ')" 'INFO' $logPath
        if (-not $PSCmdlet.ShouldProcess($id, 'Silent uninstall')) { continue }

        $notify = $null
        try {
            if (Get-Command Get-WauConfigDeployerRemovalNotifySettings -ErrorAction SilentlyContinue) {
                $notify = Get-WauConfigDeployerRemovalNotifySettings -Config $cfg -AppEntry $entry -AppDisplayName $appName -AppId $id
            }
        }
        catch {
            Write-RemovalLog "${id}: notify settings ignored: $($_.Exception.Message)" 'WARN' $logPath
        }

        $outcome = $null
        switch -Regex ($id) {
            '^(?i)Mozilla\.Firefox(\.ESR)?$' {
                $fid = if ($id -match '(?i)ESR') { 'Mozilla.Firefox.ESR' } else { 'Mozilla.Firefox' }
                $outcome = Uninstall-WauConfigDeployerFirefoxSilent -Id $fid -DisplayNameMatch $displayMatch -LogPath $logPath -TimeoutSeconds 240
            }
            '^(9NZVDKPMR9RD|MSIX\\Mozilla\.Firefox_)' {
                $outcome = Uninstall-WauConfigDeployerStoreMsixSilent -Id $id `
                    -DisplayNameMatch $(if ($displayMatch) { $displayMatch } else { 'Mozilla Firefox' }) `
                    -AppxName $(if ($appxName) { $appxName } else { 'Mozilla.Firefox' }) `
                    -PackageFamilyName $(if ($pkgFamily) { $pkgFamily } else { 'Mozilla.Firefox_n80bbvh6b1yt2' }) `
                    -NameQuery $(if ($nameQuery) { $nameQuery } else { 'Mozilla Firefox' }) `
                    -KillProcesses @('firefox') `
                    -LogPath $logPath -TimeoutSeconds 240
            }
            '^(?i)Adobe\.Acrobat\.Reader' {
                $outcome = Uninstall-WauConfigDeployerAdobeReaderSilent -Id $id -LogPath $logPath -TimeoutSeconds 360
            }
            '^(?i)(XPDP273C0XHQH2|MSIX\\AdobeAcrobatReaderCoreApp)' {
                $outcome = Uninstall-WauConfigDeployerStoreMsixSilent -Id $id `
                    -DisplayNameMatch $(if ($displayMatch) { $displayMatch } else { 'AdobeAcrobatReaderCoreApp' }) `
                    -AppxName $(if ($appxName) { $appxName } else { 'AdobeAcrobatReaderCoreApp' }) `
                    -PackageFamilyName $(if ($pkgFamily) { $pkgFamily } else { 'AdobeAcrobatReaderCoreApp_33qsgwvbcw8mw' }) `
                    -NameQuery $(if ($nameQuery) { $nameQuery } else { 'AdobeAcrobatReaderCoreAp' }) `
                    -KillProcesses @('AcroRd32', 'Acrobat') `
                    -LogPath $logPath -TimeoutSeconds 240
            }
            '^(?i)Notepad\+\+\.Notepad\+\+$' {
                $outcome = Uninstall-WauConfigDeployerGenericSilent -Id $id `
                    -DisplayNameMatch 'Notepad\+\+' `
                    -KillProcesses @('notepad++') `
                    -SilentUninstallRelPaths @('Notepad++\uninstall.exe') `
                    -SilentArgs @('/S') `
                    -NameQuery 'Notepad++' `
                    -LogPath $logPath -TimeoutSeconds 180
            }
            '^(?i)7zip\.7zip$' {
                $outcome = Uninstall-WauConfigDeployerGenericSilent -Id $id `
                    -DisplayNameMatch '7-Zip' `
                    -KillProcesses @('7zFM', '7zG', '7z') `
                    -SilentUninstallRelPaths @('7-Zip\Uninstall.exe') `
                    -SilentArgs @('/S') `
                    -NameQuery '7-Zip' `
                    -LogPath $logPath -TimeoutSeconds 180
            }
            '^(?i)RARLab\.WinRAR$' {
                $outcome = Uninstall-WauConfigDeployerGenericSilent -Id $id `
                    -DisplayNameMatch $(if ($displayMatch) { $displayMatch } else { 'WinRAR' }) `
                    -KillProcesses @('WinRAR', 'Rar', 'UnRAR') `
                    -SilentUninstallRelPaths @('WinRAR\uninstall.exe') `
                    -SilentArgs @('/S') `
                    -NameQuery 'WinRAR' `
                    -LogPath $logPath -TimeoutSeconds 180
            }
            default {
                $kills = @()
                if ($entry.killProcesses) { $kills = @($entry.killProcesses | Where-Object { $_ }) }
                if ((Test-WauConfigDeployerMsixWingetId -Id $id) -or (Test-WauConfigDeployerStoreProductId -Id $id) -or $appxName) {
                    $outcome = Uninstall-WauConfigDeployerStoreMsixSilent -Id $id `
                        -DisplayNameMatch $displayMatch `
                        -AppxName $appxName `
                        -PackageFamilyName $pkgFamily `
                        -NameQuery $nameQuery `
                        -KillProcesses $kills `
                        -LogPath $logPath -TimeoutSeconds 240
                }
                else {
                    $outcome = Uninstall-WauConfigDeployerGenericSilent -Id $id `
                        -DisplayNameMatch $displayMatch `
                        -KillProcesses $kills `
                        -AppxName $appxName `
                        -PackageFamilyName $pkgFamily `
                        -NameQuery $nameQuery `
                        -LogPath $logPath -TimeoutSeconds 240
                }
            }
        }

        foreach ($a in @($outcome.Actions)) {
            Write-RemovalLog "${id}: $a" 'INFO' $logPath
        }
        if (@($outcome.UiSeen).Count -gt 0) {
            Write-RemovalLog "${id}: UI detected: $($outcome.UiSeen -join '; ')" 'ERROR' $logPath
            $null = Stop-WauConfigDeployerStrayInstallerUi -LogPath $logPath
        }

        $left = @(Get-WauConfigDeployerRemainingInstalls -Id $id -DisplayNameMatch $displayMatch -AppxName $appxName -PackageFamilyName $pkgFamily -NameQuery $nameQuery)
        $product = Get-WauConfigDeployerRemovalProductKey -Id $id -DisplayNameMatch $displayMatch -AppxName $appxName -NameQuery $nameQuery
        $removed = ($left.Count -eq 0)
        if ($removed) {
            Write-RemovalLog "$id removed OK (silent)" 'INFO' $logPath
        }
        else {
            $failures++
            Write-RemovalLog "$id removal incomplete: $($outcome.FailReason); still present: $($left -join ', ')" 'ERROR' $logPath
        }

        try {
            if ($notify -and $notify.Enabled -and $notify.NotifyAfter -and
                (Get-Command Send-WauConfigDeployerRemovalNotify -ErrorAction SilentlyContinue)) {
                $noticeKey = '{0}:{1}' -f $product, $(if ($removed) { 'success' } else { 'fail' })
                if ($notifiedProducts.ContainsKey($noticeKey)) {
                    Write-RemovalLog "${id}: notify skipped; product $product already notified for this status" 'INFO' $logPath
                }
                else {
                    $msg = $(if ($removed) { $notify.MessageAfter } else { $notify.MessageFail })
                    $kind = $(if ($removed) { 'success' } else { 'error' })
                    $n2 = Send-WauConfigDeployerRemovalNotify -Title $notify.Title -Message $msg -MessageType $kind -TimeoutSeconds 5
                    $notifiedProducts[$noticeKey] = $true
                    Write-RemovalLog "${id}: notify status=$kind method=$($n2.Method) ok=$($n2.Ok)" 'INFO' $logPath
                }
            }
            elseif ($notify -and $notify.Suppressed) {
                Write-RemovalLog "${id}: notify suppressed for Microsoft/Windows package id" 'INFO' $logPath
            }
        }
        catch {
            Write-RemovalLog "${id}: notify ignored: $($_.Exception.Message)" 'WARN' $logPath
        }
    }

    Write-RemovalLog "Done failures=$failures" 'INFO' $logPath
    if ($failures -gt 0) { exit 1 }
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Output ("[{0}] [ERROR] {1}" -f ([DateTime]::UtcNow.ToString('o')), $msg)
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
