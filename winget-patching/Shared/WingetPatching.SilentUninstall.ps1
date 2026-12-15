#Requires -Version 5.1
<#
.SYNOPSIS
  Fully silent uninstall helpers for removal-list apps (Firefox, Adobe Reader, NPP, 7-Zip).
.DESCRIPTION
  Never launches UI. Uses vendor silent switches first, then winget --silent, then MSI /qn.
  Times out and kills stray installer/uninstaller windows.
#>

function Stop-WingetPatchingNamedProcesses {
    param(
        [string[]]$Names = @(),
        [int]$GraceMs = 500
    )
    foreach ($n in @($Names | Where-Object { $_ })) {
        Get-Process -Name $n -ErrorAction SilentlyContinue | ForEach-Object {
            try { Stop-Process -Id $_.Id -Force -ErrorAction Stop } catch { }
        }
    }
    Start-Sleep -Milliseconds $GraceMs
}

function Get-WingetPatchingVisibleUninstallerWindows {
    <#
    .SYNOPSIS
      Return processes that look like installer/uninstaller UI (non-zero main window).
    #>
    $patterns = '(?i)(firefox|helper|mozilla|acrobat|acrord|adobe|notepad|7-?zip|uninstall|setup|msiexec|sfx)'
    $hits = New-Object System.Collections.ArrayList
    Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.MainWindowHandle -ne [IntPtr]::Zero -and $_.MainWindowTitle -and (
            $_.ProcessName -match $patterns -or $_.MainWindowTitle -match $patterns -or
            $_.MainWindowTitle -match '(?i)(uninstall|setup|install|refresh firefox|preparing)'
        )
    } | ForEach-Object {
        [void]$hits.Add([pscustomobject]@{
                Id              = $_.Id
                ProcessName     = $_.ProcessName
                MainWindowTitle = $_.MainWindowTitle
            })
    }
    return @($hits.ToArray())
}

function Stop-WingetPatchingStrayInstallerUi {
    param([string]$LogPath = '')
    $killed = @()
    foreach ($p in @(Get-WingetPatchingVisibleUninstallerWindows)) {
        try {
            Stop-Process -Id $p.Id -Force -ErrorAction Stop
            $killed += ("{0}({1})" -f $p.ProcessName, $p.Id)
        }
        catch { }
    }
    # Also kill known helpers even if windowless
    Stop-WingetPatchingNamedProcesses -Names @(
        'helper', 'Un_A', 'Au_', 'firefox',
        'AcroRd32', 'Acrobat', 'AdobeARM', 'armsvc',
        'notepad++', '7zFM', '7zG'
    )
    return $killed
}

