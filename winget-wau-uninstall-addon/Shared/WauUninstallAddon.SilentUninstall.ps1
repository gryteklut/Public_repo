#Requires -Version 5.1
<#
.SYNOPSIS
  Fully silent uninstall helpers for removal-list apps (Firefox, Adobe Reader, NPP, 7-Zip, WinRAR, Store/MSIX).
.DESCRIPTION
  Never launches UI. Resolves winget.exe for SYSTEM (App Installer path, not the user alias).
  Finds installed packages by display-name substring on winget list, then uninstalls every matching ID
  (including MSIX\... and Store ids). Appx/MSIX fallback for all users. Times out and kills stray
  installer/uninstaller windows. Unrelated windows (for example Notepad editing removal_list.json) are ignored.
#>

function Stop-WauUninstallAddonNamedProcesses {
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

function ConvertFrom-WauUninstallAddonDisplayNameQuery {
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

function Test-WauUninstallAddonUninstallerWindow {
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
    $installerTitle = '(?i)(uninstall|uninstallation|setup|installing|refresh firefox|preparing to (install|uninstall)|windows installer|7-zip installer|winrar.*(setup|uninstall))'
    $firefoxInstallerTitle = '(?i)(uninstall|setup|refresh firefox|preparing|mozilla.*install)'
    $nppInstallerTitle = '(?i)(uninstall|setup|installer)'

    if ($proc -match $installerProc) { return $true }
    if ($proc -match '^(?i)firefox$' -and $title -match $firefoxInstallerTitle) { return $true }
    if ($proc -match '^(?i)notepad\+\+$' -and $title -match $nppInstallerTitle) { return $true }
    if ($proc -match '^(?i)(winrar|rar)$' -and $title -match '(?i)(uninstall|setup|install)') { return $true }
    if ($title -match $installerTitle) { return $true }
    return $false
}

function Get-WauUninstallAddonVisibleUninstallerWindows {
    <#
    .SYNOPSIS
      Return processes that look like installer/uninstaller UI (non-zero main window).
    #>
    $hits = New-Object System.Collections.ArrayList
    Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.MainWindowHandle -ne [IntPtr]::Zero -and $_.MainWindowTitle
    } | ForEach-Object {
        if (Test-WauUninstallAddonUninstallerWindow -ProcessName $_.ProcessName -MainWindowTitle $_.MainWindowTitle) {
            [void]$hits.Add([pscustomobject]@{
                    Id              = $_.Id
                    ProcessName     = $_.ProcessName
                    MainWindowTitle = $_.MainWindowTitle
                })
        }
    }
    return @($hits.ToArray())
}

function Stop-WauUninstallAddonStrayInstallerUi {
    param([string]$LogPath = '')
    $killed = @()
    foreach ($p in @(Get-WauUninstallAddonVisibleUninstallerWindows)) {
        try {
            Stop-Process -Id $p.Id -Force -ErrorAction Stop
            $killed += ("{0}({1})" -f $p.ProcessName, $p.Id)
        }
        catch { }
    }
    # Also kill known helpers even if windowless
    Stop-WauUninstallAddonNamedProcesses -Names @(
        'helper', 'Un_A', 'Au_', 'firefox',
        'AcroRd32', 'Acrobat', 'AdobeARM', 'armsvc',
        'notepad++', '7zFM', '7zG',
        'WinRAR', 'Rar', 'UnRAR'
    )
    return $killed
}

function Invoke-WauUninstallAddonHiddenProcess {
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
        foreach ($u in @(Get-WauUninstallAddonVisibleUninstallerWindows)) {
            $key = "{0}|{1}" -f $u.ProcessName, $u.MainWindowTitle
            if (-not ($uiSeen | Where-Object { $_ -eq $key })) {
                [void]$uiSeen.Add($key)
            }
        }
        if ((Get-Date) -ge $deadline) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch { }
            $stray = Stop-WauUninstallAddonStrayInstallerUi -LogPath $LogPath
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
    foreach ($u in @(Get-WauUninstallAddonVisibleUninstallerWindows)) {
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

function Get-WauUninstallAddonArpEntries {
    param([string]$DisplayNameMatch)
    if ([string]::IsNullOrWhiteSpace($DisplayNameMatch)) { return @() }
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

function Get-WauUninstallAddonWingetCandidatePaths {
    <#
    .SYNOPSIS
      Known winget.exe locations that SYSTEM can execute. User WindowsApps aliases are last.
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

    if ($env:LOCALAPPDATA) {
        Add-WingetCandidate ('{0}\Microsoft\WindowsApps\winget.exe' -f $env:LOCALAPPDATA.TrimEnd('\', '/'))
    }
    try {
        $usersRoot = 'C:\Users'
        if (Test-Path -LiteralPath $usersRoot) {
            Get-ChildItem -LiteralPath $usersRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                Add-WingetCandidate ('{0}\AppData\Local\Microsoft\WindowsApps\winget.exe' -f $_.FullName)
            }
        }
    }
    catch { }

    return @($paths)
}

function Get-WauUninstallAddonWingetPath {
    <#
    .SYNOPSIS
      Absolute winget path. SYSTEM scheduled tasks cannot rely on the user execution alias.
    #>
    foreach ($c in @(Get-WauUninstallAddonWingetCandidatePaths)) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source -and (Test-Path -LiteralPath $cmd.Source)) {
        return [string]$cmd.Source
    }
    return $null
}

function Test-WauUninstallAddonStoreProductId {
    param([string]$Id)
    if ([string]::IsNullOrWhiteSpace($Id)) { return $false }
    # Microsoft Store product ids are 12 characters (9…) or 14 characters (X…).
    return ($Id -match '^(?i)([9][A-Z0-9]{11}|X[A-Z0-9]{13})$')
}

function Test-WauUninstallAddonMsixWingetId {
    param([string]$Id)
    if ([string]::IsNullOrWhiteSpace($Id)) { return $false }
    return ($Id -match '^(?i)MSIX\\')
}

function ConvertFrom-WauUninstallAddonMsixPackageId {
    <#
    .SYNOPSIS
      Parse winget MSIX ids such as MSIX\Mozilla.Firefox_162.0.1.0_x64__n80bbvh6b1yt2.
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

function Get-WauUninstallAddonKnownStoreAppxName {
    param([string]$Id)
    switch -Regex ($Id) {
        '^9NZVDKPMR9RD$' { return 'Mozilla.Firefox' }
        '^(?i)Mozilla\.Firefox$' { return 'Mozilla.Firefox' }
        '^(?i)XPDP273C0XHQH2$' { return 'AdobeAcrobatReaderCoreApp' }
        '^(?i)Adobe\.ExpressPhotos$' { return 'AdobeSystemsIncorporated.AdobePhotoshopExpress' }
        '^(?i)9WZDNCRFJ27N$' { return 'AdobeSystemsIncorporated.AdobePhotoshopExpress' }
        default {
            $parsed = ConvertFrom-WauUninstallAddonMsixPackageId -Id $Id
            if ($parsed) { return [string]$parsed.Name }
            return $null
        }
    }
}

function ConvertFrom-WauUninstallAddonWingetListText {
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

function ConvertFrom-WauUninstallAddonWingetListJson {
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

function Invoke-WauUninstallAddonWingetCli {
    param(
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [int]$TimeoutSeconds = 120
    )
    $winget = Get-WauUninstallAddonWingetPath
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

function Get-WauUninstallAddonWingetInstalledPackages {
    <#
    .SYNOPSIS
      Installed packages from winget list (JSON when available, else table parse).
    #>
    $jsonTry = Invoke-WauUninstallAddonWingetCli -ArgumentList @(
        'list', '--output', 'json', '--disable-interactivity', '--accept-source-agreements'
    ) -TimeoutSeconds 90
    $fromJson = @(ConvertFrom-WauUninstallAddonWingetListJson -Json $jsonTry.StdOut)
    if ($fromJson.Count -gt 0) { return $fromJson }

    $textTry = Invoke-WauUninstallAddonWingetCli -ArgumentList @(
        'list', '--disable-interactivity', '--accept-source-agreements'
    ) -TimeoutSeconds 90
    return @(ConvertFrom-WauUninstallAddonWingetListText -Text $textTry.StdOut)
}

function Find-WauUninstallAddonWingetListMatches {
    <#
    .SYNOPSIS
      All winget list rows whose Name (or Id) contains the query. Equivalent to winget list | Select-String.
    .DESCRIPTION
      Returns every match, not only the first. ESR rows are excluded unless IncludeEsr is set.
    #>
    param(
        [Parameter(Mandatory)][string]$Query,
        [object[]]$Packages = $null,
        [switch]$IncludeEsr,
        [string]$ListText = ''
    )
    $plain = ConvertFrom-WauUninstallAddonDisplayNameQuery -DisplayNameMatch $Query
    if ([string]::IsNullOrWhiteSpace($plain)) { $plain = $Query }
    if ([string]::IsNullOrWhiteSpace($plain)) { return @() }

    $rows = @()
    if ($null -ne $Packages) { $rows = @($Packages) }
    elseif (-not [string]::IsNullOrWhiteSpace($ListText)) {
        $rows = @(ConvertFrom-WauUninstallAddonWingetListText -Text $ListText)
        if ($rows.Count -eq 0) { $rows = @(ConvertFrom-WauUninstallAddonWingetListJson -Json $ListText) }
    }
    else {
        $rows = @(Get-WauUninstallAddonWingetInstalledPackages)
    }

    $escaped = [regex]::Escape($plain)
    $hits = @($rows | Where-Object {
            ($_.Name -and ($_.Name -match $escaped)) -or
            ($_.Id -and ($_.Id -match $escaped)) -or
            ($_.Line -and ($_.Line | Select-String -Pattern $escaped -Quiet))
        })

    if (-not $IncludeEsr -and $plain -notmatch '(?i)esr') {
        $hits = @($hits | Where-Object {
                -not (($_.Name -match '(?i)\bESR\b') -or ($_.Id -match '(?i)Firefox\.ESR'))
            })
    }
    return @($hits)
}

function Get-WauUninstallAddonAppxPackages {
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
    $plain = ConvertFrom-WauUninstallAddonDisplayNameQuery -DisplayNameMatch $DisplayNameMatch
    return @($pkgs | Where-Object {
            $n = [string]$_.Name
            $fam = [string]$_.PackageFamilyName
            $full = [string]$_.PackageFullName
            ($Name -and ($n -eq $Name)) -or
            ($PackageFamilyName -and ($fam -eq $PackageFamilyName)) -or
            ($plain -and ($n -match [regex]::Escape($plain) -or $fam -match [regex]::Escape($plain))) -or
            ($DisplayNameMatch -and $n -match $DisplayNameMatch)
        })
}

function Uninstall-WauUninstallAddonAppxPackages {
    param(
        [string]$Name = '',
        [string]$PackageFamilyName = '',
        [string]$DisplayNameMatch = ''
    )
    $actions = New-Object System.Collections.ArrayList
    $targets = @(Get-WauUninstallAddonAppxPackages -Name $Name -PackageFamilyName $PackageFamilyName -DisplayNameMatch $DisplayNameMatch)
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
    return @($actions.ToArray())
}

function Test-WauUninstallAddonFirefoxEsrLabel {
    param(
        [string]$Id = '',
        [string]$DisplayNameMatch = '',
        [string]$NameQuery = ''
    )
    if ($Id -match '(?i)ESR') { return $true }
    if ($DisplayNameMatch -match '(?i)esr') { return $true }
    if ($NameQuery -match '(?i)esr') { return $true }
    return $false
}

function Get-WauUninstallAddonRemovalProductKey {
    <#
    .SYNOPSIS
      Stable product key so classic / Store / MSIX Firefox share one toast after removal.
      Firefox ESR stays a separate product.
    #>
    param(
        [string]$Id = '',
        [string]$DisplayNameMatch = '',
        [string]$AppxName = '',
        [string]$NameQuery = ''
    )
    if (Test-WauUninstallAddonFirefoxEsrLabel -Id $Id -DisplayNameMatch $DisplayNameMatch -NameQuery $NameQuery) {
        return 'Mozilla.Firefox.ESR'
    }
    if ($Id -match '^(?i)Mozilla\.Firefox$' -or
        $Id -eq '9NZVDKPMR9RD' -or
        $Id -match '^(?i)MSIX\\Mozilla\.Firefox_' -or
        $AppxName -eq 'Mozilla.Firefox' -or
        $DisplayNameMatch -match '(?i)Mozilla Firefox' -or
        $NameQuery -match '(?i)Mozilla Firefox') {
        return 'Mozilla.Firefox'
    }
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
    $fallback = ConvertFrom-WauUninstallAddonDisplayNameQuery -DisplayNameMatch $DisplayNameMatch
    if ($fallback) { return $fallback }
    return 'unknown'
}

function Get-WauUninstallAddonRemainingInstalls {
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
    $isEsr = Test-WauUninstallAddonFirefoxEsrLabel -Id $Id -DisplayNameMatch $DisplayNameMatch -NameQuery $NameQuery

    if ($DisplayNameMatch) {
        $arpHits = @()
        if ($UseArpEntries) {
            $arpHits = @($ArpEntries | Where-Object { $_.DisplayName -and ($_.DisplayName -match $DisplayNameMatch) })
        }
        else {
            $arpHits = @(Get-WauUninstallAddonArpEntries -DisplayNameMatch $DisplayNameMatch)
        }
        if (-not $isEsr) {
            $arpHits = @($arpHits | Where-Object { $_.DisplayName -notmatch '(?i)\bESR\b' })
        }
        foreach ($hit in $arpHits) {
            [void]$left.Add(('ARP:{0}' -f $hit.DisplayName))
        }
    }

    $appx = $AppxName
    if (-not $appx) { $appx = Get-WauUninstallAddonKnownStoreAppxName -Id $Id }
    $family = $PackageFamilyName
    $parsed = ConvertFrom-WauUninstallAddonMsixPackageId -Id $Id
    if ($parsed) {
        if (-not $appx) { $appx = $parsed.Name }
        if (-not $family) { $family = $parsed.PackageFamilyName }
    }
    $appxHits = @()
    if ($UseAppxPackages) {
        $plain = ConvertFrom-WauUninstallAddonDisplayNameQuery -DisplayNameMatch $DisplayNameMatch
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
        $appxHits = @(Get-WauUninstallAddonAppxPackages -Name $appx -PackageFamilyName $family -DisplayNameMatch $DisplayNameMatch)
    }
    if ($isEsr) {
        $appxHits = @($appxHits | Where-Object {
                ([string]$_.Name -match '(?i)ESR') -or ([string]$_.PackageFamilyName -match '(?i)ESR')
            })
    }
    else {
        $appxHits = @($appxHits | Where-Object {
                -not (([string]$_.Name -match '(?i)ESR') -or ([string]$_.PackageFamilyName -match '(?i)ESR'))
            })
    }
    foreach ($pkg in $appxHits) {
        [void]$left.Add(('Appx:{0}' -f $pkg.PackageFullName))
    }

    $query = $NameQuery
    if (-not $query) { $query = ConvertFrom-WauUninstallAddonDisplayNameQuery -DisplayNameMatch $DisplayNameMatch }
    if ($query) {
        $find = @{ Query = $query; IncludeEsr = $isEsr }
        if ($UseWingetPackages) { $find['Packages'] = @($WingetPackages) }
        foreach ($m in @(Find-WauUninstallAddonWingetListMatches @find)) {
            [void]$left.Add(('winget:{0}|{1}' -f $m.Name, $m.Id))
        }
    }
    elseif ($Id) {
        $find = @{ Query = $Id; IncludeEsr = $true }
        if ($UseWingetPackages) { $find['Packages'] = @($WingetPackages) }
        foreach ($m in @(Find-WauUninstallAddonWingetListMatches @find)) {
            if ($m.Id -eq $Id) { [void]$left.Add(('winget:{0}|{1}' -f $m.Name, $m.Id)) }
        }
    }
    return @($left.ToArray())
}

function Test-WauUninstallAddonRemovalAppPresent {
    <#
    .SYNOPSIS
      True when the app is still installed according to ARP, winget list (including MSIX), or Appx.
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
    $left = @(Get-WauUninstallAddonRemainingInstalls @PSBoundParameters)
    return ($left.Count -gt 0)
}

function Invoke-WauUninstallAddonSilentWingetUninstall {
    param(
        [Parameter(Mandatory)][string]$Id,
        [string]$Scope = 'machine',
        [string]$Source = '',
        [int]$TimeoutSeconds = 240,
        [string]$LogPath = ''
    )
    $winget = Get-WauUninstallAddonWingetPath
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
    $isMsixOrStore = (Test-WauUninstallAddonMsixWingetId -Id $Id) -or (Test-WauUninstallAddonStoreProductId -Id $Id)
    if (-not $isMsixOrStore) { $wingetArgs += '--all-versions' }
    if ($Source) { $wingetArgs += @('--source', $Source) }
    elseif (Test-WauUninstallAddonStoreProductId -Id $Id) { $wingetArgs += @('--source', 'msstore') }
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
            foreach ($u in @(Get-WauUninstallAddonVisibleUninstallerWindows)) {
                $key = "{0}|{1}" -f $u.ProcessName, $u.MainWindowTitle
                if (-not ($uiSeen | Where-Object { $_ -eq $key })) { [void]$uiSeen.Add($key) }
            }
            if ((Get-Date) -ge $deadline) {
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
                $null = Stop-WauUninstallAddonStrayInstallerUi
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
        foreach ($u in @(Get-WauUninstallAddonVisibleUninstallerWindows)) {
            $key = "{0}|{1}" -f $u.ProcessName, $u.MainWindowTitle
            if (-not ($uiSeen | Where-Object { $_ -eq $key })) { [void]$uiSeen.Add($key) }
        }
        $code = -2
        try { $code = [int]$p.ExitCode } catch { }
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
        return [pscustomobject]@{
            ExitCode = -1; TimedOut = $false; DurationSeconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
            Error = $_.Exception.Message; UiSeen = @(); StdOut = ''
        }
    }
    finally {
        Remove-Item -LiteralPath $stdout, $stderr -Force -ErrorAction SilentlyContinue
    }
}

function Uninstall-WauUninstallAddonWingetListMatches {
    <#
    .SYNOPSIS
      Search winget list by name and silently uninstall every matching ID.
    #>
    param(
        [Parameter(Mandatory)][string]$Query,
        [switch]$IncludeEsr,
        [int]$TimeoutSeconds = 240,
        [string]$LogPath = ''
    )
    $actions = New-Object System.Collections.ArrayList
    $uiAny = New-Object System.Collections.ArrayList
    $matches = @(Find-WauUninstallAddonWingetListMatches -Query $Query -IncludeEsr:$IncludeEsr)
    [void]$actions.Add(("winget list search '{0}' hits={1}" -f $Query, $matches.Count))
    foreach ($m in $matches) {
        $src = [string]$m.Source
        if (Test-WauUninstallAddonStoreProductId -Id $m.Id -and -not $src) { $src = 'msstore' }
        [void]$actions.Add(("winget uninstall --id {0} (name={1})" -f $m.Id, $m.Name))
        $wg = Invoke-WauUninstallAddonSilentWingetUninstall -Id $m.Id -Source $src -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
        foreach ($u in @($wg.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
        [void]$actions.Add(("winget {0} exit={1} ui={2} err={3}" -f $m.Id, $wg.ExitCode, (($wg.UiSeen) -join ';'), $wg.Error))
        if ($wg.TimedOut -or (@($wg.UiSeen).Count -gt 0)) {
            $null = Stop-WauUninstallAddonStrayInstallerUi
            return [pscustomobject]@{
                Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray())
                FailReason = 'UI or timeout on winget list uninstall'; Matches = $matches
            }
        }
    }
    return [pscustomobject]@{
        Ok = $true; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = $null; Matches = $matches
    }
}

function Uninstall-WauUninstallAddonStoreMsixSilent {
    <#
    .SYNOPSIS
      Remove Store/MSIX packages discovered by winget list name search, then Appx fallback.
    #>
    param(
        [string]$Id = '9NZVDKPMR9RD',
        [string]$DisplayNameMatch = 'Mozilla Firefox',
        [string]$AppxName = '',
        [string]$PackageFamilyName = '',
        [string]$NameQuery = '',
        [string[]]$KillProcesses = @('firefox'),
        [string]$LogPath = '',
        [int]$TimeoutSeconds = 180
    )
    $actions = New-Object System.Collections.ArrayList
    $uiAny = New-Object System.Collections.ArrayList
    function Add-Act([string]$m) { [void]$actions.Add($m) }

    Stop-WauUninstallAddonNamedProcesses -Names $KillProcesses
    Add-Act ("killed {0}" -f ($KillProcesses -join ','))

    $query = $NameQuery
    if (-not $query) { $query = ConvertFrom-WauUninstallAddonDisplayNameQuery -DisplayNameMatch $DisplayNameMatch }
    if (-not $query) { $query = 'firefox' }
    $includeEsr = ($Id -match '(?i)ESR') -or ($query -match '(?i)esr')

    $search = Uninstall-WauUninstallAddonWingetListMatches -Query $query -IncludeEsr:$includeEsr -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
    foreach ($a in @($search.Actions)) { Add-Act $a }
    foreach ($u in @($search.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
    if (-not $search.Ok) {
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = $search.FailReason }
    }

    if ($Id -and -not (@($search.Matches) | Where-Object { $_.Id -eq $Id })) {
        Add-Act "winget uninstall listed id $Id"
        $src = ''
        if (Test-WauUninstallAddonStoreProductId -Id $Id) { $src = 'msstore' }
        $wg = Invoke-WauUninstallAddonSilentWingetUninstall -Id $Id -Source $src -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
        foreach ($u in @($wg.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
        Add-Act ("winget listed-id exit={0}" -f $wg.ExitCode)
        if ($wg.TimedOut -or (@($wg.UiSeen).Count -gt 0)) {
            $null = Stop-WauUninstallAddonStrayInstallerUi
            return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI or timeout on winget listed id' }
        }
    }

    $appx = $AppxName
    if (-not $appx) { $appx = Get-WauUninstallAddonKnownStoreAppxName -Id $Id }
    $parsed = ConvertFrom-WauUninstallAddonMsixPackageId -Id $Id
    $family = $PackageFamilyName
    if ($parsed) {
        if (-not $appx) { $appx = $parsed.Name }
        if (-not $family) { $family = $parsed.PackageFamilyName }
    }
    if (-not $family -and $appx -eq 'Mozilla.Firefox') { $family = 'Mozilla.Firefox_n80bbvh6b1yt2' }

    foreach ($a in @(Uninstall-WauUninstallAddonAppxPackages -Name $appx -PackageFamilyName $family -DisplayNameMatch $DisplayNameMatch)) {
        Add-Act $a
    }

    $left = @(Get-WauUninstallAddonRemainingInstalls -Id $Id -DisplayNameMatch $DisplayNameMatch -AppxName $appx -PackageFamilyName $family -NameQuery $query)
    $ok = ($left.Count -eq 0)
    if (-not $ok) { Add-Act ("still present: {0}" -f ($left -join ', ')) }
    $stray = @(Get-WauUninstallAddonVisibleUninstallerWindows)
    if ($stray.Count -gt 0) {
        $null = Stop-WauUninstallAddonStrayInstallerUi
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray() + ($stray | ForEach-Object { $_.MainWindowTitle })); FailReason = 'stray UI after Store/MSIX cleanup' }
    }
    return [pscustomobject]@{ Ok = $ok; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = $(if ($ok) { $null } else { 'Appx/winget leftovers' }) }
}

function Uninstall-WauUninstallAddonFirefoxSilent {
    <#
    .SYNOPSIS
      Ordered silent Firefox / Firefox ESR removal. Never shows UI.
    .NOTES
      Chain (machine): kill procs → helper.exe /S → QuietUninstallString →
      winget list name search (all matching IDs, including MSIX\...) → Appx fallback → leftover cleanup.
    #>
    param(
        [string]$Id = 'Mozilla.Firefox',
        [string]$DisplayNameMatch = '',
        [string]$LogPath = '',
        [int]$TimeoutSeconds = 180
    )
    $actions = New-Object System.Collections.ArrayList
    $uiAny = New-Object System.Collections.ArrayList

    function Add-Act([string]$m) { [void]$actions.Add($m) }

    $isEsr = ($Id -match 'ESR')
    Stop-WauUninstallAddonNamedProcesses -Names @('firefox', 'helper', 'maintenanceservice', 'maintenanceservice_installer', 'Un_A')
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
        if ($h -and (Test-Path -LiteralPath $h)) {
            Add-Act "helper /S -> $h"
            $r = Invoke-WauUninstallAddonHiddenProcess -FilePath $h -ArgumentList @('/S') -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
            foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
            Add-Act ("helper exit={0} ui={1} timeout={2}" -f $r.ExitCode, (($r.UiSeen) -join ';'), $r.TimedOut)
            if ($r.TimedOut -or (@($r.UiSeen).Count -gt 0)) {
                $null = Stop-WauUninstallAddonStrayInstallerUi
                return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI or timeout on helper.exe' }
            }
        }
    }

    $match = $DisplayNameMatch
    if (-not $match) { $match = $(if ($isEsr) { 'Firefox ESR' } else { 'Mozilla Firefox' }) }
    foreach ($hit in @(Get-WauUninstallAddonArpEntries -DisplayNameMatch $match)) {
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
            $r = Invoke-WauUninstallAddonHiddenProcess -FilePath $cmd -ArgumentList $cmdArgs -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
            foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
            Add-Act ("ARP exit={0} ui={1}" -f $r.ExitCode, (($r.UiSeen) -join ';'))
            if ($r.TimedOut -or (@($r.UiSeen).Count -gt 0)) {
                $null = Stop-WauUninstallAddonStrayInstallerUi
                return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI or timeout on ARP uninstall' }
            }
        }
        if ($hit.PSChildName -match '^\{[0-9A-Fa-f\-]+\}$') {
            Add-Act "msiexec /x $($hit.PSChildName) /qn"
            $r = Invoke-WauUninstallAddonHiddenProcess -FilePath "$env:SystemRoot\System32\msiexec.exe" `
                -ArgumentList @('/x', $hit.PSChildName, '/qn', '/norestart') -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
            foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
            Add-Act ("msiexec exit={0}" -f $r.ExitCode)
            if ($r.TimedOut -or (@($r.UiSeen).Count -gt 0)) {
                $null = Stop-WauUninstallAddonStrayInstallerUi
                return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI or timeout on msiexec' }
            }
        }
    }

    $query = ConvertFrom-WauUninstallAddonDisplayNameQuery -DisplayNameMatch $match
    if (-not $query) { $query = $(if ($isEsr) { 'Firefox ESR' } else { 'Mozilla Firefox' }) }
    $search = Uninstall-WauUninstallAddonWingetListMatches -Query $query -IncludeEsr:$isEsr -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
    foreach ($a in @($search.Actions)) { Add-Act $a }
    foreach ($u in @($search.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
    if (-not $search.Ok) {
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = $search.FailReason }
    }

    if (-not $isEsr) {
        foreach ($a in @(Uninstall-WauUninstallAddonAppxPackages -Name 'Mozilla.Firefox' -PackageFamilyName 'Mozilla.Firefox_n80bbvh6b1yt2' -DisplayNameMatch 'Mozilla Firefox')) {
            Add-Act $a
        }
        $store = Invoke-WauUninstallAddonSilentWingetUninstall -Id '9NZVDKPMR9RD' -Source 'msstore' -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
        Add-Act ("winget msstore 9NZVDKPMR9RD exit={0}" -f $store.ExitCode)
        foreach ($u in @($store.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
        if ($store.TimedOut -or (@($store.UiSeen).Count -gt 0)) {
            $null = Stop-WauUninstallAddonStrayInstallerUi
            return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI or timeout on Store Firefox winget' }
        }
    }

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
        if ($dir -and (Test-Path -LiteralPath $dir)) {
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

    $appxName = $(if ($isEsr) { '' } else { 'Mozilla.Firefox' })
    $family = $(if ($isEsr) { '' } else { 'Mozilla.Firefox_n80bbvh6b1yt2' })
    $left = @(Get-WauUninstallAddonRemainingInstalls -Id $Id -DisplayNameMatch $match -AppxName $appxName -PackageFamilyName $family -NameQuery $query)
    $ok = ($left.Count -eq 0)
    if (-not $ok) { Add-Act ("still present: {0}" -f ($left -join ', ')) }
    $stray = @(Get-WauUninstallAddonVisibleUninstallerWindows)
    if ($stray.Count -gt 0) {
        $null = Stop-WauUninstallAddonStrayInstallerUi
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray() + ($stray | ForEach-Object { $_.MainWindowTitle })); FailReason = 'stray UI after cleanup' }
    }
    return [pscustomobject]@{ Ok = $ok; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = $(if ($ok) { $null } else { 'ARP/Appx/winget leftovers' }) }
}

function Uninstall-WauUninstallAddonAdobeReaderSilent {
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

    Stop-WauUninstallAddonNamedProcesses -Names @('AcroRd32', 'Acrobat', 'AdobeARM', 'armsvc', 'adobe_licensing_wf', 'AdobeDesktopService')
    Add-Act 'killed Acrobat/ARM processes'

    $hits = @(Get-WauUninstallAddonArpEntries -DisplayNameMatch 'Adobe Acrobat')
    foreach ($hit in $hits) {
        if ($hit.PSChildName -match '^\{[0-9A-Fa-f\-]+\}$') {
            Add-Act "msiexec /x $($hit.PSChildName) /qn ($($hit.DisplayName))"
            $r = Invoke-WauUninstallAddonHiddenProcess -FilePath "$env:SystemRoot\System32\msiexec.exe" `
                -ArgumentList @('/x', $hit.PSChildName, '/qn', '/norestart') -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
            foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
            Add-Act ("msiexec exit={0} ui={1}" -f $r.ExitCode, (($r.UiSeen) -join ';'))
            if ($r.TimedOut -or (@($r.UiSeen).Count -gt 0)) {
                $null = Stop-WauUninstallAddonStrayInstallerUi
                return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI/timeout msiexec Adobe' }
            }
        }
    }

    $search = Uninstall-WauUninstallAddonWingetListMatches -Query 'Adobe Acrobat' -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
    foreach ($a in @($search.Actions)) { Add-Act $a }
    foreach ($u in @($search.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
    if (-not $search.Ok) {
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = $search.FailReason }
    }

    $coreSearch = Uninstall-WauUninstallAddonWingetListMatches -Query 'AdobeAcrobatReaderCoreAp' -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
    foreach ($a in @($coreSearch.Actions)) { Add-Act $a }
    foreach ($u in @($coreSearch.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
    if (-not $coreSearch.Ok) {
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = $coreSearch.FailReason }
    }
    $storeReader = Invoke-WauUninstallAddonSilentWingetUninstall -Id 'XPDP273C0XHQH2' -Source 'msstore' -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
    Add-Act ("winget msstore XPDP273C0XHQH2 exit={0}" -f $storeReader.ExitCode)
    foreach ($u in @($storeReader.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
    if ($storeReader.TimedOut -or (@($storeReader.UiSeen).Count -gt 0)) {
        $null = Stop-WauUninstallAddonStrayInstallerUi
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI/timeout Store Adobe Reader' }
    }
    foreach ($a in @(Uninstall-WauUninstallAddonAppxPackages -Name 'AdobeAcrobatReaderCoreApp' -DisplayNameMatch 'AdobeAcrobatReaderCoreApp')) {
        Add-Act $a
    }

    if ($Id -match '64-bit') {
        $wg32 = Invoke-WauUninstallAddonSilentWingetUninstall -Id 'Adobe.Acrobat.Reader.32-bit' -TimeoutSeconds 120 -LogPath $LogPath
        Add-Act ("winget 32-bit exit={0}" -f $wg32.ExitCode)
        foreach ($u in @($wg32.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
        if ($wg32.TimedOut -or (@($wg32.UiSeen).Count -gt 0)) {
            $null = Stop-WauUninstallAddonStrayInstallerUi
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
        if ($dir -and (Test-Path -LiteralPath $dir)) {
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

    $left = @(Get-WauUninstallAddonRemainingInstalls -Id $Id -DisplayNameMatch 'Adobe Acrobat' -AppxName 'AdobeAcrobatReaderCoreApp' -NameQuery 'Adobe Acrobat')
    $left += @(Get-WauUninstallAddonRemainingInstalls -Id 'XPDP273C0XHQH2' -DisplayNameMatch 'AdobeAcrobatReaderCoreApp' -AppxName 'AdobeAcrobatReaderCoreApp' -NameQuery 'AdobeAcrobatReaderCoreAp')
    $left = @($left | Select-Object -Unique)
    $ok = ($left.Count -eq 0)
    $stray = @(Get-WauUninstallAddonVisibleUninstallerWindows)
    if ($stray.Count -gt 0) {
        $null = Stop-WauUninstallAddonStrayInstallerUi
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'stray UI after Adobe cleanup' }
    }
    return [pscustomobject]@{ Ok = $ok; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = $(if ($ok) { $null } else { 'ARP leftovers' }) }
}

function Uninstall-WauUninstallAddonGenericSilent {
    param(
        [Parameter(Mandatory)][string]$Id,
        [string]$DisplayNameMatch = '',
        [string[]]$KillProcesses = @(),
        [string[]]$SilentUninstallRelPaths = @(),
        [string[]]$SilentArgs = @('/S'),
        [string]$AppxName = '',
        [string]$PackageFamilyName = '',
        [string]$NameQuery = '',
        [string]$LogPath = '',
        [int]$TimeoutSeconds = 180
    )
    $actions = New-Object System.Collections.ArrayList
    $uiAny = New-Object System.Collections.ArrayList
    function Add-Act([string]$m) { [void]$actions.Add($m) }

    Stop-WauUninstallAddonNamedProcesses -Names $KillProcesses
    Add-Act ("killed {0}" -f ($KillProcesses -join ','))

    foreach ($rel in $SilentUninstallRelPaths) {
        foreach ($root in @(${env:ProgramFiles}, ${env:ProgramFiles(x86)})) {
            if (-not $root) { continue }
            $exe = Join-Path $root $rel
            if (Test-Path -LiteralPath $exe) {
                Add-Act "$exe $($SilentArgs -join ' ')"
                $r = Invoke-WauUninstallAddonHiddenProcess -FilePath $exe -ArgumentList $SilentArgs -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
                foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
                if ($r.TimedOut -or (@($r.UiSeen).Count -gt 0)) {
                    $null = Stop-WauUninstallAddonStrayInstallerUi
                    return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = "UI/timeout $exe" }
                }
            }
        }
    }

    if ($DisplayNameMatch) {
        foreach ($hit in @(Get-WauUninstallAddonArpEntries -DisplayNameMatch $DisplayNameMatch)) {
            if ($hit.PSChildName -match '^\{[0-9A-Fa-f\-]+\}$') {
                $r = Invoke-WauUninstallAddonHiddenProcess -FilePath "$env:SystemRoot\System32\msiexec.exe" `
                    -ArgumentList @('/x', $hit.PSChildName, '/qn', '/norestart') -TimeoutSeconds $TimeoutSeconds
                foreach ($u in @($r.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
                Add-Act ("msiexec /x {0} exit={1}" -f $hit.PSChildName, $r.ExitCode)
                if ($r.TimedOut -or (@($r.UiSeen).Count -gt 0)) {
                    $null = Stop-WauUninstallAddonStrayInstallerUi
                    return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI/timeout msiexec' }
                }
            }
        }
    }

    $query = $NameQuery
    if (-not $query) { $query = ConvertFrom-WauUninstallAddonDisplayNameQuery -DisplayNameMatch $DisplayNameMatch }
    if ($query) {
        $includeEsr = ($Id -match '(?i)ESR') -or ($query -match '(?i)esr')
        $search = Uninstall-WauUninstallAddonWingetListMatches -Query $query -IncludeEsr:$includeEsr -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
        foreach ($a in @($search.Actions)) { Add-Act $a }
        foreach ($u in @($search.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
        if (-not $search.Ok) {
            return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = $search.FailReason }
        }
    }
    else {
        $wg = Invoke-WauUninstallAddonSilentWingetUninstall -Id $Id -TimeoutSeconds $TimeoutSeconds -LogPath $LogPath
        foreach ($u in @($wg.UiSeen)) { if ($u) { [void]$uiAny.Add($u) } }
        Add-Act ("winget exit={0}" -f $wg.ExitCode)
        if ($wg.TimedOut -or (@($wg.UiSeen).Count -gt 0)) {
            $null = Stop-WauUninstallAddonStrayInstallerUi
            return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'UI/timeout winget' }
        }
    }

    $appx = $AppxName
    if (-not $appx) { $appx = Get-WauUninstallAddonKnownStoreAppxName -Id $Id }
    if ($appx -or $PackageFamilyName -or (Test-WauUninstallAddonMsixWingetId -Id $Id) -or (Test-WauUninstallAddonStoreProductId -Id $Id)) {
        foreach ($a in @(Uninstall-WauUninstallAddonAppxPackages -Name $appx -PackageFamilyName $PackageFamilyName -DisplayNameMatch $DisplayNameMatch)) {
            Add-Act $a
        }
    }

    $left = @(Get-WauUninstallAddonRemainingInstalls -Id $Id -DisplayNameMatch $DisplayNameMatch -AppxName $appx -PackageFamilyName $PackageFamilyName -NameQuery $query)
    $ok = ($left.Count -eq 0)
    $stray = @(Get-WauUninstallAddonVisibleUninstallerWindows)
    if ($stray.Count -gt 0) {
        $null = Stop-WauUninstallAddonStrayInstallerUi
        return [pscustomobject]@{ Ok = $false; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = 'stray UI' }
    }
    return [pscustomobject]@{ Ok = $ok; Actions = @($actions.ToArray()); UiSeen = @($uiAny.ToArray()); FailReason = $(if ($ok) { $null } else { 'ARP/Appx/winget leftovers' }) }
}

function Install-WauUninstallAddonAdobeReaderSilent {
    <#
    .SYNOPSIS
      Silent install Adobe Acrobat Reader 64-bit for tests (no bootstrapper UI).
    #>
    param(
        [string]$Id = 'Adobe.Acrobat.Reader.64-bit',
        [int]$TimeoutSeconds = 600,
        [string]$LogPath = ''
    )
    $winget = Get-WauUninstallAddonWingetPath
    if (-not $winget) {
        return [pscustomobject]@{
            Ok = $false; ExitCode = -1; TimedOut = $false; DurationSeconds = 0
            UiSeen = @(); Actions = @('winget.exe not found')
        }
    }
    $wingetArgs = @(
        'install', '--id', $Id, '--exact', '--silent', '--disable-interactivity',
        '--accept-package-agreements', '--accept-source-agreements', '--scope', 'machine', '--force'
    )
    $stdout = Join-Path ([System.IO.Path]::GetTempPath()) ("wp-adobe-in-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    $stderr = Join-Path ([System.IO.Path]::GetTempPath()) ("wp-adobe-in-err-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $uiSeen = New-Object System.Collections.ArrayList
    try {
        $p = Start-Process -FilePath $winget -ArgumentList $wingetArgs -PassThru -WindowStyle Hidden `
            -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
        while (-not $p.HasExited) {
            foreach ($u in @(Get-WauUninstallAddonVisibleUninstallerWindows)) {
                $key = "{0}|{1}" -f $u.ProcessName, $u.MainWindowTitle
                if (-not ($uiSeen | Where-Object { $_ -eq $key })) { [void]$uiSeen.Add($key) }
            }
            if ((Get-Date) -ge $deadline) {
                Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
                $null = Stop-WauUninstallAddonStrayInstallerUi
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
            $null = Stop-WauUninstallAddonStrayInstallerUi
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
