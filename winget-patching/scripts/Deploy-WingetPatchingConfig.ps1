#Requires -Version 5.1
<#
.SYNOPSIS
  Redeploy config.json only (generate excluded_apps.txt). Use for policy updates and paused:true without reinstalling WAU.
.NOTES
  Exit 0 success, 1 failure, 2 invalid config
#>
[CmdletBinding()]
param(
    # Default empty: $PSScriptRoot can be '' on Windows PowerShell 5.1 (-File), which breaks Join-Path.
    [string]$PackageRoot = '',
    [string]$ConfigSource,
    [string]$RemovalListSource = ''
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
    }

    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $c 'version.json')) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }

    $tried = if ($candidates.Count -gt 0) { $candidates -join '; ' } else { '(none)' }
    throw "Could not locate package root (version.json not found). Tried: $tried. Pass -PackageRoot to the package folder that contains version.json."
}

try {
    $root = Resolve-WPBootstrapRoot -Hint $PackageRoot

    . (Join-Path $root 'Shared\WingetPatching.Paths.ps1')
    . (Join-Path $root 'Shared\WingetPatching.Config.ps1')

    if (-not $ConfigSource) {
        $ConfigSource = Join-Path $root 'config\config.json'
    }

    $paths = Get-WingetPatchingPathBag

    if (-not (Test-Path -LiteralPath $ConfigSource)) {
        throw "Config source not found: $ConfigSource"
    }
    New-Item -ItemType Directory -Path $paths.PolicyRoot -Force | Out-Null
    Copy-Item -LiteralPath $ConfigSource -Destination $paths.ConfigPath -Force

    # Keep Shared modules in sync if present in package
    $sharedSrc = Join-Path $root 'Shared'
    if (Test-Path -LiteralPath $sharedSrc) {
        $sharedDest = Join-Path $paths.PolicyRoot 'Shared'
        New-Item -ItemType Directory -Path $sharedDest -Force | Out-Null
        Copy-Item -Path (Join-Path $sharedSrc '*') -Destination $sharedDest -Force
    }

    $removalSrc = $RemovalListSource
    if ([string]::IsNullOrWhiteSpace($removalSrc)) {
        $removalSrc = Join-Path $root 'config\removal_list.json'
    }
    if (Test-Path -LiteralPath $removalSrc) {
        Copy-Item -LiteralPath $removalSrc -Destination (Join-Path $paths.PolicyRoot 'removal_list.json') -Force
    }
    # If ConfigSource omitted package removeApps, merge ids from removal_list.json into live config excludes via prep.
    if (Test-Path -LiteralPath (Join-Path $paths.PolicyRoot 'removal_list.json')) {
        try {
            $rl = Get-Content -LiteralPath (Join-Path $paths.PolicyRoot 'removal_list.json') -Raw | ConvertFrom-Json
            $rid = @()
            foreach ($a in @($rl.apps)) { if ($a.id) { $rid += [string]$a.id } }
            if ($rid.Count -gt 0) {
                $live = Read-WingetPatchingConfig -Path $paths.ConfigPath
                if (-not $live.ContainsKey('removeApps') -or -not $live.removeApps -or @($live.removeApps).Count -eq 0) {
                    $live.removeApps = $rid
                    # Persist ids into config object used by prep below by rewriting ConfigPath removeApps via merge only in memory for prep
                    # Re-read after optional write skipped — prep reads ConfigPath; ensure removeApps present:
                    $null = Write-WingetPatchingConfigFile -Config $live -Path $paths.ConfigPath -RemoveAppsOverride $rid
                }
            }
        }
        catch {
            Write-Output "removal_list merge skipped: $($_.Exception.Message)"
        }
    }

    $prep = Invoke-WingetPatchingConfigPrep -ConfigPath $paths.ConfigPath -ExcludedAppsPath $paths.ExcludedAppsPath
    if (-not $prep.Ok) {
        Write-Output "CONFIG_INVALID: $($prep.Message)"
        exit 2
    }

    $status = Get-WingetPatchingStatusObject `
        -Config $prep.Config `
        -RunResult $(if ($prep.Paused) { 'Paused' } else { 'Success' }) `
        -Message 'Config redeployed' `
        -ConfigPath $paths.ConfigPath `
        -ExcludedAppsPath $paths.ExcludedAppsPath
    $null = Write-WingetPatchingStatusFile -Status $status -Path $paths.StatusPath

    Write-Output "OK configVersion=$($prep.Config.configVersion) paused=$($prep.Paused) excludedPath=$($paths.ExcludedAppsPath)"
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Output ("[{0}] [ERROR] {1}" -f ([DateTime]::UtcNow.ToString('o')), $msg)
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