function Invoke-WingetPatchingHiddenProcess {
    <#
    .SYNOPSIS
      Start a process hidden, wait up to TimeoutSeconds; on timeout kill process tree + stray UI.
    #>
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [int]$TimeoutSeconds = 180,
        [string]$LogPath = ''
    )
    if (-not (Test-Path -LiteralPath $FilePath)) {
        return [pscustomobject]@{
            ExitCode = -1; TimedOut = $false; DurationSeconds = 0; Error = "missing $FilePath"; UiSeen = @()
        }
    }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $uiSeen = New-Object System.Collections.ArrayList
    $p = Start-Process -FilePath $FilePath -ArgumentList $ArgumentList -WindowStyle Hidden -PassThru `
        -WorkingDirectory ([System.IO.Path]::GetDirectoryName($FilePath))
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while (-not $p.HasExited) {
        foreach ($u in @(Get-WingetPatchingVisibleUninstallerWindows)) {
            $key = "{0}|{1}" -f $u.ProcessName, $u.MainWindowTitle
            if (-not ($uiSeen | Where-Object { $_ -eq $key })) {
                [void]$uiSeen.Add($key)
            }
        }
        if ((Get-Date) -ge $deadline) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
            $stray = Stop-WingetPatchingStrayInstallerUi -LogPath $LogPath
            $sw.Stop()
            return [pscustomobject]@{
                ExitCode        = -9
                TimedOut        = $true
                DurationSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
                Error           = "timeout ${TimeoutSeconds}s; killed=$($stray -join ',')"
                UiSeen          = @($uiSeen.ToArray())
            }
        }
        Start-Sleep -Milliseconds 400
        try { $p.Refresh() } catch { break }
    }
    $sw.Stop()
    # Post-check for leftover UI
    Start-Sleep -Milliseconds 500
    foreach ($u in @(Get-WingetPatchingVisibleUninstallerWindows)) {
        $key = "{0}|{1}" -f $u.ProcessName, $u.MainWindowTitle
        if (-not ($uiSeen | Where-Object { $_ -eq $key })) { [void]$uiSeen.Add($key) }
    }
    $code = 0
    try { $code = [int]$p.ExitCode } catch { $code = -2 }
    return [pscustomobject]@{
        ExitCode        = $code
        TimedOut        = $false
        DurationSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
        Error           = $null
        UiSeen          = @($uiSeen.ToArray())
    }
}

function Get-WingetPatchingArpEntries {
    param([string]$DisplayNameMatch)
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    return @(
        Get-ItemProperty -Path $paths -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -and ($_.DisplayName -match $DisplayNameMatch) }
    )
}

function Invoke-WingetPatchingSilentWingetUninstall {
    param(
        [Parameter(Mandatory)][string]$Id,
        [string]$Scope = 'machine',
        [int]$TimeoutSeconds = 240,
        [string]$LogPath = ''
    )
    $args = @(
        'uninstall', '--id', $Id, '--exact', '--silent', '--disable-interactivity',
        '--accept-source-agreements', '--force', '--all-versions'
    )
    if ($Scope -in @('machine', 'user')) { $args += @('--scope', $Scope) }
    $stdout = Join-Path $env:TEMP ("wp-su-out-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    $stderr = Join-Path $env:TEMP ("wp-su-err-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $uiSeen = New-Object System.Collections.ArrayList
    try {
        $p = Start-Process -FilePath 'winget.exe' -ArgumentList $args -PassThru -WindowStyle Hidden `
            -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        while (-not $p.HasExited) {
            foreach ($u in @(Get-WingetPatchingVisibleUninstallerWindows)) {
                $key = "{0}|{1}" -f $u.ProcessName, $u.MainWindowTitle
                if (-not ($uiSeen | Where-Object { $_ -eq $key })) { [void]$uiSeen.Add($key) }
            }
            if ((Get-Date) -ge $deadline) {
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
                $null = Stop-WingetPatchingStrayInstallerUi
                $sw.Stop()
                return [pscustomobject]@{
                    ExitCode = -9; TimedOut = $true; DurationSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
                    Error = 'winget uninstall timeout'; UiSeen = @($uiSeen.ToArray()); StdOut = ''
                }
            }
            Start-Sleep -Milliseconds 400
            try { $p.Refresh() } catch { break }
        }
        $sw.Stop()
        $out = Get-Content -LiteralPath $stdout -Raw -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 500
        foreach ($u in @(Get-WingetPatchingVisibleUninstallerWindows)) {
            $key = "{0}|{1}" -f $u.ProcessName, $u.MainWindowTitle
            if (-not ($uiSeen | Where-Object { $_ -eq $key })) { [void]$uiSeen.Add($key) }
        }
        return [pscustomobject]@{
            ExitCode        = [int]$p.ExitCode
            TimedOut        = $false
            DurationSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
            Error           = $null
            UiSeen          = @($uiSeen.ToArray())
            StdOut          = [string]$out
        }
    }
    finally {
        Remove-Item -LiteralPath $stdout, $stderr -Force -ErrorAction SilentlyContinue
    }
}

