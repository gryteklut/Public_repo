#Requires -Version 5.1
<#
.SYNOPSIS
  Fully silent uninstall helpers for removal-list apps (Adobe Reader, NPP, 7-Zip, WinRAR, Store/MSIX).
.DESCRIPTION
  Never launches UI. Resolves winget.exe for SYSTEM (App Installer path, not the user alias).
  Finds installed packages by display-name substring on winget list, then uninstalls every matching ID
  (including MSIX\... and Store ids). Appx/MSIX fallback for all users. Times out and kills stray
  installer/uninstaller windows. Unrelated windows (for example Notepad editing removal_list.json) are ignored.
#>

function Stop-WauConfigDeployerNamedProcesses {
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

function ConvertFrom-WauConfigDeployerDisplayNameQuery {
    <#
    .SYNOPSIS
      Turn a removal_list displayNameMatch regex into a plain substring for winget list / Select-String.
    #>
    param([string]$DisplayNameMatch)
    if ([string]::IsNullOrWhiteSpace($DisplayNameMatch)) { return '' }
    $q = [string]$DisplayNameMatch
    $q = $q -replace '\\([\+\.\(\)\[\]\{\}\|\?\*\^\$\\])', '$1'
    $q = $q -replace '[\^\$]', ''
    return $q.Trim()
}

function Test-WauConfigDeployerUninstallerWindow {
    <#
    .SYNOPSIS
      True only for installer/uninstaller UI. Editors and unrelated titles are ignored.
    #>
    param(
        [string]$ProcessName = '',
        [string]$MainWindowTitle = ''
    )
    if ([string]::IsNullOrWhiteSpace($MainWindowTitle)) { return $false }

    $proc = [string]$ProcessName
    $title = [string]$MainWindowTitle

    # Plain Notepad / code editors must never count as uninstall UI, even if the title
    # contains removal_list.json or an app name.
    if ($proc -match '^(?i)(notepad|wordpad|code|cursor|devenv|notepad2|notepad3)$') {
        return $false
    }
    if ($title -match '(?i)removal_list\.json|config\.json|excluded_apps\.txt') {
        return $false
    }

    $installerProc = '(?i)^(helper|un_a|au_|setup|msiexec|uninstall|sfx|acrord32|acrobat|adobe_?setup|7z|7zg)$'
    $installerTitle = '(?i)(uninstall|uninstallation|setup|installing|preparing to (install|uninstall)|windows installer|7-zip installer|winrar.*(setup|uninstall))'
    $nppInstallerTitle = '(?i)(uninstall|setup|installer)'

    if ($proc -match $installerProc) { return $true }
    if ($proc -match '^(?i)notepad\+\+$' -and $title -match $nppInstallerTitle) { return $true }
    if ($proc -match '^(?i)(winrar|rar)$' -and $title -match '(?i)(uninstall|setup|install)') { return $true }
    if ($title -match $installerTitle) { return $true }
    return $false
}

function Get-WauConfigDeployerVisibleUninstallerWindows {
    <#
    .SYNOPSIS
      Return processes that look like installer/uninstaller UI (non-zero main window).
    #>
    $hits = New-Object System.Collections.ArrayList
    Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.MainWindowHandle -ne [IntPtr]::Zero -and $_.MainWindowTitle
    } | ForEach-Object {
        if (Test-WauConfigDeployerUninstallerWindow -ProcessName $_.ProcessName -MainWindowTitle $_.MainWindowTitle) {
            [void]$hits.Add([pscustomobject]@{
                    Id              = $_.Id
                    ProcessName     = $_.ProcessName
                    MainWindowTitle = $_.MainWindowTitle
                })
        }
    }
    return @($hits.ToArray())
}

function Get-WauConfigDeployerActiveKillProcesses {
    if ($null -eq $script:WauConfigDeployerActiveKillProcesses) { return @() }
    return @($script:WauConfigDeployerActiveKillProcesses)
}

function Set-WauConfigDeployerActiveKillProcesses {
    param([string[]]$KillProcesses = @())
    $script:WauConfigDeployerActiveKillProcesses = @($KillProcesses | Where-Object { $_ })
}

function New-WauConfigDeployerOutcome {
    param(
        [bool]$Ok,
        [object[]]$Actions = @(),
        [object[]]$UiSeen = @(),
        [string]$FailReason = $null,
        [object[]]$MatchRows = $null
    )
    $outcome = [pscustomobject]@{
        Ok         = $Ok
        Actions    = @($Actions)
        UiSeen     = @($UiSeen)
        FailReason = $FailReason
    }
    if ($PSBoundParameters.ContainsKey('MatchRows')) {
        $outcome | Add-Member -NotePropertyName Matches -NotePropertyValue @($MatchRows)
    }
    return $outcome
}

function Test-WauConfigDeployerUiFail {
    param($Result)
    if (-not $Result) { return $false }
    if ($Result.TimedOut) { return $true }
    return (@($Result.UiSeen).Count -gt 0)
}

function Stop-WauConfigDeployerStrayInstallerUi {
    param([string[]]$KillProcesses = @())
    if (-not $PSBoundParameters.ContainsKey('KillProcesses')) {
        $KillProcesses = @(Get-WauConfigDeployerActiveKillProcesses)
    }
    $allowed = @('msiexec', 'Un_A', 'Au_') + @($KillProcesses | Where-Object { $_ })
    $allowed = @($allowed | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique)
    $killed = @()
    foreach ($p in @(Get-WauConfigDeployerVisibleUninstallerWindows)) {
        if ($allowed -notcontains ([string]$p.ProcessName).ToLowerInvariant()) { continue }
        try {
            Stop-Process -Id $p.Id -Force -ErrorAction Stop
            $killed += ("{0}({1})" -f $p.ProcessName, $p.Id)
        }
        catch { }
    }
    Stop-WauConfigDeployerNamedProcesses -Names $allowed
    return $killed
}

