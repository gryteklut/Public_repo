#Requires -Version 5.1
<#
.SYNOPSIS
  WAU pre-mod: apply Toast Mod toast policy and start the summary-toast watcher.
.DESCRIPTION
  Official WAU hook. Runs as SYSTEM before upgrades. A non-zero exit re-runs WAU.
  Re-asserts WAU_NotificationLevel from ProgramData config (sample SuccessOnly).
  When Simplistic presentation is active, forces None so stock per-app toasts stay muted.
  Does not abort or wrap the update loop.
#>

$ErrorActionPreference = 'Continue'

function Write-WauConfigDeployerModContinue {
    param([string]$Message)
    $result = @{
        Action   = 'Continue'
        Message  = $Message
        LogLevel = 'Green'
    } | ConvertTo-Json -Compress
    Write-Output $result
}

try {
    $programData = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    $policyRoot = Join-Path $programData 'WauConfigDeployer'
    $shared = Join-Path $policyRoot 'Shared'
    $summary = Join-Path $shared 'WauConfigDeployer.SummaryToast.ps1'
    if (-not (Test-Path -LiteralPath $summary)) {
        Write-WauConfigDeployerModContinue -Message 'WAU Config Deployer summary toast files missing; skip watcher.'
        return
    }

    . (Join-Path $shared 'WauConfigDeployer.Paths.ps1')
    . $summary
    $simplisticShared = Join-Path $shared 'WauConfigDeployer.SimplisticToast.ps1'
    if (Test-Path -LiteralPath $simplisticShared) { . $simplisticShared }
    $notify = Join-Path $shared 'WauConfigDeployer.Notify.ps1'
    if (Test-Path -LiteralPath $notify) { . $notify }

    $notifyLevel = 'SuccessOnly'
    $cfgPath = Join-Path $policyRoot 'config.json'
    if (Test-Path -LiteralPath $cfgPath) {
        try {
            $cfgObj = Get-Content -LiteralPath $cfgPath -Raw -ErrorAction Stop | ConvertFrom-Json
            $fromCfg = [string]$cfgObj.notificationLevel
            if (-not [string]::IsNullOrWhiteSpace($fromCfg)) { $notifyLevel = $fromCfg }
        }
        catch { }
    }
    # Simplistic: only the summary toast — mute stock WAU per-app cards (SuccessOnly still shows them).
    $simplisticOn = $false
    if (Get-Command Read-WauConfigDeployerPresentation -ErrorAction SilentlyContinue) {
        $simplisticOn = ([string](Read-WauConfigDeployerPresentation).style -eq 'simplistic')
    }
    elseif (Test-Path -LiteralPath (Join-Path $policyRoot 'presentation.json')) {
        try {
            $presObj = Get-Content -LiteralPath (Join-Path $policyRoot 'presentation.json') -Raw | ConvertFrom-Json
            if ([string]$presObj.style -eq 'simplistic') { $simplisticOn = $true }
        }
        catch { }
    }
    if ($simplisticOn) { $notifyLevel = 'None' }
    Set-WauConfigDeployerNotificationLevelRegistry -Level $notifyLevel

    $wauDir = Resolve-WauConfigDeployerWauInstallDir
    $logFile = Get-WauConfigDeployerUpdatesLogPath -WauInstallDir $wauDir
    $offset = Get-WauConfigDeployerUpdatesLogRunOffset -LogPath $logFile

    $state = Read-WauConfigDeployerSummaryState
    $watcherAlive = $false
    if ([int]$state.watcherPid -gt 0) {
        $proc = Get-Process -Id ([int]$state.watcherPid) -ErrorAction SilentlyContinue
        if ($proc) { $watcherAlive = $true }
    }

    $state.logOffset = $offset
    $state.startSent = $false
    $state.finishSent = $false

    if (-not $watcherAlive) {
        $watcher = Join-Path $policyRoot 'scripts\Watch-WauSummaryToast.ps1'
        if (Test-Path -LiteralPath $watcher) {
            $p = Start-Process -FilePath 'powershell.exe' -ArgumentList @(
                '-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass', '-File', $watcher
            ) -PassThru -WindowStyle Hidden
            if ($p) { $state.watcherPid = [int]$p.Id }
        }
    }

    Write-WauConfigDeployerSummaryState -State $state
    Write-WauConfigDeployerSummaryLog -Message ("pre-mod offset={0} watcherPid={1}" -f $state.logOffset, $state.watcherPid)
    Write-WauConfigDeployerModContinue -Message 'WAU Config Deployer summary toast watcher started.'
}
catch {
    Write-WauConfigDeployerModContinue -Message ("WAU Config Deployer summary toast pre-mod skipped: {0}" -f $_.Exception.Message)
}
