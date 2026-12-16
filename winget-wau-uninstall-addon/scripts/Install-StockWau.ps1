#Requires -Version 5.1
<#
.SYNOPSIS
  Install official Winget-AutoUpdate (WAU) from the upstream MSI, then apply addon files.
.DESCRIPTION
  Downloads the official WAU.msi pinned in version.json (SHA256), stages excluded_apps.txt / included_apps.txt
  next to the MSI (upstream install copies them), runs msiexec with documented properties
  (including DISABLEWAUAUTOUPDATE=0 so WAU self-update stays on), then writes lists, pin mods,
  and optional weekday adjustment. Does not modify WAU scripts.
  Run as SYSTEM / elevated.
.NOTES
  Exit codes: 0 success, 1 failure, 2 config invalid
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$PackageRoot = '',
    [switch]$SkipWauInstall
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

function Write-InstallLog {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '[{0}] [{1}] {2}' -f ([DateTime]::UtcNow.ToString('o')), $Level, $Message
    Write-Output $line
}

try {
    $bootstrapRoot = $PackageRoot
    if ([string]::IsNullOrWhiteSpace($bootstrapRoot)) {
        $hint = $script:CapturedScriptRoot
        if (-not $hint -and $script:InvocationPath) { $hint = Split-Path -Parent $script:InvocationPath }
        if ($hint) { $bootstrapRoot = Split-Path -Parent $hint }
    }

    . (Join-Path (Join-Path $bootstrapRoot 'Shared') 'WauUninstallAddon.Paths.ps1')
    . (Join-Path (Join-Path $bootstrapRoot 'Shared') 'WauUninstallAddon.Config.ps1')

    $root = Resolve-WauUninstallAddonPackageRoot -PackageRoot $PackageRoot -ScriptRoot $script:CapturedScriptRoot -InvocationPath $script:InvocationPath -CommandPath $script:CommandPath
    $configPath = Join-Path $root 'config\config.json'
    $config = Read-WauUninstallAddonConfig -Path $configPath
    $validation = Test-WauUninstallAddonConfig -Config $config
    if (-not $validation.IsValid) {
        Write-InstallLog ("Config invalid: " + ($validation.Errors -join '; ')) 'ERROR'
        exit 2
    }

    $removal = $null
    $removalPath = Join-Path $root 'config\removal_list.json'
    if (Test-Path -LiteralPath $removalPath) {
        $removal = Read-WauUninstallAddonJsonFile -Path $removalPath
        $rv = Test-WauUninstallAddonRemovalList -RemovalList $removal
        if (-not $rv.IsValid) {
            Write-InstallLog ("removal_list invalid: " + ($rv.Errors -join '; ')) 'ERROR'
            exit 2
        }
    }

    if (-not $SkipWauInstall) {
        $ver = Get-Content -LiteralPath (Join-Path $root 'version.json') -Raw | ConvertFrom-Json
        $wau = $ver.wau
        $stageDir = Join-Path $env:TEMP 'WauUninstallAddon-Msi'
        New-Item -ItemType Directory -Path $stageDir -Force | Out-Null
        $msiPath = Join-Path $stageDir 'WAU.msi'

        if ($PSCmdlet.ShouldProcess($wau.msiUrl, 'Download official WAU MSI')) {
            Write-InstallLog "Downloading WAU $($wau.version) from $($wau.msiUrl)"
            Invoke-WebRequest -Uri $wau.msiUrl -OutFile $msiPath -UseBasicParsing
            $hash = (Get-FileHash -LiteralPath $msiPath -Algorithm SHA256).Hash.ToLowerInvariant()
            $expected = ([string]$wau.msiSha256).ToLowerInvariant()
            if ($hash -ne $expected) {
                throw "WAU MSI SHA256 mismatch. Expected $expected, got $hash"
            }
            Write-InstallLog "SHA256 OK: $hash"
        }

        $excluded = @(Get-WauUninstallAddonExcludedIds -Config $config)
        $included = @(Get-WauUninstallAddonIncludedIds -Config $config)
        $null = Write-WauUninstallAddonListFile -Path (Join-Path $stageDir 'excluded_apps.txt') -Ids $excluded
        if ($included.Count -gt 0) {
            $null = Write-WauUninstallAddonListFile -Path (Join-Path $stageDir 'included_apps.txt') -Ids $included
        }

        $props = Get-WauUninstallAddonMsiPropertyMap -Config $config
        $msiArgs = @('/i', "`"$msiPath`"", '/qn')
        foreach ($k in $props.Keys) {
            $msiArgs += ('{0}={1}' -f $k, $props[$k])
        }
        Write-InstallLog ("msiexec " + ($msiArgs -join ' '))
        if ($PSCmdlet.ShouldProcess($msiPath, 'Install official WAU MSI')) {
            $p = Start-Process -FilePath 'msiexec.exe' -ArgumentList $msiArgs -Wait -PassThru -WorkingDirectory $stageDir
            if ($p.ExitCode -notin @(0, 3010)) {
                throw "msiexec failed with exit code $($p.ExitCode)"
            }
            Write-InstallLog "msiexec exit $($p.ExitCode)"
        }
    }
    else {
        Write-InstallLog 'SkipWauInstall set — applying addon files onto existing WAU'
    }

    $apply = Join-Path $root 'scripts\Apply-WauUninstallAddon.ps1'
    Write-InstallLog "Running $apply"
    $applyArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $apply, '-PackageRoot', $root)
    $ap = Start-Process -FilePath 'powershell.exe' -ArgumentList $applyArgs -Wait -PassThru -NoNewWindow
    if ($ap.ExitCode -ne 0) {
        throw "Apply-WauUninstallAddon.ps1 exit $($ap.ExitCode)"
    }

    $reg = Join-Path $root 'scripts\Register-RemovalTask.ps1'
    Write-InstallLog "Running $reg"
    $regArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $reg, '-PackageRoot', $root)
    $rp = Start-Process -FilePath 'powershell.exe' -ArgumentList $regArgs -Wait -PassThru -NoNewWindow
    if ($rp.ExitCode -ne 0) {
        throw "Register-RemovalTask.ps1 exit $($rp.ExitCode)"
    }

    Write-InstallLog 'Stock WAU install + addon apply succeeded'
    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-InstallLog $msg 'ERROR'
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
