#Requires -Version 5.1
<#
.SYNOPSIS
  Uninstall apps from the maintainable removal list (config/removal_list.json + config.removeApps).
.DESCRIPTION
  Finds installed matches via winget list and Uninstall registry fallback, uninstalls silently,
  verifies removal, logs to ProgramData\Winget-Patching\logs\removal.log and updates status.json.
  Apps on the list are also excluded from WAU (via config prep) so they are not reinstalled.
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

    # Ensure WAU excludes these ids (so they do not come back)
    if (Test-Path -LiteralPath $paths.ConfigPath) {
        $cfg = Read-WingetPatchingConfig -Path $paths.ConfigPath
        $ids = @()
        foreach ($a in $apps) {
            if ($a.id) { $ids += [string]$a.id }
        }
        $null = Merge-WingetPatchingExcludeIds -Config $cfg -ExtraIds $ids
        $null = Write-WingetPatchingExcludedAppsFile -Config $cfg -Path $paths.ExcludedAppsPath
        # Persist removeApps on live config for future prep runs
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
        $scope = 'machine'
        if ($app.scope) { $scope = [string]$app.scope }
        $displayMatch = ''
        if ($app.displayNameMatch) { $displayMatch = [string]$app.displayNameMatch }

        Write-RemovalLog "Processing $id (scope=$scope)" 'INFO' $logPath

        # Kill processes if requested
        foreach ($procName in @($app.killProcesses)) {
            if (-not $procName) { continue }
            Get-Process -Name $procName -ErrorAction SilentlyContinue | ForEach-Object {
                if ($PSCmdlet.ShouldProcess($_.ProcessName, 'Stop-Process')) {
                    try {
                        Stop-Process -Id $_.Id -Force -ErrorAction Stop
                        Write-RemovalLog "Stopped process $($_.ProcessName) pid=$($_.Id)" 'INFO' $logPath
                    }
                    catch {
                        Write-RemovalLog "Stop-Process $($_.ProcessName) failed: $($_.Exception.Message)" 'WARN' $logPath
                    }
                }
            }
        }

        $before = @(Get-WingetPatchingInstalledVersionsForId -Id $id)
        $regHits = @()
        if ($displayMatch) {
            $uninstKeys = @(
                'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
            )
            $regHits = @(
                Get-ItemProperty -Path $uninstKeys -ErrorAction SilentlyContinue |
                    Where-Object { $_.DisplayName -and ($_.DisplayName -match $displayMatch) }
            )
        }

        if ($before.Count -eq 0 -and $regHits.Count -eq 0) {
            Write-RemovalLog "$id already absent" 'INFO' $logPath
            [void]$results.Add([pscustomobject]@{ Id = $id; Status = 'Absent'; Detail = 'already gone' })
            continue
        }

        if ($WhatIfPreference -or $WhatIfPreferenceOverride) {
            Write-RemovalLog "WhatIf: would uninstall $id (winget versions=$($before -join ','), regHits=$($regHits.Count))" 'INFO' $logPath
            [void]$results.Add([pscustomobject]@{ Id = $id; Status = 'WhatIf'; Detail = "versions=$($before -join ',')" })
            continue
        }

        if (-not $PSCmdlet.ShouldProcess($id, 'Uninstall')) {
            continue
        }

        $wingetArgs = @(
            'uninstall', '--id', $id, '--exact', '--disable-interactivity',
            '--accept-source-agreements', '--force'
        )
        if ($scope -eq 'machine' -or $scope -eq 'user') {
            $wingetArgs += @('--scope', $scope)
        }
        # Prefer removing all correlated versions under the id (KeePass-style multi-row)
        $wingetArgs += '--all-versions'

        $stdoutPath = Join-Path $env:TEMP ("wp-remove-out-{0}.txt" -f [guid]::NewGuid().ToString('N'))
        $stderrPath = Join-Path $env:TEMP ("wp-remove-err-{0}.txt" -f [guid]::NewGuid().ToString('N'))
        try {
            $p = Start-Process -FilePath 'winget.exe' -ArgumentList $wingetArgs -Wait -PassThru -NoNewWindow `
                -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
            $out = Get-Content -LiteralPath $stdoutPath -Raw -ErrorAction SilentlyContinue
            Write-RemovalLog "winget uninstall $id exit=$($p.ExitCode)" 'INFO' $logPath
            if ($out) { Write-RemovalLog ($out.Trim() -replace '\r?\n', ' | ') 'INFO' $logPath }
        }
        finally {
            Remove-Item -LiteralPath $stdoutPath, $stderrPath -Force -ErrorAction SilentlyContinue
        }

        # Registry uninstall fallback for leftovers matched by display name
        Start-Sleep -Seconds 2
        $regHits = @(
            Get-ItemProperty -Path @(
                'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
            ) -ErrorAction SilentlyContinue |
                Where-Object { $displayMatch -and $_.DisplayName -and ($_.DisplayName -match $displayMatch) }
        )
        foreach ($hit in $regHits) {
            if ($hit.PSChildName -match '^\{[0-9A-Fa-f\-]+\}$') {
                Write-RemovalLog "msiexec /x $($hit.PSChildName) ($($hit.DisplayName))" 'INFO' $logPath
                $mp = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/x', $hit.PSChildName, '/qn', '/norestart') -Wait -PassThru
                Write-RemovalLog "msiexec exit=$($mp.ExitCode)" 'INFO' $logPath
            }
            elseif ($hit.UninstallString) {
                $us = [string]$hit.UninstallString
                Write-RemovalLog "UninstallString fallback: $us" 'INFO' $logPath
                if ($us -match '(?i)unins\d*\.exe') {
                    $exe = ($us -replace '"', '')
                    if (Test-Path -LiteralPath $exe) {
                        Start-Process -FilePath $exe -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -Wait -ErrorAction SilentlyContinue
                    }
                }
            }
        }

        Start-Sleep -Seconds 2
        $after = @(Get-WingetPatchingInstalledVersionsForId -Id $id)
        $regLeft = @(
            Get-ItemProperty -Path @(
                'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
            ) -ErrorAction SilentlyContinue |
                Where-Object { $displayMatch -and $_.DisplayName -and ($_.DisplayName -match $displayMatch) }
        )

        if ($after.Count -eq 0 -and $regLeft.Count -eq 0) {
            Write-RemovalLog "$id removed OK" 'INFO' $logPath
            [void]$results.Add([pscustomobject]@{ Id = $id; Status = 'Removed'; Detail = 'verified absent' })
        }
        else {
            $failures++
            $detail = "still winget=$($after -join ',') reg=$($regLeft.Count)"
            Write-RemovalLog "$id removal incomplete: $detail" 'ERROR' $logPath
            [void]$results.Add([pscustomobject]@{ Id = $id; Status = 'Failed'; Detail = $detail })
        }
    }

    # status.json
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
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
