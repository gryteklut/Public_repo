#Requires -Version 5.1
<#
.SYNOPSIS
  Install/repair for Winget AutoUpdate deploy (WAU + local config).
.DESCRIPTION
  Downloads pinned WAU MSI (SHA256 verified), installs with documented MSI properties,
  hardens the Winget-AutoUpdate scheduled task for Sunday 11:00 local + StartWhenAvailable,
  deploys config.json, Shared modules, and WAU mods.
  Run as SYSTEM via any endpoint management / RMM tool, GPO, or elevated script.
.NOTES
  PackageVersion: 1.0.0
  WAU: 2.12.0 (Romanitho/Winget-AutoUpdate)
  Exit codes: 0 success, 1 failure, 2 config invalid
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$PackageRoot = $PSScriptRoot
)

$ErrorActionPreference = 'Stop'
$script:ScriptVersion = '1.0.0'

# When script lives in scripts/, package root is parent
if (Test-Path -LiteralPath (Join-Path $PackageRoot 'version.json')) {
    $root = $PackageRoot
}
elseif (Test-Path -LiteralPath (Join-Path $PackageRoot '..\version.json')) {
    $root = (Resolve-Path (Join-Path $PackageRoot '..')).Path
}
else {
    $root = $PackageRoot
}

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

function Set-WauSundayTaskHardening {
    <#
    .SYNOPSIS
      Ensure Winget-AutoUpdate runs Weekly on Sunday at 11:00 local with StartWhenAvailable and up to 2h random delay.
      WAU MSI Weekly interval does not document a weekday selector — task trigger is adjusted here.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    $taskName = 'Winget-AutoUpdate'
    if (-not $PSCmdlet.ShouldProcess($taskName, 'Harden schedule for Sunday 11:00 local')) {
        return
    }

    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if (-not $task) {
        Write-WPLog "Scheduled task $taskName not found after install" 'WARN'
        return
    }

    # Local-time Sunday 11:00 (no Z / synchronize across time zones)
    $start = (Get-Date).Date
    while ($start.DayOfWeek -ne [DayOfWeek]::Sunday) { $start = $start.AddDays(1) }
    $start = $start.AddHours(11)
    $boundary = $start.ToString('yyyy-MM-ddTHH:mm:ss')

    $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At 11:00am
    # Force local StartBoundary (New-ScheduledTaskTrigger may emit Z)
    $trigger.StartBoundary = $boundary
    if ($trigger.PSObject.Properties['RandomDelay']) {
        $trigger.RandomDelay = 'PT2H'
    }

    $settings = $task.Settings
    $settings.StartWhenAvailable = $true
    $settings.DisallowStartIfOnBatteries = $false
    $settings.StopIfGoingOnBatteries = $false

    # Preserve logon trigger if present; replace calendar triggers with Sunday weekly
    $logonTriggers = @($task.Triggers | Where-Object { $_.CimClass.CimClassName -match 'Logon' })
    $newTriggers = @($trigger) + $logonTriggers

    Set-ScheduledTask -TaskName $taskName -Trigger $newTriggers -Settings $settings | Out-Null
    Write-WPLog 'Hardened Winget-AutoUpdate task: Sunday 11:00 local, StartWhenAvailable, RandomDelay<=2h, keep logon trigger(s)'
}

function Install-PolicyBundle {
    [CmdletBinding(SupportsShouldProcess)]
    param($VersionInfo)

    $paths = Get-WingetPatchingPathBag
    if (-not $PSCmdlet.ShouldProcess($paths.PolicyRoot, 'Deploy policy files and WAU mods')) {
        return
    }

    New-Item -ItemType Directory -Path $paths.PolicyRoot -Force | Out-Null
    New-Item -ItemType Directory -Path $paths.LogDirectory -Force | Out-Null

    $sharedDest = Join-Path $paths.PolicyRoot 'Shared'
    New-Item -ItemType Directory -Path $sharedDest -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $root 'Shared\WingetPatching.Paths.ps1') -Destination $sharedDest -Force
    Copy-Item -LiteralPath (Join-Path $root 'Shared\WingetPatching.Config.ps1') -Destination $sharedDest -Force
    Copy-Item -LiteralPath (Join-Path $root 'version.json') -Destination $paths.PolicyRoot -Force

    $configSrc = Join-Path $root 'config\config.json'
    Copy-Item -LiteralPath $configSrc -Destination $paths.ConfigPath -Force

    $config = Read-WingetPatchingConfig -Path $paths.ConfigPath
    $validation = Test-WingetPatchingConfig -Config $config
    if (-not $validation.IsValid) {
        throw "Bundled config invalid: $($validation.Errors -join '; ')"
    }

    $null = Write-WingetPatchingExcludedAppsFile -Config $config -Path $paths.ExcludedAppsPath

    # Deploy mods into WAU mods folder
    if (-not (Test-Path -LiteralPath $paths.ModsDirectory)) {
        New-Item -ItemType Directory -Path $paths.ModsDirectory -Force | Out-Null
    }
    Copy-Item -LiteralPath (Join-Path $root 'mods\_WAU-mods.ps1') -Destination $paths.ModsDirectory -Force
    Copy-Item -LiteralPath (Join-Path $root 'mods\_WAU-mods-postsys.ps1') -Destination $paths.ModsDirectory -Force

    $status = Get-WingetPatchingStatusObject `
        -Config $config `
        -RunResult 'Success' `
        -Message 'Install/repair completed' `
        -PackageVersion ([string]$VersionInfo.packageVersion) `
        -WauVersion ([string]$VersionInfo.wau.version) `
        -ScriptVersion $script:ScriptVersion `
        -ConfigPath $paths.ConfigPath `
        -ExcludedAppsPath $paths.ExcludedAppsPath
    $null = Write-WingetPatchingStatusFile -Status $status -Path $paths.StatusPath
    Write-WPLog "Policy deployed to $($paths.PolicyRoot); excluded_apps at $($paths.ExcludedAppsPath)"
}

try {
    Write-WPLog "Install-WingetPatching.ps1 v$script:ScriptVersion starting"
    if (-not (Test-IsWindows)) {
        throw 'Install-WingetPatching.ps1 must run on Windows.'
    }

    $ver = Get-PackageVersionInfo
    Install-PinnedWau -VersionInfo $ver
    Set-WauSundayTaskHardening
    Install-PolicyBundle -VersionInfo $ver
    Write-WPLog 'Install/repair succeeded'
    exit 0
}
catch {
    Write-WPLog $_.Exception.Message 'ERROR'
    Write-Error $_
    exit 1
}
