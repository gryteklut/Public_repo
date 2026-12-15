#Requires -Version 5.1
<#
.SYNOPSIS
  Install/repair for Winget AutoUpdate deploy (WAU + local config).
.DESCRIPTION
  Downloads pinned WAU MSI (SHA256 verified), installs with documented MSI properties,
  hardens the Winget-AutoUpdate scheduled task from config.schedule (multi-day + frequency) + StartWhenAvailable,
  deploys config.json, Shared modules, and WAU mods.
  Run as SYSTEM via any endpoint management / RMM tool, GPO, or elevated script.
.NOTES
  PackageVersion: 1.0.0
  WAU: 2.12.0 (Romanitho/Winget-AutoUpdate)
  Exit codes: 0 success, 1 failure, 2 config invalid
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    # Default empty: $PSScriptRoot can be '' on Windows PowerShell 5.1 (-File), which breaks Join-Path.
    [string]$PackageRoot = '',

    # Optional remote sync (empty = do not register scheduled sync).
    [string]$ConfigUrl = '',
    [string]$RemovalListUrl = '',
    [string]$ConfigSha256 = '',
    [string]$RemovalListSha256 = '',
    [string]$SyncBaseUrl = ''
)

$ErrorActionPreference = 'Stop'
$script:ScriptVersion = '1.0.0'

# Capture invocation paths at script scope ($MyInvocation inside functions is the function call).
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
    if (-not [string]::IsNullOrWhiteSpace($script:CapturedScriptRoot)) {
        $scriptDir = $script:CapturedScriptRoot
    }
    elseif (-not [string]::IsNullOrWhiteSpace($script:InvocationPath)) {
        $scriptDir = Split-Path -Parent $script:InvocationPath
    }
    elseif (-not [string]::IsNullOrWhiteSpace($script:CommandPath)) {
        $scriptDir = Split-Path -Parent $script:CommandPath
    }
    else {
        $scriptDir = (Get-Location).Path
    }

    Add-Candidate $scriptDir
    if (-not [string]::IsNullOrWhiteSpace($scriptDir)) {
        Add-Candidate (Split-Path -Parent $scriptDir)
    }

    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $c 'version.json')) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }

    $tried = if ($candidates.Count -gt 0) { $candidates -join '; ' } else { '(none)' }
    throw "Could not locate package root (version.json not found). Tried: $tried. Pass -PackageRoot to the package folder that contains version.json."
}

function Write-WPFailure {
    param(
        [string]$Message,
        $ErrorRecord = $null
    )
    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add(('[{0}] [ERROR] {1}' -f ([DateTime]::UtcNow.ToString('o')), $Message))
    if ($ErrorRecord) {
        if ($ErrorRecord.InvocationInfo -and $ErrorRecord.InvocationInfo.PositionMessage) {
            [void]$lines.Add(('[{0}] [ERROR] Position: {1}' -f ([DateTime]::UtcNow.ToString('o')), ($ErrorRecord.InvocationInfo.PositionMessage -replace '\r?\n', ' | ')))
        }
        if ($ErrorRecord.ScriptStackTrace) {
            [void]$lines.Add(('[{0}] [ERROR] ScriptStackTrace: {1}' -f ([DateTime]::UtcNow.ToString('o')), ($ErrorRecord.ScriptStackTrace -replace '\r?\n', ' <- ')))
        }
    }

    foreach ($line in $lines) {
        Write-Output $line
    }

    try {
        if (Get-Command Get-WingetPatchingPathBag -ErrorAction SilentlyContinue) {
            $paths = Get-WingetPatchingPathBag
            if (-not (Test-Path -LiteralPath $paths.LogDirectory)) {
                New-Item -ItemType Directory -Path $paths.LogDirectory -Force | Out-Null
            }
            $logPath = Join-Path $paths.LogDirectory 'install.log'
            foreach ($line in $lines) {
                Add-Content -LiteralPath $logPath -Value $line
            }
        }
    }
    catch {
        Write-Verbose "install log write skipped during failure report: $($_.Exception.Message)"
    }
    Write-Error -Message $Message -ErrorAction Continue
}