function Invoke-WauConfigDeployerHiddenProcess {
    <#
    .SYNOPSIS
      Start a process hidden, wait up to TimeoutSeconds; on timeout kill process tree + stray UI.
    #>
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [int]$TimeoutSeconds = 180,
        [string[]]$KillProcesses = @()
    )
    if (-not $PSBoundParameters.ContainsKey('KillProcesses')) {
        $KillProcesses = @(Get-WauConfigDeployerActiveKillProcesses)
    }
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
        foreach ($u in @(Get-WauConfigDeployerVisibleUninstallerWindows)) {
            $key = "{0}|{1}" -f $u.ProcessName, $u.MainWindowTitle
            if (-not ($uiSeen | Where-Object { $_ -eq $key })) {
                [void]$uiSeen.Add($key)
            }
        }
        if ((Get-Date) -ge $deadline) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
            $stray = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses $KillProcesses
            $sw.Stop()
            Clear-WauConfigDeployerWingetListCache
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
    Clear-WauConfigDeployerWingetListCache
    # Post-check for leftover UI
    Start-Sleep -Milliseconds 500
    foreach ($u in @(Get-WauConfigDeployerVisibleUninstallerWindows)) {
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

function Get-WauConfigDeployerUninstallRegistryPaths {
    <#
    .SYNOPSIS
      Machine ARP plus every loaded user hive. SYSTEM HKCU is not the interactive user's hive.
    #>
    $paths = New-Object System.Collections.Generic.List[string]
    foreach ($p in @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
        )) {
        [void]$paths.Add($p)
    }
    try {
        if (-not (Get-PSDrive -Name HKU -ErrorAction SilentlyContinue)) {
            $null = New-PSDrive -Name HKU -PSProvider Registry -Root HKEY_USERS -ErrorAction SilentlyContinue
        }
        if (Get-PSDrive -Name HKU -ErrorAction SilentlyContinue) {
            Get-ChildItem -LiteralPath 'HKU:\' -ErrorAction SilentlyContinue | ForEach-Object {
                $sid = [string]$_.PSChildName
                if ($sid -match '^S-1-5-21-\d+-\d+-\d+-\d+$') {
                    [void]$paths.Add(('HKU:\{0}\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -f $sid))
                    [void]$paths.Add(('HKU:\{0}\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -f $sid))
                }
            }
        }
    }
    catch { }
    return @($paths)
}

function Get-WauConfigDeployerArpEntries {
    param([string]$DisplayNameMatch)
    if ([string]::IsNullOrWhiteSpace($DisplayNameMatch)) { return @() }
    $paths = @(Get-WauConfigDeployerUninstallRegistryPaths)
    return @(
        Get-ItemProperty -Path $paths -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -and ($_.DisplayName -match $DisplayNameMatch) }
    )
}

function Test-WauConfigDeployerPackageIdEquals {
    param([string]$Left, [string]$Right)
    if ([string]::IsNullOrWhiteSpace($Left) -or [string]::IsNullOrWhiteSpace($Right)) { return $false }
    return [string]::Equals($Left.Trim(), $Right.Trim(), [StringComparison]::OrdinalIgnoreCase)
}

function Get-WauConfigDeployerWingetCandidatePaths {
    <#
    .SYNOPSIS
      Known winget.exe locations that SYSTEM can execute from the machine App Installer package.
    #>
    $paths = New-Object System.Collections.Generic.List[string]
    function Add-WingetCandidate([string]$Path) {
        if ([string]::IsNullOrWhiteSpace($Path)) { return }
        if (-not $paths.Contains($Path)) { [void]$paths.Add($Path) }
    }

    $programFiles = ${env:ProgramFiles}
    if ([string]::IsNullOrWhiteSpace($programFiles)) { $programFiles = 'C:\Program Files' }
    $windowsApps = '{0}\WindowsApps' -f $programFiles.TrimEnd('\', '/')

    if (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue) {
        try {
            $pkgs = @(Get-AppxPackage -AllUsers -Name 'Microsoft.DesktopAppInstaller' -ErrorAction SilentlyContinue)
            if ($pkgs.Count -eq 0) {
                $pkgs = @(Get-AppxPackage -Name 'Microsoft.DesktopAppInstaller' -ErrorAction SilentlyContinue)
            }
            foreach ($pkg in @($pkgs | Sort-Object { $_.Version } -Descending)) {
                if ($pkg.InstallLocation) {
                    Add-WingetCandidate (Join-Path $pkg.InstallLocation 'winget.exe')
                    Add-WingetCandidate (Join-Path $pkg.InstallLocation 'AppInstallerCLI.exe')
                }
            }
        }
        catch { }
    }

    try {
        if (Test-Path -LiteralPath $windowsApps) {
            $dirs = @(Get-ChildItem -LiteralPath $windowsApps -Directory -Filter 'Microsoft.DesktopAppInstaller_*' -ErrorAction SilentlyContinue |
                    Sort-Object Name -Descending)
            foreach ($d in $dirs) {
                Add-WingetCandidate ('{0}\winget.exe' -f $d.FullName)
                Add-WingetCandidate ('{0}\AppInstallerCLI.exe' -f $d.FullName)
            }
            $resolved = @(Resolve-Path -Path ('{0}\Microsoft.DesktopAppInstaller_*_8wekyb3d8bbwe' -f $windowsApps) -ErrorAction SilentlyContinue)
            foreach ($r in @($resolved | Sort-Object Path -Descending)) {
                Add-WingetCandidate ('{0}\winget.exe' -f $r.Path)
                Add-WingetCandidate ('{0}\AppInstallerCLI.exe' -f $r.Path)
            }
        }
    }
    catch { }

    # Always record the well-known App Installer layout so SYSTEM lookup does not depend on listing WindowsApps.
    Add-WingetCandidate ('{0}\Microsoft.DesktopAppInstaller_*_x64__8wekyb3d8bbwe\winget.exe' -f $windowsApps)
    Add-WingetCandidate ('{0}\Microsoft.DesktopAppInstaller_*_x64__8wekyb3d8bbwe\AppInstallerCLI.exe' -f $windowsApps)

    return @($paths)
}

function Get-WauConfigDeployerWingetSignature {
    param([Parameter(Mandatory)][string]$FilePath)
    if (-not (Get-Command Get-AuthenticodeSignature -ErrorAction SilentlyContinue)) {
        return [pscustomobject]@{ Status = 'NotSupported'; SignerCertificate = $null }
    }
    return Get-AuthenticodeSignature -FilePath $FilePath -ErrorAction Stop
}

function Test-WauConfigDeployerTrustedWingetBinary {
    <#
    .SYNOPSIS
      True only for a Microsoft-signed winget under the machine App Installer package.
    #>
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'missing' }
    }
    $programFiles = ${env:ProgramFiles}
    if ([string]::IsNullOrWhiteSpace($programFiles)) { $programFiles = 'C:\Program Files' }
    $full = $Path
    try {
        $resolved = [string](Resolve-Path -LiteralPath $Path -ErrorAction Stop).Path
        if ($resolved) { $full = $resolved }
    }
    catch {
        if ($Path -notmatch '^[A-Za-z]:[\\/]') {
            try { $full = [System.IO.Path]::GetFullPath($Path) } catch { $full = $Path }
        }
    }
    $normalized = ($full -replace '/', '\').TrimEnd('\')
    $prefix = (($programFiles.TrimEnd('\', '/') + '\WindowsApps\Microsoft.DesktopAppInstaller_') -replace '/', '\')
    if (-not $normalized.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'path is not under Program Files\WindowsApps\Microsoft.DesktopAppInstaller_*' }
    }
    try {
        $sig = Get-WauConfigDeployerWingetSignature -FilePath $Path
    }
    catch {
        return [pscustomobject]@{ Ok = $false; Reason = "signature check failed: $($_.Exception.Message)" }
    }
    $subject = ''
    if ($sig.SignerCertificate) { $subject = [string]$sig.SignerCertificate.Subject }
    if ([string]$sig.Status -ne 'Valid' -or $subject -notlike '*O=Microsoft Corporation*') {
        return [pscustomobject]@{ Ok = $false; Reason = ("signature Status={0} Subject={1}" -f $sig.Status, $subject) }
    }
    return [pscustomobject]@{ Ok = $true; Reason = $null }
}

function Get-WauConfigDeployerWingetPath {
    <#
    .SYNOPSIS
      Absolute winget path. SYSTEM scheduled tasks cannot rely on the user execution alias.
    #>
    $candidates = @(Get-WauConfigDeployerWingetCandidatePaths)
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) { $candidates += [string]$cmd.Source }
    foreach ($c in $candidates) {
        if (-not $c -or -not (Test-Path -LiteralPath $c)) { continue }
        $trust = Test-WauConfigDeployerTrustedWingetBinary -Path $c
        if ($trust.Ok) { return $c }
        Write-Warning ("Skipping winget candidate {0}: {1}" -f $c, $trust.Reason)
    }
    Write-Warning 'No trusted machine App Installer winget.exe found'
    return $null
}

function Test-WauConfigDeployerStoreProductId {
    param([string]$Id)
    if ([string]::IsNullOrWhiteSpace($Id)) { return $false }
    # Microsoft Store product ids are 12 characters (9…) or 14 characters (X…).
    return ($Id -match '^(?i)([9][A-Z0-9]{11}|X[A-Z0-9]{13})$')
}

function Test-WauConfigDeployerMsixWingetId {
    param([string]$Id)
    if ([string]::IsNullOrWhiteSpace($Id)) { return $false }
    return ($Id -match '^(?i)MSIX\\')
}

function ConvertFrom-WauConfigDeployerMsixPackageId {
    <#
    .SYNOPSIS
      Parse winget MSIX ids such as MSIX\AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw.
    #>
    param([string]$Id)
    if ([string]::IsNullOrWhiteSpace($Id)) { return $null }
    $full = [string]$Id
    if ($full -match '^(?i)MSIX\\(.+)$') { $full = $Matches[1] }
    if ($full -match '^(?<Name>.+)_(?<Version>\d+\.\d+\.\d+\.\d+)_(?<Arch>x64|x86|arm|arm64|neutral)_(?<Resource>.*)_(?<Publisher>[a-z0-9]+)$') {
        return [pscustomobject]@{
            Name               = $Matches['Name']
            Version            = $Matches['Version']
            Arch               = $Matches['Arch']
            PackageFullName    = $full
            PublisherId        = $Matches['Publisher']
            PackageFamilyName  = ('{0}_{1}' -f $Matches['Name'], $Matches['Publisher'])
            WingetId           = ('MSIX\{0}' -f $full)
        }
    }
    return $null
}

function Get-WauConfigDeployerKnownStoreAppxName {
    param([string]$Id)
    switch -Regex ($Id) {
        '^(?i)XPDP273C0XHQH2$' { return 'AdobeAcrobatReaderCoreApp' }
        '^(?i)Adobe\.ExpressPhotos$' { return 'AdobeSystemsIncorporated.AdobePhotoshopExpress' }
        '^(?i)9WZDNCRFJ27N$' { return 'AdobeSystemsIncorporated.AdobePhotoshopExpress' }
        default {
            $parsed = ConvertFrom-WauConfigDeployerMsixPackageId -Id $Id
            if ($parsed) { return [string]$parsed.Name }
            return $null
        }
    }
}

function ConvertFrom-WauConfigDeployerWingetListText {
    <#
    .SYNOPSIS
      Parse winget list table text into Name / Id / Version / Source rows.
    #>
    param([string]$Text)
    $rows = New-Object System.Collections.ArrayList
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }

    $lines = @($Text -split '\r?\n')
    $sep = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^-{8,}') { $sep = $i; break }
    }
    if ($sep -lt 1) { return @() }
    $header = [string]$lines[$sep - 1]
    $idIdx = $header.IndexOf('Id')
    $verIdx = $header.IndexOf('Version')
    $srcIdx = $header.IndexOf('Source')
    if ($idIdx -lt 1) { return @() }

    for ($i = $sep + 1; $i -lt $lines.Count; $i++) {
        $line = [string]$lines[$i]
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line -match '^(?i)(The following|No installed|Failed )') { continue }
        $name = ''
        $id = ''
        $ver = ''
        $src = ''
        if ($line.Length -gt $idIdx) {
            $name = $line.Substring(0, [Math]::Min($idIdx, $line.Length)).Trim()
            $rest = $line.Substring($idIdx).Trim()
            if ($verIdx -gt $idIdx -and $line.Length -gt $verIdx) {
                $id = $line.Substring($idIdx, $verIdx - $idIdx).Trim()
                if ($srcIdx -gt $verIdx -and $line.Length -gt $srcIdx) {
                    $ver = $line.Substring($verIdx, $srcIdx - $verIdx).Trim()
                    $src = $line.Substring($srcIdx).Trim()
                }
                else {
                    $tail = $line.Substring($verIdx).Trim() -split '\s{2,}'
                    $ver = [string]$tail[0]
                    if ($tail.Count -gt 1) { $src = [string]$tail[-1] }
                }
            }
            else {
                $parts = $rest -split '\s{2,}'
                $id = [string]$parts[0]
                if ($parts.Count -gt 1) { $ver = [string]$parts[1] }
                if ($parts.Count -gt 2) { $src = [string]$parts[-1] }
            }
        }
        if ([string]::IsNullOrWhiteSpace($id)) { continue }
        [void]$rows.Add([pscustomobject]@{
                Name    = $name
                Id      = $id
                Version = $ver
                Source  = $src
                Line    = $line
            })
    }
    return @($rows.ToArray())
}

