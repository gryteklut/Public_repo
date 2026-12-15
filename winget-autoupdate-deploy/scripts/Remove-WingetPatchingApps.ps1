#Requires -Version 5.1
<#
.SYNOPSIS
  Uninstall apps from the maintainable removal list (config/removal_list.json + config.removeApps).
.DESCRIPTION
  Fully silent / unattended. Uses vendor silent switches (Firefox helper.exe /S verified chain,
  NPP/7-Zip /S, Adobe MSI /qn) with winget --silent fallbacks. Never leaves installer UI open:
  timeouts kill stray windows and fail the run.
  Optional best-effort toast to the interactive user (WAU Notify task → user task → msg.exe)
  before/after each uninstall; never blocks or fails removal.
.NOTES
  Exit codes: 0 success (all targeted apps absent or removed), 1 failure, 2 invalid config/list
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$PackageRoot = '',
    [string]$RemovalListPath = '',
    [switch]$WhatIfPreferenceOverride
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

function Resolve-WPBootstrapRoot {
    param([string]$Hint)
    $candidates = New-Object System.Collections.Generic.List[string]
    function Add-Candidate([string]$Path) {
        if ([string]::IsNullOrWhiteSpace($Path)) { return }
        try { $full = [System.IO.Path]::GetFullPath($Path) } catch { $full = $Path.TrimEnd('\', '/') }
        if (-not [string]::IsNullOrWhiteSpace($full) -and -not $candidates.Contains($full)) {
            [void]$candidates.Add($full)
        }
    }
    Add-Candidate $Hint
    $scriptDir = $null
    if (-not [string]::IsNullOrWhiteSpace($script:CapturedScriptRoot)) { $scriptDir = $script:CapturedScriptRoot }
    elseif (-not [string]::IsNullOrWhiteSpace($script:InvocationPath)) { $scriptDir = Split-Path -Parent $script:InvocationPath }
    elseif (-not [string]::IsNullOrWhiteSpace($script:CommandPath)) { $scriptDir = Split-Path -Parent $script:CommandPath }
    else { $scriptDir = (Get-Location).Path }
    Add-Candidate $scriptDir
    if ($scriptDir) { Add-Candidate (Split-Path -Parent $scriptDir) }
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $c 'version.json')) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }
    throw "Could not locate package root (version.json). Pass -PackageRoot."
}

function Write-RemovalLog {
    param([string]$Message, [string]$Level = 'INFO', [string]$LogPath)
    $line = '[{0}] [{1}] {2}' -f ([DateTime]::UtcNow.ToString('o')), $Level, $Message
    Write-Output $line
    if ($LogPath) {
        try { Add-Content -LiteralPath $LogPath -Value $line } catch { }
    }
}

