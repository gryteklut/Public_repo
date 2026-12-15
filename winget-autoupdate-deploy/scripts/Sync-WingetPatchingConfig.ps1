#Requires -Version 5.1
<#
.SYNOPSIS
  Fetch remote config.json + removal_list.json, verify optional SHA256, deploy only when changed.
.DESCRIPTION
  Reads sync settings from ProgramData\Winget-Patching\sync.json (written by Install when a
  config URL is set). Empty configUrl = no-op (exit 0). When content changes, calls
  Deploy-WingetPatchingConfig.ps1 and optionally Remove-WingetPatchingApps.ps1.
.NOTES
  Exit 0 success / nothing to do, 1 failure, 2 invalid config
#>
[CmdletBinding()]
param(
    [string]$PackageRoot = '',
    [string]$SyncSettingsPath = ''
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
        # PolicyRoot\scripts -> PolicyRoot (has Shared after install)
        Add-Candidate (Split-Path -Parent $scriptDir)
    }

    # Prefer a tree that has version.json (package) OR Shared\WingetPatching.Config.ps1 (policy copy).
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $c 'version.json')) {
            return (Resolve-Path -LiteralPath $c).Path
        }
        if (Test-Path -LiteralPath (Join-Path $c 'Shared\WingetPatching.Config.ps1')) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }

    $programData = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    $policy = Join-Path $programData 'Winget-Patching'
    if (Test-Path -LiteralPath (Join-Path $policy 'Shared\WingetPatching.Config.ps1')) {
        return $policy
    }

    $tried = if ($candidates.Count -gt 0) { $candidates -join '; ' } else { '(none)' }
    throw "Could not locate package/policy root. Tried: $tried"
}

function Write-SyncLog {
    param([string]$Message, [string]$Level = 'INFO', [string]$LogPath = '')
    $line = '[{0}] [{1}] {2}' -f ([DateTime]::UtcNow.ToString('o')), $Level, $Message
    Write-Output $line
    if ($LogPath) {
        try { Add-Content -LiteralPath $LogPath -Value $line } catch {
            Write-Verbose "sync log write skipped: $($_.Exception.Message)"
        }
    }
}

function Get-RemoteOrLocalFile {
    param(
        [Parameter(Mandatory)]
        [string]$Source,
        [Parameter(Mandatory)]
        [string]$Destination
    )
    $dir = Split-Path -Parent $Destination
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    if (Test-Path -LiteralPath $Source) {
        Copy-Item -LiteralPath $Source -Destination $Destination -Force
        return
    }
    Invoke-WebRequest -Uri $Source -OutFile $Destination -UseBasicParsing
}

function Test-OptionalSha256 {
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [string]$Expected = ''
    )
    if ([string]::IsNullOrWhiteSpace($Expected)) { return $true }
    $hash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    $want = $Expected.Trim().ToLowerInvariant()
    if ($hash -ne $want) {
        throw "SHA256 mismatch for $Path. Expected $want, got $hash"
    }
    return $true
}