function ConvertFrom-WauConfigDeployerWingetListJson {
    param([string]$Json)
    $rows = New-Object System.Collections.ArrayList
    if ([string]::IsNullOrWhiteSpace($Json)) { return @() }
    try {
        $obj = $Json | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        return @()
    }
    $packages = @()
    if ($obj -is [System.Array]) { $packages = @($obj) }
    elseif ($obj.Packages) { $packages = @($obj.Packages) }
    elseif ($obj.Sources) {
        foreach ($s in @($obj.Sources)) {
            if ($s.Packages) { $packages += @($s.Packages) }
        }
    }
    foreach ($p in $packages) {
        $id = $null
        $name = $null
        if ($p.Id) { $id = [string]$p.Id }
        elseif ($p.PackageIdentifier) { $id = [string]$p.PackageIdentifier }
        if ($p.Name) { $name = [string]$p.Name }
        elseif ($p.PackageName) { $name = [string]$p.PackageName }
        if ([string]::IsNullOrWhiteSpace($id)) { continue }
        [void]$rows.Add([pscustomobject]@{
                Name    = $name
                Id      = $id
                Version = $(if ($p.Version) { [string]$p.Version } else { '' })
                Source  = $(if ($p.Source) { [string]$p.Source } elseif ($p.SourceName) { [string]$p.SourceName } else { '' })
                Line    = ('{0} {1}' -f $name, $id)
            })
    }
    return @($rows.ToArray())
}

