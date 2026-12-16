#Requires -Version 5.1
<#
.SYNOPSIS
  Matrix: silent Firefox uninstall + silent Adobe Reader install/uninstall methods.
.DESCRIPTION
  Reinstalls between methods. Records exit code, UI visibility, duration, ARP/files cleanup.
  Writes JSON + Markdown under -ResultsDir.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Matrix harness progress output')]
[CmdletBinding()]
param(
    [string]$PackageRoot = '',
    [string]$ResultsDir = 'C:\wp-test\results',
    [switch]$SkipAdobe,
    [switch]$SkipFirefox,
    [switch]$SkipEsr,
    [switch]$SkipPerUser
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'WindowsTest.Helpers.ps1')
Assert-IsAdministrator

if (-not $PackageRoot) { $PackageRoot = Get-PackageRootFromTest }
. (Join-Path $PackageRoot 'Shared\WingetPatching.SilentUninstall.ps1')

$runId = Get-Date -Format 'yyyyMMdd-HHmmss'
$outDir = Join-Path $ResultsDir "silent-matrix-$runId"
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$screenshotDir = Join-Path $outDir 'screenshots'
New-Item -ItemType Directory -Path $screenshotDir -Force | Out-Null

function Capture-DesktopPng {
    param([string]$Path)
    try {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
        $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
        $g.Dispose(); $bmp.Dispose()
        return $true
    }
    catch { return $false }
}

function Get-FirefoxFootprint {
    $arp = @(Get-WingetPatchingArpEntries -DisplayNameMatch 'Mozilla Firefox|Firefox ESR')
    $dirs = @()
    foreach ($d in @(
            (Join-Path ${env:ProgramFiles} 'Mozilla Firefox'),
            (Join-Path ${env:ProgramFiles(x86)} 'Mozilla Firefox'),
            (Join-Path ${env:ProgramFiles} 'Mozilla Firefox ESR'),
            (Join-Path ${env:ProgramFiles(x86)} 'Mozilla Firefox ESR'),
            (Join-Path ${env:ProgramFiles} 'Mozilla Maintenance Service'),
            (Join-Path $env:LOCALAPPDATA 'Mozilla Firefox')
        )) {
        if (Test-Path -LiteralPath $d) { $dirs += $d }
    }
    $tasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -match '(?i)firefox|mozilla' } | ForEach-Object { "$($_.TaskPath)$($_.TaskName)" })
    $startMenu = @(
        Get-ChildItem "$env:ProgramData\Microsoft\Windows\Start Menu\Programs" -Recurse -Filter '*Firefox*' -ErrorAction SilentlyContinue |
            ForEach-Object { $_.FullName }
    )
    return [pscustomobject]@{
        ArpCount     = $arp.Count
        ArpNames     = @($arp | ForEach-Object { $_.DisplayName })
        DirsLeft     = $dirs
        TasksLeft    = $tasks
        StartMenu    = $startMenu
        WingetVer    = ((& winget.exe list --id Mozilla.Firefox --exact --accept-source-agreements --disable-interactivity 2>$null | Out-String) -match 'Mozilla\.Firefox')
    }
}

function Get-AdobeFootprint {
    $arp = @(Get-WingetPatchingArpEntries -DisplayNameMatch 'Adobe Acrobat')
    $dirs = @()
    foreach ($d in @(
            (Join-Path ${env:ProgramFiles} 'Adobe\Acrobat DC'),
            (Join-Path ${env:ProgramFiles(x86)} 'Adobe\Acrobat Reader DC'),
            (Join-Path ${env:ProgramFiles(x86)} 'Common Files\Adobe\ARM')
        )) {
        if (Test-Path -LiteralPath $d) { $dirs += $d }
    }
    $svc = @(Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'AdobeARM' } | ForEach-Object { $_.Name })
    $tasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -match '(?i)Adobe|Acrobat|ARM' } | ForEach-Object { $_.TaskName })
    return [pscustomobject]@{
        ArpCount  = $arp.Count
        ArpNames  = @($arp | ForEach-Object { $_.DisplayName })
        DirsLeft  = $dirs
        Services  = $svc
        TasksLeft = $tasks
    }
}

