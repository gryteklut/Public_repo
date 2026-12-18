#Requires -Version 5.1
<#
.SYNOPSIS
  WAU pre-mod: apply notifications-layer toast policy and start the summary-toast watcher.
.DESCRIPTION
  Official WAU hook. Runs as SYSTEM before upgrades. A non-zero exit re-runs WAU.
  Re-asserts WAU_NotificationLevel from ProgramData config (sample SuccessOnly).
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
