#Requires -Version 5.1
<#
.SYNOPSIS
  Watch WAU updates.log and send one start toast and one finish toast.
.DESCRIPTION
  Started hidden by the WAU pre-mod. Parses the current run, sends English summary toasts,
  and waits for the user-context pass when WAU starts it. Never throws to the caller.
  Simplistic presentation: static MS-style <progress> toasts (no live UpdateAsync), NoIcon,
  and mid-run re-fires when completed app count changes.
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

    # Simplistic: cleaner copy, static progress bar XML, no status glyph icons.
    $presentationStyle = 'default'
    if (Get-Command Read-WauConfigDeployerPresentation -ErrorAction SilentlyContinue) {
        $presentationStyle = [string](Read-WauConfigDeployerPresentation).style
    }
    $omitStatusIcon = ($presentationStyle -eq 'simplistic')
    $lastProgressKey = ''
    Write-WauConfigDeployerSummaryLog -Message ("presentation={0} noIcon={1}" -f $presentationStyle, $omitStatusIcon)

    while ((Get-Date) -lt $deadline) {
        $state = Read-WauConfigDeployerSummaryState
        $lines = @(Read-WauConfigDeployerUpdatesLog -LogPath $logFile)
        $run = Get-WauConfigDeployerSummaryRunState -Lines $lines

        $upgradeStarted = $false
        foreach ($raw in @($run.Slice)) {
            $msg = ConvertTo-WauConfigDeployerLogMessage -Line ([string]$raw)
            if ($msg -match '^Updating .+ from .+ to .+\.\.\.$') { $upgradeStarted = $true; break }
        }

        if ($omitStatusIcon -and $upgradeStarted -and @($run.UpdatingNames).Count -gt 0 -and -not $run.Finished) {
            $completed = @($run.UpdatedNames).Count + @($run.FailedNames).Count
            $total = @($run.UpdatingNames).Count
            $progressKey = ('{0}/{1}' -f $completed, $total)
            if ($progressKey -ne $lastProgressKey) {
                $phase = if (-not $state.startSent) { 'start' } else { 'progress' }
                $text = Get-WauConfigDeployerPresentedToastText -Phase $phase -UpdatingNames $run.UpdatingNames -UpdatingDetails $run.UpdatingDetails -CompletedCount $completed
                if ($text.ShouldSend) {
                    $sendArgs = @{
                        Title       = $text.Title
                        Message     = $text.Message
                        MessageType = 'info'
                    }
                    if ($omitStatusIcon) { $sendArgs['NoIcon'] = $true }
                    if ($text.Progress) { $sendArgs['Progress'] = $text.Progress }
                    $null = Send-WauConfigDeployerSummaryToast @sendArgs
                    Write-WauConfigDeployerSummaryLog -Message ("progress toast: {0} | {1}" -f $text.Progress.ValueStringOverride, $text.Message)
                }
                $lastProgressKey = $progressKey
                if (-not $state.startSent) {
                    $state.startSent = $true
                    Write-WauConfigDeployerSummaryState -State $state
                }
            }
        }
        elseif (-not $omitStatusIcon -and -not $state.startSent -and $upgradeStarted -and @($run.UpdatingNames).Count -gt 0) {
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
                    $sendArgs = @{
                        Title       = $text.Title
                        Message     = $text.Message
                        MessageType = $kind
                    }
                    if ($omitStatusIcon) { $sendArgs['NoIcon'] = $true }
                    if ($text.Progress) { $sendArgs['Progress'] = $text.Progress }
                    $null = Send-WauConfigDeployerSummaryToast @sendArgs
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
                $sendArgs = @{
                    Title       = $text.Title
                    Message     = $text.Message
                    MessageType = $kind
                }
                if ($omitStatusIcon) { $sendArgs['NoIcon'] = $true }
                if ($text.Progress) { $sendArgs['Progress'] = $text.Progress }
                $null = Send-WauConfigDeployerSummaryToast @sendArgs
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