function Install-FirefoxFresh {
    param(
        [ValidateSet('machine', 'user')][string]$Scope = 'machine',
        [switch]$Esr,
        [int]$TimeoutSeconds = 420
    )
    $id = if ($Esr) { 'Mozilla.Firefox.ESR' } else { 'Mozilla.Firefox' }
    # INTENTIONAL: matrix reinstalls Firefox before each method so variants are comparable.
    Write-Host "REINSTALL FOR NEXT MATRIX METHOD: $id scope=$Scope (test harness — not WAU)" -ForegroundColor Yellow
    $null = Uninstall-WingetPatchingFirefoxSilent -Id $(if ($Esr) { 'Mozilla.Firefox.ESR' } else { 'Mozilla.Firefox' }) -TimeoutSeconds 120
    Stop-WingetPatchingStrayInstallerUi | Out-Null
    $args = @(
        'install', '--id', $id, '--exact', '--silent', '--disable-interactivity',
        '--accept-package-agreements', '--accept-source-agreements', '--force'
    )
    if ($Scope -eq 'machine') { $args += @('--scope', 'machine') }
    elseif ($Scope -eq 'user') { $args += @('--scope', 'user') }
    # Timed wait + UI kill (Start-Process -Wait can hang forever on Firefox Setup UI).
    $p = Start-Process -FilePath 'winget.exe' -ArgumentList $args -PassThru -WindowStyle Hidden
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while (-not $p.HasExited) {
        if ((Get-Date) -ge $deadline) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
            $null = Stop-WingetPatchingStrayInstallerUi
            Start-Sleep 2
            return [pscustomobject]@{ ExitCode = -9; Id = $id; Scope = $Scope; TimedOut = $true }
        }
        # Visible installer = not silent enough for this harness step; kill and fail install.
        $ui = @(Get-WingetPatchingVisibleUninstallerWindows)
        if ($ui.Count -gt 0) {
            $null = Stop-WingetPatchingStrayInstallerUi
            try { if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } } catch { }
            Start-Sleep 2
            $code = -8
            try { if ($p.HasExited) { $code = [int]$p.ExitCode } } catch { }
            return [pscustomobject]@{ ExitCode = $code; Id = $id; Scope = $Scope; UiSeen = @($ui | ForEach-Object { "$($_.ProcessName)|$($_.MainWindowTitle)" }) }
        }
        Start-Sleep -Milliseconds 500
        try { $p.Refresh() } catch { break }
    }
    Start-Sleep 2
    return [pscustomobject]@{ ExitCode = [int]$p.ExitCode; Id = $id; Scope = $Scope }
}