try {
    $root = Resolve-WPBootstrapRoot -Hint $PackageRoot

    . (Join-Path $root 'Shared\WingetPatching.Paths.ps1')
    . (Join-Path $root 'Shared\WingetPatching.Config.ps1')

    function Write-WPLog {
        param([string]$Message, [string]$Level = 'INFO')
        $line = '[{0}] [{1}] {2}' -f ([DateTime]::UtcNow.ToString('o')), $Level, $Message
        Write-Output $line
        try {
            $paths = Get-WingetPatchingPathBag
            if (-not (Test-Path -LiteralPath $paths.LogDirectory)) {
                New-Item -ItemType Directory -Path $paths.LogDirectory -Force | Out-Null
            }
            Add-Content -LiteralPath (Join-Path $paths.LogDirectory 'install.log') -Value $line
        }
        catch {
            Write-Verbose "install log write skipped: $($_.Exception.Message)"
        }
    }

    function Get-PackageVersionInfo {
        $p = Join-Path $root 'version.json'
        return (Get-Content -LiteralPath $p -Raw | ConvertFrom-Json)
    }

    function Test-IsWindows {
        return ($env:OS -eq 'Windows_NT') -or ($PSVersionTable.PSEdition -eq 'Desktop') -or
        ($IsWindows -eq $true)
    }

    function Install-PinnedWau {
        [CmdletBinding(SupportsShouldProcess)]
        param($VersionInfo)

        $wau = $VersionInfo.wau
        $tempDir = Join-Path $env:TEMP 'Winget-Patching'
        $msiPath = Join-Path $tempDir 'WAU.msi'

        if (-not $PSCmdlet.ShouldProcess($wau.msiUrl, 'Download and install pinned WAU MSI')) {
            return
        }

        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null

        Write-WPLog "Downloading WAU $($wau.version) from $($wau.msiUrl)"
        Invoke-WebRequest -Uri $wau.msiUrl -OutFile $msiPath -UseBasicParsing

        $hash = (Get-FileHash -LiteralPath $msiPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $expected = ([string]$wau.msiSha256).ToLowerInvariant()
        if ($hash -ne $expected) {
            throw "WAU MSI SHA256 mismatch. Expected $expected, got $hash"
        }
        Write-WPLog "SHA256 OK: $hash"

        # MSI properties from upstream README:
        # USERCONTEXT, NOTIFICATIONLEVEL, DISABLEWAUAUTOUPDATE, UPDATESATLOGON,
        # UPDATESINTERVAL, UPDATESATTIME, UPDATESATTIMEDELAY
        # NOTE: UPDATESINTERVAL=Weekly does not select Sunday by itself; we harden the task after install.
        $msiArgs = @(
            '/i', "`"$msiPath`"",
            '/qn',
            'USERCONTEXT=1',
            'NOTIFICATIONLEVEL=Full',
            'DISABLEWAUAUTOUPDATE=1',
            'UPDATESATLOGON=1',
            'UPDATESINTERVAL=Weekly',
            'UPDATESATTIME=11:00:00',
            'UPDATESATTIMEDELAY=02:00:00'
        )
        Write-WPLog "msiexec $($msiArgs -join ' ')"
        $p = Start-Process -FilePath 'msiexec.exe' -ArgumentList $msiArgs -Wait -PassThru
        if ($p.ExitCode -notin @(0, 3010)) {
            throw "msiexec failed with exit code $($p.ExitCode)"
        }
        Write-WPLog "msiexec exit $($p.ExitCode)"
    }

    function Get-WingetPatchingScheduleIntent {
        <#
        .SYNOPSIS
          Read schedule from live config (string or string[] weekday; weekly/biweekly/monthly).
        #>
        $paths = Get-WingetPatchingPathBag
        $frequency = 'weekly'
        $monthlyWeek = 'Second'
        $weekdays = @([DayOfWeek]::Sunday)
        $localTime = '11:00:00'
        $randomDelayMax = '02:00:00'
        $atLogon = $true

        try {
            if (Test-Path -LiteralPath $paths.ConfigPath) {
                $cfg = Read-WingetPatchingConfig -Path $paths.ConfigPath
                if ($cfg.ContainsKey('schedule') -and $cfg.schedule) {
                    $s = ConvertTo-WingetPatchingHashtable $cfg.schedule
                    if ($s.ContainsKey('frequency') -and $s.frequency) {
                        $f = ([string]$s.frequency).ToLowerInvariant()
                        if ($f -in @('biweekly', 'fortnightly', 'every2weeks')) { $frequency = 'biweekly' }
                        elseif ($f -in @('monthly', 'month')) { $frequency = 'monthly' }
                        else { $frequency = 'weekly' }
                    }
                    if ($s.ContainsKey('monthlyWeek') -and $s.monthlyWeek) {
                        $mw = [string]$s.monthlyWeek
                        foreach ($opt in @('First', 'Second', 'Third', 'Fourth', 'Last')) {
                            if ($opt.Equals($mw, [StringComparison]::OrdinalIgnoreCase)) { $monthlyWeek = $opt; break }
                        }
                    }
                    if ($s.ContainsKey('weekday') -and $null -ne $s.weekday) {
                        $rawDays = @()
                        if ($s.weekday -is [System.Array]) { $rawDays = @($s.weekday) }
                        else { $rawDays = @(([string]$s.weekday) -split '[,;]') }
                        $parsed = New-Object System.Collections.Generic.List[DayOfWeek]
                        foreach ($d in $rawDays) {
                            $name = ([string]$d).Trim()
                            if ([string]::IsNullOrWhiteSpace($name)) { continue }
                            try { [void]$parsed.Add([Enum]::Parse([DayOfWeek], $name, $true)) } catch { }
                        }
                        if ($parsed.Count -gt 0) { $weekdays = @($parsed.ToArray()) }
                    }
                    if ($s.ContainsKey('localTime') -and $s.localTime) { $localTime = [string]$s.localTime }
                    if ($s.ContainsKey('randomDelayMax') -and $s.randomDelayMax) { $randomDelayMax = [string]$s.randomDelayMax }
                    if ($s.ContainsKey('atLogon')) { $atLogon = [bool]$s.atLogon }
                }
            }
        }
        catch {
            Write-WPLog "Schedule intent: using defaults ($($_.Exception.Message))" 'WARN'
        }

        return [pscustomobject]@{
            Frequency      = $frequency
            MonthlyWeek    = $monthlyWeek
            Weekdays       = $weekdays
            LocalTime      = $localTime
            RandomDelayMax = $randomDelayMax
            AtLogon        = $atLogon
        }
    }

    function Set-WauSundayTaskHardening {
        <#
        .SYNOPSIS
          Ensure \WAU\Winget-AutoUpdate calendar trigger matches config.schedule (multi-day + frequency).
          WAU MSI Weekly defaults to Monday; we re-register from live config.json.
          Do not call Set-ScheduledTask without -TaskPath '\WAU\' — that yields "The system cannot find the file specified."
        #>
        [CmdletBinding(SupportsShouldProcess)]
        param()

        $paths = Get-WingetPatchingPathBag
        $taskName = if ($paths.WauTaskName) { [string]$paths.WauTaskName } else { 'Winget-AutoUpdate' }
        $taskPath = if ($paths.WauTaskPath) { [string]$paths.WauTaskPath } else { '\WAU\' }
        if ($taskPath -notmatch '\\$') { $taskPath = $taskPath + '\' }
        if ($taskPath -notmatch '^\\') { $taskPath = '\' + $taskPath }

        $intent = Get-WingetPatchingScheduleIntent
        $dayNames = @($intent.Weekdays | ForEach-Object { $_.ToString() }) -join ','
        $taskFullName = "${taskPath}${taskName}"
        $summary = '{0} {1} at {2}' -f $intent.Frequency, $dayNames, $intent.LocalTime
        if (-not $PSCmdlet.ShouldProcess($taskFullName, "Harden schedule for $summary")) {
            return
        }

        try {
            Write-WPLog "Task hardening: looking up $taskFullName"

            $task = Get-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction SilentlyContinue
            if (-not $task) {
                # Fallback: name-only search (older hosts / odd path formatting)
                $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue |
                    Where-Object { $_.TaskPath -replace '\\', '' -eq ($taskPath -replace '\\', '') } |
                    Select-Object -First 1
            }
            if (-not $task) {
                Write-WPLog "Scheduled task $taskFullName not found after install" 'WARN'
                return
            }

            Write-WPLog "Task hardening: found task Path=$($task.TaskPath) State=$($task.State)"

            $wauDir = Resolve-WingetPatchingWauInstallDir -Preferred $paths.WauInstallDir
            $upgradeScript = Join-Path $wauDir 'winget-upgrade.ps1'
            if (-not (Test-Path -LiteralPath $upgradeScript)) {
                throw "WAU upgrade script not found at $upgradeScript (InstallLocation / Program Files / ProgramData)"
            }
            Write-WPLog "Task hardening: WAU install dir=$wauDir"

            # Fresh objects only — do not reuse $task.Settings or existing CIM triggers with Set-ScheduledTask.
            $keepLogon = [bool]$intent.AtLogon
            if (-not $keepLogon) {
                try {
                    foreach ($t in @($task.Triggers)) {
                        $cimName = $null
                        if ($t.PSObject.Properties['CimClass'] -and $t.CimClass) {
                            $cimName = [string]$t.CimClass.CimClassName
                        }
                        elseif ($t.PSObject.Properties['TriggerType']) {
                            $cimName = [string]$t.TriggerType
                        }
                        if ($cimName -match 'Logon') {
                            # Preserve existing logon trigger only when config atLogon is true; already false here
                            break
                        }
                    }
                }
                catch { }
            }

            $delay = New-TimeSpan -Hours 2
            try {
                if ($intent.RandomDelayMax -match '^(\d{1,2}):(\d{2}):(\d{2})$') {
                    $delay = New-TimeSpan -Hours ([int]$Matches[1]) -Minutes ([int]$Matches[2]) -Seconds ([int]$Matches[3])
                }
            }
            catch {
                $delay = New-TimeSpan -Hours 2
            }

            $at = Get-Date '11:00:00'
            try {
                if ($intent.LocalTime -match '^(\d{2}):(\d{2})(?::(\d{2}))?$') {
                    $at = Get-Date -Hour ([int]$Matches[1]) -Minute ([int]$Matches[2]) -Second $(if ($Matches[3]) { [int]$Matches[3] } else { 0 })
                }
            }
            catch {
                $at = Get-Date '11:00:00'
            }

            $triggers = New-Object System.Collections.Generic.List[object]
            $daysEnum = @($intent.Weekdays)

            if ($intent.Frequency -eq 'monthly') {
                $week = $intent.MonthlyWeek
                foreach ($day in $daysEnum) {
                    $monthly = New-ScheduledTaskTrigger -Monthly -DaysOfWeek $day -Weeks $week -At $at -RandomDelay $delay
                    $start = (Get-Date).Date.AddHours($at.Hour).AddMinutes($at.Minute).AddSeconds($at.Second)
                    $monthly.StartBoundary = $start.ToString('yyyy-MM-ddTHH:mm:ss')
                    [void]$triggers.Add($monthly)
                }
            }
            else {
                $weeksInterval = if ($intent.Frequency -eq 'biweekly') { 2 } else { 1 }
                $weekly = New-ScheduledTaskTrigger -Weekly -DaysOfWeek $daysEnum -At $at -RandomDelay $delay -WeeksInterval $weeksInterval
                # Force local StartBoundary on the next selected weekday
                $start = (Get-Date).Date
                $guard = 0
                while (($daysEnum -notcontains $start.DayOfWeek) -and $guard -lt 8) {
                    $start = $start.AddDays(1)
                    $guard++
                }
                $start = $start.AddHours($at.Hour).AddMinutes($at.Minute).AddSeconds($at.Second)
                $weekly.StartBoundary = $start.ToString('yyyy-MM-ddTHH:mm:ss')
                [void]$triggers.Add($weekly)
            }

            if ($keepLogon) {
                [void]$triggers.Add((New-ScheduledTaskTrigger -AtLogOn))
            }

            $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
                -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$upgradeScript`""
            $principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -RunLevel Highest
            $settings = New-ScheduledTaskSettingsSet -Compatibility Win8 -StartWhenAvailable `
                -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
                -ExecutionTimeLimit (New-TimeSpan -Hours 3)

            Write-WPLog "Task hardening: Register-ScheduledTask -TaskPath $taskPath -TaskName $taskName ($summary; logon=$keepLogon)"
            $inputObject = New-ScheduledTask -Action $action -Trigger $triggers.ToArray() -Principal $principal -Settings $settings
            Register-ScheduledTask -TaskName $taskName -TaskPath $taskPath -InputObject $inputObject -Force | Out-Null
            Write-WPLog "Hardened ${taskFullName}: $summary, StartWhenAvailable, RandomDelay<=$($intent.RandomDelayMax), keepLogon=$keepLogon"
        }
        catch {
            $detail = $_.Exception.Message
            Write-WPLog "Task hardening failed: $detail" 'ERROR'
            if ($_.InvocationInfo -and $_.InvocationInfo.PositionMessage) {
                Write-WPLog ("Task hardening position: " + ($_.InvocationInfo.PositionMessage -replace '\r?\n', ' | ')) 'ERROR'
            }
            if ($_.ScriptStackTrace) {
                Write-WPLog ("Task hardening stack: " + ($_.ScriptStackTrace -replace '\r?\n', ' <- ')) 'ERROR'
            }
            throw
        }
    }

    function Install-PolicyBundle {
        [CmdletBinding(SupportsShouldProcess)]
        param($VersionInfo)

        $paths = Get-WingetPatchingPathBag
        if (-not $PSCmdlet.ShouldProcess($paths.PolicyRoot, 'Deploy policy files and WAU mods')) {
            return
        }

        # Re-resolve WAU dir after MSI install (registry InstallLocation now present).
        $wauDir = Resolve-WingetPatchingWauInstallDir -Preferred $paths.WauInstallDir
        $modsDir = Join-Path $wauDir 'mods'
        $excludedPath = Join-Path $wauDir 'excluded_apps.txt'
        Write-WPLog "Policy deploy: WauInstallDir=$wauDir ModsDirectory=$modsDir ExcludedAppsPath=$excludedPath"

        New-Item -ItemType Directory -Path $paths.PolicyRoot -Force | Out-Null
        New-Item -ItemType Directory -Path $paths.LogDirectory -Force | Out-Null

        $sharedDest = Join-Path $paths.PolicyRoot 'Shared'
        New-Item -ItemType Directory -Path $sharedDest -Force | Out-Null
        Write-WPLog 'Policy deploy: copying Shared modules + version.json'
        Copy-Item -LiteralPath (Join-Path $root 'Shared\WingetPatching.Paths.ps1') -Destination $sharedDest -Force
        Copy-Item -LiteralPath (Join-Path $root 'Shared\WingetPatching.Config.ps1') -Destination $sharedDest -Force
        $silentSrc = Join-Path $root 'Shared\WingetPatching.SilentUninstall.ps1'
        if (Test-Path -LiteralPath $silentSrc) {
            Copy-Item -LiteralPath $silentSrc -Destination $sharedDest -Force
            Write-WPLog 'Policy deploy: copied WingetPatching.SilentUninstall.ps1'
        }
        $notifySrc = Join-Path $root 'Shared\WingetPatching.Notify.ps1'
        if (Test-Path -LiteralPath $notifySrc) {
            Copy-Item -LiteralPath $notifySrc -Destination $sharedDest -Force
            Write-WPLog 'Policy deploy: copied WingetPatching.Notify.ps1'
        }
        Copy-Item -LiteralPath (Join-Path $root 'version.json') -Destination $paths.PolicyRoot -Force

        $configSrc = Join-Path $root 'config\config.json'
        Write-WPLog "Policy deploy: copying config from $configSrc"
        Copy-Item -LiteralPath $configSrc -Destination $paths.ConfigPath -Force
        $removalSrc = Join-Path $root 'config\removal_list.json'
        if (Test-Path -LiteralPath $removalSrc) {
            Copy-Item -LiteralPath $removalSrc -Destination (Join-Path $paths.PolicyRoot 'removal_list.json') -Force
            Write-WPLog 'Policy deploy: copied removal_list.json'
        }

        $config = Read-WingetPatchingConfig -Path $paths.ConfigPath
        $validation = Test-WingetPatchingConfig -Config $config
        if (-not $validation.IsValid) {
            throw "Bundled config invalid: $($validation.Errors -join '; ')"
        }

        Write-WPLog "Policy deploy: writing excluded_apps.txt to $excludedPath"
        $null = Write-WingetPatchingExcludedAppsFile -Config $config -Path $excludedPath

        $modSrc1 = Join-Path $root 'mods\_WAU-mods.ps1'
        $modSrc2 = Join-Path $root 'mods\_WAU-mods-postsys.ps1'
        if (-not (Test-Path -LiteralPath $modSrc1)) { throw "Package mod missing: $modSrc1" }
        if (-not (Test-Path -LiteralPath $modSrc2)) { throw "Package mod missing: $modSrc2" }
        if (-not (Test-Path -LiteralPath $modsDir)) {
            Write-WPLog "Policy deploy: creating mods directory $modsDir"
            New-Item -ItemType Directory -Path $modsDir -Force | Out-Null
        }
        Write-WPLog "Policy deploy: copying mods into $modsDir"
        Copy-Item -LiteralPath $modSrc1 -Destination $modsDir -Force
        Copy-Item -LiteralPath $modSrc2 -Destination $modsDir -Force

        $status = Get-WingetPatchingStatusObject `
            -Config $config `
            -RunResult 'Success' `
            -Message 'Install/repair completed' `
            -PackageVersion ([string]$VersionInfo.packageVersion) `
            -WauVersion ([string]$VersionInfo.wau.version) `
            -ScriptVersion $script:ScriptVersion `
            -ConfigPath $paths.ConfigPath `
            -ExcludedAppsPath $excludedPath
        $null = Write-WingetPatchingStatusFile -Status $status -Path $paths.StatusPath
        Write-WPLog "Policy deployed to $($paths.PolicyRoot); excluded_apps at $excludedPath; mods at $modsDir"

        # Keep device-side sync + deploy helpers under PolicyRoot for scheduled sync.
        $scriptsDest = if ($paths.PSObject.Properties['ScriptsDirectory']) { $paths.ScriptsDirectory } else { Join-Path $paths.PolicyRoot 'scripts' }
        New-Item -ItemType Directory -Path $scriptsDest -Force | Out-Null
        foreach ($name in @(
                'Sync-WingetPatchingConfig.ps1',
                'Deploy-WingetPatchingConfig.ps1',
                'Remove-WingetPatchingApps.ps1'
            )) {
            $src = Join-Path $root "scripts\$name"
            if (Test-Path -LiteralPath $src) {
                Copy-Item -LiteralPath $src -Destination $scriptsDest -Force
                Write-WPLog "Policy deploy: copied $name to $scriptsDest"
            }
        }

        # Best-effort: apply removal list so install also uninstalls + excludes listed apps.
        $removeScript = Join-Path $root 'scripts\Remove-WingetPatchingApps.ps1'
        if ((Test-Path -LiteralPath $removeScript) -and (Test-Path -LiteralPath (Join-Path $paths.PolicyRoot 'removal_list.json'))) {
            Write-WPLog 'Policy deploy: running Remove-WingetPatchingApps.ps1 (removal list)'
            try {
                $rr = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $removeScript -PackageRoot $root 2>&1 | Out-String
                Write-WPLog ("Remove-WingetPatchingApps exit=$LASTEXITCODE :: " + ($rr.Trim() -replace '\r?\n', ' | '))
            }
            catch {
                Write-WPLog "Remove-WingetPatchingApps failed (non-fatal): $($_.Exception.Message)"
            }
        }
    }

    function Write-WingetPatchingSyncSetting {
        [CmdletBinding(SupportsShouldProcess)]
        param(
            [string]$ConfigUrl,
            [string]$RemovalListUrl,
            [string]$ConfigSha256,
            [string]$RemovalListSha256,
            [string]$SyncBaseUrl,
            [string]$Ring = ''
        )

        $paths = Get-WingetPatchingPathBag
        $syncPath = if ($paths.PSObject.Properties['SyncSettingsPath']) { $paths.SyncSettingsPath } else { Join-Path $paths.PolicyRoot 'sync.json' }

        if ([string]::IsNullOrWhiteSpace($ConfigUrl) -and [string]::IsNullOrWhiteSpace($SyncBaseUrl)) {
            if (Test-Path -LiteralPath $syncPath) {
                if ($PSCmdlet.ShouldProcess($syncPath, 'Clear sync settings (empty URL)')) {
                    $empty = @{
                        schemaVersion       = 1
                        ring                = $Ring
                        configUrl           = ''
                        removalListUrl      = ''
                        configSha256        = ''
                        removalListSha256   = ''
                        baseUrl             = ''
                    }
                    ($empty | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $syncPath -Encoding utf8
                    Write-WPLog "Cleared sync URL in $syncPath (scheduled sync becomes no-op)"
                }
            }
            return $false
        }

        if ([string]::IsNullOrWhiteSpace($ConfigUrl) -and -not [string]::IsNullOrWhiteSpace($SyncBaseUrl)) {
            $base = $SyncBaseUrl.TrimEnd('/')
            if ($Ring) {
                $ConfigUrl = "$base/$Ring/config.json"
                if ([string]::IsNullOrWhiteSpace($RemovalListUrl)) {
                    $RemovalListUrl = "$base/$Ring/removal_list.json"
                }
            }
            else {
                $ConfigUrl = "$base/config.json"
                if ([string]::IsNullOrWhiteSpace($RemovalListUrl)) {
                    $RemovalListUrl = "$base/removal_list.json"
                }
            }
        }

        $payload = @{
            schemaVersion     = 1
            ring              = $Ring
            configUrl         = $ConfigUrl
            removalListUrl    = $RemovalListUrl
            configSha256      = $ConfigSha256
            removalListSha256 = $RemovalListSha256
            baseUrl           = $SyncBaseUrl
        }
        if ($PSCmdlet.ShouldProcess($syncPath, 'Write sync.json')) {
            New-Item -ItemType Directory -Path $paths.PolicyRoot -Force | Out-Null
            ($payload | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath $syncPath -Encoding utf8
            Write-WPLog "Wrote sync settings configUrl=$ConfigUrl"
        }
        return $true
    }

    function Register-WingetPatchingSyncTask {
        [CmdletBinding(SupportsShouldProcess)]
        param([bool]$Enabled)

        $paths = Get-WingetPatchingPathBag
        $taskName = if ($paths.PSObject.Properties['SyncTaskName']) { [string]$paths.SyncTaskName } else { 'Sync-Config' }
        $taskPath = if ($paths.PSObject.Properties['SyncTaskPath']) { [string]$paths.SyncTaskPath } else { '\Winget-Patching\' }
        if ($taskPath -notmatch '\\$') { $taskPath = $taskPath + '\' }
        if ($taskPath -notmatch '^\\') { $taskPath = '\' + $taskPath }
        $full = "${taskPath}${taskName}"

        $scriptsDest = if ($paths.PSObject.Properties['ScriptsDirectory']) { $paths.ScriptsDirectory } else { Join-Path $paths.PolicyRoot 'scripts' }
        $syncScript = Join-Path $scriptsDest 'Sync-WingetPatchingConfig.ps1'
        if (-not (Test-Path -LiteralPath $syncScript)) {
            $syncScript = Join-Path $root 'scripts\Sync-WingetPatchingConfig.ps1'
        }

        if (-not $Enabled) {
            $existing = Get-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction SilentlyContinue
            if ($existing) {
                if ($PSCmdlet.ShouldProcess($full, 'Unregister sync task (no config URL)')) {
                    Unregister-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Confirm:$false -ErrorAction SilentlyContinue
                    Write-WPLog "Removed scheduled sync task $full (config URL empty)"
                }
            }
            else {
                Write-WPLog 'Sync task not registered (config URL empty)'
            }
            return
        }

        if (-not (Test-Path -LiteralPath $syncScript)) {
            throw "Sync script missing; cannot register task: $syncScript"
        }

        if (-not $PSCmdlet.ShouldProcess($full, 'Register sync task (logon + every 6 hours)')) {
            return
        }

        $arg = "-NoProfile -ExecutionPolicy Bypass -File `"$syncScript`" -PackageRoot `"$($paths.PolicyRoot)`""
        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
        $triggers = @(
            (New-ScheduledTaskTrigger -AtLogOn),
            (New-ScheduledTaskTrigger -Once -At (Get-Date).Date.AddMinutes(15) `
                -RepetitionInterval (New-TimeSpan -Hours 6) `
                -RepetitionDuration (New-TimeSpan -Days 3650))
        )
        $principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -RunLevel Highest
        $settings = New-ScheduledTaskSettingsSet -Compatibility Win8 -StartWhenAvailable `
            -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
            -ExecutionTimeLimit (New-TimeSpan -Hours 1)

        $inputObject = New-ScheduledTask -Action $action -Trigger $triggers -Principal $principal -Settings $settings
        Register-ScheduledTask -TaskName $taskName -TaskPath $taskPath -InputObject $inputObject -Force | Out-Null
        Write-WPLog "Registered sync task $full (SYSTEM, logon + every 6h) -> $syncScript"
    }

    Write-WPLog "Install-WingetPatching.ps1 v$script:ScriptVersion starting; packageRoot=$root"
    if (-not (Test-IsWindows)) {
        throw 'Install-WingetPatching.ps1 must run on Windows.'
    }

    Write-WPLog 'Step: read version.json'
    $ver = Get-PackageVersionInfo

    Write-WPLog 'Step: Install-PinnedWau'
    Install-PinnedWau -VersionInfo $ver

    Write-WPLog 'Step: Install-PolicyBundle'
    Install-PolicyBundle -VersionInfo $ver

    # After policy deploy so calendar trigger uses schedule.frequency / weekday[] from config.json
    Write-WPLog 'Step: Set-WauSundayTaskHardening'
    Set-WauSundayTaskHardening

    $ring = ''
    try {
        $liveCfg = Read-WingetPatchingConfig -Path (Get-WingetPatchingPathBag).ConfigPath
        if ($liveCfg.ContainsKey('ring') -and $liveCfg.ring) { $ring = [string]$liveCfg.ring }
    }
    catch {
        Write-WPLog "Could not read ring from live config: $($_.Exception.Message)" 'WARN'
    }

    Write-WPLog 'Step: Write-WingetPatchingSyncSetting / Register-WingetPatchingSyncTask'
    $syncEnabled = Write-WingetPatchingSyncSetting `
        -ConfigUrl $ConfigUrl `
        -RemovalListUrl $RemovalListUrl `
        -ConfigSha256 $ConfigSha256 `
        -RemovalListSha256 $RemovalListSha256 `
        -SyncBaseUrl $SyncBaseUrl `
        -Ring $ring
    Register-WingetPatchingSyncTask -Enabled:$syncEnabled

    Write-WPLog 'Install/repair succeeded'
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-WPFailure -Message $msg -ErrorRecord $_
    exit 1
}
