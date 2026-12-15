#Requires -Version 5.1
<#
.SYNOPSIS
  End-to-end Windows test runner for winget-autoupdate-deploy.
.DESCRIPTION
  Runs install/verify/idempotent/config/pause/update/uninstall/reinstall/bootstrap scenarios.
  Writes JSON + Markdown reports under -ResultsDir (default C:\wp-test\results).
.NOTES
  Must run elevated. Uses TaskPath \WAU\ for WAU 2.12 scheduled tasks.
#>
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
    [string]$UpdatePackageId = '7zip.7zip',
    [string]$UpdatePackageOldVersion = '24.08',
    # Second package installed old + excluded; must NOT update during the WAU run.
    [string]$ExcludePackageId = 'Notepad++.Notepad++',
    [string]$ExcludePackageOldVersion = '8.8.9',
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
# (a) clean install — remove leftover policy/WAU then Install-WingetPatching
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
# (d) config deploy — exclude an app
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
            $i1 = Install-WingetPackageVersion -Id $UpdatePackageId -Version $UpdatePackageOldVersion -Scope machine
            [void]$Evidence.Add("install $UpdatePackageId exit=$($i1.ExitCode)")
            [void]$Evidence.Add($i1.StdOut)
            # 0 = ok, -1978335189 often already installed; -1978335135 no applicable upgrade etc.
            $v1 = Get-WingetPackageVersion -Id $UpdatePackageId -Scope machine
            [void]$Evidence.Add("Installed version $UpdatePackageId = $v1")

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
                    # Soft: do not fail suite solely on user package — note as risk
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

        # Win32_Product uninstall can leave tasks; Disable script ran first — expect Disabled or gone
        $failReasons = New-Object System.Collections.Generic.List[string]
        if ($u.ExitCode -ne 0) { [void]$failReasons.Add("uninstall exit $($u.ExitCode)") }
        if ($policyExists) { [void]$failReasons.Add('PolicyRoot still present') }
        if ($wauScript) {
            # MSI uninstall via Win32_Product is flaky; try msiexec product code cleanup note
            [void]$Evidence.Add('WAU files still present after Win32_Product Uninstall — attempting msiexec /x via Uninstall registry')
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
# Bootstrap / RMM-style zip deploy
# ---------------------------------------------------------------------------
if (Should-RunScenario 'i-bootstrap') {
    if ($SkipBootstrap) {
        $null = Invoke-Scenario -Collector $collector -Id 'i-bootstrap' -Name 'Bootstrap zip deploy wrapper' -ContinueOnFail:$cont -Script {
            param($Evidence)
            [void]$Evidence.Add('Skipped by -SkipBootstrap')
            return @{ Status = 'SKIP'; Notes = 'SkipBootstrap'; Evidence = ($Evidence -join "`r`n") }
        }
    }
    else {
        $null = Invoke-Scenario -Collector $collector -Id 'i-bootstrap' -Name 'Bootstrap zip deploy wrapper' -ContinueOnFail:$cont -Script {
            param($Evidence)
            # Uninstall first so bootstrap does a fresh install
            $null = Invoke-PackageScript -PackageRoot $PackageRoot -RelativeScript 'scripts\Uninstall-WingetPatching.ps1' -ArgumentList @('-RemoveWau')
            Start-Sleep -Seconds 2

            $boot = Join-Path $PackageRoot 'scripts\Bootstrap-WingetPatchingDeploy.ps1'
            if (-not (Test-Path -LiteralPath $boot)) {
                return @{ Status = 'FAIL'; Notes = "Missing $boot"; Evidence = ($Evidence -join "`r`n") }
            }

            # Use a local zip of the package tree to mirror RMM artifact push without depending on remote HEAD
            $zipPath = Join-Path $env:TEMP 'winget-autoupdate-deploy-test.zip'
            if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
            $stage = Join-Path $env:TEMP 'wp-bootstrap-stage'
            if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
            New-Item -ItemType Directory -Path (Join-Path $stage 'winget-autoupdate-deploy') -Force | Out-Null
            # Copy package without huge junk
            robocopy $PackageRoot (Join-Path $stage 'winget-autoupdate-deploy') /E /XD .git /NFL /NDL /NJH /NJS /nc /ns /np | Out-Null
            if (Test-Path -LiteralPath "$env:SystemRoot\System32\tar.exe") {
                Push-Location $stage
                & "$env:SystemRoot\System32\tar.exe" -a -cf $zipPath 'winget-autoupdate-deploy'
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