function Invoke-MatrixMethod {
    param(
        [string]$Name,
        [string]$Family, # Firefox|Adobe
        [scriptblock]$Install,
        [scriptblock]$Uninstall,
        [switch]$KillFirst
    )
    Write-Host "=== MATRIX $Name ===" -ForegroundColor Cyan
    $null = Stop-WingetPatchingStrayInstallerUi
    $inst = & $Install
    Start-Sleep 2
    if ($KillFirst) {
        if ($Family -eq 'Firefox') {
            Stop-WingetPatchingNamedProcesses -Names @('firefox', 'helper', 'maintenanceservice')
        }
        else {
            Stop-WingetPatchingNamedProcesses -Names @('AcroRd32', 'Acrobat', 'AdobeARM', 'armsvc')
        }
    }
    $shotBefore = Join-Path $screenshotDir ("{0}-before.png" -f ($Name -replace '[^\w\-]+', '_'))
    $null = Capture-DesktopPng -Path $shotBefore
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $result = & $Uninstall
    $sw.Stop()
    Start-Sleep 1
    $uiAfter = @(Get-WingetPatchingVisibleUninstallerWindows)
    if ($uiAfter.Count -gt 0) { $null = Stop-WingetPatchingStrayInstallerUi }
    $shotAfter = Join-Path $screenshotDir ("{0}-after.png" -f ($Name -replace '[^\w\-]+', '_'))
    $null = Capture-DesktopPng -Path $shotAfter
    $fp = if ($Family -eq 'Firefox') { Get-FirefoxFootprint } else { Get-AdobeFootprint }
    $uiSeen = @()
    if ($result.PSObject.Properties['UiSeen']) { $uiSeen = @($result.UiSeen) }
    $uiSeen += @($uiAfter | ForEach-Object { "{0}|{1}" -f $_.ProcessName, $_.MainWindowTitle })
    $exit = $null
    if ($result.PSObject.Properties['ExitCode']) { $exit = $result.ExitCode }
    elseif ($result.PSObject.Properties['Ok']) { $exit = $(if ($result.Ok) { 0 } else { 1 }) }
    $fullyGone = ($fp.ArpCount -eq 0 -and @($fp.DirsLeft).Count -eq 0)
    return [pscustomobject]@{
        Method           = $Name
        Family           = $Family
        KillFirst        = [bool]$KillFirst
        InstallExit      = $inst.ExitCode
        ExitCode         = $exit
        TimedOut         = $(if ($result.PSObject.Properties['TimedOut']) { [bool]$result.TimedOut } else { $false })
        DurationSeconds  = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
        UiAppeared       = ($uiSeen.Count -gt 0)
        UiDetails        = ($uiSeen -join ' || ')
        FullyGone        = $fullyGone
        ArpLeft          = $fp.ArpCount
        ArpNames         = ($fp.ArpNames -join '; ')
        DirsLeft         = (@($fp.DirsLeft) -join '; ')
        TasksLeft        = $(if ($fp.PSObject.Properties['TasksLeft']) { ($fp.TasksLeft -join '; ') } else { '' })
        ScreenshotBefore = $shotBefore
        ScreenshotAfter  = $shotAfter
        Notes            = $(if ($result.PSObject.Properties['Actions']) { ($result.Actions -join ' | ') } elseif ($result.PSObject.Properties['Error']) { [string]$result.Error } else { '' })
    }
}

$rows = New-Object System.Collections.ArrayList

