#Requires -Version 5.1
<#
.SYNOPSIS
  Watch WAU updates.log and send one start toast and one finish toast.
.DESCRIPTION
  Started hidden by the WAU pre-mod. Parses the current run, sends English summary toasts,
  and waits for the user-context pass when WAU starts it. Never throws to the caller.
#>
[CmdletBinding()]
param(
    [int]$PollSeconds = 2,
    [int]$TimeoutSeconds = 10800
)

$ErrorActionPreference = 'Continue'

try {
    $programData = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    $shared = Join-Path $programData 'WauConfigDeployer\Shared'
    . (Join-Path $shared 'WauConfigDeployer.Paths.ps1')
    . (Join-Path $shared 'WauConfigDeployer.SummaryToast.ps1')
    $simplistic = Join-Path $shared 'WauConfigDeployer.SimplisticToast.ps1'
    if (Test-Path -LiteralPath $simplistic) { . $simplistic }
    $notify = Join-Path $shared 'WauConfigDeployer.Notify.ps1'
    if (Test-Path -LiteralPath $notify) { . $notify }

    $wauDir = Resolve-WauConfigDeployerWauInstallDir
    $logFile = Get-WauConfigDeployerUpdatesLogPath -WauInstallDir $wauDir
    $deadline = (Get-Date).AddSeconds([Math]::Max($TimeoutSeconds, 30))
    $poll = [Math]::Max($PollSeconds, 1)

    Write-WauConfigDeployerSummaryLog -Message 'watcher started'

    while ((Get-Date) -lt $deadline) {
        $state = Read-WauConfigDeployerSummaryState
        $lines = @(Read-WauConfigDeployerUpdatesLog -LogPath $logFile)
        $run = Get-WauConfigDeployerSummaryRunState -Lines $lines

        $upgradeStarted = $false
        foreach ($raw in @($run.Slice)) {
            $msg = ConvertTo-WauConfigDeployerLogMessage -Line ([string]$raw)
            if ($msg -match '^Updating .+ from .+ to .+\.\.\.$') { $upgradeStarted = $true; break }
        }
        if (-not $state.startSent -and $upgradeStarted -and @($run.UpdatingNames).Count -gt 0) {
            $text = Get-WauConfigDeployerPresentedToastText -Phase start -UpdatingNames $run.UpdatingNames -UpdatingDetails $run.UpdatingDetails
            if ($text.ShouldSend) {
                $null = Send-WauConfigDeployerSummaryToast -Title $text.Title -Message $text.Message -MessageType 'info'
                Write-WauConfigDeployerSummaryLog -Message ("start toast: {0} | {1}" -f $text.Title, $text.Message)
            }
            $state.startSent = $true
            Write-WauConfigDeployerSummaryState -State $state
        }

        if ($run.Finished -and -not $state.finishSent) {
            $updated = @($run.UpdatedNames)
            $failed = @($run.FailedNames)
            $planned = @($run.UpdatingNames)
            if (($updated.Count + $failed.Count) -eq 0 -and $planned.Count -eq 0) {
                Write-WauConfigDeployerSummaryLog -Message 'run finished with no app updates'
            }
            else {
                if ($updated.Count -eq 0 -and $failed.Count -eq 0) {
                    $failed = @($planned)
                }
                $text = Get-WauConfigDeployerPresentedToastText -Phase finish -UpdatingNames $planned -UpdatedNames $updated -FailedNames $failed -UpdatingDetails $run.UpdatingDetails -UpdatedDetails $run.UpdatedDetails
                if ($text.ShouldSend) {
                    $kind = if ($failed.Count -gt 0) { 'warning' } else { 'success' }
                    $null = Send-WauConfigDeployerSummaryToast -Title $text.Title -Message $text.Message -MessageType $kind
                    Write-WauConfigDeployerSummaryLog -Message ("finish toast: {0} | {1}" -f $text.Title, $text.Message)
                }
            }
            $state.finishSent = $true
            Write-WauConfigDeployerSummaryState -State $state
            Write-WauConfigDeployerSummaryLog -Message 'watcher finished'
            exit 0
        }

        Start-Sleep -Seconds $poll
    }

    $state = Read-WauConfigDeployerSummaryState
    if (-not $state.finishSent) {
        $lines = @(Read-WauConfigDeployerUpdatesLog -LogPath $logFile)
        $run = Get-WauConfigDeployerSummaryRunState -Lines $lines
        $updated = @($run.UpdatedNames)
        $failed = @($run.FailedNames)
        if (($updated.Count + $failed.Count) -gt 0) {
            $text = Get-WauConfigDeployerPresentedToastText -Phase finish -UpdatingNames $run.UpdatingNames -UpdatedNames $updated -FailedNames $failed -UpdatingDetails $run.UpdatingDetails -UpdatedDetails $run.UpdatedDetails
            if ($text.ShouldSend) {
                $kind = if ($failed.Count -gt 0) { 'warning' } else { 'success' }
                $null = Send-WauConfigDeployerSummaryToast -Title $text.Title -Message $text.Message -MessageType $kind
                Write-WauConfigDeployerSummaryLog -Message ("timeout finish toast: {0}" -f $text.Title)
            }
        }
        $state.finishSent = $true
        Write-WauConfigDeployerSummaryState -State $state
    }
    Write-WauConfigDeployerSummaryLog -Message 'watcher timeout'
    exit 0
}
catch {
    try { Write-WauConfigDeployerSummaryLog -Message ("watcher error: {0}" -f $_.Exception.Message) } catch { }
    exit 0
}
