#Requires -Version 5.1
<#
.SYNOPSIS
  End-to-end Windows test runner for winget-patching.
.DESCRIPTION
  Runs install/verify/idempotent/config/pause/update/uninstall/reinstall/bootstrap scenarios.
  Writes JSON + Markdown reports under -ResultsDir (default C:\wp-test\results).
.NOTES
  Must run elevated. Uses TaskPath \WAU\ for WAU 2.12 scheduled tasks.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'E2E runner progress output')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'Should-RunScenario test helper')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Scenario switches bound at call sites')]
[CmdletBinding()]
param(
    [string]$PackageRoot = '',
    [string]$ResultsDir = 'C:\wp-test\results',
    # Comma-separated or repeated -Scenarios values. Empty = run all.
    [string[]]$Scenarios = @(),
    [switch]$SkipUpdateTest,
    [switch]$SkipBootstrap,
    [switch]$ContinueOnFail,
    # Machine-wide package intentionally installed at an old version, then updated by WAU.
    # Must NOT be on config/removal_list.json (those ids are excluded + uninstalled by WD-8).
    [string]$UpdatePackageId = 'Git.Git',
    [string]$UpdatePackageOldVersion = '2.54.0',
    # Second package installed old + excluded; must NOT update during the WAU run.
    [string]$ExcludePackageId = 'WinSCP.WinSCP',
    [string]$ExcludePackageOldVersion = '6.5.2',
    # Optional per-user package (USERCONTEXT path). Empty = skip user package install.
    [string]$UserUpdatePackageId = 'Microsoft.WindowsTerminal',
    [string]$UserUpdatePackageOldVersion = '1.19.10302.0'
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WindowsTest.Helpers.ps1')

Assert-IsAdministrator
$PackageRoot = Get-PackageRootFromTest -Hint $PackageRoot
$runId = Get-Date -Format 'yyyyMMdd-HHmmss'
$collector = New-TestResultCollector -ResultsDir $ResultsDir -RunId $runId

Write-Host "PackageRoot=$PackageRoot"
Write-Host "ResultsDir=$ResultsDir"
Write-Host "RunId=$runId"

function Should-RunScenario {
    param([string]$Id)
    if (-not $Scenarios -or $Scenarios.Count -eq 0) { return $true }
    $wanted = New-Object System.Collections.Generic.List[string]
    foreach ($raw in $Scenarios) {
        foreach ($part in (($raw -split ',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
            [void]$wanted.Add($part)
        }
    }
    if ($wanted.Count -eq 0) { return $true }
    return ($wanted -contains $Id)
}

$cont = [bool]$ContinueOnFail

# ---------------------------------------------------------------------------
# (a) clean install - remove leftover policy/WAU then Install-WingetPatching
# ---------------------------------------------------------------------------
if (Should-RunScenario 'a-clean-install') {
    $null = Invoke-Scenario -Collector $collector -Id 'a-clean-install' -Name 'Clean install' -ContinueOnFail:$cont -Script {
        param($Evidence)
        [void]$Evidence.Add('Pre-clean: uninstall policy + WAU if present')
        $pre = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Uninstall-WingetPatching.ps1' -ArgumentList @('-RemoveWau')
        [void]$Evidence.Add("Uninstall exit=$($pre.ExitCode)")
        [void]$Evidence.Add($pre.StdOut)
        Start-Sleep -Seconds 2

        # Ensure tasks/policy gone (best-effort)
        foreach ($name in @('Winget-AutoUpdate', 'Winget-AutoUpdate-UserContext')) {
            $t = Get-WauTask -TaskName $name
            if ($t) {
                Unregister-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -Confirm:$false -ErrorAction SilentlyContinue
                [void]$Evidence.Add("Unregistered leftover $($t.TaskPath)$($t.TaskName)")
            }
        }
        if (Test-Path -LiteralPath 'C:\ProgramData\Winget-Patching') {
            Remove-Item -LiteralPath 'C:\ProgramData\Winget-Patching' -Recurse -Force -ErrorAction SilentlyContinue
            [void]$Evidence.Add('Removed leftover C:\ProgramData\Winget-Patching')
        }

        [void]$Evidence.Add('Running Install-WingetPatching.ps1')
        $inst = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Install-WingetPatching.ps1' `
            -ArgumentList @('-PackageRoot', $PackageRoot)
        [void]$Evidence.Add("Install exit=$($inst.ExitCode)")
        [void]$Evidence.Add($inst.StdOut)
        if ($inst.StdErr) { [void]$Evidence.Add("STDERR: $($inst.StdErr)") }

        $logPath = 'C:\ProgramData\Winget-Patching\logs\install.log'
        if (Test-Path -LiteralPath $logPath) {
            [void]$Evidence.Add('--- install.log (tail) ---')
            [void]$Evidence.Add(((Get-Content -LiteralPath $logPath -ErrorAction SilentlyContinue | Select-Object -Last 40) -join "`r`n"))
        }

        if ($inst.ExitCode -ne 0) {
            return @{ Status = 'FAIL'; Notes = "Install exit $($inst.ExitCode)"; Evidence = ($Evidence -join "`r`n") }
        }
        return @{ Status = 'PASS'; Notes = 'Install exit 0'; Evidence = ($Evidence -join "`r`n") }
    }
}

# ---------------------------------------------------------------------------
# (b) verify install artifacts + \WAU\ tasks
# ---------------------------------------------------------------------------
if (Should-RunScenario 'b-verify') {
    $null = Invoke-Scenario -Collector $collector -Id 'b-verify' -Name 'Verify WAU, tasks, config, mods, status' -ContinueOnFail:$cont -Script {
        param($Evidence)
        $art = Test-InstallArtifacts
        foreach ($k in $art.Checks.Keys) {
            [void]$Evidence.Add("$k = $($art.Checks[$k])")
        }
        if ($art.SysTask) {
            [void]$Evidence.Add("SysTask FullName=$($art.SysTask.FullName) State=$($art.SysTask.State)")
            [void]$Evidence.Add("IsSunday=$($art.SysTask.IsSunday) DaysMask=$($art.SysTask.DaysOfWeekMask) StartWhenAvailable=$($art.SysTask.StartWhenAvailable) Logon=$($art.SysTask.HasLogonTrigger)")
            [void]$Evidence.Add("StartBoundary=$($art.SysTask.StartBoundary) RandomDelay=$($art.SysTask.RandomDelay)")
        }
        else {
            [void]$Evidence.Add('SysTask missing')
        }
        if (Test-Path -LiteralPath $art.Paths.StatusPath) {
            [void]$Evidence.Add('status.json:')
            [void]$Evidence.Add((Get-Content -LiteralPath $art.Paths.StatusPath -Raw))
        }
        if (Test-Path -LiteralPath (Join-Path $art.WauDir 'excluded_apps.txt')) {
            [void]$Evidence.Add('excluded_apps.txt:')
            [void]$Evidence.Add((Get-Content -LiteralPath (Join-Path $art.WauDir 'excluded_apps.txt') -Raw))
        }

        $failReasons = New-Object System.Collections.Generic.List[string]
        foreach ($k in $art.Checks.Keys) {
            if (-not $art.Checks[$k]) { [void]$failReasons.Add("$k=false") }
        }
        if (-not $art.SysTask) { [void]$failReasons.Add('system task missing') }
        elseif (-not $art.SysTask.IsSunday) { [void]$failReasons.Add('weekly trigger not Sunday (DaysOfWeek bit 1)') }
        elseif (-not $art.SysTask.StartWhenAvailable) { [void]$failReasons.Add('StartWhenAvailable false') }
        elseif (-not $art.SysTask.HasLogonTrigger) { [void]$failReasons.Add('logon trigger missing') }
        elseif ($art.SysTask.TaskPath -notmatch 'WAU') { [void]$failReasons.Add("unexpected TaskPath $($art.SysTask.TaskPath)") }

        if ($failReasons.Count -gt 0) {
            return @{ Status = 'FAIL'; Notes = ($failReasons -join '; '); Evidence = ($Evidence -join "`r`n") }
        }
        return @{ Status = 'PASS'; Notes = '\WAU\Winget-AutoUpdate Sunday 11:00 + StartWhenAvailable + logon; config/mods/status OK'; Evidence = ($Evidence -join "`r`n") }
    }
}

# ---------------------------------------------------------------------------
# (c) idempotent re-run / repair
# ---------------------------------------------------------------------------
if (Should-RunScenario 'c-idempotent') {
    $null = Invoke-Scenario -Collector $collector -Id 'c-idempotent' -Name 'Idempotent re-run / repair' -ContinueOnFail:$cont -Script {
        param($Evidence)
        $before = Get-WauTaskInfo
        [void]$Evidence.Add("Before: IsSunday=$($before.IsSunday) State=$($before.State)")
        $inst = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Install-WingetPatching.ps1' `
            -ArgumentList @('-PackageRoot', $PackageRoot)
        [void]$Evidence.Add("Repair exit=$($inst.ExitCode)")
        [void]$Evidence.Add($inst.StdOut)
        $after = Test-InstallArtifacts
        [void]$Evidence.Add("After AllOk=$($after.AllOk) IsSunday=$($after.SysTask.IsSunday)")
        if ($inst.ExitCode -ne 0 -or -not $after.AllOk) {
            return @{ Status = 'FAIL'; Notes = "Repair exit $($inst.ExitCode) AllOk=$($after.AllOk)"; Evidence = ($Evidence -join "`r`n") }
        }
        return @{ Status = 'PASS'; Notes = 'Second install exit 0; artifacts intact'; Evidence = ($Evidence -join "`r`n") }
    }
}

# ---------------------------------------------------------------------------
# (d) config deploy - exclude an app
# ---------------------------------------------------------------------------
if (Should-RunScenario 'd-config-deploy') {
    $null = Invoke-Scenario -Collector $collector -Id 'd-config-deploy' -Name 'Deploy-WingetPatchingConfig excludes app' -ContinueOnFail:$cont -Script {
        param($Evidence)
        $cfgPath = Join-Path $PackageRoot 'config\config.json'
        $backup = Join-Path $env:TEMP 'wp-test-config-backup.json'
        Copy-Item -LiteralPath $cfgPath -Destination $backup -Force
        try {
            $cfg = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
            $list = @($cfg.excludedApps)
            if ($list -notcontains $ExcludePackageId) {
                $cfg.excludedApps = @($list + $ExcludePackageId)
            }
            $cfg.configVersion = [int]$cfg.configVersion + 1
            ($cfg | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $cfgPath -Encoding UTF8
            [void]$Evidence.Add("Updated package config excludedApps += $ExcludePackageId configVersion=$($cfg.configVersion)")

            $dep = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Deploy-WingetPatchingConfig.ps1' `
                -ArgumentList @('-PackageRoot', $PackageRoot)
            [void]$Evidence.Add("Deploy exit=$($dep.ExitCode)")
            [void]$Evidence.Add($dep.StdOut)

            $art = Test-InstallArtifacts
            $exPath = Join-Path $art.WauDir 'excluded_apps.txt'
            $exText = if (Test-Path -LiteralPath $exPath) { Get-Content -LiteralPath $exPath -Raw } else { '' }
            [void]$Evidence.Add("excluded_apps.txt:`r`n$exText")
            $policyCfg = Get-Content -LiteralPath $art.Paths.ConfigPath -Raw
            [void]$Evidence.Add("policy config.json:`r`n$policyCfg")

            if ($dep.ExitCode -ne 0) {
                return @{ Status = 'FAIL'; Notes = "Deploy exit $($dep.ExitCode)"; Evidence = ($Evidence -join "`r`n") }
            }
            if ($exText -notmatch [regex]::Escape($ExcludePackageId)) {
                return @{ Status = 'FAIL'; Notes = "$ExcludePackageId not in excluded_apps.txt"; Evidence = ($Evidence -join "`r`n") }
            }
            return @{ Status = 'PASS'; Notes = "$ExcludePackageId present in excluded_apps.txt"; Evidence = ($Evidence -join "`r`n") }
        }
        finally {
            if (Test-Path -LiteralPath $backup) {
                Copy-Item -LiteralPath $backup -Destination $cfgPath -Force
            }
        }
    }
}

# ---------------------------------------------------------------------------
# (e) disable / enable tasks
# ---------------------------------------------------------------------------
if (Should-RunScenario 'e-disable-enable') {
    $null = Invoke-Scenario -Collector $collector -Id 'e-disable-enable' -Name 'Disable then Enable WAU tasks' -ContinueOnFail:$cont -Script {
        param($Evidence)
        $dis = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Disable-WingetPatchingTasks.ps1'
        [void]$Evidence.Add("Disable exit=$($dis.ExitCode)`r`n$($dis.StdOut)")
        $sys = Get-WauTaskInfo
        $usr = Get-WauTaskInfo -TaskName 'Winget-AutoUpdate-UserContext'
        [void]$Evidence.Add("After disable: sys=$($sys.State) user=$($usr.State)")
        if ($dis.ExitCode -ne 0 -or $sys.State -ne 'Disabled') {
            return @{ Status = 'FAIL'; Notes = "Expected Disabled, got sys=$($sys.State)"; Evidence = ($Evidence -join "`r`n") }
        }

        $en = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Enable-WingetPatchingTasks.ps1'
        [void]$Evidence.Add("Enable exit=$($en.ExitCode)`r`n$($en.StdOut)")
        $sys2 = Get-WauTaskInfo
        $usr2 = Get-WauTaskInfo -TaskName 'Winget-AutoUpdate-UserContext'
        [void]$Evidence.Add("After enable: sys=$($sys2.State) user=$($usr2.State)")
        if ($en.ExitCode -ne 0 -or $sys2.State -eq 'Disabled') {
            return @{ Status = 'FAIL'; Notes = "Enable failed; sys=$($sys2.State)"; Evidence = ($Evidence -join "`r`n") }
        }
        return @{ Status = 'PASS'; Notes = 'Tasks Disabled then re-Enabled under \WAU\'; Evidence = ($Evidence -join "`r`n") }
    }
}

# ---------------------------------------------------------------------------
# (f) real update test
# ---------------------------------------------------------------------------
if (Should-RunScenario 'f-real-update') {
    if ($SkipUpdateTest) {
        $null = Invoke-Scenario -Collector $collector -Id 'f-real-update' -Name 'Real WAU update of old packages' -ContinueOnFail:$cont -Script {
            param($Evidence)
            [void]$Evidence.Add('Skipped by -SkipUpdateTest')
            return @{ Status = 'SKIP'; Notes = 'SkipUpdateTest'; Evidence = ($Evidence -join "`r`n") }
        }
    }
    else {
        $null = Invoke-Scenario -Collector $collector -Id 'f-real-update' -Name 'Real WAU update of old packages' -ContinueOnFail:$cont -Script {
            param($Evidence)
            Ensure-WingetSourceReady
            [void]$Evidence.Add("Installing old machine package $UpdatePackageId $UpdatePackageOldVersion")
            $null = Uninstall-WingetPackageId -Id $UpdatePackageId -Scope machine
            Start-Sleep -Seconds 2
            # Extra cleanup: Git often leaves ARP/path that blocks downgrade installs
            if ($UpdatePackageId -eq 'Git.Git') {
                foreach ($gp in @(
                        (Join-Path ${env:ProgramFiles} 'Git'),
                        (Join-Path ${env:ProgramFiles(x86)} 'Git')
                    )) {
                    if (Test-Path -LiteralPath $gp) {
                        Remove-Item -LiteralPath $gp -Recurse -Force -ErrorAction SilentlyContinue
                        [void]$Evidence.Add("Removed leftover $gp")
                    }
                }
                Get-ItemProperty HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*,HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\* -ErrorAction SilentlyContinue |
                    Where-Object { $_.DisplayName -match '^Git$' } | ForEach-Object {
                        if ($_.PSChildName -match '^\{') {
                            $null = Start-Process msiexec.exe -ArgumentList @('/x', $_.PSChildName, '/qn', '/norestart') -Wait -PassThru
                        }
                        elseif ($_.UninstallString -match 'unins\d*\.exe') {
                            $exe = ($_.UninstallString -replace '"', '').Split(' ')[0]
                            if (Test-Path $exe) { $null = Start-Process $exe -ArgumentList @('/VERYSILENT', '/NORESTART') -Wait -PassThru }
                        }
                    }
            }
            $i1 = Install-WingetPackageVersion -Id $UpdatePackageId -Version $UpdatePackageOldVersion -Scope machine
            [void]$Evidence.Add("install $UpdatePackageId exit=$($i1.ExitCode)")
            [void]$Evidence.Add($i1.StdOut)
            # 0 = ok, -1978335189 often already installed; -1978335135 no applicable upgrade etc.
            $v1 = Get-WingetPackageVersion -Id $UpdatePackageId -Scope machine
            [void]$Evidence.Add("Installed version $UpdatePackageId = $v1")
            if (-not $v1 -or ($v1 -ne $UpdatePackageOldVersion -and $v1 -notlike "$UpdatePackageOldVersion*")) {
                [void]$Evidence.Add("WARN: expected old $UpdatePackageOldVersion but have $v1 — update assertion may fail")
            }

            [void]$Evidence.Add("Installing old exclude package $ExcludePackageId $ExcludePackageOldVersion")
            $i2 = Install-WingetPackageVersion -Id $ExcludePackageId -Version $ExcludePackageOldVersion -Scope machine
            [void]$Evidence.Add("install $ExcludePackageId exit=$($i2.ExitCode)")
            [void]$Evidence.Add($i2.StdOut)
            $vExBefore = Get-WingetPackageVersion -Id $ExcludePackageId -Scope machine
            [void]$Evidence.Add("Installed version $ExcludePackageId = $vExBefore")

            $userInstalled = $false
            $vUserBefore = $null
            if ($UserUpdatePackageId) {
                [void]$Evidence.Add("Attempting per-user install $UserUpdatePackageId $UserUpdatePackageOldVersion")
                $iu = Install-WingetPackageVersion -Id $UserUpdatePackageId -Version $UserUpdatePackageOldVersion -Scope user
                [void]$Evidence.Add("user install exit=$($iu.ExitCode)")
                [void]$Evidence.Add($iu.StdOut)
                $vUserBefore = Get-WingetPackageVersion -Id $UserUpdatePackageId -Scope user
                if ($vUserBefore) {
                    $userInstalled = $true
                    [void]$Evidence.Add("User package version before=$vUserBefore")
                }
                else {
                    [void]$Evidence.Add('User package install not confirmed; continuing without user assertion')
                }
            }

            # Ensure exclude list includes ExcludePackageId (policy already deployed in d, but re-assert)
            $art = Test-InstallArtifacts
            $exPath = Join-Path $art.WauDir 'excluded_apps.txt'
            $exText = if (Test-Path -LiteralPath $exPath) { Get-Content -LiteralPath $exPath -Raw } else { '' }
            if ($exText -notmatch [regex]::Escape($ExcludePackageId)) {
                # Deploy exclude via temp config
                $tmpCfg = Join-Path $env:TEMP 'wp-test-exclude-config.json'
                $cfgObj = Get-Content -LiteralPath $art.Paths.ConfigPath -Raw | ConvertFrom-Json
                $cfgObj.excludedApps = @($ExcludePackageId)
                $cfgObj.paused = $false
                ($cfgObj | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $tmpCfg -Encoding UTF8
                $dep = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Deploy-WingetPatchingConfig.ps1' `
                    -ArgumentList @('-PackageRoot', $PackageRoot, '-ConfigSource', $tmpCfg)
                [void]$Evidence.Add("Re-deploy exclude exit=$($dep.ExitCode) $($dep.StdOut)")
                $exText = Get-Content -LiteralPath $exPath -Raw
            }
            [void]$Evidence.Add("excluded_apps.txt for run:`r`n$exText")

            # Ensure not paused
            $cfgLive = Get-Content -LiteralPath $art.Paths.ConfigPath -Raw | ConvertFrom-Json
            if ($cfgLive.paused) {
                $cfgLive.paused = $false
                $tmpCfg2 = Join-Path $env:TEMP 'wp-test-unpause.json'
                ($cfgLive | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $tmpCfg2 -Encoding UTF8
                $null = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Deploy-WingetPatchingConfig.ps1' `
                    -ArgumentList @('-PackageRoot', $PackageRoot, '-ConfigSource', $tmpCfg2)
            }

            [void]$Evidence.Add('Starting \WAU\Winget-AutoUpdate scheduled task')
            $wait = Start-WauSystemTaskAndWait -TimeoutSeconds 2400
            [void]$Evidence.Add("Task finished State=$($wait.State) LastTaskResult=$($wait.LastTaskResult) LastRunTime=$($wait.LastRunTime)")

            # Capture WAU logs
            $wauLogDir = Join-Path $art.WauDir 'logs'
            $pdLogDir = 'C:\ProgramData\Winget-AutoUpdate\logs'
            foreach ($ld in @($wauLogDir, $pdLogDir, 'C:\ProgramData\Winget-AutoUpdate\Logs')) {
                if (Test-Path -LiteralPath $ld) {
                    [void]$Evidence.Add("Log dir $ld :")
                    Get-ChildItem -LiteralPath $ld -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 5 | ForEach-Object {
                        [void]$Evidence.Add("  $($_.FullName) $($_.LastWriteTime)")
                    }
                    $latest = Get-ChildItem -LiteralPath $ld -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
                    if ($latest) {
                        [void]$Evidence.Add("--- $($latest.Name) tail ---")
                        [void]$Evidence.Add(((Get-Content -LiteralPath $latest.FullName -ErrorAction SilentlyContinue | Select-Object -Last 60) -join "`r`n"))
                    }
                }
            }
            if (Test-Path -LiteralPath $art.Paths.StatusPath) {
                [void]$Evidence.Add('status.json after WAU:')
                [void]$Evidence.Add((Get-Content -LiteralPath $art.Paths.StatusPath -Raw))
            }

            Start-Sleep -Seconds 3
            $v1After = Get-WingetPackageVersion -Id $UpdatePackageId -Scope machine
            $vExAfter = Get-WingetPackageVersion -Id $ExcludePackageId -Scope machine
            [void]$Evidence.Add("After WAU: $UpdatePackageId=$v1After (was $v1)")
            [void]$Evidence.Add("After WAU: $ExcludePackageId=$vExAfter (was $vExBefore) [excluded]")

            $failReasons = New-Object System.Collections.Generic.List[string]
            if (-not $v1) {
                [void]$failReasons.Add("Failed to install/detect old $UpdatePackageId before WAU")
            }
            elseif (-not $v1After) {
                [void]$failReasons.Add("$UpdatePackageId missing after WAU")
            }
            elseif ($v1After -eq $v1) {
                [void]$failReasons.Add("$UpdatePackageId did not update (still $v1After)")
            }

            if (-not $vExBefore) {
                [void]$failReasons.Add("Failed to install/detect excluded package $ExcludePackageId before WAU")
            }
            elseif ($vExAfter -and ($vExAfter -ne $vExBefore)) {
                [void]$failReasons.Add("Excluded $ExcludePackageId updated from $vExBefore to $vExAfter")
            }

            $userNote = 'user package not asserted'
            if ($userInstalled) {
                # UserContext task is started by SYSTEM WAU when USERCONTEXT=1; may need interactive user.
                $vUserAfter = Get-WingetPackageVersion -Id $UserUpdatePackageId -Scope user
                [void]$Evidence.Add("After WAU user package: $UserUpdatePackageId=$vUserAfter (was $vUserBefore)")
                if ($vUserAfter -and $vUserAfter -ne $vUserBefore) {
                    $userNote = "user package updated $vUserBefore -> $vUserAfter"
                }
                else {
                    $userNote = "user package unchanged ($vUserBefore); USERCONTEXT may need interactive session"
                    # Soft: do not fail suite solely on user package - note as risk
                }
            }

            if ($failReasons.Count -gt 0) {
                return @{ Status = 'FAIL'; Notes = (($failReasons -join '; ') + " | $userNote"); Evidence = ($Evidence -join "`r`n") }
            }
            return @{
                Status   = 'PASS'
                Notes    = "$UpdatePackageId $v1 -> $v1After; excluded $ExcludePackageId stayed $vExAfter; $userNote"
                Evidence = ($Evidence -join "`r`n")
            }
        }
    }
}

# ---------------------------------------------------------------------------
# (g) uninstall + clean removal
# ---------------------------------------------------------------------------
if (Should-RunScenario 'g-uninstall') {
    $null = Invoke-Scenario -Collector $collector -Id 'g-uninstall' -Name 'Uninstall and verify clean removal' -ContinueOnFail:$cont -Script {
        param($Evidence)
        $u = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Uninstall-WingetPatching.ps1' `
            -ArgumentList @('-RemoveWau')
        [void]$Evidence.Add("Uninstall exit=$($u.ExitCode)`r`n$($u.StdOut)")
        Start-Sleep -Seconds 3

        $policyExists = Test-Path -LiteralPath 'C:\ProgramData\Winget-Patching'
        $wauScript = Test-Path -LiteralPath 'C:\Program Files\Winget-AutoUpdate\winget-upgrade.ps1'
        $sys = Get-WauTask -TaskName 'Winget-AutoUpdate'
        [void]$Evidence.Add("PolicyRootExists=$policyExists WauScriptExists=$wauScript SysTask=$([bool]$sys)")

        # Win32_Product uninstall can leave tasks; Disable script ran first - expect Disabled or gone
        $failReasons = New-Object System.Collections.Generic.List[string]
        if ($u.ExitCode -ne 0) { [void]$failReasons.Add("uninstall exit $($u.ExitCode)") }
        if ($policyExists) { [void]$failReasons.Add('PolicyRoot still present') }
        if ($wauScript) {
            # MSI uninstall via Win32_Product is flaky; try msiexec product code cleanup note
            [void]$Evidence.Add('WAU files still present after Win32_Product Uninstall - attempting msiexec /x via Uninstall registry')
            $uninst = Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue |
                Get-ItemProperty -ErrorAction SilentlyContinue |
                Where-Object { $_.DisplayName -match 'Winget-AutoUpdate|Winget AutoUpdate' } |
                Select-Object -First 1
            if ($uninst -and $uninst.UninstallString) {
                [void]$Evidence.Add("UninstallString=$($uninst.UninstallString) ProductCode-ish=$($uninst.PSChildName)")
                if ($uninst.PSChildName -match '^\{') {
                    $p = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/x', $uninst.PSChildName, '/qn') -Wait -PassThru
                    [void]$Evidence.Add("msiexec /x exit=$($p.ExitCode)")
                    Start-Sleep -Seconds 2
                }
            }
            $wauScript = Test-Path -LiteralPath 'C:\Program Files\Winget-AutoUpdate\winget-upgrade.ps1'
            [void]$Evidence.Add("WauScriptExists after msiexec=$wauScript")
        }
        if ($wauScript) { [void]$failReasons.Add('WAU install dir still present') }

        # Tasks may remain after MSI removal depending on WAU custom actions; unregister leftover \WAU\ tasks for cleanliness check of *policy*
        # For "clean removal" of our package: policy gone + WAU gone is enough; note leftover tasks if any
        if ($sys) {
            [void]$Evidence.Add("Note: scheduled task still registered: $($sys.TaskPath)$($sys.TaskName) State=$($sys.State)")
        }

        if ($failReasons.Count -gt 0) {
            return @{ Status = 'FAIL'; Notes = ($failReasons -join '; '); Evidence = ($Evidence -join "`r`n") }
        }
        return @{ Status = 'PASS'; Notes = 'Policy removed; WAU removed'; Evidence = ($Evidence -join "`r`n") }
    }
}

# ---------------------------------------------------------------------------
# (h) reinstall after uninstall
# ---------------------------------------------------------------------------
if (Should-RunScenario 'h-reinstall') {
    $null = Invoke-Scenario -Collector $collector -Id 'h-reinstall' -Name 'Reinstall after uninstall' -ContinueOnFail:$cont -Script {
        param($Evidence)
        $inst = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Install-WingetPatching.ps1' `
            -ArgumentList @('-PackageRoot', $PackageRoot)
        [void]$Evidence.Add("Reinstall exit=$($inst.ExitCode)")
        [void]$Evidence.Add($inst.StdOut)
        $art = Test-InstallArtifacts
        foreach ($k in $art.Checks.Keys) { [void]$Evidence.Add("$k=$($art.Checks[$k])") }
        if ($art.SysTask) {
            [void]$Evidence.Add("IsSunday=$($art.SysTask.IsSunday) StartWhenAvailable=$($art.SysTask.StartWhenAvailable) Path=$($art.SysTask.TaskPath)")
        }
        if ($inst.ExitCode -ne 0 -or -not $art.AllOk) {
            return @{ Status = 'FAIL'; Notes = "Reinstall exit $($inst.ExitCode) AllOk=$($art.AllOk)"; Evidence = ($Evidence -join "`r`n") }
        }
        return @{ Status = 'PASS'; Notes = 'Reinstall OK with Sunday hardening'; Evidence = ($Evidence -join "`r`n") }
    }
}

# ---------------------------------------------------------------------------
# (i) third-party app: install old → delete entirely → reinstall old → WAU update
#     WAU / Winget-Patching stay installed; this is NOT package uninstall.
# ---------------------------------------------------------------------------
if (Should-RunScenario 'i-app-delete-reinstall-update') {
    $null = Invoke-Scenario -Collector $collector -Id 'i-app-delete-reinstall-update' -Name 'App delete, reinstall old, WAU update' -ContinueOnFail:$cont -Script {
        param($Evidence)
        $appId = $UpdatePackageId
        $oldVer = $UpdatePackageOldVersion
        $probe = Get-DefaultThirdPartyProbe -Id $appId

        $wauBefore = Assert-WauStillInstalled
        [void]$Evidence.Add("WAU before: Ok=$($wauBefore.Ok) WauDir=$($wauBefore.WauDir)")
        if (-not $wauBefore.Ok) {
            return @{ Status = 'FAIL'; Notes = 'WAU/policy not installed before third-party app scenario (run after h-reinstall)'; Evidence = ($Evidence -join "`r`n") }
        }

        # Ensure this app is not excluded / not paused so WAU will upgrade it
        $art = Test-InstallArtifacts
        $cfgLive = Get-Content -LiteralPath $art.Paths.ConfigPath -Raw | ConvertFrom-Json
        $ex = @($cfgLive.excludedApps | Where-Object { $_ -and $_ -ne $appId })
        $majLocks = New-Object System.Collections.ArrayList
        if ($cfgLive.PSObject.Properties['majorLockedApps']) {
            foreach ($m in @($cfgLive.majorLockedApps)) {
                if ($m -is [string]) {
                    if ($m -and $m -ne $appId) { [void]$majLocks.Add([string]$m) }
                    continue
                }
                $mid = [string]$m.id
                if (-not $mid -or $mid -eq $appId) { continue }
                $row = @{ id = $mid }
                if ($m.PSObject.Properties['maxMajor'] -and $null -ne $m.maxMajor) {
                    $row.maxMajor = [int]$m.maxMajor
                }
                [void]$majLocks.Add($row)
            }
        }
        $tmpCfg = Join-Path $env:TEMP 'wp-test-lifecycle-config.json'
        $seriesMaps = New-Object System.Collections.ArrayList
        if ($cfgLive.PSObject.Properties['seriesMaps'] -and $cfgLive.seriesMaps) {
            foreach ($sm in @($cfgLive.seriesMaps)) {
                $row = @{
                    fromId    = [string]$sm.fromId
                    toId      = [string]$sm.toId
                    whenMajor = [int]$sm.whenMajor
                }
                if ($sm.displayNameMatch) { $row.displayNameMatch = [string]$sm.displayNameMatch }
                [void]$seriesMaps.Add($row)
            }
        }
        $removeApps = New-Object System.Collections.ArrayList
        if ($cfgLive.PSObject.Properties['removeApps'] -and $cfgLive.removeApps) {
            foreach ($r in @($cfgLive.removeApps)) {
                $rid = if ($r -is [string]) { [string]$r } elseif ($r.id) { [string]$r.id } else { '' }
                if ($rid -and $rid -ne $appId) { [void]$removeApps.Add($rid) }
            }
        }
        $hash = @{
            schemaVersion     = [int]$cfgLive.schemaVersion
            configVersion     = ([int]$cfgLive.configVersion) + 1
            ring              = [string]$cfgLive.ring
            paused            = $false
            mode              = [string]$cfgLive.mode
            excludedApps      = @($ex | ForEach-Object { [string]$_ })
            pinnedApps        = @()
            lockMajorVersion  = $false
            majorLockedApps   = @($majLocks.ToArray())
            seriesMaps        = @($seriesMaps.ToArray())
            removeApps        = @($removeApps.ToArray())
            notificationLevel = [string]$cfgLive.notificationLevel
        }
        Add-Type -AssemblyName System.Web.Extensions -ErrorAction SilentlyContinue
        $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $ser.MaxJsonLength = 16MB
        [System.IO.File]::WriteAllText($tmpCfg, $ser.Serialize($hash))
        $dep = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Deploy-WingetPatchingConfig.ps1' `
            -ArgumentList @('-PackageRoot', $PackageRoot, '-ConfigSource', $tmpCfg)
        [void]$Evidence.Add("Deploy lifecycle config (paused=false, $appId not excluded) exit=$($dep.ExitCode) $($dep.StdOut)")
        if ($dep.ExitCode -ne 0) {
            return @{ Status = 'FAIL'; Notes = "Config deploy failed exit $($dep.ExitCode)"; Evidence = ($Evidence -join "`r`n") }
        }

        # Start from a clean third-party install
        $null = Uninstall-WingetPackageId -Id $appId -Scope machine
        Start-Sleep -Seconds 2

        # (1) Install old version so WAU can see it
        [void]$Evidence.Add("Step1: install old $appId $oldVer")
        $i1 = Install-WingetPackageVersion -Id $appId -Version $oldVer -Scope machine
        [void]$Evidence.Add("install exit=$($i1.ExitCode)")
        [void]$Evidence.Add($i1.StdOut)
        $v1 = Get-WingetPackageVersion -Id $appId -Scope machine
        $fp1 = Get-ThirdPartyAppFootprint -Id $appId -InstallPathHints $probe.InstallPathHints -DisplayNameMatch $probe.DisplayNameMatch
        [void]$Evidence.Add("After install: version=$v1 WingetPresent=$($fp1.WingetPresent) Paths=$($fp1.PathsPresent -join ';') RegHits=$($fp1.RegistryHits.Count)")
        if (-not $v1) {
            return @{ Status = 'FAIL'; Notes = "Failed to install old $appId $oldVer"; Evidence = ($Evidence -join "`r`n") }
        }

        # (2) Uninstall the third-party app entirely (winget uninstall - NOT Uninstall-WingetPatching)
        [void]$Evidence.Add('Step2: uninstall third-party app via winget (WAU must remain)')
        $u = Uninstall-WingetPackageId -Id $appId -Scope machine
        [void]$Evidence.Add("winget uninstall exit=$($u.ExitCode)")
        [void]$Evidence.Add($u.StdOut)
        Start-Sleep -Seconds 3

        # Extra cleanup if winget left crumbs (still not touching WAU)
        $fpMid = Get-ThirdPartyAppFootprint -Id $appId -InstallPathHints $probe.InstallPathHints -DisplayNameMatch $probe.DisplayNameMatch
        if (-not $fpMid.FullyAbsent) {
            foreach ($hit in @($fpMid.RegistryHits)) {
                if ($hit.Key -match '^\{[0-9A-Fa-f\-]+\}$') {
                    $p = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/x', $hit.Key, '/qn', '/norestart') -Wait -PassThru
                    [void]$Evidence.Add("Extra msiexec /x $($hit.Key) ($($hit.DisplayName)) exit=$($p.ExitCode)")
                }
                elseif ($hit.UninstallString -and $hit.UninstallString -match '(?i)unins\d*\.exe') {
                    $exe = (($hit.UninstallString -replace '"', '') -split '\s+')[0]
                    if (Test-Path -LiteralPath $exe) {
                        $p = Start-Process -FilePath $exe -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART') -Wait -PassThru
                        [void]$Evidence.Add("Extra Inno uninstall $exe exit=$($p.ExitCode)")
                    }
                }
            }
            foreach ($path in @($fpMid.PathsPresent)) {
                Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
                [void]$Evidence.Add("Removed leftover path $path")
            }
            # Git: winget list can linger briefly; clear path + re-query
            if ($appId -eq 'Git.Git') {
                foreach ($gp in @((Join-Path ${env:ProgramFiles} 'Git'), (Join-Path ${env:ProgramFiles(x86)} 'Git'))) {
                    if (Test-Path -LiteralPath $gp) { Remove-Item -LiteralPath $gp -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
            Start-Sleep -Seconds 3
        }

        $fpGone = Get-ThirdPartyAppFootprint -Id $appId -InstallPathHints $probe.InstallPathHints -DisplayNameMatch $probe.DisplayNameMatch
        [void]$Evidence.Add("After delete: WingetPresent=$($fpGone.WingetPresent) version=$($fpGone.WingetVersion) Paths=$($fpGone.PathsPresent -join ';') RegHits=$($fpGone.RegistryHits.Count) FullyAbsent=$($fpGone.FullyAbsent)")
        $wauMid = Assert-WauStillInstalled
        [void]$Evidence.Add("WAU after app delete: Ok=$($wauMid.Ok)")
        if (-not $wauMid.Ok) {
            return @{ Status = 'FAIL'; Notes = 'WAU/policy was removed while deleting third-party app - wrong uninstall path'; Evidence = ($Evidence -join "`r`n") }
        }
        if (-not $fpGone.FullyAbsent) {
            $detail = "winget=$($fpGone.WingetPresent) paths=$($fpGone.PathsPresent -join ',') reg=$($fpGone.RegistryHits.Count)"
            return @{ Status = 'FAIL'; Notes = "App $appId not fully gone after uninstall ($detail)"; Evidence = ($Evidence -join "`r`n") }
        }

        # (3) Reinstall old version (update available)
        [void]$Evidence.Add("Step3: reinstall old $appId $oldVer")
        $i2 = Install-WingetPackageVersion -Id $appId -Version $oldVer -Scope machine
        [void]$Evidence.Add("reinstall exit=$($i2.ExitCode)")
        [void]$Evidence.Add($i2.StdOut)
        $vOld = Get-WingetPackageVersion -Id $appId -Scope machine
        [void]$Evidence.Add("Reinstalled version=$vOld")
        if (-not $vOld) {
            return @{ Status = 'FAIL'; Notes = "Reinstall of old $appId failed"; Evidence = ($Evidence -join "`r`n") }
        }

        # (4) Run WAU and verify upgrade
        [void]$Evidence.Add('Step4: Start-ScheduledTask \WAU\Winget-AutoUpdate')
        $wait = Start-WauSystemTaskAndWait -TimeoutSeconds 2400
        [void]$Evidence.Add("Task finished State=$($wait.State) LastTaskResult=$($wait.LastTaskResult) LastRunTime=$($wait.LastRunTime)")

        Start-Sleep -Seconds 3
        $vAfter = Get-WingetPackageVersion -Id $appId -Scope machine
        [void]$Evidence.Add("After WAU: $appId=$vAfter (was $vOld)")

        $statusPath = $art.Paths.StatusPath
        if (Test-Path -LiteralPath $statusPath) {
            [void]$Evidence.Add('status.json:')
            [void]$Evidence.Add((Get-Content -LiteralPath $statusPath -Raw))
        }
        $logCandidates = @(
            (Join-Path $art.WauDir 'logs\updates.log'),
            'C:\ProgramData\Winget-AutoUpdate\logs\updates.log',
            'C:\ProgramData\Winget-AutoUpdate\Logs\updates.log'
        )
        foreach ($lp in $logCandidates) {
            if (Test-Path -LiteralPath $lp) {
                [void]$Evidence.Add("--- log tail $lp ---")
                [void]$Evidence.Add(((Get-Content -LiteralPath $lp -ErrorAction SilentlyContinue | Select-Object -Last 40) -join "`r`n"))
                break
            }
        }

        $wauAfter = Assert-WauStillInstalled
        [void]$Evidence.Add("WAU after update: Ok=$($wauAfter.Ok)")

        $failReasons = New-Object System.Collections.Generic.List[string]
        if (-not $vAfter) { [void]$failReasons.Add("$appId missing after WAU") }
        elseif ($vAfter -eq $vOld) { [void]$failReasons.Add("$appId did not update (still $vAfter)") }
        if (-not $wauAfter.Ok) { [void]$failReasons.Add('WAU/policy missing after scenario') }

        # status.json should reflect a successful non-paused run if mods wrote it
        if (Test-Path -LiteralPath $statusPath) {
            try {
                $st = Get-Content -LiteralPath $statusPath -Raw | ConvertFrom-Json
                [void]$Evidence.Add("status RunResult=$($st.RunResult) Paused=$($st.Paused) Message=$($st.Message)")
            }
            catch {
                [void]$Evidence.Add("status.json parse note: $($_.Exception.Message)")
            }
        }

        if ($failReasons.Count -gt 0) {
            return @{ Status = 'FAIL'; Notes = ($failReasons -join '; '); Evidence = ($Evidence -join "`r`n") }
        }
        return @{
            Status   = 'PASS'
            Notes    = "$appId deleted fully, reinstalled $vOld, WAU updated to $vAfter; WAU stayed installed"
            Evidence = ($Evidence -join "`r`n")
        }
    }
}

# ---------------------------------------------------------------------------
# (k) KeePass Classic 1.x series map: install Classic 1.x, WAU → latest 1.x, never 2.x
# ---------------------------------------------------------------------------
if (Should-RunScenario 'k-keepass-classic-major-lock') {
    $null = Invoke-Scenario -Collector $collector -Id 'k-keepass-classic-major-lock' -Name 'KeePass Classic 1.x series map (no 2.x)' -ContinueOnFail:$cont -Script {
        param($Evidence)
        $classicId = 'DominikReichl.KeePass.Classic'
        $v2Id = 'DominikReichl.KeePass'
        $oldClassicVer = '1.40'

        function Format-KeePassArpSummary {
            param($Rows)
            $parts = @()
            foreach ($r in @($Rows)) {
                $parts += ('{0}={1}' -f $r.DisplayName, $r.DisplayVersion)
            }
            return ($parts -join '; ')
        }

        $wauBefore = Assert-WauStillInstalled
        [void]$Evidence.Add("WAU before: Ok=$($wauBefore.Ok)")
        if (-not $wauBefore.Ok) {
            return @{ Status = 'FAIL'; Notes = 'WAU/policy not installed (run after h-reinstall or a-clean-install)'; Evidence = ($Evidence -join "`r`n") }
        }

        [void]$Evidence.Add('Pre-clean: uninstall all KeePass variants')
        Uninstall-AllKeePass
        $arp0 = @(Get-KeePassArpRows)
        [void]$Evidence.Add('ARP after clean: ' + (Format-KeePassArpSummary $arp0))
        if ($arp0.Count -gt 0) {
            [void]$Evidence.Add('WARN: some KeePass ARP rows remain after clean')
        }

        # Install old Classic MSI 1.40 (winget catalog currently lists only 1.43).
        # Prefer a SourceForge mirror + curl: the /download interstitial returns HTML to Invoke-WebRequest.
        $msiPath = Join-Path $env:TEMP 'KeePass-1.40.msi'
        $msiUrls = @(
            'https://cfhcable.dl.sourceforge.net/project/keepass/KeePass%201.x/1.40/KeePass-1.40.msi',
            'https://netix.dl.sourceforge.net/project/keepass/KeePass%201.x/1.40/KeePass-1.40.msi',
            'https://master.dl.sourceforge.net/project/keepass/KeePass%201.x/1.40/KeePass-1.40.msi?viasf=1'
        )
        $downloaded = $false
        foreach ($msiUrl in $msiUrls) {
            [void]$Evidence.Add("Downloading Classic MSI $oldClassicVer from $msiUrl")
            if (Test-Path -LiteralPath $msiPath) { Remove-Item -LiteralPath $msiPath -Force -ErrorAction SilentlyContinue }
            $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
            if ($curl) {
                $null = & curl.exe -L -A 'Wget/1.21' -o $msiPath --fail --silent --show-error $msiUrl 2>&1
            }
            else {
                try { Invoke-WebRequest -Uri $msiUrl -OutFile $msiPath -UseBasicParsing } catch { }
            }
            if ((Test-Path -LiteralPath $msiPath) -and ((Get-Item -LiteralPath $msiPath).Length -gt 500000)) {
                $hdr = [System.IO.File]::ReadAllBytes($msiPath)[0]
                if ($hdr -eq 0xD0) { $downloaded = $true; break }
            }
            [void]$Evidence.Add("Download not a valid MSI yet; trying next mirror")
        }
        if (-not $downloaded) {
            return @{ Status = 'FAIL'; Notes = 'Classic MSI download failed from all mirrors'; Evidence = ($Evidence -join "`r`n") }
        }
        [void]$Evidence.Add("Downloaded MSI size=$((Get-Item -LiteralPath $msiPath).Length)")
        $msiexit = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/i', $msiPath, '/qn', '/norestart') -Wait -PassThru
        [void]$Evidence.Add("msiexec Classic $oldClassicVer exit=$($msiexit.ExitCode)")
        if ($msiexit.ExitCode -ne 0) {
            return @{ Status = 'FAIL'; Notes = "msiexec Classic install exit $($msiexit.ExitCode)"; Evidence = ($Evidence -join "`r`n") }
        }
        Start-Sleep -Seconds 3

        $arp1 = @(Get-KeePassArpRows)
        [void]$Evidence.Add('ARP after Classic install: ' + (Format-KeePassArpSummary $arp1))
        $has1 = $false
        foreach ($r in $arp1) {
            if ($r.DisplayVersion -match '^1\.' -or $r.DisplayName -match '\b1\.\d') { $has1 = $true }
        }
        $classicVer = Get-WingetPackageVersion -Id $classicId -Scope machine
        $v2Ver = Get-WingetPackageVersion -Id $v2Id -Scope machine
        [void]$Evidence.Add("winget Classic=$classicVer KeePass2id=$v2Ver")
        if (-not $has1 -and -not $classicVer) {
            return @{ Status = 'FAIL'; Notes = 'Classic 1.x did not install'; Evidence = ($Evidence -join "`r`n") }
        }

        # Deploy package config (seriesMaps + majorLockedApps) so prep remaps 1.x → Classic
        $cfgSrc = Join-Path $PackageRoot 'config\config.json'
        $dep = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Deploy-WingetPatchingConfig.ps1' `
            -ArgumentList @('-PackageRoot', $PackageRoot, '-ConfigSource', $cfgSrc)
        [void]$Evidence.Add("Deploy config exit=$($dep.ExitCode) $($dep.StdOut)")
        if ($dep.ExitCode -ne 0) {
            return @{ Status = 'FAIL'; Notes = "Config deploy failed exit $($dep.ExitCode)"; Evidence = ($Evidence -join "`r`n") }
        }

        $art = Test-InstallArtifacts
        $exPath = $art.Paths.ExcludedAppsPath
        if (-not (Test-Path -LiteralPath $exPath)) {
            $exPath = 'C:\ProgramData\Winget-Patching\WAU\excluded_apps.txt'
        }
        if (Test-Path -LiteralPath $exPath) {
            $exRaw = Get-Content -LiteralPath $exPath -Raw
            [void]$Evidence.Add("excluded_apps.txt:`r`n$exRaw")
        }
        $preMod = Join-Path $art.WauDir "mods\$v2Id-preinstall.ps1"
        if (-not (Test-Path -LiteralPath $preMod)) {
            $preMod = Join-Path 'C:\Program Files\Winget-AutoUpdate\mods' "$v2Id-preinstall.ps1"
        }
        [void]$Evidence.Add("preinstall skip mod present=$(Test-Path -LiteralPath $preMod) path=$preMod")

        [void]$Evidence.Add('Start-ScheduledTask \WAU\Winget-AutoUpdate')
        $wait = Start-WauSystemTaskAndWait -TimeoutSeconds 2400
        [void]$Evidence.Add("System task finished State=$($wait.State) LastTaskResult=$($wait.LastTaskResult)")

        # WAU may upgrade Classic in UserContext after the system task returns (SYSTEM list
        # often correlates KeePass 1.x to DominikReichl.KeePass / Available 2.x and skips via exclude;
        # UserContext then upgrades DominikReichl.KeePass.Classic within 1.x).
        $deadline = (Get-Date).AddMinutes(8)
        $classicAfter = $null
        do {
            Start-Sleep -Seconds 5
            $usr = Get-WauTask -TaskName 'Winget-AutoUpdate-UserContext'
            if ($usr -and $usr.State -eq 'Running') {
                [void]$Evidence.Add("UserContext still Running at $(Get-Date -Format o)")
                continue
            }
            $classicAfter = Get-WingetPackageVersion -Id $classicId -Scope machine
            if ($classicAfter -and $classicAfter -ne '1.40.0' -and $classicAfter -match '^\s*1\.') {
                break
            }
            # Catalog latest probe
            $showTmp = & winget.exe show --id $classicId --exact --source winget --accept-source-agreements --disable-interactivity 2>&1 | Out-String
            $latestTmp = $null
            if ($showTmp -match '(?m)^\s*Version:\s*([^\r\n]+)') { $latestTmp = $Matches[1].Trim() }
            if ($classicAfter -and $latestTmp -and $classicAfter -eq $latestTmp) { break }
        } while ((Get-Date) -lt $deadline)

        $v2After = Get-WingetPackageVersion -Id $v2Id -Scope machine
        $arpAfter = @(Get-KeePassArpRows)
        [void]$Evidence.Add("After WAU (+user wait): Classic=$classicAfter v2id=$v2After")
        [void]$Evidence.Add('ARP after WAU: ' + (Format-KeePassArpSummary $arpAfter))

        $has2 = $false
        $best1 = $null
        foreach ($r in $arpAfter) {
            $maj = $null
            if ($r.DisplayVersion -match '^\s*(\d+)') { $maj = [int]$Matches[1] }
            elseif ($r.DisplayName -match '\b(\d+)\.\d+') { $maj = [int]$Matches[1] }
            if ($maj -eq 2) { $has2 = $true }
            if ($maj -eq 1 -and $r.DisplayVersion) {
                $best1 = [string]$r.DisplayVersion
            }
        }
        # winget list may still show 1.40 under DominikReichl.KeePass - OK only if version stays 1.x
        if ($v2After -and ($v2After -match '^\s*2\.')) { $has2 = $true }

        $classicMajorOk = $false
        if ($classicAfter -and ($classicAfter -match '^\s*1\.')) { $classicMajorOk = $true }
        if ($best1) { $classicMajorOk = $true }

        $failReasons = New-Object System.Collections.Generic.List[string]
        if ($has2) { [void]$failReasons.Add("KeePass 2.x present after WAU (Classic=$classicAfter v2id=$v2After)") }
        if (-not $classicMajorOk) { [void]$failReasons.Add('No KeePass 1.x remaining after WAU') }
        # Prefer ending on latest Classic catalog version when winget tracks Classic
        if ($classicAfter) {
            $show = & winget.exe show --id $classicId --exact --source winget --accept-source-agreements --disable-interactivity 2>&1 | Out-String
            $latest = $null
            if ($show -match '(?m)^\s*Version:\s*([^\r\n]+)') { $latest = $Matches[1].Trim() }
            [void]$Evidence.Add("Catalog Classic latest=$latest installed=$classicAfter")
            function Normalize-WingetVer([string]$v) {
                if ([string]::IsNullOrWhiteSpace($v)) { return '' }
                $parts = @($v.Trim() -split '\.' | Where-Object { $_ -ne '' })
                while ($parts.Count -gt 1 -and $parts[-1] -eq '0') {
                    $parts = $parts[0..($parts.Count - 2)]
                }
                return ($parts -join '.')
            }
            if ($latest -and ((Normalize-WingetVer $classicAfter) -ne (Normalize-WingetVer $latest))) {
                [void]$failReasons.Add("Classic not at latest 1.x (have $classicAfter, catalog $latest)")
            }
        }
        elseif ($best1 -and $best1 -match '^1\.40') {
            [void]$Evidence.Add('Classic winget id not listed; remaining on ARP 1.40 without 2.x - checking exclude/preinstall held')
            if (Test-Path -LiteralPath $exPath) {
                $exRaw2 = Get-Content -LiteralPath $exPath -Raw
                if ($exRaw2 -notmatch [regex]::Escape($v2Id)) {
                    [void]$failReasons.Add("$v2Id missing from excluded_apps after series map")
                }
            }
        }

        if ($failReasons.Count -gt 0) {
            return @{ Status = 'FAIL'; Notes = ($failReasons -join '; '); Evidence = ($Evidence -join "`r`n") }
        }
        return @{
            Status   = 'PASS'
            Notes    = "KeePass stayed on 1.x (Classic=$classicAfter ARP1=$best1); no 2.x"
            Evidence = ($Evidence -join "`r`n")
        }
    }
}

# ---------------------------------------------------------------------------
# (l) App removal list: uninstall Firefox/Acrobat/NPP/7-Zip, WAU must not
#     reinstall them; unlisted apps (control) stay untouched.
# ---------------------------------------------------------------------------
if (Should-RunScenario 'l-app-removal-list') {
    $null = Invoke-Scenario -Collector $collector -Id 'l-app-removal-list' -Name 'Removal list uninstall + WAU no-reinstall' -ContinueOnFail:$cont -Script {
        param($Evidence)
        $removalIds = @(
            'Mozilla.Firefox',
            'Mozilla.Firefox.ESR',
            'Adobe.Acrobat.Reader.64-bit',
            'Notepad++.Notepad++',
            '7zip.7zip'
        )
        $controlId = 'DominikReichl.KeePass.Classic'

        $wauBefore = Assert-WauStillInstalled
        [void]$Evidence.Add("WAU before: Ok=$($wauBefore.Ok)")
        if (-not $wauBefore.Ok) {
            return @{ Status = 'FAIL'; Notes = 'WAU/policy not installed before removal scenario'; Evidence = ($Evidence -join "`r`n") }
        }

        # Control: ensure an unlisted app is present
        $controlBefore = Get-WingetPackageVersion -Id $controlId -Scope machine
        if (-not $controlBefore) {
            [void]$Evidence.Add("Installing control (unlisted) $controlId")
            $ic = Install-WingetPackageVersion -Id $controlId -Version '' -Scope machine
            [void]$Evidence.Add("control install exit=$($ic.ExitCode)")
            $controlBefore = Get-WingetPackageVersion -Id $controlId -Scope machine
        }
        [void]$Evidence.Add("Control before: $controlId=$controlBefore")
        if (-not $controlBefore) {
            return @{ Status = 'FAIL'; Notes = "Could not install control app $controlId"; Evidence = ($Evidence -join "`r`n") }
        }

        # Install removal-list apps silently so Remove has something to uninstall (no UI).
        . (Join-Path $PackageRoot 'Shared\WingetPatching.SilentUninstall.ps1')
        foreach ($rid in $removalIds) {
            if ($rid -eq 'Mozilla.Firefox.ESR') {
                [void]$Evidence.Add("Attempting silent install $rid (optional if conflicts with Firefox)")
            }
            else {
                [void]$Evidence.Add("Installing removal target $rid (silent)")
            }
            $null = Uninstall-WingetPackageId -Id $rid -Scope machine
            if ($rid -match '^Adobe\.Acrobat') {
                $ir = Install-WingetPatchingAdobeReaderSilent -Id $rid -TimeoutSeconds 600
                [void]$Evidence.Add("Adobe silent install Ok=$($ir.Ok) exit=$($ir.ExitCode) ui=$($ir.UiSeen -join ';')")
                if (@($ir.UiSeen).Count -gt 0) {
                    $null = Stop-WingetPatchingStrayInstallerUi
                    return @{ Status = 'FAIL'; Notes = "Adobe install showed UI: $($ir.UiSeen -join '; ')"; Evidence = ($Evidence -join "`r`n") }
                }
            }
            else {
                # winget install --silent --disable-interactivity
                $args = @(
                    'install', '--id', $rid, '--exact', '--silent', '--disable-interactivity',
                    '--accept-package-agreements', '--accept-source-agreements', '--scope', 'machine', '--force'
                )
                $p = Start-Process -FilePath 'winget.exe' -ArgumentList $args -Wait -PassThru -WindowStyle Hidden
                [void]$Evidence.Add("silent install $rid exit=$($p.ExitCode)")
                $ui = @(Get-WingetPatchingVisibleUninstallerWindows)
                if ($ui.Count -gt 0) {
                    $null = Stop-WingetPatchingStrayInstallerUi
                    $uiTitles = @($ui | ForEach-Object { $_.MainWindowTitle }) -join '; '
                    return @{ Status = 'FAIL'; Notes = ("Install UI for {0}: {1}" -f $rid, $uiTitles); Evidence = ($Evidence -join "`r`n") }
                }
            }
            $vr = Get-WingetPackageVersion -Id $rid -Scope machine
            [void]$Evidence.Add("version $rid=$vr")
        }

        # Deploy package config so removeApps + removal_list are live
        $cfgSrc = Join-Path $PackageRoot 'config\config.json'
        $dep = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Deploy-WingetPatchingConfig.ps1' `
            -ArgumentList @('-PackageRoot', $PackageRoot, '-ConfigSource', $cfgSrc)
        [void]$Evidence.Add("Deploy config exit=$($dep.ExitCode) $($dep.StdOut)")

        $rem = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Remove-WingetPatchingApps.ps1' `
            -ArgumentList @('-PackageRoot', $PackageRoot)
        [void]$Evidence.Add("Remove-WingetPatchingApps exit=$($rem.ExitCode)")
        [void]$Evidence.Add($rem.StdOut)
        if ($rem.StdErr) { [void]$Evidence.Add("STDERR: $($rem.StdErr)") }

        $failReasons = New-Object System.Collections.Generic.List[string]
        if ($rem.ExitCode -ne 0) {
            [void]$failReasons.Add("Remove script exit $($rem.ExitCode)")
        }
        # Regression: no uninstaller/installer window may remain
        $uiLeft = @(Get-WingetPatchingVisibleUninstallerWindows)
        if ($uiLeft.Count -gt 0) {
            $null = Stop-WingetPatchingStrayInstallerUi
            [void]$failReasons.Add("Uninstaller UI remained: $(($uiLeft | ForEach-Object { $_.MainWindowTitle }) -join '; ')")
        }

        foreach ($rid in $removalIds) {
            $v = Get-WingetPackageVersion -Id $rid -Scope machine
            $probe = Get-DefaultThirdPartyProbe -Id $rid
            $fp = Get-ThirdPartyAppFootprint -Id $rid -InstallPathHints $probe.InstallPathHints -DisplayNameMatch $probe.DisplayNameMatch
            [void]$Evidence.Add("After Remove: $rid winget=$v FullyAbsent=$($fp.FullyAbsent) paths=$($fp.PathsPresent -join ',')")
            # Firefox ESR may never have installed; treat "absent" as OK either way
            if ($v -or -not $fp.FullyAbsent) {
                if ($rid -eq 'Mozilla.Firefox.ESR' -and -not $v -and $fp.RegistryHits.Count -eq 0) {
                    [void]$Evidence.Add('Firefox ESR absent (OK)')
                }
                elseif ($v -or ($fp.PathsPresent.Count -gt 0) -or ($fp.RegistryHits.Count -gt 0)) {
                    [void]$failReasons.Add("$rid still present after Remove (winget=$v)")
                }
            }
        }

        $controlMid = Get-WingetPackageVersion -Id $controlId -Scope machine
        [void]$Evidence.Add("Control after Remove: $controlId=$controlMid")
        if (-not $controlMid) {
            [void]$failReasons.Add("Unlisted control $controlId was removed - Remove over-reached")
        }

        $exPath = (Test-InstallArtifacts).Paths.ExcludedAppsPath
        if (Test-Path -LiteralPath $exPath) {
            $exRaw = Get-Content -LiteralPath $exPath -Raw
            [void]$Evidence.Add("excluded_apps after Remove:`r`n$exRaw")
            foreach ($rid in @('Mozilla.Firefox', 'Adobe.Acrobat.Reader.64-bit', 'Notepad++.Notepad++', '7zip.7zip')) {
                if ($exRaw -notmatch [regex]::Escape($rid)) {
                    [void]$failReasons.Add("$rid missing from excluded_apps after Remove")
                }
            }
        }

        [void]$Evidence.Add('Run WAU - removal-list apps must not come back')
        $wait = Start-WauSystemTaskAndWait -TimeoutSeconds 2400
        [void]$Evidence.Add("WAU State=$($wait.State) LastTaskResult=$($wait.LastTaskResult)")
        # Brief wait for UserContext side effects
        Start-Sleep -Seconds 15

        foreach ($rid in $removalIds) {
            $v = Get-WingetPackageVersion -Id $rid -Scope machine
            [void]$Evidence.Add("After WAU: $rid=$v")
            if ($v) {
                [void]$failReasons.Add("$rid reappeared after WAU ($v)")
            }
        }
        $controlAfter = Get-WingetPackageVersion -Id $controlId -Scope machine
        [void]$Evidence.Add("Control after WAU: $controlId=$controlAfter")
        if (-not $controlAfter) {
            [void]$failReasons.Add("Unlisted control $controlId missing after WAU")
        }

        if ($failReasons.Count -gt 0) {
            return @{ Status = 'FAIL'; Notes = ($failReasons -join '; '); Evidence = ($Evidence -join "`r`n") }
        }
        return @{
            Status   = 'PASS'
            Notes    = "Removal list gone; WAU did not reinstall; control $controlId=$controlAfter untouched"
            Evidence = ($Evidence -join "`r`n")
        }
    }
}

# ---------------------------------------------------------------------------
# (m) Removal notify: toast to interactive user via WAU Notify (best-effort)
# ---------------------------------------------------------------------------
if (Should-RunScenario 'm-removal-notify') {
    $null = Invoke-Scenario -Collector $collector -Id 'm-removal-notify' -Name 'Removal user toast (WAU Notify / fallback)' -ContinueOnFail:$cont -Script {
        param($Evidence)
        . (Join-Path $PackageRoot 'Shared\WingetPatching.Notify.ps1')
        . (Join-Path $PackageRoot 'Shared\WingetPatching.Config.ps1')

        $cfgPath = Join-Path $PackageRoot 'config\config.json'
        $cfg = Read-WingetPatchingConfig -Path $cfgPath
        $settings = Get-WingetPatchingRemovalNotifySettings -Config $cfg -AppEntry @{
            id = 'Notepad++.Notepad++'; notify = $true
        } -AppDisplayName 'Notepad++' -AppId 'Notepad++.Notepad++'
        [void]$Evidence.Add("settings enabled=$($settings.Enabled) title=$($settings.Title) before=$($settings.MessageBefore)")
        if (-not $settings.Enabled) {
            return @{ Status = 'FAIL'; Notes = 'removalNotify should default enabled'; Evidence = ($Evidence -join "`r`n") }
        }
        # Title carries {AppName}; body is a short fixed English sentence (must not truncate in toast).
        if ($settings.Title -notmatch 'Notepad') {
            return @{ Status = 'FAIL'; Notes = ("title AppName expand failed: {0}" -f $settings.Title); Evidence = ($Evidence -join "`r`n") }
        }
        if ($settings.MessageBefore -notmatch '(?i)Being removed from your computer') {
            return @{ Status = 'FAIL'; Notes = ("body default unexpected: {0}" -f $settings.MessageBefore); Evidence = ($Evidence -join "`r`n") }
        }

        $session = Test-WingetPatchingInteractiveSession
        [void]$Evidence.Add("interactiveSession=$session user=$(Get-WingetPatchingActiveSessionUser)")

        # Capture desktop before/after toast
        $shotDir = Join-Path $ResultsDir 'notify-screenshots'
        New-Item -ItemType Directory -Path $shotDir -Force | Out-Null
        $before = Join-Path $shotDir 'm-notify-before.png'
        $after = Join-Path $shotDir 'm-notify-after.png'
        try {
            Add-Type -AssemblyName System.Windows.Forms
            Add-Type -AssemblyName System.Drawing
            $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
            $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
            $bmp.Save($before, [System.Drawing.Imaging.ImageFormat]::Png)
            $g.Dispose(); $bmp.Dispose()
            [void]$Evidence.Add("shot before=$before")
        }
        catch { [void]$Evidence.Add("screenshot before failed: $($_.Exception.Message)") }

        $n = Send-WingetPatchingRemovalNotify -Title $settings.Title -Message $settings.MessageBefore -MessageType 'warning' -TimeoutSeconds 8
        [void]$Evidence.Add("notify method=$($n.Method) ok=$($n.Ok) skipped=$($n.Skipped) detail=$($n.Detail)")

        Start-Sleep -Seconds 2
        try {
            $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
            $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
            $bmp.Save($after, [System.Drawing.Imaging.ImageFormat]::Png)
            $g.Dispose(); $bmp.Dispose()
            [void]$Evidence.Add("shot after=$after")
        }
        catch { [void]$Evidence.Add("screenshot after failed: $($_.Exception.Message)") }

        # Disable path must no-op without error
        $off = Get-WingetPatchingRemovalNotifySettings -Config @{ removalNotify = @{ enabled = $false } } -AppEntry @{ id = 'x' } -AppDisplayName 'X' -AppId 'x'
        if ($off.Enabled) {
            return @{ Status = 'FAIL'; Notes = 'enabled=false not honored'; Evidence = ($Evidence -join "`r`n") }
        }

        if ($session -and -not $n.Ok -and -not $n.Skipped) {
            return @{ Status = 'FAIL'; Notes = "toast failed with session present: $($n.Detail)"; Evidence = ($Evidence -join "`r`n") }
        }
        if (-not $session -and -not $n.Skipped) {
            return @{ Status = 'FAIL'; Notes = 'expected skip when no interactive session'; Evidence = ($Evidence -join "`r`n") }
        }
        return @{
            Status   = 'PASS'
            Notes    = "notify $($n.Method) ok=$($n.Ok) skipped=$($n.Skipped); screenshots under $shotDir"
            Evidence = ($Evidence -join "`r`n")
        }
    }
}

# ---------------------------------------------------------------------------
# (j) Bootstrap / RMM-style zip deploy
# ---------------------------------------------------------------------------
if (Should-RunScenario 'j-bootstrap') {
    if ($SkipBootstrap) {
        $null = Invoke-Scenario -Collector $collector -Id 'j-bootstrap' -Name 'Bootstrap zip deploy wrapper' -ContinueOnFail:$cont -Script {
            param($Evidence)
            [void]$Evidence.Add('Skipped by -SkipBootstrap')
            return @{ Status = 'SKIP'; Notes = 'SkipBootstrap'; Evidence = ($Evidence -join "`r`n") }
        }
    }
    else {
        $null = Invoke-Scenario -Collector $collector -Id 'j-bootstrap' -Name 'Bootstrap zip deploy wrapper' -ContinueOnFail:$cont -Script {
            param($Evidence)
            # Uninstall first so bootstrap does a fresh install
            $null = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Uninstall-WingetPatching.ps1' -ArgumentList @('-RemoveWau')
            Start-Sleep -Seconds 2

            $boot = Join-Path $PackageRoot 'scripts\Bootstrap-WingetPatchingDeploy.ps1'
            if (-not (Test-Path -LiteralPath $boot)) {
                return @{ Status = 'FAIL'; Notes = "Missing $boot"; Evidence = ($Evidence -join "`r`n") }
            }

            # Use a local zip of the package tree to mirror RMM artifact push without depending on remote HEAD
            $zipPath = Join-Path $env:TEMP 'winget-patching-test.zip'
            if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
            $stage = Join-Path $env:TEMP 'wp-bootstrap-stage'
            if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
            New-Item -ItemType Directory -Path (Join-Path $stage 'winget-patching') -Force | Out-Null
            # Copy package without huge junk
            robocopy $PackageRoot (Join-Path $stage 'winget-patching') /E /XD .git /NFL /NDL /NJH /NJS /nc /ns /np | Out-Null
            if (Test-Path -LiteralPath "$env:SystemRoot\System32\tar.exe") {
                Push-Location $stage
                & "$env:SystemRoot\System32\tar.exe" -a -cf $zipPath 'winget-patching'
                Pop-Location
            }
            else {
                Add-Type -AssemblyName System.IO.Compression.FileSystem
                [System.IO.Compression.ZipFile]::CreateFromDirectory($stage, $zipPath)
            }
            [void]$Evidence.Add("Created local package zip $zipPath size=$((Get-Item $zipPath).Length)")

            $work = Join-Path $env:TEMP 'wp-bootstrap-work'
            $argList = @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $boot,
                '-PackageZipUrl', $zipPath,
                '-WorkRoot', $work,
                '-SkipHashCheck'
            )
            $stdoutPath = Join-Path $env:TEMP 'wp-boot-out.txt'
            $stderrPath = Join-Path $env:TEMP 'wp-boot-err.txt'
            $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Wait -PassThru -NoNewWindow `
                -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
            $out = Get-Content -LiteralPath $stdoutPath -Raw -ErrorAction SilentlyContinue
            $err = Get-Content -LiteralPath $stderrPath -Raw -ErrorAction SilentlyContinue
            [void]$Evidence.Add("Bootstrap exit=$($p.ExitCode)")
            [void]$Evidence.Add($out)
            if ($err) { [void]$Evidence.Add("STDERR: $err") }

            $art = Test-InstallArtifacts
            [void]$Evidence.Add("Post-bootstrap AllOk=$($art.AllOk) IsSunday=$($art.SysTask.IsSunday)")
            if ($p.ExitCode -ne 0 -or -not $art.AllOk) {
                return @{ Status = 'FAIL'; Notes = "Bootstrap exit $($p.ExitCode) AllOk=$($art.AllOk)"; Evidence = ($Evidence -join "`r`n") }
            }
            return @{ Status = 'PASS'; Notes = 'Bootstrap zip extract + Install exit 0'; Evidence = ($Evidence -join "`r`n") }
        }
    }
}

$report = Write-TestReports -Collector $collector
Write-Host ""
Write-Host "Report JSON: $($report.JsonPath)"
Write-Host "Report MD:   $($report.MdPath)"
Write-Host "PASS=$($report.Pass) FAIL=$($report.Fail) SKIP=$($report.Skip)"

if (-not $report.AllPassed) {
    exit 1
}
exit 0