# -------------------- Firefox matrix --------------------
if (-not $SkipFirefox) {
    # (a) helper.exe /S
    [void]$rows.Add((Invoke-MatrixMethod -Name 'ff-a-helper-S' -Family Firefox -Install {
            Install-FirefoxFresh -Scope machine
        } -Uninstall {
            $h = Join-Path ${env:ProgramFiles} 'Mozilla Firefox\uninstall\helper.exe'
            if (-not (Test-Path $h)) { $h = Join-Path ${env:ProgramFiles(x86)} 'Mozilla Firefox\uninstall\helper.exe' }
            Invoke-WingetPatchingHiddenProcess -FilePath $h -ArgumentList @('/S') -TimeoutSeconds 180
        }))

    # (b) winget uninstall --silent
    [void]$rows.Add((Invoke-MatrixMethod -Name 'ff-b-winget-silent' -Family Firefox -Install {
            Install-FirefoxFresh -Scope machine
        } -Uninstall {
            Invoke-WingetPatchingSilentWingetUninstall -Id 'Mozilla.Firefox' -TimeoutSeconds 240
        }))

    # (c) MSI if present (often N/A for Nullsoft winget package)
    [void]$rows.Add((Invoke-MatrixMethod -Name 'ff-c-msiexec-qn' -Family Firefox -Install {
            Install-FirefoxFresh -Scope machine
        } -Uninstall {
            $codes = @(Get-WingetPatchingArpEntries -DisplayNameMatch 'Mozilla Firefox' | Where-Object { $_.PSChildName -match '^\{' })
            if ($codes.Count -eq 0) {
                return [pscustomobject]@{ ExitCode = -3; TimedOut = $false; UiSeen = @(); Error = 'no MSI product code (Nullsoft install)' }
            }
            $allUi = @(); $last = 0
            foreach ($c in $codes) {
                $r = Invoke-WingetPatchingHiddenProcess -FilePath "$env:SystemRoot\System32\msiexec.exe" `
                    -ArgumentList @('/x', $c.PSChildName, '/qn', '/norestart') -TimeoutSeconds 180
                $allUi += @($r.UiSeen); $last = $r.ExitCode
            }
            [pscustomobject]@{ ExitCode = $last; TimedOut = $false; UiSeen = $allUi }
        }))

    # (d) UninstallString / QuietUninstallString + /S
    [void]$rows.Add((Invoke-MatrixMethod -Name 'ff-d-arp-uninstallstring-S' -Family Firefox -Install {
            Install-FirefoxFresh -Scope machine
        } -Uninstall {
            $hit = @(Get-WingetPatchingArpEntries -DisplayNameMatch 'Mozilla Firefox') | Select-Object -First 1
            if (-not $hit) { return [pscustomobject]@{ ExitCode = -3; UiSeen = @(); Error = 'no ARP' } }
            $us = [string]($hit.QuietUninstallString)
            if (-not $us) { $us = [string]$hit.UninstallString }
            $cmd = $null; $a = @('/S')
            if ($us -match '"([^"]+)"') { $cmd = $Matches[1] }
            elseif ($us -match '^(\S+)') { $cmd = $Matches[1] }
            if (-not $cmd) { return [pscustomobject]@{ ExitCode = -3; UiSeen = @(); Error = "parse fail: $us" } }
            Invoke-WingetPatchingHiddenProcess -FilePath $cmd -ArgumentList $a -TimeoutSeconds 180
        }))

    # (e) kill first + helper
    [void]$rows.Add((Invoke-MatrixMethod -Name 'ff-e-kill-then-helper-S' -Family Firefox -KillFirst -Install {
            Install-FirefoxFresh -Scope machine
        } -Uninstall {
            $h = Join-Path ${env:ProgramFiles} 'Mozilla Firefox\uninstall\helper.exe'
            Invoke-WingetPatchingHiddenProcess -FilePath $h -ArgumentList @('/S') -TimeoutSeconds 180
        }))

    # (e2) kill first + winget
    [void]$rows.Add((Invoke-MatrixMethod -Name 'ff-e-kill-then-winget-silent' -Family Firefox -KillFirst -Install {
            Install-FirefoxFresh -Scope machine
        } -Uninstall {
            Invoke-WingetPatchingSilentWingetUninstall -Id 'Mozilla.Firefox' -TimeoutSeconds 240
        }))

    # Full chain (production candidate)
    [void]$rows.Add((Invoke-MatrixMethod -Name 'ff-chain-production' -Family Firefox -KillFirst -Install {
            Install-FirefoxFresh -Scope machine
        } -Uninstall {
            Uninstall-WingetPatchingFirefoxSilent -Id 'Mozilla.Firefox' -TimeoutSeconds 240
        }))

    if (-not $SkipEsr) {
        [void]$rows.Add((Invoke-MatrixMethod -Name 'ff-esr-helper-S' -Family Firefox -KillFirst -Install {
                Install-FirefoxFresh -Scope machine -Esr
            } -Uninstall {
                Uninstall-WingetPatchingFirefoxSilent -Id 'Mozilla.Firefox.ESR' -TimeoutSeconds 240
            }))
    }

    if (-not $SkipPerUser) {
        [void]$rows.Add((Invoke-MatrixMethod -Name 'ff-f-peruser-helper-S' -Family Firefox -KillFirst -Install {
                Install-FirefoxFresh -Scope user
            } -Uninstall {
                $h = Join-Path $env:LOCALAPPDATA 'Mozilla Firefox\uninstall\helper.exe'
                if (-not (Test-Path $h)) {
                    # user scope may still land in Program Files
                    return Uninstall-WingetPatchingFirefoxSilent -Id 'Mozilla.Firefox' -TimeoutSeconds 240
                }
                Invoke-WingetPatchingHiddenProcess -FilePath $h -ArgumentList @('/S') -TimeoutSeconds 180
            }))
    }
}

# -------------------- Adobe matrix --------------------
if (-not $SkipAdobe) {
    function Install-AdobeWingetSilent {
        Install-WingetPatchingAdobeReaderSilent -Id 'Adobe.Acrobat.Reader.64-bit' -TimeoutSeconds 600
    }
    function Install-AdobeVendorSilent {
        # Download installer via winget download then run with -sfx_nu /sALL /msi ...
        $dl = Join-Path $env:TEMP 'wp-adobe-dl'
        if (Test-Path $dl) { Remove-Item $dl -Recurse -Force -ErrorAction SilentlyContinue }
        New-Item -ItemType Directory -Path $dl -Force | Out-Null
        $dlArgs = @(
            'download', '--id', 'Adobe.Acrobat.Reader.64-bit', '--exact',
            '--download-directory', $dl, '--accept-package-agreements', '--accept-source-agreements',
            '--disable-interactivity'
        )
        $p = Start-Process -FilePath 'winget.exe' -ArgumentList $dlArgs -PassThru -WindowStyle Hidden
        $dlDeadline = (Get-Date).AddSeconds(480)
        while (-not $p.HasExited) {
            if ((Get-Date) -ge $dlDeadline) {
                try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
                return [pscustomobject]@{ ExitCode = -9; Ok = $false; UiSeen = @(); Actions = @('winget download timeout'); TimedOut = $true }
            }
            Start-Sleep -Milliseconds 500
            try { $p.Refresh() } catch { break }
        }
        $exe = Get-ChildItem -Path $dl -Recurse -Filter 'AcroRdr*.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $exe) {
            return [pscustomobject]@{ ExitCode = -4; Ok = $false; UiSeen = @(); Actions = @("download exit=$($p.ExitCode); no exe") }
        }
        # Vendor silent: -sfx_nu /sALL /msi EULA_ACCEPT=YES
        $r = Invoke-WingetPatchingHiddenProcess -FilePath $exe.FullName -ArgumentList @(
            '-sfx_nu', '/sALL', '/msi', 'EULA_ACCEPT=YES', 'ALLUSERS=1'
        ) -TimeoutSeconds 900
        return [pscustomobject]@{
            ExitCode = $r.ExitCode; Ok = (-not $r.TimedOut -and @($r.UiSeen).Count -eq 0 -and $r.ExitCode -eq 0)
            UiSeen = $r.UiSeen; Actions = @("vendor sfx $($exe.Name) exit=$($r.ExitCode) ui=$($r.UiSeen -join ';')")
            TimedOut = $r.TimedOut; DurationSeconds = $r.DurationSeconds
        }
    }

    # Install method A: winget --silent (also records UI during install)
    Write-Host '=== Adobe install method: winget --silent ===' -ForegroundColor Cyan
    $null = Uninstall-WingetPatchingAdobeReaderSilent -TimeoutSeconds 300
    $adobeInstWinget = Install-WingetPatchingAdobeReaderSilent -TimeoutSeconds 600
    [void]$rows.Add([pscustomobject]@{
            Method = 'adobe-install-winget-silent'; Family = 'AdobeInstall'; KillFirst = $false
            InstallExit = $adobeInstWinget.ExitCode; ExitCode = $adobeInstWinget.ExitCode
            TimedOut = [bool]$adobeInstWinget.TimedOut; DurationSeconds = $adobeInstWinget.DurationSeconds
            UiAppeared = (@($adobeInstWinget.UiSeen).Count -gt 0); UiDetails = ($adobeInstWinget.UiSeen -join ' || ')
            FullyGone = $false; ArpLeft = (Get-AdobeFootprint).ArpCount; ArpNames = ''; DirsLeft = ''
            TasksLeft = ''; ScreenshotBefore = ''; ScreenshotAfter = ''
            Notes = ($adobeInstWinget.Actions -join ' | ')
        })

    # Uninstall after winget install: msiexec
    if ((Get-AdobeFootprint).ArpCount -gt 0) {
        [void]$rows.Add((Invoke-MatrixMethod -Name 'adobe-un-msiexec-qn' -Family Adobe -KillFirst -Install {
                # already installed
                [pscustomobject]@{ ExitCode = 0 }
            } -Uninstall {
                $codes = @(Get-WingetPatchingArpEntries -DisplayNameMatch 'Adobe Acrobat' | Where-Object { $_.PSChildName -match '^\{' })
                if ($codes.Count -eq 0) { return [pscustomobject]@{ ExitCode = -3; UiSeen = @(); Error = 'no MSI code' } }
                $ui = @(); $last = 0
                foreach ($c in $codes) {
                    $r = Invoke-WingetPatchingHiddenProcess -FilePath "$env:SystemRoot\System32\msiexec.exe" `
                        -ArgumentList @('/x', $c.PSChildName, '/qn', '/norestart') -TimeoutSeconds 300
                    $ui += @($r.UiSeen); $last = $r.ExitCode
                }
                [pscustomobject]@{ ExitCode = $last; UiSeen = $ui }
            }))
    }

    # Reinstall via winget silent then uninstall via winget silent
    [void]$rows.Add((Invoke-MatrixMethod -Name 'adobe-un-winget-silent' -Family Adobe -KillFirst -Install {
            $null = Uninstall-WingetPatchingAdobeReaderSilent -TimeoutSeconds 180
            Install-WingetPatchingAdobeReaderSilent -TimeoutSeconds 600
        } -Uninstall {
            Invoke-WingetPatchingSilentWingetUninstall -Id 'Adobe.Acrobat.Reader.64-bit' -TimeoutSeconds 300
        }))

    # Vendor silent install + production uninstall chain
    Write-Host '=== Adobe install method: vendor -sfx_nu /sALL ===' -ForegroundColor Cyan
    $null = Uninstall-WingetPatchingAdobeReaderSilent -TimeoutSeconds 300
    $adobeInstVendor = Install-AdobeVendorSilent
    [void]$rows.Add([pscustomobject]@{
            Method = 'adobe-install-vendor-sfx-silent'; Family = 'AdobeInstall'; KillFirst = $false
            InstallExit = $adobeInstVendor.ExitCode; ExitCode = $adobeInstVendor.ExitCode
            TimedOut = [bool]$adobeInstVendor.TimedOut
            DurationSeconds = $(if ($adobeInstVendor.PSObject.Properties['DurationSeconds']) { $adobeInstVendor.DurationSeconds } else { 0 })
            UiAppeared = (@($adobeInstVendor.UiSeen).Count -gt 0); UiDetails = ($adobeInstVendor.UiSeen -join ' || ')
            FullyGone = $false; ArpLeft = (Get-AdobeFootprint).ArpCount; ArpNames = ''; DirsLeft = ''
            TasksLeft = ''; ScreenshotBefore = ''; ScreenshotAfter = ''
            Notes = ($adobeInstVendor.Actions -join ' | ')
        })

    [void]$rows.Add((Invoke-MatrixMethod -Name 'adobe-chain-production' -Family Adobe -KillFirst -Install {
            if ((Get-AdobeFootprint).ArpCount -eq 0) {
                Install-WingetPatchingAdobeReaderSilent -TimeoutSeconds 600
            }
            else { [pscustomobject]@{ ExitCode = 0 } }
        } -Uninstall {
            Uninstall-WingetPatchingAdobeReaderSilent -Id 'Adobe.Acrobat.Reader.64-bit' -TimeoutSeconds 360
        }))
}