function Get-FileSha256OrEmpty {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

try {
    $root = Resolve-WPBootstrapRoot -Hint $PackageRoot

    $pathsModule = Join-Path $root 'Shared\WingetPatching.Paths.ps1'
    $configModule = Join-Path $root 'Shared\WingetPatching.Config.ps1'
    if (-not (Test-Path -LiteralPath $pathsModule)) {
        throw "Missing Shared module: $pathsModule"
    }
    . $pathsModule
    . $configModule

    $paths = Get-WingetPatchingPathBag
    New-Item -ItemType Directory -Path $paths.LogDirectory -Force | Out-Null
    $logPath = Join-Path $paths.LogDirectory 'sync.log'

    if (-not $SyncSettingsPath) {
        $SyncSettingsPath = $paths.SyncSettingsPath
    }

    if (-not (Test-Path -LiteralPath $SyncSettingsPath)) {
        Write-SyncLog "No sync settings at $SyncSettingsPath - nothing to do" 'INFO' $logPath
        exit 0
    }

    $syncRaw = Get-Content -LiteralPath $SyncSettingsPath -Raw -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($syncRaw)) {
        Write-SyncLog 'sync.json is empty - nothing to do' 'INFO' $logPath
        exit 0
    }

    $sync = $syncRaw | ConvertFrom-Json -ErrorAction Stop
    $configUrl = [string]$sync.configUrl
    $removalUrl = [string]$sync.removalListUrl
    $configSha = if ($sync.PSObject.Properties['configSha256']) { [string]$sync.configSha256 } else { '' }
    $removalSha = if ($sync.PSObject.Properties['removalListSha256']) { [string]$sync.removalListSha256 } else { '' }

    if ([string]::IsNullOrWhiteSpace($configUrl)) {
        Write-SyncLog 'configUrl is empty - sync disabled' 'INFO' $logPath
        exit 0
    }

    if ([string]::IsNullOrWhiteSpace($removalUrl) -and $sync.PSObject.Properties['baseUrl'] -and $sync.baseUrl) {
        $base = ([string]$sync.baseUrl).TrimEnd('/')
        $ring = if ($sync.PSObject.Properties['ring'] -and $sync.ring) { [string]$sync.ring } else { '' }
        if ($ring) {
            $removalUrl = "$base/$ring/removal_list.json"
        }
        else {
            $removalUrl = "$base/removal_list.json"
        }
    }

    $work = Join-Path $paths.LogDirectory ('sync-work-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    try {
        $newConfig = Join-Path $work 'config.json'
        $newRemoval = Join-Path $work 'removal_list.json'

        Write-SyncLog "Fetching config from $configUrl" 'INFO' $logPath
        Get-RemoteOrLocalFile -Source $configUrl -Destination $newConfig
        $null = Test-OptionalSha256 -Path $newConfig -Expected $configSha

        $cfg = Read-WingetPatchingConfig -Path $newConfig
        $validation = Test-WingetPatchingConfig -Config $cfg
        if (-not $validation.IsValid) {
            Write-SyncLog ("CONFIG_INVALID: " + ($validation.Errors -join '; ')) 'ERROR' $logPath
            exit 2
        }

        $haveRemoval = $false
        if (-not [string]::IsNullOrWhiteSpace($removalUrl)) {
            try {
                Write-SyncLog "Fetching removal list from $removalUrl" 'INFO' $logPath
                Get-RemoteOrLocalFile -Source $removalUrl -Destination $newRemoval
                $null = Test-OptionalSha256 -Path $newRemoval -Expected $removalSha
                $null = Get-Content -LiteralPath $newRemoval -Raw | ConvertFrom-Json -ErrorAction Stop
                $haveRemoval = $true
            }
            catch {
                Write-SyncLog "removal_list fetch/validate skipped: $($_.Exception.Message)" 'WARN' $logPath
                $haveRemoval = $false
            }
        }

        $oldConfigHash = Get-FileSha256OrEmpty -Path $paths.ConfigPath
        $newConfigHash = Get-FileSha256OrEmpty -Path $newConfig
        $oldRemovalPath = if ($paths.PSObject.Properties['RemovalListPath']) { $paths.RemovalListPath } else { Join-Path $paths.PolicyRoot 'removal_list.json' }
        $oldRemovalHash = Get-FileSha256OrEmpty -Path $oldRemovalPath
        $newRemovalHash = if ($haveRemoval) { Get-FileSha256OrEmpty -Path $newRemoval } else { $oldRemovalHash }

        $configChanged = ($oldConfigHash -ne $newConfigHash)
        $removalChanged = $haveRemoval -and ($oldRemovalHash -ne $newRemovalHash)

        if (-not $configChanged -and -not $removalChanged) {
            Write-SyncLog 'Remote config unchanged - no deploy' 'INFO' $logPath
            exit 0
        }

        Write-SyncLog "Change detected configChanged=$configChanged removalChanged=$removalChanged - deploying" 'INFO' $logPath

        # Stage into a mini package layout so Deploy can copy Shared + removal from PackageRoot/config.
        $stage = Join-Path $work 'package'
        $stageConfigDir = Join-Path $stage 'config'
        $stageShared = Join-Path $stage 'Shared'
        $stageScripts = Join-Path $stage 'scripts'
        New-Item -ItemType Directory -Path $stageConfigDir -Force | Out-Null
        New-Item -ItemType Directory -Path $stageShared -Force | Out-Null
        New-Item -ItemType Directory -Path $stageScripts -Force | Out-Null
        Copy-Item -LiteralPath $newConfig -Destination (Join-Path $stageConfigDir 'config.json') -Force
        if ($haveRemoval) {
            Copy-Item -LiteralPath $newRemoval -Destination (Join-Path $stageConfigDir 'removal_list.json') -Force
        }
        Copy-Item -LiteralPath $pathsModule -Destination $stageShared -Force
        Copy-Item -LiteralPath $configModule -Destination $stageShared -Force
        # version.json marker for Resolve-WPBootstrapRoot
        if (Test-Path -LiteralPath (Join-Path $root 'version.json')) {
            Copy-Item -LiteralPath (Join-Path $root 'version.json') -Destination $stage -Force
        }
        else {
            (@{ packageVersion = 'sync-stage' } | ConvertTo-Json -Compress) | Set-Content -LiteralPath (Join-Path $stage 'version.json') -Encoding utf8
        }

        $deployScript = Join-Path $root 'scripts\Deploy-WingetPatchingConfig.ps1'
        if (-not (Test-Path -LiteralPath $deployScript)) {
            $deployScript = Join-Path $paths.ScriptsDirectory 'Deploy-WingetPatchingConfig.ps1'
        }
        if (-not (Test-Path -LiteralPath $deployScript)) {
            # Inline deploy: copy config + removal and run prep
            New-Item -ItemType Directory -Path $paths.PolicyRoot -Force | Out-Null
            Copy-Item -LiteralPath $newConfig -Destination $paths.ConfigPath -Force
            if ($haveRemoval) {
                Copy-Item -LiteralPath $newRemoval -Destination $oldRemovalPath -Force
            }
            $prep = Invoke-WingetPatchingConfigPrep -ConfigPath $paths.ConfigPath -ExcludedAppsPath $paths.ExcludedAppsPath
            if (-not $prep.Ok) {
                Write-SyncLog "CONFIG_INVALID after copy: $($prep.Message)" 'ERROR' $logPath
                exit 2
            }
            Write-SyncLog "Inline deploy OK configVersion=$($prep.Config.configVersion)" 'INFO' $logPath
        }
        else {
            Copy-Item -LiteralPath $deployScript -Destination $stageScripts -Force
            $p = Start-Process -FilePath 'powershell.exe' -ArgumentList @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass',
                '-File', (Join-Path $stageScripts 'Deploy-WingetPatchingConfig.ps1'),
                '-PackageRoot', $stage,
                '-ConfigSource', (Join-Path $stageConfigDir 'config.json')
            ) -Wait -PassThru -NoNewWindow
            if ($p.ExitCode -eq 2) {
                Write-SyncLog 'Deploy reported invalid config' 'ERROR' $logPath
                exit 2
            }
            if ($p.ExitCode -notin @(0, $null)) {
                throw "Deploy-WingetPatchingConfig.ps1 exit $($p.ExitCode)"
            }
            Write-SyncLog "Deploy OK exit=$($p.ExitCode)" 'INFO' $logPath
        }

        if ($haveRemoval -or $removalChanged) {
            $removeScript = Join-Path $root 'scripts\Remove-WingetPatchingApps.ps1'
            if (-not (Test-Path -LiteralPath $removeScript)) {
                $removeScript = Join-Path $paths.ScriptsDirectory 'Remove-WingetPatchingApps.ps1'
            }
            if (Test-Path -LiteralPath $removeScript) {
                Write-SyncLog 'Running Remove-WingetPatchingApps.ps1 after config change' 'INFO' $logPath
                $rp = Start-Process -FilePath 'powershell.exe' -ArgumentList @(
                    '-NoProfile', '-ExecutionPolicy', 'Bypass',
                    '-File', $removeScript,
                    '-PackageRoot', $root,
                    '-RemovalListPath', $oldRemovalPath
                ) -Wait -PassThru -NoNewWindow
                Write-SyncLog "Remove-WingetPatchingApps exit=$($rp.ExitCode)" 'INFO' $logPath
            }
            else {
                Write-SyncLog 'Remove-WingetPatchingApps.ps1 not found - skipped' 'WARN' $logPath
            }
        }

        Write-SyncLog 'Sync completed' 'INFO' $logPath
        exit 0
    }
    finally {
        if (Test-Path -LiteralPath $work) {
            try { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue } catch {
                Write-Verbose "sync work cleanup skipped: $($_.Exception.Message)"
            }
        }
    }
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Output ("[{0}] [ERROR] {1}" -f ([DateTime]::UtcNow.ToString('o')), $msg)
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
