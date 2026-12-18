#Requires -Version 5.1
<#
.SYNOPSIS
  Thin winget failsafe: probe after App Installer / WAU prereqs; repair App Installer (WAR 1.8 quiet only if register needs it).
#>

function Test-WauConfigDeployerWingetHealthy {
    [CmdletBinding()] param()
    if ($env:OS -ne 'Windows_NT') { return $false }
    $pf = if ($env:ProgramFiles) { $env:ProgramFiles } else { 'C:\Program Files' }
    $exe = $null
    foreach ($d in @(Get-ChildItem -LiteralPath "$pf\WindowsApps" -Directory -Filter 'Microsoft.DesktopAppInstaller_*' -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
        $c = Join-Path $d.FullName 'winget.exe'; if (Test-Path -LiteralPath $c) { $exe = $c; break }
    }
    if (-not $exe) { $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue; if ($cmd) { $exe = [string]$cmd.Source } }
    if (-not $exe) { return $false }
    try { $o = & $exe --version 2>&1; return (($LASTEXITCODE -eq 0) -and ("$o" -match '\d+\.\d+')) } catch { return $false }
}

function Repair-WauConfigDeployerWinget {
    [CmdletBinding()] param([string]$LogPath = '')
    if ($env:OS -ne 'Windows_NT') { return $false }
    $stage = Join-Path $env:TEMP ('wau-wg-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    try {
        $installWar = {
            $war = Join-Path $stage 'windowsappruntimeinstall-x64.exe'
            Invoke-WebRequest -Uri 'https://aka.ms/windowsappsdk/1.8/latest/windowsappruntimeinstall-x64.exe' -OutFile $war -UseBasicParsing
            $p = Start-Process -FilePath $war -ArgumentList '-q' -Wait -PassThru
            if ($p.ExitCode -notin @(0, 3010)) { throw "WAR 1.8 quiet install failed (exit $($p.ExitCode))" }
            Write-WauConfigDeployerLog 'Installed Windows App Runtime 1.8 (quiet)' -LogPath $LogPath
        }
        $dep = { param($m) $m -match '0x80073CF3|WindowsAppRuntime\.1\.8|(?i)dependenc' }
        $pkgs = @(Get-AppxPackage -AllUsers -Name 'Microsoft.DesktopAppInstaller' -ErrorAction SilentlyContinue)
        if ($pkgs.Count -eq 0) { $pkgs = @(Get-AppxPackage -Name 'Microsoft.DesktopAppInstaller' -ErrorAction SilentlyContinue) }
        $pkg = @($pkgs | Sort-Object Version -Descending | Select-Object -First 1)[0]
        $registered = $false
        $m = if ($pkg -and $pkg.InstallLocation) { Join-Path $pkg.InstallLocation 'AppxManifest.xml' } else { $null }
        if ($m -and (Test-Path -LiteralPath $m)) {
            try { Add-AppxPackage -Register $m -DisableDevelopmentMode -ErrorAction Stop; $registered = $true }
            catch {
                if (-not (& $dep ([string]$_.Exception.Message))) { throw }
                Write-WauConfigDeployerLog 'App Installer register needs Windows App Runtime 1.8' -Level 'WARN' -LogPath $LogPath
                & $installWar; Add-AppxPackage -Register $m -DisableDevelopmentMode -ErrorAction Stop; $registered = $true
            }
        }
        if (-not $registered -or -not (Test-WauConfigDeployerWingetHealthy)) {
            Write-WauConfigDeployerLog 'Reinstalling App Installer from aka.ms/getwinget' -Level 'WARN' -LogPath $LogPath
            $bundle = Join-Path $stage 'AppInstaller.msixbundle'
            Invoke-WebRequest -Uri 'https://aka.ms/getwinget' -OutFile $bundle -UseBasicParsing
            try { Add-AppxPackage -Path $bundle -ErrorAction Stop }
            catch {
                if (-not (& $dep ([string]$_.Exception.Message))) { throw }
                & $installWar; Add-AppxPackage -Path $bundle -ErrorAction Stop
            }
        }
        $ok = Test-WauConfigDeployerWingetHealthy
        Write-WauConfigDeployerLog ("Winget repair finished; healthy={0}" -f $ok) -Level $(if ($ok) { 'INFO' } else { 'WARN' }) -LogPath $LogPath
        return $ok
    }
    finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
}