# Final cleanup
$null = Uninstall-WingetPatchingFirefoxSilent -TimeoutSeconds 120
$null = Uninstall-WingetPatchingAdobeReaderSilent -TimeoutSeconds 180
$null = Stop-WingetPatchingStrayInstallerUi

# Rank Firefox uninstall methods: FullyGone && !UiAppeared && !TimedOut
$ffUn = @($rows | Where-Object { $_.Family -eq 'Firefox' })
$ffRanked = @($ffUn | Sort-Object @{e = { -not $_.UiAppeared }; Descending = $true }, @{e = { $_.FullyGone }; Descending = $true }, DurationSeconds)

$report = @{
    runId              = $runId
    generatedUtc       = [DateTime]::UtcNow.ToString('o')
    rows               = @($rows)
    firefoxRecommended = @($ffRanked | Select-Object -First 5 -ExpandProperty Method)
    adobeInstallOk     = @($rows | Where-Object { $_.Family -eq 'AdobeInstall' -and -not $_.UiAppeared -and $_.ExitCode -eq 0 } | ForEach-Object { $_.Method })
}

# Markdown first (survives even if JSON serialization fails)
$md = New-Object System.Collections.ArrayList
[void]$md.Add('# Silent install/uninstall matrix (Firefox + Adobe)')
[void]$md.Add('')
[void]$md.Add("- RunId: $runId")
[void]$md.Add("- Generated (UTC): $($report.generatedUtc)")
[void]$md.Add('')
[void]$md.Add('## Results')
[void]$md.Add('')
[void]$md.Add('| Method | Family | KillFirst | Exit | UI? | FullyGone | Seconds | ARP left | Dirs left | Notes |')
[void]$md.Add('|--------|--------|-----------|------|-----|-----------|---------|----------|-----------|-------|')
foreach ($r in $rows) {
    $n = ([string]$r.Notes -replace '\|', '/' -replace "`r?`n", ' ')
    if ($n.Length -gt 80) { $n = $n.Substring(0, 80) + '...' }
    [void]$md.Add("| $($r.Method) | $($r.Family) | $($r.KillFirst) | $($r.ExitCode) | $($r.UiAppeared) | $($r.FullyGone) | $($r.DurationSeconds) | $($r.ArpLeft) | $(([string]$r.DirsLeft -replace '\|',';')) | $n |")
}
[void]$md.Add('')
[void]$md.Add('## Recommended Firefox uninstall order')
[void]$md.Add('')
foreach ($m in @($report.firefoxRecommended)) { [void]$md.Add("- $m") }
[void]$md.Add('')
[void]$md.Add('## Adobe silent install methods with no UI')
[void]$md.Add('')
foreach ($m in @($report.adobeInstallOk)) { [void]$md.Add("- $m") }
$mdPath = Join-Path $outDir 'silent-uninstall-matrix.md'
[System.IO.File]::WriteAllText($mdPath, ($md -join "`r`n"))
Copy-Item $mdPath (Join-Path $ResultsDir 'silent-uninstall-matrix-latest.md') -Force