function Invoke-WauConfigDeployerWingetCli {
    param(
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [int]$TimeoutSeconds = 120
    )
    $winget = Get-WauConfigDeployerWingetPath
    if (-not $winget) {
        return [pscustomobject]@{ ExitCode = -1; StdOut = ''; StdErr = 'winget.exe not found'; Path = $null }
    }
    $stdout = Join-Path ([System.IO.Path]::GetTempPath()) ("wau-wg-out-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    $stderr = Join-Path ([System.IO.Path]::GetTempPath()) ("wau-wg-err-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    try {
        $p = Start-Process -FilePath $winget -ArgumentList $ArgumentList -PassThru -WindowStyle Hidden `
            -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
            return [pscustomobject]@{ ExitCode = -9; StdOut = ''; StdErr = 'winget timeout'; Path = $winget }
        }
        $out = Get-Content -LiteralPath $stdout -Raw -ErrorAction SilentlyContinue
        $err = Get-Content -LiteralPath $stderr -Raw -ErrorAction SilentlyContinue
        return [pscustomobject]@{
            ExitCode = [int]$p.ExitCode
            StdOut   = [string]$out
            StdErr   = [string]$err
            Path     = $winget
        }
    }
    catch {
        return [pscustomobject]@{ ExitCode = -1; StdOut = ''; StdErr = $_.Exception.Message; Path = $winget }
    }
    finally {
        Remove-Item -LiteralPath $stdout, $stderr -Force -ErrorAction SilentlyContinue
    }
}

function Clear-WauConfigDeployerWingetListCache {
    $script:WauConfigDeployerWingetListCache = $null
}

function Get-WauConfigDeployerWingetInstalledPackages {
    <#
    .SYNOPSIS
      Installed packages from winget list (JSON when available, else table parse).
      One live lookup is reused until Clear-WauConfigDeployerWingetListCache.
    #>
    if ($null -ne $script:WauConfigDeployerWingetListCache) {
        return @($script:WauConfigDeployerWingetListCache)
    }
    $jsonTry = Invoke-WauConfigDeployerWingetCli -ArgumentList @(
        'list', '--output', 'json', '--disable-interactivity', '--accept-source-agreements'
    ) -TimeoutSeconds 90
    $fromJson = @(ConvertFrom-WauConfigDeployerWingetListJson -Json $jsonTry.StdOut)
    if ($fromJson.Count -gt 0) {
        $script:WauConfigDeployerWingetListCache = @($fromJson)
        return @($fromJson)
    }

    $textTry = Invoke-WauConfigDeployerWingetCli -ArgumentList @(
        'list', '--disable-interactivity', '--accept-source-agreements'
    ) -TimeoutSeconds 90
    $rows = @(ConvertFrom-WauConfigDeployerWingetListText -Text $textTry.StdOut)
    $script:WauConfigDeployerWingetListCache = @($rows)
    return @($rows)
}

function Find-WauConfigDeployerWingetListMatches {
    <#
    .SYNOPSIS
      All winget list rows whose Name (or Id) contains the query. Equivalent to winget list | Select-String.
    .DESCRIPTION
      Returns every match, not only the first.
    #>
    param(
        [Parameter(Mandatory)][string]$Query,
        [object[]]$Packages = $null,
        [string]$ListText = ''
    )
    $plain = ConvertFrom-WauConfigDeployerDisplayNameQuery -DisplayNameMatch $Query
    if ([string]::IsNullOrWhiteSpace($plain)) { $plain = $Query }
    if ([string]::IsNullOrWhiteSpace($plain)) { return @() }

    $rows = @()
    if ($null -ne $Packages) { $rows = @($Packages) }
    elseif (-not [string]::IsNullOrWhiteSpace($ListText)) {
        $rows = @(ConvertFrom-WauConfigDeployerWingetListText -Text $ListText)
        if ($rows.Count -eq 0) { $rows = @(ConvertFrom-WauConfigDeployerWingetListJson -Json $ListText) }
    }
    else {
        $rows = @(Get-WauConfigDeployerWingetInstalledPackages)
    }

    $escaped = [regex]::Escape($plain)
    $hits = @($rows | Where-Object {
            ($_.Name -and ($_.Name -match $escaped)) -or
            ($_.Id -and (($_.Id -match $escaped) -or (Test-WauConfigDeployerPackageIdEquals -Left $_.Id -Right $plain))) -or
            ($_.Line -and ($_.Line | Select-String -Pattern $escaped -Quiet))
        })
    return @($hits)
}

function Get-WauConfigDeployerAppxPackages {
    param(
        [string]$Name = '',
        [string]$PackageFamilyName = '',
        [string]$DisplayNameMatch = ''
    )
    if (-not (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue)) { return @() }
    $pkgs = @()
    try { $pkgs = @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue) } catch { }
    if ($pkgs.Count -eq 0) {
        try { $pkgs = @(Get-AppxPackage -ErrorAction SilentlyContinue) } catch { $pkgs = @() }
    }
    $plain = ConvertFrom-WauConfigDeployerDisplayNameQuery -DisplayNameMatch $DisplayNameMatch
    return @($pkgs | Where-Object {
            $n = [string]$_.Name
            $fam = [string]$_.PackageFamilyName
            ($Name -and ($n -eq $Name)) -or
            ($PackageFamilyName -and ($fam -eq $PackageFamilyName)) -or
            ($plain -and ($n -match [regex]::Escape($plain) -or $fam -match [regex]::Escape($plain))) -or
            ($DisplayNameMatch -and $n -match $DisplayNameMatch)
        })
}

function Uninstall-WauConfigDeployerAppxPackages {
    param(
        [string]$Name = '',
        [string]$PackageFamilyName = '',
        [string]$DisplayNameMatch = ''
    )
    $actions = New-Object System.Collections.ArrayList
    $targets = @(Get-WauConfigDeployerAppxPackages -Name $Name -PackageFamilyName $PackageFamilyName -DisplayNameMatch $DisplayNameMatch)
    foreach ($pkg in $targets) {
        $full = [string]$pkg.PackageFullName
        if ([string]::IsNullOrWhiteSpace($full)) { continue }
        try {
            if (Get-Command Remove-AppxPackage -ErrorAction SilentlyContinue) {
                Remove-AppxPackage -Package $full -AllUsers -ErrorAction Stop
                [void]$actions.Add("Remove-AppxPackage -AllUsers $full")
            }
        }
        catch {
            try {
                Remove-AppxPackage -Package $full -ErrorAction Stop
                [void]$actions.Add("Remove-AppxPackage $full")
            }
            catch {
                [void]$actions.Add("Remove-AppxPackage failed ${full}: $($_.Exception.Message)")
            }
        }
    }

    if (Get-Command Get-AppxProvisionedPackage -ErrorAction SilentlyContinue) {
        try {
            $prov = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object {
                    ($Name -and ($_.DisplayName -eq $Name -or $_.PackageName -like "$Name*")) -or
                    ($PackageFamilyName -and $_.PackageName -like "$PackageFamilyName*")
                })
            foreach ($p in $prov) {
                try {
                    $null = Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName -ErrorAction Stop
                    [void]$actions.Add("Remove-AppxProvisionedPackage $($p.PackageName)")
                }
                catch {
                    [void]$actions.Add("Remove-AppxProvisionedPackage failed $($p.PackageName): $($_.Exception.Message)")
                }
            }
        }
        catch { }
    }
    Clear-WauConfigDeployerWingetListCache
    return @($actions.ToArray())
}

function Get-WauConfigDeployerRemovalProductKey {
    <#
    .SYNOPSIS
      Stable product key so classic / Store / MSIX copies of the same product share one toast.
    #>
    param(
        [string]$Id = '',
        [string]$DisplayNameMatch = '',
        [string]$AppxName = '',
        [string]$NameQuery = ''
    )
    if ($Id -match '^(?i)Adobe\.Acrobat\.Reader' -or
        $Id -match '^(?i)XPDP273C0XHQH2$' -or
        $Id -match '^(?i)MSIX\\AdobeAcrobatReaderCoreApp' -or
        $AppxName -eq 'AdobeAcrobatReaderCoreApp' -or
        $DisplayNameMatch -match '(?i)AdobeAcrobatReaderCoreApp' -or
        $NameQuery -match '(?i)AdobeAcrobatReaderCoreAp') {
        return 'Adobe.Acrobat.Reader.64-bit'
    }
    if ($Id -match '^(?i)Adobe\.ExpressPhotos$' -or
        $Id -match '^(?i)9WZDNCRFJ27N$' -or
        $Id -match '^(?i)MSIX\\AdobeSystemsIncorporated\.AdobePhotoshopExpress' -or
        $AppxName -eq 'AdobeSystemsIncorporated.AdobePhotoshopExpress') {
        return 'Adobe.ExpressPhotos'
    }
    if (-not [string]::IsNullOrWhiteSpace($Id)) { return $Id }
    $fallback = ConvertFrom-WauConfigDeployerDisplayNameQuery -DisplayNameMatch $DisplayNameMatch
    if ($fallback) { return $fallback }
    return 'unknown'
}

function Get-WauConfigDeployerRemainingInstalls {
    <#
    .SYNOPSIS
      Presence check: ARP + Appx + remaining winget list name matches (including MSIX).
    .DESCRIPTION
      Optional -UseArpEntries / -UseAppxPackages / -UseWingetPackages skip live Windows
      lookups so Pester can inject fixtures on Linux.
    #>
    param(
        [string]$Id = '',
        [string]$DisplayNameMatch = '',
        [string]$AppxName = '',
        [string]$PackageFamilyName = '',
        [string]$NameQuery = '',
        [object[]]$ArpEntries = $null,
        [switch]$UseArpEntries,
        [object[]]$AppxPackages = $null,
        [switch]$UseAppxPackages,
        [object[]]$WingetPackages = $null,
        [switch]$UseWingetPackages
    )
    $left = New-Object System.Collections.ArrayList

    if ($DisplayNameMatch) {
        $arpHits = @()
        if ($UseArpEntries) {
            $arpHits = @($ArpEntries | Where-Object { $_.DisplayName -and ($_.DisplayName -match $DisplayNameMatch) })
        }
        else {
            $arpHits = @(Get-WauConfigDeployerArpEntries -DisplayNameMatch $DisplayNameMatch)
        }
        foreach ($hit in $arpHits) {
            [void]$left.Add(('ARP:{0}' -f $hit.DisplayName))
        }
    }

    $appx = $AppxName
    if (-not $appx) { $appx = Get-WauConfigDeployerKnownStoreAppxName -Id $Id }
    $family = $PackageFamilyName
    $parsed = ConvertFrom-WauConfigDeployerMsixPackageId -Id $Id
    if ($parsed) {
        if (-not $appx) { $appx = $parsed.Name }
        if (-not $family) { $family = $parsed.PackageFamilyName }
    }
    $appxHits = @()
    if ($UseAppxPackages) {
        $plain = ConvertFrom-WauConfigDeployerDisplayNameQuery -DisplayNameMatch $DisplayNameMatch
        $appxHits = @($AppxPackages | Where-Object {
                $n = [string]$_.Name
                $fam = [string]$_.PackageFamilyName
                ($appx -and ($n -eq $appx)) -or
                ($family -and ($fam -eq $family)) -or
                ($plain -and ($n -match [regex]::Escape($plain) -or $fam -match [regex]::Escape($plain))) -or
                ($DisplayNameMatch -and $n -match $DisplayNameMatch)
            })
    }
    else {
        $appxHits = @(Get-WauConfigDeployerAppxPackages -Name $appx -PackageFamilyName $family -DisplayNameMatch $DisplayNameMatch)
    }
    foreach ($pkg in $appxHits) {
        [void]$left.Add(('Appx:{0}' -f $pkg.PackageFullName))
    }

    $query = $NameQuery
    if (-not $query) { $query = ConvertFrom-WauConfigDeployerDisplayNameQuery -DisplayNameMatch $DisplayNameMatch }
    if ($query) {
        $find = @{ Query = $query }
        if ($UseWingetPackages) { $find['Packages'] = @($WingetPackages) }
        foreach ($m in @(Find-WauConfigDeployerWingetListMatches @find)) {
            [void]$left.Add(('winget:{0}|{1}' -f $m.Name, $m.Id))
        }
    }
    elseif ($Id) {
        $find = @{ Query = $Id }
        if ($UseWingetPackages) { $find['Packages'] = @($WingetPackages) }
        foreach ($m in @(Find-WauConfigDeployerWingetListMatches @find)) {
            if (Test-WauConfigDeployerPackageIdEquals -Left $m.Id -Right $Id) { [void]$left.Add(('winget:{0}|{1}' -f $m.Name, $m.Id)) }
        }
    }

    # Display-name search misses id-only rows (package id vs display name).
    if ($Id) {
        $idRows = @()
        if ($UseWingetPackages) { $idRows = @($WingetPackages) }
        else { $idRows = @(Get-WauConfigDeployerWingetInstalledPackages) }
        foreach ($m in @($idRows)) {
            $mid = [string]$m.Id
            if (Test-WauConfigDeployerPackageIdEquals -Left $mid -Right $Id) {
                $label = ('winget:{0}|{1}' -f $m.Name, $mid)
                if (-not ($left -contains $label)) { [void]$left.Add($label) }
            }
        }
    }
    return @($left.ToArray())
}

function Invoke-WauConfigDeployerSilentWingetUninstall {
    param(
        [Parameter(Mandatory)][string]$Id,
        [string]$Scope = '',
        [string]$Source = '',
        [int]$TimeoutSeconds = 240,
        [string[]]$KillProcesses = @()
    )
    if (-not $PSBoundParameters.ContainsKey('KillProcesses')) {
        $KillProcesses = @(Get-WauConfigDeployerActiveKillProcesses)
    }
    $winget = Get-WauConfigDeployerWingetPath
    if (-not $winget) {
        return [pscustomobject]@{
            ExitCode = -1; TimedOut = $false; DurationSeconds = 0
            Error = 'winget.exe not found (SYSTEM cannot see user alias)'; UiSeen = @(); StdOut = ''
        }
    }

    $wingetArgs = @(
        'uninstall', '--id', $Id, '--exact', '--silent', '--disable-interactivity',
        '--accept-source-agreements', '--force'
    )
    $isMsixOrStore = (Test-WauConfigDeployerMsixWingetId -Id $Id) -or (Test-WauConfigDeployerStoreProductId -Id $Id)
    if (-not $isMsixOrStore) { $wingetArgs += '--all-versions' }
    if ($Source) { $wingetArgs += @('--source', $Source) }
    elseif (Test-WauConfigDeployerStoreProductId -Id $Id) { $wingetArgs += @('--source', 'msstore') }
    if (-not $isMsixOrStore -and $Scope -in @('machine', 'user')) { $wingetArgs += @('--scope', $Scope) }

    $stdout = Join-Path ([System.IO.Path]::GetTempPath()) ("wp-su-out-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    $stderr = Join-Path ([System.IO.Path]::GetTempPath()) ("wp-su-err-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $uiSeen = New-Object System.Collections.ArrayList
    try {
        $p = Start-Process -FilePath $winget -ArgumentList $wingetArgs -PassThru -WindowStyle Hidden `
            -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        while (-not $p.HasExited) {
            foreach ($u in @(Get-WauConfigDeployerVisibleUninstallerWindows)) {
                $key = "{0}|{1}" -f $u.ProcessName, $u.MainWindowTitle
                if (-not ($uiSeen | Where-Object { $_ -eq $key })) { [void]$uiSeen.Add($key) }
            }
            if ((Get-Date) -ge $deadline) {
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
                $null = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses $KillProcesses
                $sw.Stop()
                Clear-WauConfigDeployerWingetListCache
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
        foreach ($u in @(Get-WauConfigDeployerVisibleUninstallerWindows)) {
            $key = "{0}|{1}" -f $u.ProcessName, $u.MainWindowTitle
            if (-not ($uiSeen | Where-Object { $_ -eq $key })) { [void]$uiSeen.Add($key) }
        }
        $code = -2
        try { $code = [int]$p.ExitCode } catch { }
        Clear-WauConfigDeployerWingetListCache
        return [pscustomobject]@{
            ExitCode        = $code
            TimedOut        = $false
            DurationSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
            Error           = $null
            UiSeen          = @($uiSeen.ToArray())
            StdOut          = [string]$out
        }
    }
    catch {
        $sw.Stop()
        Clear-WauConfigDeployerWingetListCache
        return [pscustomobject]@{
            ExitCode = -1; TimedOut = $false; DurationSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
            Error = $_.Exception.Message; UiSeen = @(); StdOut = ''
        }
    }
    finally {
        Remove-Item -LiteralPath $stdout, $stderr -Force -ErrorAction SilentlyContinue
    }
}

function Uninstall-WauConfigDeployerWingetListMatches {
    <#
    .SYNOPSIS
      Search winget list by name and silently uninstall every matching ID.
    #>
    param(
        [Parameter(Mandatory)][string]$Query,
        [int]$TimeoutSeconds = 240,
        [string]$SkipIdMatch = '',
        [string]$SkipNameMatch = ''
    )
    $actions = New-Object System.Collections.ArrayList
    $uiAny = New-Object System.Collections.ArrayList
    $hits = @(Find-WauConfigDeployerWingetListMatches -Query $Query)
    [void]$actions.Add(("winget list search '{0}' hits={1}" -f $Query, $hits.Count))
    foreach ($m in $hits) {
        $id = [string]$m.Id
        $name = [string]$m.Name
        if (($SkipIdMatch -and $id -match $SkipIdMatch) -or ($SkipNameMatch -and $name -match $SkipNameMatch)) {
            [void]$actions.Add(("skipped licensed package {0} (name={1})" -f $id, $name))
            continue
        }
        $src = [string]$m.Source
        if ((Test-WauConfigDeployerStoreProductId -Id $m.Id) -and -not $src) { $src = 'msstore' }
        [void]$actions.Add(("winget uninstall --id {0} (name={1})" -f $m.Id, $m.Name))
        $wg = Invoke-WauConfigDeployerSilentWingetUninstall -Id $m.Id -Source $src -TimeoutSeconds $TimeoutSeconds
        foreach ($u in @($wg.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
        [void]$actions.Add(("winget {0} exit={1} ui={2} err={3}" -f $m.Id, $wg.ExitCode, (($wg.UiSeen) -join ';'), $wg.Error))
        if (Test-WauConfigDeployerUiFail -Result $wg) {
            $null = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses @(Get-WauConfigDeployerActiveKillProcesses)
            return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason 'UI or timeout on winget list uninstall' -MatchRows $hits)
        }
    }
    return (New-WauConfigDeployerOutcome -Ok $true -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason $null -MatchRows $hits)
}

function Uninstall-WauConfigDeployerStoreMsixSilent {
    <#
    .SYNOPSIS
      Remove Store/MSIX packages discovered by winget list name search, then Appx fallback.
    #>
    param(
        [string]$Id = '',
        [string]$DisplayNameMatch = '',
        [string]$AppxName = '',
        [string]$PackageFamilyName = '',
        [string]$NameQuery = '',
        [string[]]$KillProcesses = @(),
        [int]$TimeoutSeconds = 180
    )
    $actions = New-Object System.Collections.ArrayList
    $uiAny = New-Object System.Collections.ArrayList
    function Add-Act([string]$m) { [void]$actions.Add($m) }

    Set-WauConfigDeployerActiveKillProcesses -KillProcesses $KillProcesses
    Stop-WauConfigDeployerNamedProcesses -Names $KillProcesses
    Add-Act ("killed {0}" -f ($KillProcesses -join ','))

    $query = $NameQuery
    if (-not $query) { $query = ConvertFrom-WauConfigDeployerDisplayNameQuery -DisplayNameMatch $DisplayNameMatch }

    $search = [pscustomobject]@{ Ok = $true; Actions = @(); UiSeen = @(); FailReason = $null; Matches = @() }
    if ($query) {
        $search = Uninstall-WauConfigDeployerWingetListMatches -Query $query -TimeoutSeconds $TimeoutSeconds
        foreach ($a in @($search.Actions)) { Add-Act $a }
        foreach ($u in @($search.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
        if (-not $search.Ok) {
            return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason $search.FailReason)
        }
    }

    if ($Id -and -not (@($search.Matches) | Where-Object { Test-WauConfigDeployerPackageIdEquals -Left $_.Id -Right $Id })) {
        Add-Act "winget uninstall listed id $Id"
        $src = ''
        if (Test-WauConfigDeployerStoreProductId -Id $Id) { $src = 'msstore' }
        $wg = Invoke-WauConfigDeployerSilentWingetUninstall -Id $Id -Source $src -TimeoutSeconds $TimeoutSeconds
        foreach ($u in @($wg.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
        Add-Act ("winget listed-id exit={0}" -f $wg.ExitCode)
        if (Test-WauConfigDeployerUiFail -Result $wg) {
            $null = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses @(Get-WauConfigDeployerActiveKillProcesses)
            return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason 'UI or timeout on winget listed id')
        }
    }

    $appx = $AppxName
    if (-not $appx) { $appx = Get-WauConfigDeployerKnownStoreAppxName -Id $Id }
    $parsed = ConvertFrom-WauConfigDeployerMsixPackageId -Id $Id
    $family = $PackageFamilyName
    if ($parsed) {
        if (-not $appx) { $appx = $parsed.Name }
        if (-not $family) { $family = $parsed.PackageFamilyName }
    }
    foreach ($a in @(Uninstall-WauConfigDeployerAppxPackages -Name $appx -PackageFamilyName $family -DisplayNameMatch $DisplayNameMatch)) {
        Add-Act $a
    }

    $left = @(Get-WauConfigDeployerRemainingInstalls -Id $Id -DisplayNameMatch $DisplayNameMatch -AppxName $appx -PackageFamilyName $family -NameQuery $query)
    $ok = ($left.Count -eq 0)
    if (-not $ok) { Add-Act ("still present: {0}" -f ($left -join ', ')) }
    $stray = @(Get-WauConfigDeployerVisibleUninstallerWindows)
    if ($stray.Count -gt 0) {
        $null = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses @(Get-WauConfigDeployerActiveKillProcesses)
        return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray() + ($stray | ForEach-Object { $_.MainWindowTitle })) -FailReason 'stray UI after Store/MSIX cleanup')
    }
    return (New-WauConfigDeployerOutcome -Ok $ok -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason $(if ($ok) { $null } else { 'Appx/winget leftovers' }))
}

function Test-WauConfigDeployerLicensedAcrobatPresent {
    <#
    .SYNOPSIS
      True when Acrobat Pro or Standard is installed. Reader and Pro can share the display name Adobe Acrobat.
    #>
    param(
        [object[]]$ArpEntries = $null,
        [switch]$UseArpEntries,
        [object[]]$WingetPackages = $null,
        [switch]$UseWingetPackages
    )
    $pkgs = @()
    if ($UseWingetPackages) { $pkgs = @($WingetPackages) }
    else { $pkgs = @(Get-WauConfigDeployerWingetInstalledPackages) }
    foreach ($p in $pkgs) {
        $id = [string]$p.Id
        $name = [string]$p.Name
        if ($id -match '(?i)^Adobe\.Acrobat\.(Pro|Standard)') { return $true }
        if ($name -match '(?i)Acrobat (Pro|Standard)') { return $true }
    }
    $arp = @()
    if ($UseArpEntries) { $arp = @($ArpEntries) }
    else { $arp = @(Get-WauConfigDeployerArpEntries -DisplayNameMatch 'Acrobat') }
    foreach ($e in $arp) {
        if ([string]$e.DisplayName -match '(?i)Acrobat (Pro|Standard)') { return $true }
    }
    return $false
}

function Uninstall-WauConfigDeployerAdobeReaderSilent {
    <#
    .SYNOPSIS
      Ordered silent Adobe Acrobat Reader removal. Never shows UI.
    #>
    param(
        [string]$Id = 'Adobe.Acrobat.Reader.64-bit',
        [int]$TimeoutSeconds = 300
    )
    $actions = New-Object System.Collections.ArrayList
    $uiAny = New-Object System.Collections.ArrayList
    function Add-Act([string]$m) { [void]$actions.Add($m) }

    if (Test-WauConfigDeployerLicensedAcrobatPresent) {
        Add-Act 'licensed Acrobat present; skipped Reader removal'
        return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @() -FailReason 'licensed Acrobat present; skipped Reader removal')
    }

    $adobeKills = @('AcroRd32', 'Acrobat', 'AdobeARM', 'armsvc', 'adobe_licensing_wf')
    Set-WauConfigDeployerActiveKillProcesses -KillProcesses $adobeKills
    Stop-WauConfigDeployerNamedProcesses -Names $adobeKills
    Add-Act 'killed Acrobat/ARM processes'

    $hits = @(Get-WauConfigDeployerArpEntries -DisplayNameMatch 'Adobe Acrobat')
    foreach ($hit in $hits) {
        if ([string]$hit.DisplayName -match '(?i)Acrobat (Pro|Standard)') { continue }
        if ($hit.PSChildName -match '^\{[0-9A-Fa-f\-]+\}$') {
            Add-Act "msiexec /x $($hit.PSChildName) /qn ($($hit.DisplayName))"
            $r = Invoke-WauConfigDeployerHiddenProcess -FilePath "$env:SystemRoot\System32\msiexec.exe" `
                -ArgumentList @('/x', $hit.PSChildName, '/qn', '/norestart') -TimeoutSeconds $TimeoutSeconds
            foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
            Add-Act ("msiexec exit={0} ui={1}" -f $r.ExitCode, (($r.UiSeen) -join ';'))
            if (Test-WauConfigDeployerUiFail -Result $r) {
                $null = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses @(Get-WauConfigDeployerActiveKillProcesses)
                return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason 'UI/timeout msiexec Adobe')
            }
        }
    }

    $search = Uninstall-WauConfigDeployerWingetListMatches -Query 'Adobe Acrobat' -TimeoutSeconds $TimeoutSeconds `
        -SkipIdMatch '(?i)^Adobe\.Acrobat\.(Pro|Standard)' -SkipNameMatch '(?i)Acrobat (Pro|Standard)'
    foreach ($a in @($search.Actions)) { Add-Act $a }
    foreach ($u in @($search.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
    if (-not $search.Ok) {
        return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason $search.FailReason)
    }

    $coreSearch = Uninstall-WauConfigDeployerWingetListMatches -Query 'AdobeAcrobatReaderCoreAp' -TimeoutSeconds $TimeoutSeconds
    foreach ($a in @($coreSearch.Actions)) { Add-Act $a }
    foreach ($u in @($coreSearch.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
    if (-not $coreSearch.Ok) {
        return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason $coreSearch.FailReason)
    }
    $storeReader = Invoke-WauConfigDeployerSilentWingetUninstall -Id 'XPDP273C0XHQH2' -Source 'msstore' -TimeoutSeconds $TimeoutSeconds
    Add-Act ("winget msstore XPDP273C0XHQH2 exit={0}" -f $storeReader.ExitCode)
    foreach ($u in @($storeReader.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
    if (Test-WauConfigDeployerUiFail -Result $storeReader) {
        $null = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses @(Get-WauConfigDeployerActiveKillProcesses)
        return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason 'UI/timeout Store Adobe Reader')
    }
    foreach ($a in @(Uninstall-WauConfigDeployerAppxPackages -Name 'AdobeAcrobatReaderCoreApp' -DisplayNameMatch 'AdobeAcrobatReaderCoreApp')) {
        Add-Act $a
    }

    if ($Id -match '64-bit') {
        $wg32 = Invoke-WauConfigDeployerSilentWingetUninstall -Id 'Adobe.Acrobat.Reader.32-bit' -TimeoutSeconds 120
        Add-Act ("winget 32-bit exit={0}" -f $wg32.ExitCode)
        foreach ($u in @($wg32.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
        if (Test-WauConfigDeployerUiFail -Result $wg32) {
            $null = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses @(Get-WauConfigDeployerActiveKillProcesses)
            return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason 'UI/timeout winget Adobe 32-bit')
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
        $_.TaskName -match '^Adobe Acrobat Update Task$'
    } | ForEach-Object {
        Unregister-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -Confirm:$false -ErrorAction SilentlyContinue
        Add-Act "unregistered $($_.TaskPath)$($_.TaskName)"
    }

    $left = @(Get-WauConfigDeployerRemainingInstalls -Id $Id -DisplayNameMatch 'Adobe Acrobat' -AppxName 'AdobeAcrobatReaderCoreApp' -NameQuery 'Adobe Acrobat')
    $left += @(Get-WauConfigDeployerRemainingInstalls -Id 'XPDP273C0XHQH2' -DisplayNameMatch 'AdobeAcrobatReaderCoreApp' -AppxName 'AdobeAcrobatReaderCoreApp' -NameQuery 'AdobeAcrobatReaderCoreAp')
    $left = @($left | Select-Object -Unique)
    if ($left.Count -gt 0 -and -not (Test-WauConfigDeployerLicensedAcrobatPresent)) {
        foreach ($dir in @(
                (Join-Path ${env:ProgramFiles} 'Adobe\Acrobat DC'),
                (Join-Path ${env:ProgramFiles(x86)} 'Adobe\Acrobat Reader DC'),
                (Join-Path ${env:ProgramFiles(x86)} 'Adobe\Acrobat DC')
            )) {
            if ($dir -and (Test-Path -LiteralPath $dir)) {
                Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
                Add-Act "removed leftover $dir"
            }
        }
        $left = @(Get-WauConfigDeployerRemainingInstalls -Id $Id -DisplayNameMatch 'Adobe Acrobat' -AppxName 'AdobeAcrobatReaderCoreApp' -NameQuery 'Adobe Acrobat')
        $left += @(Get-WauConfigDeployerRemainingInstalls -Id 'XPDP273C0XHQH2' -DisplayNameMatch 'AdobeAcrobatReaderCoreApp' -AppxName 'AdobeAcrobatReaderCoreApp' -NameQuery 'AdobeAcrobatReaderCoreAp')
        $left = @($left | Select-Object -Unique)
    }
    $ok = ($left.Count -eq 0)
    $stray = @(Get-WauConfigDeployerVisibleUninstallerWindows)
    if ($stray.Count -gt 0) {
        $null = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses @(Get-WauConfigDeployerActiveKillProcesses)
        return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason 'stray UI after Adobe cleanup')
    }
    return (New-WauConfigDeployerOutcome -Ok $ok -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason $(if ($ok) { $null } else { 'ARP leftovers' }))
}

function Uninstall-WauConfigDeployerGenericSilent {
    param(
        [Parameter(Mandatory)][string]$Id,
        [string]$DisplayNameMatch = '',
        [string[]]$KillProcesses = @(),
        [string[]]$SilentUninstallRelPaths = @(),
        [string[]]$SilentArgs = @('/S'),
        [string]$AppxName = '',
        [string]$PackageFamilyName = '',
        [string]$NameQuery = '',
        [int]$TimeoutSeconds = 180
    )
    $actions = New-Object System.Collections.ArrayList
    $uiAny = New-Object System.Collections.ArrayList
    function Add-Act([string]$m) { [void]$actions.Add($m) }

    Set-WauConfigDeployerActiveKillProcesses -KillProcesses $KillProcesses
    Stop-WauConfigDeployerNamedProcesses -Names $KillProcesses
    Add-Act ("killed {0}" -f ($KillProcesses -join ','))

    foreach ($rel in $SilentUninstallRelPaths) {
        foreach ($root in @(${env:ProgramFiles}, ${env:ProgramFiles(x86)})) {
            if (-not $root) { continue }
            $exe = Join-Path $root $rel
            if (Test-Path -LiteralPath $exe) {
                Add-Act "$exe $($SilentArgs -join ' ')"
                $r = Invoke-WauConfigDeployerHiddenProcess -FilePath $exe -ArgumentList $SilentArgs -TimeoutSeconds $TimeoutSeconds
                foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
                if (Test-WauConfigDeployerUiFail -Result $r) {
                    $null = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses @(Get-WauConfigDeployerActiveKillProcesses)
                    return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason "UI/timeout $exe")
                }
            }
        }
    }

    if ($DisplayNameMatch) {
        foreach ($hit in @(Get-WauConfigDeployerArpEntries -DisplayNameMatch $DisplayNameMatch)) {
            if ($hit.PSChildName -match '^\{[0-9A-Fa-f\-]+\}$') {
                $r = Invoke-WauConfigDeployerHiddenProcess -FilePath "$env:SystemRoot\System32\msiexec.exe" `
                    -ArgumentList @('/x', $hit.PSChildName, '/qn', '/norestart') -TimeoutSeconds $TimeoutSeconds
                foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
                Add-Act ("msiexec /x {0} exit={1}" -f $hit.PSChildName, $r.ExitCode)
                if (Test-WauConfigDeployerUiFail -Result $r) {
                    $null = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses @(Get-WauConfigDeployerActiveKillProcesses)
                    return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason 'UI/timeout msiexec')
                }
            }
        }
    }

    Add-Act "winget uninstall --id $Id --exact --silent"
    $wg = Invoke-WauConfigDeployerSilentWingetUninstall -Id $Id -TimeoutSeconds $TimeoutSeconds
    foreach ($u in @($wg.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
    Add-Act ("winget exit={0}" -f $wg.ExitCode)
    if (Test-WauConfigDeployerUiFail -Result $wg) {
        $null = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses @(Get-WauConfigDeployerActiveKillProcesses)
        return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason 'UI/timeout winget')
    }

    $query = $NameQuery
    if (-not $query) { $query = ConvertFrom-WauConfigDeployerDisplayNameQuery -DisplayNameMatch $DisplayNameMatch }
    if ($query) {
        $search = Uninstall-WauConfigDeployerWingetListMatches -Query $query -TimeoutSeconds $TimeoutSeconds
        foreach ($a in @($search.Actions)) { Add-Act $a }
        foreach ($u in @($search.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
        if (-not $search.Ok) {
            return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason $search.FailReason)
        }
    }

    $appx = $AppxName
    if (-not $appx) { $appx = Get-WauConfigDeployerKnownStoreAppxName -Id $Id }
    if ($appx -or $PackageFamilyName -or (Test-WauConfigDeployerMsixWingetId -Id $Id) -or (Test-WauConfigDeployerStoreProductId -Id $Id)) {
        foreach ($a in @(Uninstall-WauConfigDeployerAppxPackages -Name $appx -PackageFamilyName $PackageFamilyName -DisplayNameMatch $DisplayNameMatch)) {
            Add-Act $a
        }
    }

    $left = @(Get-WauConfigDeployerRemainingInstalls -Id $Id -DisplayNameMatch $DisplayNameMatch -AppxName $appx -PackageFamilyName $PackageFamilyName -NameQuery $query)
    $ok = ($left.Count -eq 0)
    $stray = @(Get-WauConfigDeployerVisibleUninstallerWindows)
    if ($stray.Count -gt 0) {
        $null = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses @(Get-WauConfigDeployerActiveKillProcesses)
        return (New-WauConfigDeployerOutcome -Ok $false -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason 'stray UI')
    }
    return (New-WauConfigDeployerOutcome -Ok $ok -Actions @($actions.ToArray()) -UiSeen @($uiAny.ToArray()) -FailReason $(if ($ok) { $null } else { 'ARP/Appx/winget leftovers' }))
}

function Get-WauConfigDeployerRemovalEntryValue {
    param($Entry, [string]$Name)
    if ($null -eq $Entry) { return $null }
    if ($Entry -is [System.Collections.IDictionary]) {
        if ($Entry.Contains($Name)) { return $Entry[$Name] }
        return $null
    }
    $prop = $Entry.PSObject.Properties[$Name]
    if ($prop) { return $prop.Value }
    return $null
}

function Invoke-WauConfigDeployerRemovalEntry {
    <#
    .SYNOPSIS
      Run one removal_list entry: skip if absent, uninstall, verify, and toast once per product.
    #>
    param(
        [Parameter(Mandatory)]$Entry,
        $Config = $null,
        [hashtable]$NotifiedProducts = $null,
        [scriptblock]$ShouldProcess = $null
    )
    if (-not $NotifiedProducts) { $NotifiedProducts = @{} }
    $logs = New-Object System.Collections.ArrayList
    function Add-Log([string]$Message, [string]$Level = 'INFO') {
        [void]$logs.Add([pscustomobject]@{ Level = $Level; Message = $Message })
    }

    $id = [string](Get-WauConfigDeployerRemovalEntryValue -Entry $Entry -Name 'id')
    if ([string]::IsNullOrWhiteSpace($id)) {
        return [pscustomobject]@{
            Id = ''; Status = 'ignored'; FailReason = $null; Actions = @(); UiSeen = @()
            Left = @(); Notified = $false; Logs = @($logs.ToArray())
        }
    }

    $displayMatch = [string](Get-WauConfigDeployerRemovalEntryValue -Entry $Entry -Name 'displayNameMatch')
    $appxName = [string](Get-WauConfigDeployerRemovalEntryValue -Entry $Entry -Name 'appxName')
    $pkgFamily = [string](Get-WauConfigDeployerRemovalEntryValue -Entry $Entry -Name 'packageFamilyName')
    $nameQuery = [string](Get-WauConfigDeployerRemovalEntryValue -Entry $Entry -Name 'wingetNameQuery')
    if ([string]::IsNullOrWhiteSpace($nameQuery) -and $displayMatch) {
        $nameQuery = ConvertFrom-WauConfigDeployerDisplayNameQuery -DisplayNameMatch $displayMatch
    }
    $kills = @()
    $killRaw = Get-WauConfigDeployerRemovalEntryValue -Entry $Entry -Name 'killProcesses'
    if ($killRaw) { $kills = @($killRaw | Where-Object { $_ }) }
    $relPaths = @()
    $uninstallExe = [string](Get-WauConfigDeployerRemovalEntryValue -Entry $Entry -Name 'uninstallExe')
    if ($uninstallExe) { $relPaths = @($uninstallExe) }
    $silentArgs = @('/S')
    $silentRaw = Get-WauConfigDeployerRemovalEntryValue -Entry $Entry -Name 'silentArgs'
    if ($null -ne $silentRaw -and [string]$silentRaw) { $silentArgs = @($silentRaw | ForEach-Object { [string]$_ }) }

    Clear-WauConfigDeployerWingetListCache
    $present = @(Get-WauConfigDeployerRemainingInstalls -Id $id -DisplayNameMatch $displayMatch -AppxName $appxName -PackageFamilyName $pkgFamily -NameQuery $nameQuery)
    if ($present.Count -eq 0) {
        Add-Log "$id not installed (ARP/winget/Appx); skip"
        return [pscustomobject]@{
            Id = $id; Status = 'skipped'; FailReason = $null; Actions = @(); UiSeen = @()
            Left = @(); Notified = $false; Logs = @($logs.ToArray())
        }
    }

    $appName = $id
    if ($displayMatch) {
        try {
            $hit = @(Get-WauConfigDeployerArpEntries -DisplayNameMatch $displayMatch | Select-Object -First 1)
            if ($hit -and $hit[0].DisplayName) { $appName = [string]$hit[0].DisplayName }
        }
        catch { }
    }

    Add-Log "Processing $id (silent); present: $($present -join ', ')"
    if ($ShouldProcess -and -not (& $ShouldProcess $id)) {
        return [pscustomobject]@{
            Id = $id; Status = 'skipped'; FailReason = $null; Actions = @(); UiSeen = @()
            Left = @($present); Notified = $false; Logs = @($logs.ToArray())
        }
    }

    $notify = $null
    try {
        if (Get-Command Get-WauConfigDeployerRemovalNotifySettings -ErrorAction SilentlyContinue) {
            $notify = Get-WauConfigDeployerRemovalNotifySettings -Config $Config -AppEntry $Entry -AppDisplayName $appName -AppId $id
        }
    }
    catch {
        Add-Log "${id}: notify settings ignored: $($_.Exception.Message)" 'WARN'
    }

    Set-WauConfigDeployerActiveKillProcesses -KillProcesses $kills
    $readerId = $id -match '(?i)^(Adobe\.Acrobat\.Reader|XPDP273C0XHQH2$|MSIX\\AdobeAcrobatReaderCoreApp)'
    $outcome = $null
    if ($readerId -and (Test-WauConfigDeployerLicensedAcrobatPresent)) {
        $outcome = New-WauConfigDeployerOutcome -Ok $false -Actions @('licensed Acrobat present; skipped Reader removal') -UiSeen @() -FailReason 'licensed Acrobat present; skipped Reader removal'
    }
    elseif ($readerId) {
        $outcome = Uninstall-WauConfigDeployerAdobeReaderSilent -Id $id -TimeoutSeconds 360
    }
    elseif ((Test-WauConfigDeployerMsixWingetId -Id $id) -or (Test-WauConfigDeployerStoreProductId -Id $id) -or $appxName) {
        $outcome = Uninstall-WauConfigDeployerStoreMsixSilent -Id $id `
            -DisplayNameMatch $displayMatch -AppxName $appxName -PackageFamilyName $pkgFamily `
            -NameQuery $nameQuery -KillProcesses $kills -TimeoutSeconds 240
    }
    else {
        $outcome = Uninstall-WauConfigDeployerGenericSilent -Id $id `
            -DisplayNameMatch $displayMatch -KillProcesses $kills `
            -SilentUninstallRelPaths $relPaths -SilentArgs $silentArgs `
            -AppxName $appxName -PackageFamilyName $pkgFamily -NameQuery $nameQuery `
            -TimeoutSeconds 240
    }

    foreach ($a in @($outcome.Actions)) { Add-Log "${id}: $a" }
    if (@($outcome.UiSeen).Count -gt 0) {
        Add-Log "${id}: UI detected: $($outcome.UiSeen -join '; ')" 'ERROR'
        $null = Stop-WauConfigDeployerStrayInstallerUi -KillProcesses $kills
    }

    Clear-WauConfigDeployerWingetListCache
    $left = @(Get-WauConfigDeployerRemainingInstalls -Id $id -DisplayNameMatch $displayMatch -AppxName $appxName -PackageFamilyName $pkgFamily -NameQuery $nameQuery)
    $product = Get-WauConfigDeployerRemovalProductKey -Id $id -DisplayNameMatch $displayMatch -AppxName $appxName -NameQuery $nameQuery
    $removed = ($left.Count -eq 0)
    if ($removed) { Add-Log "$id removed OK (silent)" }
    else { Add-Log "$id removal incomplete: $($outcome.FailReason); still present: $($left -join ', ')" 'ERROR' }

    $notified = $false
    try {
        if ($notify -and $notify.Enabled -and $notify.NotifyAfter -and
            (Get-Command Send-WauConfigDeployerRemovalNotify -ErrorAction SilentlyContinue)) {
            $noticeKey = '{0}:{1}' -f $product, $(if ($removed) { 'success' } else { 'fail' })
            if ($NotifiedProducts.ContainsKey($noticeKey)) {
                Add-Log "${id}: notify skipped; product $product already notified for this status"
            }
            else {
                $kind = $(if ($removed) { 'success' } else { 'error' })
                if (Get-Command Send-WauConfigDeployerRemovalOutcomeNotify -ErrorAction SilentlyContinue) {
                    $n2 = Send-WauConfigDeployerRemovalOutcomeNotify -NotifySettings $notify -Removed:$removed -TimeoutSeconds 5
                }
                else {
                    $msg = $(if ($removed) { $notify.MessageAfter } else { $notify.MessageFail })
                    $n2 = Send-WauConfigDeployerRemovalNotify -Title $notify.Title -Message $msg -MessageType $kind -TimeoutSeconds 5 -NoIcon
                }
                $NotifiedProducts[$noticeKey] = $true
                $notified = $true
                Add-Log "${id}: notify status=$kind method=$($n2.Method) ok=$($n2.Ok)"
            }
        }
        elseif ($notify -and $notify.Suppressed) {
            Add-Log "${id}: notify suppressed for Microsoft/Windows package id"
        }
    }
    catch {
        Add-Log "${id}: notify ignored: $($_.Exception.Message)" 'WARN'
    }

    return [pscustomobject]@{
        Id = $id
        Status = $(if ($removed) { 'removed' } else { 'failed' })
        FailReason = $outcome.FailReason
        Actions = @($outcome.Actions)
        UiSeen = @($outcome.UiSeen)
        Left = @($left)
        Notified = $notified
        Logs = @($logs.ToArray())
    }
}