function Uninstall-WingetPatchingFirefoxSilent {
    <#
    .SYNOPSIS
      Ordered silent Firefox / Firefox ESR removal. Never shows UI.
    .NOTES
      Chain (machine): kill procs → helper.exe /S (PF + PFx86 + LocalAppData) →
      QuietUninstallString/UninstallString+/S → winget --silent → MSI /qn → leftover cleanup.
    #>
    param(
        [ValidateSet('Mozilla.Firefox', 'Mozilla.Firefox.ESR')]
        [string]$Id = 'Mozilla.Firefox',
        [string]$LogPath = '',
        [int]$TimeoutSeconds = 180
    )
    $actions = New-Object System.Collections.ArrayList
    $uiAny = New-Object System.Collections.ArrayList

    function Add-Act([string]$m) { [void]$actions.Add($m) }

    Stop-WingetPatchingNamedProcesses -Names @('firefox', 'helper', 'maintenanceservice', 'maintenanceservice_installer', 'Un_A')
    Add-Act 'killed firefox/helper/maintenance'

    $helpers = @(
        (Join-Path ${env:ProgramFiles} 'Mozilla Firefox\uninstall\helper.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Mozilla Firefox\uninstall\helper.exe'),
        (Join-Path $env:LOCALAPPDATA 'Mozilla Firefox\uninstall\helper.exe'),
        (Join-Path ${env:ProgramFiles} 'Mozilla Firefox ESR\uninstall\helper.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Mozilla Firefox ESR\uninstall\helper.exe'),
        (Join-Path $env:LOCALAPPDATA 'Mozilla Firefox ESR\uninstall\helper.exe')
    )
    foreach ($h in $helpers) {
        if (Test-Path -LiteralPath $h) {
            Add-Act "helper /S -> $h"
            $r = Invoke-WingetPatchingHiddenProcess -FilePath $h -ArgumentList @('/S') -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
            foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
            Add-Act ("helper exit={0} ui={1} timeout={2}" -f $r.ExitCode, (($r.UiSeen) -join ';'), $r.TimedOut)
            if ($r.TimedOut -or (@($r.UiSeen).Count -gt 0)) {
                $null = Stop-WingetPatchingStrayInstallerUi
                return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI or timeout on helper.exe' }
            }
        }
    }

    # Registry QuietUninstallString / UninstallString + /S
    $match = if ($Id -match 'ESR') { 'Firefox ESR' } else { 'Mozilla Firefox' }
    foreach ($hit in @(Get-WingetPatchingArpEntries -DisplayNameMatch $match)) {
        $quiet = [string]$hit.QuietUninstallString
        $us = [string]$hit.UninstallString
        $cmd = $null
        $cmdArgs = @()
        if ($quiet) {
            if ($quiet -match '^"([^"]+)"\s*(.*)$') { $cmd = $Matches[1]; $cmdArgs = @($Matches[2].Trim() -split '\s+' | Where-Object { $_ }) }
            elseif ($quiet -match '^(\S+)\s*(.*)$') { $cmd = $Matches[1]; $cmdArgs = @($Matches[2].Trim() -split '\s+' | Where-Object { $_ }) }
        }
        elseif ($us) {
            if ($us -match '(?i)helper\.exe') {
                if ($us -match '"([^"]+helper\.exe)"') { $cmd = $Matches[1]; $cmdArgs = @('/S') }
                elseif ($us -match '([^\s"]+helper\.exe)') { $cmd = $Matches[1]; $cmdArgs = @('/S') }
            }
        }
        if ($cmd -and (Test-Path -LiteralPath $cmd)) {
            if ($cmdArgs -notcontains '/S' -and $cmdArgs -notcontains '-ms' -and ($cmd -match '(?i)helper')) {
                $cmdArgs = @('/S') + @($cmdArgs | Where-Object { $_ -and $_ -ne '/S' })
            }
            Add-Act "ARP silent $cmd $($cmdArgs -join ' ')"
            $r = Invoke-WingetPatchingHiddenProcess -FilePath $cmd -ArgumentList $cmdArgs -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
            foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
            Add-Act ("ARP exit={0} ui={1}" -f $r.ExitCode, (($r.UiSeen) -join ';'))
            if ($r.TimedOut -or (@($r.UiSeen).Count -gt 0)) {
                $null = Stop-WingetPatchingStrayInstallerUi
                return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI or timeout on ARP uninstall' }
            }
        }
        # MSI product code
        if ($hit.PSChildName -match '^\{[0-9A-Fa-f\-]+\}$') {
            Add-Act "msiexec /x $($hit.PSChildName) /qn"
            $r = Invoke-WingetPatchingHiddenProcess -FilePath "$env:SystemRoot\System32\msiexec.exe" `
                -ArgumentList @('/x', $hit.PSChildName, '/qn', '/norestart') -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
            foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
            Add-Act ("msiexec exit={0}" -f $r.ExitCode)
            if ($r.TimedOut -or (@($r.UiSeen).Count -gt 0)) {
                $null = Stop-WingetPatchingStrayInstallerUi
                return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI or timeout on msiexec' }
            }
        }
    }

    Add-Act "winget uninstall --silent $Id"
    $wg = Invoke-WingetPatchingSilentWingetUninstall -Id $Id -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
    foreach ($u in @($wg.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
    Add-Act ("winget exit={0} ui={1}" -f $wg.ExitCode, (($wg.UiSeen) -join ';'))
    if ($wg.TimedOut -or (@($wg.UiSeen).Count -gt 0)) {
        $null = Stop-WingetPatchingStrayInstallerUi
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI or timeout on winget' }
    }

    # Leftover cleanup (no UI)
    foreach ($dir in @(
            (Join-Path ${env:ProgramFiles} 'Mozilla Firefox'),
            (Join-Path ${env:ProgramFiles(x86)} 'Mozilla Firefox'),
            (Join-Path ${env:ProgramFiles} 'Mozilla Firefox ESR'),
            (Join-Path ${env:ProgramFiles(x86)} 'Mozilla Firefox ESR'),
            (Join-Path ${env:ProgramFiles} 'Mozilla Maintenance Service'),
            (Join-Path ${env:ProgramFiles(x86)} 'Mozilla Maintenance Service'),
            (Join-Path $env:LOCALAPPDATA 'Mozilla Firefox'),
            (Join-Path $env:LOCALAPPDATA 'Mozilla Firefox ESR')
        )) {
        if (Test-Path -LiteralPath $dir) {
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
            Add-Act "removed leftover dir $dir"
        }
    }
    Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
        $_.TaskName -match '(?i)firefox|mozilla'
    } | ForEach-Object {
        Unregister-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -Confirm:$false -ErrorAction SilentlyContinue
        Add-Act "unregistered task $($_.TaskPath)$($_.TaskName)"
    }

    $left = @(Get-WingetPatchingArpEntries -DisplayNameMatch $match)
    $ok = ($left.Count -eq 0)
    if (-not $ok) { Add-Act "ARP still present: $($left.DisplayName -join ', ')" }
    $stray = @(Get-WingetPatchingVisibleUninstallerWindows)
    if ($stray.Count -gt 0) {
        $null = Stop-WingetPatchingStrayInstallerUi
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray() + ($stray | ForEach-Object { $_.MainWindowTitle })); FailReason = 'stray UI after cleanup' }
    }
    return [pscustomobject]@{ Ok = $ok; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = $(if ($ok) { $null } else { 'ARP leftovers' }) }
}

function Uninstall-WingetPatchingAdobeReaderSilent {
    <#
    .SYNOPSIS
      Ordered silent Adobe Acrobat Reader removal. Never shows UI.
    #>
    param(
        [string]$Id = 'Adobe.Acrobat.Reader.64-bit',
        [string]$LogPath = '',
        [int]$TimeoutSeconds = 300
    )
    $actions = New-Object System.Collections.ArrayList
    $uiAny = New-Object System.Collections.ArrayList
    function Add-Act([string]$m) { [void]$actions.Add($m) }

    Stop-WingetPatchingNamedProcesses -Names @('AcroRd32', 'Acrobat', 'AdobeARM', 'armsvc', 'adobe_licensing_wf', 'AdobeDesktopService')
    Add-Act 'killed Acrobat/ARM processes'

    # Prefer MSI product codes from ARP (Reader installs often leave MSI entries)
    $hits = @(Get-WingetPatchingArpEntries -DisplayNameMatch 'Adobe Acrobat')
    foreach ($hit in $hits) {
        if ($hit.PSChildName -match '^\{[0-9A-Fa-f\-]+\}$') {
            Add-Act "msiexec /x $($hit.PSChildName) /qn ($($hit.DisplayName))"
            $r = Invoke-WingetPatchingHiddenProcess -FilePath "$env:SystemRoot\System32\msiexec.exe" `
                -ArgumentList @('/x', $hit.PSChildName, '/qn', '/norestart') -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
            foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
            Add-Act ("msiexec exit={0} ui={1}" -f $r.ExitCode, (($r.UiSeen) -join ';'))
            if ($r.TimedOut -or (@($r.UiSeen).Count -gt 0)) {
                $null = Stop-WingetPatchingStrayInstallerUi
                return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI/timeout msiexec Adobe' }
            }
        }
        $quiet = [string]$hit.QuietUninstallString
        if ($quiet -and $quiet -match '(?i)msiexec') {
            # already handled via product code usually
        }
    }

    Add-Act "winget uninstall --silent $Id"
    $wg = Invoke-WingetPatchingSilentWingetUninstall -Id $Id -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
    foreach ($u in @($wg.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
    Add-Act ("winget exit={0} ui={1}" -f $wg.ExitCode, (($wg.UiSeen) -join ';'))
    if ($wg.TimedOut -or (@($wg.UiSeen).Count -gt 0)) {
        $null = Stop-WingetPatchingStrayInstallerUi
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI/timeout winget Adobe' }
    }

    # Also try 32-bit id if present
    if ($Id -match '64-bit') {
        $wg32 = Invoke-WingetPatchingSilentWingetUninstall -Id 'Adobe.Acrobat.Reader.32-bit' -TimeoutSeconds 120 -LogPath $LogPath
        Add-Act ("winget 32-bit exit={0}" -f $wg32.ExitCode)
        foreach ($u in @($wg32.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
        if ($wg32.TimedOut -or (@($wg32.UiSeen).Count -gt 0)) {
            $null = Stop-WingetPatchingStrayInstallerUi
            return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI/timeout winget Adobe 32-bit' }
        }
    }

    foreach ($dir in @(
            (Join-Path ${env:ProgramFiles} 'Adobe\Acrobat DC'),
            (Join-Path ${env:ProgramFiles(x86)} 'Adobe\Acrobat Reader DC'),
            (Join-Path ${env:ProgramFiles(x86)} 'Adobe\Acrobat DC'),
            (Join-Path ${env:ProgramFiles(x86)} 'Common Files\Adobe\ARM'),
            (Join-Path ${env:ProgramFiles} 'Common Files\Adobe\ARM')
        )) {
        if (Test-Path -LiteralPath $dir) {
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
            Add-Act "removed $dir"
        }
    }
    Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '(?i)AdobeARMservice|Adobe Acrobat Update' } | ForEach-Object {
        try {
            Stop-Service -Name $_.Name -Force -ErrorAction SilentlyContinue
            Set-Service -Name $_.Name -StartupType Disabled -ErrorAction SilentlyContinue
            Add-Act "stopped service $($_.Name)"
        }
        catch { }
    }
    Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
        $_.TaskName -match '(?i)Adobe|Acrobat|ARM'
    } | ForEach-Object {
        Unregister-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -Confirm:$false -ErrorAction SilentlyContinue
        Add-Act "unregistered $($_.TaskPath)$($_.TaskName)"
    }

    $left = @(Get-WingetPatchingArpEntries -DisplayNameMatch 'Adobe Acrobat')
    $ok = ($left.Count -eq 0)
    $stray = @(Get-WingetPatchingVisibleUninstallerWindows)
    if ($stray.Count -gt 0) {
        $null = Stop-WingetPatchingStrayInstallerUi
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'stray UI after Adobe cleanup' }
    }
    return [pscustomobject]@{ Ok = $ok; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = $(if ($ok) { $null } else { 'ARP leftovers' }) }
}

function Uninstall-WingetPatchingGenericSilent {
    param(
        [Parameter(Mandatory)][string]$Id,
        [string]$DisplayNameMatch = '',
        [string[]]$KillProcesses = @(),
        [string[]]$SilentUninstallRelPaths = @(),  # e.g. 'Notepad++\uninstall.exe'
        [string[]]$SilentArgs = @('/S'),
        [string]$LogPath = '',
        [int]$TimeoutSeconds = 180
    )
    $actions = New-Object System.Collections.ArrayList
    $uiAny = New-Object System.Collections.ArrayList
    function Add-Act([string]$m) { [void]$actions.Add($m) }

    Stop-WingetPatchingNamedProcesses -Names $KillProcesses
    Add-Act ("killed {0}" -f ($KillProcesses -join ','))

    foreach ($rel in $SilentUninstallRelPaths) {
        foreach ($root in @(${env:ProgramFiles}, ${env:ProgramFiles(x86)})) {
            $exe = Join-Path $root $rel
            if (Test-Path -LiteralPath $exe) {
                Add-Act "$exe $($SilentArgs -join ' ')"
                $r = Invoke-WingetPatchingHiddenProcess -FilePath $exe -ArgumentList $SilentArgs -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
                foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
                if ($r.TimedOut -or (@($r.UiSeen).Count -gt 0)) {
                    $null = Stop-WingetPatchingStrayInstallerUi
                    return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = "UI/timeout $exe" }
                }
            }
        }
    }

    if ($DisplayNameMatch) {
        foreach ($hit in @(Get-WingetPatchingArpEntries -DisplayNameMatch $DisplayNameMatch)) {
            if ($hit.PSChildName -match '^\{[0-9A-Fa-f\-]+\}$') {
                $r = Invoke-WingetPatchingHiddenProcess -FilePath "$env:SystemRoot\System32\msiexec.exe" `
                    -ArgumentList @('/x', $hit.PSChildName, '/qn', '/norestart') -TimeoutSeconds $TimeoutSeconds
                foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
                # Do not embed GUID braces in -f format strings (PS treats {…} as placeholders).
                Add-Act ("msiexec /x {0} exit={1}" -f $hit.PSChildName, $r.ExitCode)
                if ($r.TimedOut -or (@($r.UiSeen).Count -gt 0)) {
                    $null = Stop-WingetPatchingStrayInstallerUi
                    return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI/timeout msiexec' }
                }
            }
        }
    }

    $wg = Invoke-WingetPatchingSilentWingetUninstall -Id $Id -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
    foreach ($u in @($wg.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
    Add-Act ("winget exit={0}" -f $wg.ExitCode)
    if ($wg.TimedOut -or (@($wg.UiSeen).Count -gt 0)) {
        $null = Stop-WingetPatchingStrayInstallerUi
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI/timeout winget' }
    }

    $left = @()
    if ($DisplayNameMatch) { $left = @(Get-WingetPatchingArpEntries -DisplayNameMatch $DisplayNameMatch) }
    $ok = ($left.Count -eq 0)
    $stray = @(Get-WingetPatchingVisibleUninstallerWindows)
    if ($stray.Count -gt 0) {
        $null = Stop-WingetPatchingStrayInstallerUi
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'stray UI' }
    }
    return [pscustomobject]@{ Ok = $ok; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = $(if ($ok) { $null } else { 'ARP leftovers' }) }
}

function Install-WingetPatchingAdobeReaderSilent {
    <#
    .SYNOPSIS
      Silent install Adobe Acrobat Reader 64-bit for tests (no bootstrapper UI).
    #>
    param(
        [string]$Id = 'Adobe.Acrobat.Reader.64-bit',
        [int]$TimeoutSeconds = 600,
        [string]$LogPath = ''
    )
    $actions = New-Object System.Collections.ArrayList
    # Download via winget download then run with silent switches if possible; else winget install --silent
    $args = @(
        'install', '--id', $Id, '--exact', '--silent', '--disable-interactivity',
        '--accept-package-agreements', '--accept-source-agreements', '--scope', 'machine', '--force'
    )
    $stdout = Join-Path $env:TEMP ("wp-adobe-in-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    $stderr = Join-Path $env:TEMP ("wp-adobe-in-err-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $uiSeen = New-Object System.Collections.ArrayList
    try {
        $p = Start-Process -FilePath 'winget.exe' -ArgumentList $args -PassThru -WindowStyle Hidden `
            -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        while (-not $p.HasExited) {
            foreach ($u in @(Get-WingetPatchingVisibleUninstallerWindows)) {
                # Adobe "Preparing installation / Extracting" counts as UI FAIL for silent
                $key = "{0}|{1}" -f $u.ProcessName, $u.MainWindowTitle
                if (-not ($uiSeen | Where-Object { $_ -eq $key })) { [void]$uiSeen.Add($key) }
            }
            if ((Get-Date) -ge $deadline) {
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
                $null = Stop-WingetPatchingStrayInstallerUi
                return [pscustomobject]@{
                    Ok = $false; ExitCode = -9; TimedOut = $true
                    DurationSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
                    UiSeen = @($uiSeen.ToArray()); Actions = @('winget install --silent timeout')
                }
            }
            Start-Sleep -Milliseconds 500
            try { $p.Refresh() } catch { break }
        }
        $sw.Stop()
        if (@($uiSeen).Count -gt 0) {
            $null = Stop-WingetPatchingStrayInstallerUi
            return [pscustomobject]@{
                Ok = $false; ExitCode = [int]$p.ExitCode; TimedOut = $false
                DurationSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
                UiSeen = @($uiSeen.ToArray()); Actions = @('winget install showed UI')
            }
        }
        return [pscustomobject]@{
            Ok = ($p.ExitCode -eq 0)
            ExitCode = [int]$p.ExitCode
            TimedOut = $false
            DurationSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
            UiSeen = @()
            Actions = @("winget install --silent exit=$($p.ExitCode)")
        }
    }
    finally {
        Remove-Item -LiteralPath $stdout, $stderr -Force -ErrorAction SilentlyContinue
    }
}