# Flatten to plain CLR types only — JavaScriptSerializer chokes on PSParameterizedProperty / circular PS refs
$plainRows = New-Object System.Collections.ArrayList
foreach ($r in $rows) {
    $ie = $null
    $ex = $null
    $dur = 0.0
    try { if ($null -ne $r.InstallExit) { $ie = [int]$r.InstallExit } } catch { $ie = $null }
    try { if ($null -ne $r.ExitCode) { $ex = [int]$r.ExitCode } } catch { $ex = $null }
    try { if ($null -ne $r.DurationSeconds) { $dur = [double]$r.DurationSeconds } } catch { $dur = 0.0 }
    [void]$plainRows.Add(@{
            Method          = [string]$r.Method
            Family          = [string]$r.Family
            KillFirst       = [bool]$r.KillFirst
            InstallExit     = $ie
            ExitCode        = $ex
            TimedOut        = [bool]$r.TimedOut
            DurationSeconds = $dur
            UiAppeared      = [bool]$r.UiAppeared
            UiDetails       = [string]$r.UiDetails
            FullyGone       = [bool]$r.FullyGone
            ArpLeft         = [int]$(if ($null -ne $r.ArpLeft) { $r.ArpLeft } else { 0 })
            ArpNames        = [string]$r.ArpNames
            DirsLeft        = [string]$r.DirsLeft
            TasksLeft       = [string]$r.TasksLeft
            Notes           = [string]$r.Notes
        })
}
$ffRec = @($ffRanked | Select-Object -First 5 | ForEach-Object { [string]$_.Method })
$adOk = @(
    $rows | Where-Object { $_.Family -eq 'AdobeInstall' -and -not $_.UiAppeared -and $_.ExitCode -eq 0 } |
        ForEach-Object { [string]$_.Method }
)
$payload = @{
    runId              = [string]$runId
    generatedUtc       = [string]$report.generatedUtc
    rows               = @($plainRows.ToArray())
    firefoxRecommended = $ffRec
    adobeInstallOk     = $adOk
}
$jsonPath = Join-Path $outDir 'silent-uninstall-matrix.json'
$jsonText = ($payload | ConvertTo-Json -Depth 8 -Compress)
[System.IO.File]::WriteAllText($jsonPath, $jsonText)
Copy-Item $jsonPath (Join-Path $ResultsDir 'silent-uninstall-matrix-latest.json') -Force

Write-Host "Matrix written: $mdPath"
Write-Host "JSON: $jsonPath"
Write-Output $mdPath