try {
    $root = Resolve-WPBootstrapRoot -Hint $PackageRoot
    . (Join-Path $root 'Shared\WingetPatching.Paths.ps1')
    . (Join-Path $root 'Shared\WingetPatching.Config.ps1')
    . (Join-Path $root 'Shared\WingetPatching.SilentUninstall.ps1')
    $notifyScript = Join-Path $root 'Shared\WingetPatching.Notify.ps1'
    if (Test-Path -LiteralPath $notifyScript) { . $notifyScript }

    $paths = Get-WingetPatchingPathBag
    New-Item -ItemType Directory -Path $paths.LogDirectory -Force | Out-Null
    $logPath = Join-Path $paths.LogDirectory 'removal.log'

    if (-not $RemovalListPath) {
        $candidates = @(
            (Join-Path $paths.PolicyRoot 'removal_list.json'),
            (Join-Path $root 'config\removal_list.json')
        )
        foreach ($c in $candidates) {
            if (Test-Path -LiteralPath $c) { $RemovalListPath = $c; break }
        }
    }
    if (-not $RemovalListPath -or -not (Test-Path -LiteralPath $RemovalListPath)) {
        Write-RemovalLog "removal_list.json not found" 'ERROR' $logPath
        exit 2
    }

    $listObj = Get-Content -LiteralPath $RemovalListPath -Raw | ConvertFrom-Json
    $apps = @($listObj.apps)
    if ($apps.Count -eq 0) {
        Write-RemovalLog 'removal list empty; nothing to do' 'INFO' $logPath
        exit 0
    }

    $cfg = $null
    if (Test-Path -LiteralPath $paths.ConfigPath) {
        $cfg = Read-WingetPatchingConfig -Path $paths.ConfigPath
        $ids = @()
        foreach ($a in $apps) {
            if ($a.id) { $ids += [string]$a.id }
        }
        $null = Merge-WingetPatchingExcludeIds -Config $cfg -ExtraIds $ids
        $null = Write-WingetPatchingExcludedAppsFile -Config $cfg -Path $paths.ExcludedAppsPath
        $cfg.removeApps = @($ids)
        try {
            $null = Write-WingetPatchingConfigFile -Config $cfg -Path $paths.ConfigPath -RemoveAppsOverride $ids
        }
        catch {
            Write-RemovalLog "Could not rewrite live config.json: $($_.Exception.Message)" 'WARN' $logPath
        }
        Write-RemovalLog "Synced $($ids.Count) removeApps into excluded_apps + config" 'INFO' $logPath
    }

    $results = New-Object System.Collections.ArrayList
    $failures = 0

    foreach ($app in $apps) {
        $id = [string]$app.id
        if ([string]::IsNullOrWhiteSpace($id)) { continue }
        $displayMatch = ''
        if ($app.displayNameMatch) { $displayMatch = [string]$app.displayNameMatch }
        $appName = $id
        if ($displayMatch) {
            try {
                $hit = @(Get-WingetPatchingArpEntries -DisplayNameMatch $displayMatch | Select-Object -First 1)
                if ($hit -and $hit[0].DisplayName) { $appName = [string]$hit[0].DisplayName }
            }
            catch { }
        }

        Write-RemovalLog "Processing $id (silent)" 'INFO' $logPath

        if ($WhatIfPreference -or $WhatIfPreferenceOverride) {
            Write-RemovalLog "WhatIf: would silently uninstall $id" 'INFO' $logPath
            [void]$results.Add([pscustomobject]@{ Id = $id; Status = 'WhatIf'; Detail = 'whatif' })
            continue
        }
        if (-not $PSCmdlet.ShouldProcess($id, 'Silent uninstall')) { continue }

        # Best-effort user toast BEFORE uninstall (never fails removal)
        $notify = $null
        try {
            if (Get-Command Get-WingetPatchingRemovalNotifySettings -ErrorAction SilentlyContinue) {
                $notify = Get-WingetPatchingRemovalNotifySettings -Config $cfg -AppEntry $app -AppDisplayName $appName -AppId $id
                if ($notify.Enabled) {
                    $n = Send-WingetPatchingRemovalNotify -Title $notify.Title -Message $notify.MessageBefore -MessageType 'warning' -TimeoutSeconds 6
                    Write-RemovalLog "${id}: notify-before method=$($n.Method) ok=$($n.Ok) skipped=$($n.Skipped) $($n.Detail)" 'INFO' $logPath
                }
            }
        }
        catch {
            Write-RemovalLog "${id}: notify-before ignored: $($_.Exception.Message)" 'WARN' $logPath
        }

        $outcome = $null
        switch -Regex ($id) {
            '^Mozilla\.Firefox(\.ESR)?$' {
                $fid = if ($id -match 'ESR') { 'Mozilla.Firefox.ESR' } else { 'Mozilla.Firefox' }
                $outcome = Uninstall-WingetPatchingFirefoxSilent -Id $fid -LogPath $logPath -TimeoutSeconds 240
            }
            '^Adobe\.Acrobat\.Reader' {
                $outcome = Uninstall-WingetPatchingAdobeReaderSilent -Id $id -LogPath $logPath -TimeoutSeconds 360
            }
            '^Notepad\+\+\.Notepad\+\+$' {
                $outcome = Uninstall-WingetPatchingGenericSilent -Id $id `
                    -DisplayNameMatch 'Notepad\+\+' `
                    -KillProcesses @('notepad++') `
                    -SilentUninstallRelPaths @('Notepad++\uninstall.exe') `
                    -SilentArgs @('/S') `
                    -LogPath $logPath -TimeoutSeconds 180
            }
            '^7zip\.7zip$' {
                $outcome = Uninstall-WingetPatchingGenericSilent -Id $id `
                    -DisplayNameMatch '7-Zip' `
                    -KillProcesses @('7zFM', '7zG', '7z') `
                    -SilentUninstallRelPaths @('7-Zip\Uninstall.exe') `
                    -SilentArgs @('/S') `
                    -LogPath $logPath -TimeoutSeconds 180
            }
            default {
                $kills = @($app.killProcesses | Where-Object { $_ })
                $outcome = Uninstall-WingetPatchingGenericSilent -Id $id `
                    -DisplayNameMatch $displayMatch `
                    -KillProcesses $kills `
                    -LogPath $logPath -TimeoutSeconds 240
            }
        }

        foreach ($a in @($outcome.Actions)) {
            Write-RemovalLog "${id}: $a" 'INFO' $logPath
        }
        if (@($outcome.UiSeen).Count -gt 0) {
            Write-RemovalLog "${id}: UI detected: $($outcome.UiSeen -join '; ')" 'ERROR' $logPath
            $null = Stop-WingetPatchingStrayInstallerUi -LogPath $logPath
            $failures++
            [void]$results.Add([pscustomobject]@{ Id = $id; Status = 'Failed'; Detail = "UI:$($outcome.UiSeen -join ',')" })
            continue
        }

        # Verify absent
        $afterWinget = @()
        try { $afterWinget = @(Get-WingetPatchingInstalledVersionsForId -Id $id) } catch { }
        $regLeft = @()
        if ($displayMatch) {
            $regLeft = @(Get-WingetPatchingArpEntries -DisplayNameMatch $displayMatch)
        }
        $stray = @(Get-WingetPatchingVisibleUninstallerWindows)
        if ($stray.Count -gt 0) {
            $null = Stop-WingetPatchingStrayInstallerUi -LogPath $logPath
            $failures++
            [void]$results.Add([pscustomobject]@{ Id = $id; Status = 'Failed'; Detail = 'stray uninstaller UI remained' })
            Write-RemovalLog "$id FAIL: stray UI after uninstall" 'ERROR' $logPath
            continue
        }

        if ($outcome.Ok -or ($afterWinget.Count -eq 0 -and $regLeft.Count -eq 0)) {
            Write-RemovalLog "$id removed OK (silent)" 'INFO' $logPath
            [void]$results.Add([pscustomobject]@{ Id = $id; Status = 'Removed'; Detail = 'verified absent; no UI' })
            try {
                if ($notify -and $notify.Enabled -and $notify.NotifyAfter -and
                    (Get-Command Send-WingetPatchingRemovalNotify -ErrorAction SilentlyContinue)) {
                    $n2 = Send-WingetPatchingRemovalNotify -Title $notify.Title -Message $notify.MessageAfter -MessageType 'success' -TimeoutSeconds 5
                    Write-RemovalLog "${id}: notify-after method=$($n2.Method) ok=$($n2.Ok) skipped=$($n2.Skipped) $($n2.Detail)" 'INFO' $logPath
                }
            }
            catch {
                Write-RemovalLog "${id}: notify-after ignored: $($_.Exception.Message)" 'WARN' $logPath
            }
        }
        else {
            $failures++
            $detail = "ok=$($outcome.Ok) reason=$($outcome.FailReason) winget=$($afterWinget -join ',') reg=$($regLeft.Count)"
            Write-RemovalLog "$id removal incomplete: $detail" 'ERROR' $logPath
            [void]$results.Add([pscustomobject]@{ Id = $id; Status = 'Failed'; Detail = $detail })
        }
    }

    # Final UI guard
    $finalUi = @(Get-WingetPatchingVisibleUninstallerWindows)
    if ($finalUi.Count -gt 0) {
        Write-RemovalLog ("FAIL stray UI at end: " + (($finalUi | ForEach-Object { $_.MainWindowTitle }) -join '; ')) 'ERROR' $logPath
        $null = Stop-WingetPatchingStrayInstallerUi -LogPath $logPath
        $failures++
    }

    try {
        $cfg2 = if (Test-Path -LiteralPath $paths.ConfigPath) { Read-WingetPatchingConfig -Path $paths.ConfigPath } else { @{ configVersion = 0; paused = $false; excludedApps = @() } }
        $runResult = if ($failures -eq 0) { 'Success' } else { 'Failed' }
        $status = Get-WingetPatchingStatusObject `
            -Config $cfg2 `
            -RunResult $runResult `
            -Message ("Remove-WingetPatchingApps: {0}" -f (($results | ForEach-Object { "$($_.Id)=$($_.Status)" }) -join '; ')) `
            -ConfigPath $paths.ConfigPath `
            -ExcludedAppsPath $paths.ExcludedAppsPath
        $null = Write-WingetPatchingStatusFile -Status $status -Path $paths.StatusPath
    }
    catch {
        Write-RemovalLog "status.json write skipped: $($_.Exception.Message)" 'WARN' $logPath
    }

    Write-RemovalLog "Done failures=$failures" 'INFO' $logPath
    if ($failures -gt 0) { exit 1 }
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Output ("[{0}] [ERROR] {1}" -f ([DateTime]::UtcNow.ToString('o')), $msg)
    try {
        . (Join-Path (Split-Path $PSScriptRoot -Parent) 'Shared\WingetPatching.SilentUninstall.ps1') -ErrorAction SilentlyContinue
        $null = Stop-WingetPatchingStrayInstallerUi
    }
    catch { }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
