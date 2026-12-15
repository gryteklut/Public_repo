#Requires -Version 5.1
<#
.SYNOPSIS
  Cross-platform config parse/validate, exclude-list generation, pause handling, status payload.
  Safe to unit-test on Linux pwsh (no Windows APIs).
#>
function ConvertTo-WingetPatchingHashtable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        $InputObject
    )

    process {
        if ($null -eq $InputObject) { return $null }
        if ($InputObject -is [hashtable]) { return $InputObject }
        if ($InputObject -is [System.Collections.IDictionary]) {
            $h = @{}
            foreach ($key in $InputObject.Keys) { $h[$key] = $InputObject[$key] }
            return $h
        }
        if ($InputObject -is [pscustomobject]) {
            $h = @{}
            foreach ($p in $InputObject.PSObject.Properties) {
                $h[$p.Name] = ConvertTo-WingetPatchingHashtable $p.Value
            }
            return $h
        }
        if ($InputObject -is [System.Collections.IEnumerable] -and -not ($InputObject -is [string])) {
            $list = @()
            foreach ($item in $InputObject) { $list += ,(ConvertTo-WingetPatchingHashtable $item) }
            return $list
        }
        return $InputObject
    }
}

function Read-WingetPatchingConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Config file not found: $Path"
    }

    $raw = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "Config file is empty: $Path"
    }

    try {
        $obj = $raw | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Config JSON parse failed: $($_.Exception.Message)"
    }

    $config = ConvertTo-WingetPatchingHashtable $obj
    # Windows PowerShell 5.1 ConvertFrom-Json unwraps single-element JSON arrays into scalars.
    # Normalize list fields so validation and exclude generation work on PS 5.1 and pwsh 7+.
    if ($null -eq $config) {
        throw "Config JSON did not deserialize to an object: $Path"
    }
    foreach ($listKey in @('excludedApps', 'includedApps', 'pinnedApps', 'majorLockedApps', 'removeApps', 'seriesMaps')) {
        if (-not $config.ContainsKey($listKey)) { continue }
        if ($null -eq $config[$listKey]) {
            $config[$listKey] = @()
            continue
        }
        # PS 5.1: single-element JSON arrays deserialize as a scalar string/object.
        if ($config[$listKey] -is [string]) {
            $config[$listKey] = @([string]$config[$listKey])
            continue
        }
        if ($config[$listKey] -is [System.Collections.IEnumerable] -and
            -not ($config[$listKey] -is [hashtable]) -and
            -not ($config[$listKey] -is [System.Collections.IDictionary])) {
            $config[$listKey] = @($config[$listKey])
            continue
        }
        $config[$listKey] = @($config[$listKey])
    }
    if (-not $config.ContainsKey('lockMajorVersion') -or $null -eq $config['lockMajorVersion']) {
        $config['lockMajorVersion'] = $false
    }
    elseif ($config['lockMajorVersion'] -isnot [bool]) {
        $config['lockMajorVersion'] = ($config['lockMajorVersion'] -in @($true, 1, 'true', 'True'))
    }
    # Safe defaults for GUI / sync fields (backward compatible).
    if (-not $config.ContainsKey('updateMode') -or [string]::IsNullOrWhiteSpace([string]$config['updateMode'])) {
        if ($config.ContainsKey('mode') -and [string]$config['mode'] -eq 'allowlist') {
            $config['updateMode'] = 'selected'
        }
        else {
            $config['updateMode'] = 'all'
        }
    }
    if (-not $config.ContainsKey('includedApps') -or $null -eq $config['includedApps']) {
        $config['includedApps'] = @()
    }
    if (-not $config.ContainsKey('configUrl') -or $null -eq $config['configUrl']) {
        $config['configUrl'] = ''
    }
    return $config
}

function Test-WingetPatchingConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )

    $errors = [System.Collections.Generic.List[string]]::new()

    foreach ($required in @('schemaVersion', 'configVersion', 'paused', 'excludedApps')) {
        if (-not $Config.ContainsKey($required)) {
            $errors.Add("Missing required property: $required")
        }
    }

    if ($Config.ContainsKey('schemaVersion') -and ($Config.schemaVersion -as [int]) -lt 1) {
        $errors.Add('schemaVersion must be >= 1')
    }

    if ($Config.ContainsKey('configVersion') -and ($Config.configVersion -as [int]) -lt 1) {
        $errors.Add('configVersion must be >= 1')
    }

    if ($Config.ContainsKey('paused') -and $Config.paused -isnot [bool]) {
        # JSON may deserialize as bool already; also accept 0/1
        if ($Config.paused -notin @($true, $false, 0, 1, 'true', 'false')) {
            $errors.Add('paused must be a boolean')
        }
    }

    if ($Config.ContainsKey('excludedApps') -and $null -ne $Config.excludedApps) {
        # Accept a lone string (PS 5.1 ConvertFrom-Json unwrap / ConvertTo-Json collapse) by normalizing.
        if ($Config.excludedApps -is [string]) {
            $Config.excludedApps = @([string]$Config.excludedApps)
        }
        if ($Config.excludedApps -isnot [System.Collections.IEnumerable] -or $Config.excludedApps -is [hashtable]) {
            $errors.Add('excludedApps must be an array of strings')
        }
        else {
            foreach ($id in @($Config.excludedApps)) {
                if ($null -eq $id -or [string]::IsNullOrWhiteSpace([string]$id)) {
                    $errors.Add('excludedApps entries must be non-empty strings')
                    break
                }
            }
        }
    }

    if ($Config.ContainsKey('mode') -and $Config.mode -notin @('blocklist', 'allowlist', $null, '')) {
        $errors.Add("mode must be 'blocklist' or 'allowlist' when set")
    }

    if ($Config.ContainsKey('updateMode') -and $null -ne $Config.updateMode -and "$($Config.updateMode)" -ne '') {
        if ($Config.updateMode -notin @('all', 'selected')) {
            $errors.Add("updateMode must be 'all' or 'selected' when set")
        }
        elseif ("$($Config.updateMode)" -eq 'selected') {
            $inc = @()
            if ($Config.ContainsKey('includedApps') -and $null -ne $Config.includedApps) {
                $rawInc = $Config.includedApps
                if ($rawInc -is [string]) { $rawInc = @([string]$rawInc) }
                $inc = @($rawInc | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace([string]$_) })
            }
            if ($inc.Count -eq 0) {
                $errors.Add('updateMode=selected requires at least one includedApps entry')
            }
        }
    }

    if ($Config.ContainsKey('includedApps') -and $null -ne $Config.includedApps) {
        if ($Config.includedApps -is [string]) {
            $Config.includedApps = @([string]$Config.includedApps)
        }
        if ($Config.includedApps -isnot [System.Collections.IEnumerable] -or $Config.includedApps -is [hashtable]) {
            $errors.Add('includedApps must be an array of strings')
        }
        else {
            foreach ($id in @($Config.includedApps)) {
                if ($null -eq $id -or [string]::IsNullOrWhiteSpace([string]$id)) {
                    $errors.Add('includedApps entries must be non-empty strings')
                    break
                }
            }
        }
    }

    if ($Config.ContainsKey('configUrl') -and $null -ne $Config.configUrl -and "$($Config.configUrl)" -ne '') {
        $url = [string]$Config.configUrl
        if ($url -notmatch '^(https?|file)://' -and $url -notmatch '^[A-Za-z]:\\') {
            $errors.Add('configUrl must be an http(s)/file URL or a local path when set')
        }
    }

    if ($Config.ContainsKey('pinnedApps') -and $null -ne $Config.pinnedApps) {
        foreach ($pin in @($Config.pinnedApps)) {
            $pinHash = ConvertTo-WingetPatchingHashtable $pin
            if (-not $pinHash -or -not $pinHash.ContainsKey('id') -or -not $pinHash.ContainsKey('version')) {
                $errors.Add('pinnedApps entries require id and version')
                break
            }
        }
    }

    if ($Config.ContainsKey('lockMajorVersion') -and $null -ne $Config.lockMajorVersion) {
        if ($Config.lockMajorVersion -isnot [bool] -and $Config.lockMajorVersion -notin @($true, $false, 0, 1, 'true', 'false')) {
            $errors.Add('lockMajorVersion must be a boolean')
        }
    }

    if ($Config.ContainsKey('majorLockedApps') -and $null -ne $Config.majorLockedApps) {
        if ($Config.majorLockedApps -is [string]) {
            $Config.majorLockedApps = @([string]$Config.majorLockedApps)
        }
        foreach ($entry in @($Config.majorLockedApps)) {
            if ($entry -is [string]) {
                if ([string]::IsNullOrWhiteSpace($entry)) {
                    $errors.Add('majorLockedApps string entries must be non-empty')
                    break
                }
                continue
            }
            $h = ConvertTo-WingetPatchingHashtable $entry
            if (-not $h -or -not $h.ContainsKey('id') -or [string]::IsNullOrWhiteSpace([string]$h.id)) {
                $errors.Add('majorLockedApps object entries require id')
                break
            }
            if ($h.ContainsKey('maxMajor') -and $null -ne $h.maxMajor) {
                $mm = $h.maxMajor -as [int]
                if ($null -eq $mm -or $mm -lt 0) {
                    $errors.Add('majorLockedApps.maxMajor must be a non-negative integer when set')
                    break
                }
            }
        }
    }

    if ($Config.ContainsKey('seriesMaps') -and $null -ne $Config.seriesMaps) {
        if ($Config.seriesMaps -is [string]) {
            $errors.Add('seriesMaps must be an array of objects')
        }
        else {
            foreach ($entry in @($Config.seriesMaps)) {
                $h = ConvertTo-WingetPatchingHashtable $entry
                if (-not $h -or [string]::IsNullOrWhiteSpace([string]$h.fromId) -or [string]::IsNullOrWhiteSpace([string]$h.toId)) {
                    $errors.Add('seriesMaps entries require fromId and toId')
                    break
                }
                if ($h.ContainsKey('whenMajor') -and $null -ne $h.whenMajor) {
                    $wm = $h.whenMajor -as [int]
                    if ($null -eq $wm -or $wm -lt 0) {
                        $errors.Add('seriesMaps.whenMajor must be a non-negative integer when set')
                        break
                    }
                }
            }
        }
    }

    return [pscustomobject]@{
        IsValid = ($errors.Count -eq 0)
        Errors  = @($errors)
    }
}

function Get-WingetPatchingVersionMajor {
    <#
    .SYNOPSIS
      Parse the leading major integer from a winget/semver-like version string.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Version
    )
    if ([string]::IsNullOrWhiteSpace($Version)) { return $null }
    if ($Version -match '^\s*(\d+)') {
        return [int]$Matches[1]
    }
    return $null
}

function Get-WingetPatchingMajorLockEntries {
    <#
    .SYNOPSIS
      Normalize majorLockedApps + lockMajorVersion into a list of @{ Id; MaxMajor }.
      MaxMajor may be $null meaning "use installed major at refresh time".
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )

    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($raw in @($Config.majorLockedApps)) {
        if ($null -eq $raw) { continue }
        if ($raw -is [string]) {
            if ([string]::IsNullOrWhiteSpace([string]$raw)) { continue }
            [void]$entries.Add([pscustomobject]@{ Id = [string]$raw.Trim(); MaxMajor = $null })
            continue
        }
        $h = ConvertTo-WingetPatchingHashtable $raw
        if (-not $h -or -not $h.id) { continue }
        $mm = $null
        if ($h.ContainsKey('maxMajor') -and $null -ne $h.maxMajor -and "$($h.maxMajor)" -ne '') {
            $mm = [int]$h.maxMajor
        }
        [void]$entries.Add([pscustomobject]@{ Id = [string]$h.id.Trim(); MaxMajor = $mm })
    }
    return ,$entries.ToArray()
}

function Get-WingetPatchingSeriesMaps {
    <#
    .SYNOPSIS
      Normalize config.seriesMaps: when an install looks like major N under fromId, treat canonicalId as the series.
    .DESCRIPTION
      KeePass: 1.x belongs to DominikReichl.KeePass.Classic; 2.x is DominikReichl.KeePass.
      Winget often correlates old KeePass 1.x ARP rows to DominikReichl.KeePass — exclude fromId and
      never allow WAU to install 2.x for a 1.x install.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )
    $maps = New-Object System.Collections.ArrayList
    if (-not $Config.ContainsKey('seriesMaps') -or $null -eq $Config.seriesMaps) {
        return @()
    }
    $rawMaps = $Config.seriesMaps
    if ($rawMaps -isnot [System.Collections.IEnumerable] -or $rawMaps -is [string]) {
        $rawMaps = @($rawMaps)
    }
    foreach ($raw in @($rawMaps)) {
        $h = ConvertTo-WingetPatchingHashtable $raw
        if (-not $h) { continue }
        $fromId = [string]$h.fromId
        $toId = [string]$h.toId
        if ([string]::IsNullOrWhiteSpace($fromId) -or [string]::IsNullOrWhiteSpace($toId)) { continue }
        $whenMajor = 1
        if ($h.ContainsKey('whenMajor') -and $null -ne $h.whenMajor) {
            $whenMajor = [int]$h.whenMajor
        }
        $displayMatch = ''
        if ($h.ContainsKey('displayNameMatch') -and $h.displayNameMatch) {
            $displayMatch = [string]$h.displayNameMatch
        }
        [void]$maps.Add([pscustomobject]@{
                FromId           = $fromId.Trim()
                ToId             = $toId.Trim()
                WhenMajor        = $whenMajor
                DisplayNameMatch = $displayMatch
            })
    }
    return @($maps.ToArray())
}

function Get-WingetPatchingArpVersions {
    <#
    .SYNOPSIS
      Read DisplayVersion values from Uninstall registry (works under SYSTEM; winget list may not).
    #>
    [CmdletBinding()]
    param(
        [string]$DisplayNameMatch = '',
        [string]$IdHint = ''
    )
    $versions = New-Object System.Collections.ArrayList
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    $apps = Get-ItemProperty -Path $paths -ErrorAction SilentlyContinue
    foreach ($app in @($apps)) {
        if (-not $app.DisplayName) { continue }
        $match = $false
        if ($DisplayNameMatch -and ($app.DisplayName -match $DisplayNameMatch)) { $match = $true }
        if ($IdHint -and $app.DisplayName -and ($app.DisplayName -replace '\s', '') -match [regex]::Escape(($IdHint -replace '\.', ''))) {
            # weak fallback; prefer DisplayNameMatch
        }
        if (-not $match) { continue }
        if ($app.DisplayVersion) {
            [void]$versions.Add([string]$app.DisplayVersion)
        }
    }
    return @($versions.ToArray())
}

function Get-WingetPatchingInstalledVersionsForId {
    <#
    .SYNOPSIS
      Return installed version strings for a winget package id (Windows only).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Id
    )

    $versions = New-Object System.Collections.ArrayList
    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $winget) { return @() }

    try {
        $out = & winget.exe list --id $Id --exact --accept-source-agreements --disable-interactivity 2>$null | Out-String
    }
    catch {
        return @()
    }
    if ([string]::IsNullOrWhiteSpace($out)) { return @() }
    if ($out -match 'No installed package found') { return @() }

    foreach ($line in ($out -split "`r?`n")) {
        if ($line -notmatch [regex]::Escape($Id)) { continue }
        if ($line -match '^\s*Name\s+Id\s+Version') { continue }
        if ($line -match '^-+') { continue }
        # winget columns are often single-spaced between Name and Id; prefer regex after Id.
        if ($line -match ("{0}\s+(\S+)" -f [regex]::Escape($Id))) {
            $ver = $Matches[1]
            if ($ver -and $ver -ne 'Unknown' -and $ver -ne '-' -and $ver -ne 'winget' -and $ver -ne 'msstore') {
                [void]$versions.Add($ver)
                continue
            }
        }
        $parts = @($line -split '\s{2,}' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        for ($i = 0; $i -lt $parts.Count; $i++) {
            if ($parts[$i] -eq $Id -and ($i + 1) -lt $parts.Count) {
                $ver = $parts[$i + 1]
                if ($ver -and $ver -ne 'Unknown' -and $ver -ne '-') {
                    [void]$versions.Add($ver)
                }
                break
            }
        }
    }
    return @($versions.ToArray())
}

function Get-WingetPatchingRemoveAppIds {
    <#
    .SYNOPSIS
      Collect winget ids from config.removeApps (string or object entries).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )
    $ids = New-Object System.Collections.ArrayList
    if (-not $Config.ContainsKey('removeApps') -or $null -eq $Config.removeApps) {
        return @()
    }
    $raw = $Config.removeApps
    if ($raw -is [string]) { $raw = @([string]$raw) }
    foreach ($entry in @($raw)) {
        if ($null -eq $entry) { continue }
        if ($entry -is [string]) {
            if (-not [string]::IsNullOrWhiteSpace($entry)) { [void]$ids.Add($entry.Trim()) }
            continue
        }
        $h = ConvertTo-WingetPatchingHashtable $entry
        if ($h -and $h.id -and -not [string]::IsNullOrWhiteSpace([string]$h.id)) {
            [void]$ids.Add([string]$h.id.Trim())
        }
    }
    return @($ids.ToArray())
}

function Merge-WingetPatchingExcludeIds {
    <#
    .SYNOPSIS
      Union config.excludedApps with extra ids (major-lock + removeApps).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config,

        [string[]]$ExtraIds = @()
    )
    $merged = New-Object System.Collections.ArrayList
    if ($Config.ContainsKey('excludedApps') -and $null -ne $Config.excludedApps) {
        $raw = $Config.excludedApps
        if ($raw -is [string]) { $raw = @([string]$raw) }
        foreach ($x in @($raw)) {
            if ($x -and -not [string]::IsNullOrWhiteSpace([string]$x) -and -not $merged.Contains([string]$x)) {
                [void]$merged.Add([string]$x)
            }
        }
    }
    foreach ($x in @($ExtraIds)) {
        if ($x -and -not [string]::IsNullOrWhiteSpace([string]$x) -and -not $merged.Contains([string]$x)) {
            [void]$merged.Add([string]$x)
        }
    }
    $Config.excludedApps = @($merged.ToArray())
    return @($merged.ToArray())
}

function Invoke-WingetPatchingMajorLockRefresh {
    <#
    .SYNOPSIS
      Apply major-version locks via winget gating pins and dynamic exclude merges.
    .DESCRIPTION
      WAU 2.12 upgrades with `winget upgrade --id ...`, which bypasses non-blocking pins
      when the id is named explicitly. winget also rejects combining --version with --blocking.
      Strategy: gating pin `--version N.*` for defense-in-depth, and ALWAYS add the id to
      excluded_apps.txt when catalog major > locked major (this is what stops WAU).
      KeePass footgun: ARP "KeePass Password Safe 1.x" correlates to DominikReichl.KeePass
      (2.x catalog only); WAU then falls back to install and side-installs KeePass 2.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config,

        [Parameter(Mandatory)]
        [string]$ExcludedAppsPath,

        [switch]$SkipWingetPin
    )

    $lockAll = $false
    if ($Config.ContainsKey('lockMajorVersion')) {
        $v = $Config.lockMajorVersion
        $lockAll = ($v -is [bool] -and $v) -or ($v -eq 1) -or ("$v" -eq 'true')
    }

    $lockEntries = @(Get-WingetPatchingMajorLockEntries -Config $Config)
    $actions = New-Object System.Collections.ArrayList
    $dynamicExcludes = New-Object System.Collections.ArrayList
    $appliedPins = New-Object System.Collections.ArrayList

    $idsToProcess = New-Object System.Collections.ArrayList
    $entryById = @{}
    foreach ($e in $lockEntries) {
        if ($e.Id) {
            if (-not $idsToProcess.Contains($e.Id)) { [void]$idsToProcess.Add($e.Id) }
            $entryById[$e.Id] = $e
        }
    }

    if ($lockAll) {
        [void]$actions.Add('lockMajorVersion=true: scanning winget list for installed ids')
        try {
            $out = & winget.exe list --accept-source-agreements --disable-interactivity 2>$null | Out-String
            foreach ($line in ($out -split "`r?`n")) {
                if ($line -match '([A-Za-z0-9][A-Za-z0-9_.+\-]*\.[A-Za-z0-9_.+\-]+)') {
                    $cand = $Matches[1]
                    # Skip obvious non-package tokens
                    if ($cand -match '^(MSIX\\|Microsoft\.Ink)') { continue }
                    if (-not $idsToProcess.Contains($cand)) { [void]$idsToProcess.Add($cand) }
                }
            }
        }
        catch {
            [void]$actions.Add("lockMajorVersion scan failed: $($_.Exception.Message)")
        }
    }

    foreach ($idRaw in @($idsToProcess.ToArray())) {
        # Guard: never pass hashtables/objects into [string]$Id (PS can enumerate odd items).
        if ($null -eq $idRaw -or $idRaw -is [hashtable] -or $idRaw -is [System.Collections.IDictionary]) {
            [void]$actions.Add('major lock: skipped non-string id entry')
            continue
        }
        $id = [string]$idRaw
        if ([string]::IsNullOrWhiteSpace($id) -or $id -match '^(System\.Collections|@{)') {
            [void]$actions.Add("major lock: skipped invalid id '$id'")
            continue
        }
        $installedVersions = @(Get-WingetPatchingInstalledVersionsForId -Id $id)
        if ($installedVersions.Count -eq 0) { continue }

        $majors = New-Object System.Collections.ArrayList
        foreach ($ver in $installedVersions) {
            $m = Get-WingetPatchingVersionMajor -Version ([string]$ver)
            if ($null -ne $m) { [void]$majors.Add($m) }
        }
        if ($majors.Count -eq 0) { continue }

        # Protect the lowest installed series (KeePass 1.x must not jump to 2.x).
        $installedMajor = ($majors.ToArray() | Measure-Object -Minimum).Minimum
        $targetMajor = [int]$installedMajor
        if ($entryById.ContainsKey($id) -and $null -ne $entryById[$id].MaxMajor) {
            $targetMajor = [int]$entryById[$id].MaxMajor
        }

        $pinSpec = "$targetMajor.*"
        # Note: --version and --blocking are mutually exclusive in winget; use gating pin only.
        if (-not $SkipWingetPin -and $PSCmdlet.ShouldProcess($id, "winget pin add --version $pinSpec")) {
            try {
                $null = & winget.exe pin remove --id $id --exact --disable-interactivity --accept-source-agreements 2>$null
                $pinOut = & winget.exe pin add --id $id --exact --version $pinSpec --force --accept-source-agreements --disable-interactivity 2>&1 | Out-String
                [void]$actions.Add("pin ${id} -> $pinSpec : $($pinOut.Trim() -replace '\r?\n',' | ')")
                if ($pinOut -match 'Pin added successfully|Pin already exists') {
                    [void]$appliedPins.Add("$id@$pinSpec")
                }
            }
            catch {
                [void]$actions.Add("pin ${id} failed: $($_.Exception.Message)")
            }
        }

        $availMajor = $null
        try {
            $show = & winget.exe show --id $id --exact --source winget --accept-source-agreements --disable-interactivity 2>&1 | Out-String
            if ($show -match '(?m)^\s*Version:\s*([^\r\n]+)') {
                $availMajor = Get-WingetPatchingVersionMajor -Version $Matches[1].Trim()
            }
        }
        catch {
            [void]$actions.Add("available-version probe failed for ${id}: $($_.Exception.Message)")
        }

        $needsExclude = $false
        if ($null -ne $availMajor -and $availMajor -gt $targetMajor) {
            $needsExclude = $true
            [void]$actions.Add("exclude ${id}: catalog major $availMajor > locked major $targetMajor (installed=$($installedVersions -join ','))")
        }
        else {
            $distinct = @($majors.ToArray() | Select-Object -Unique)
            $maxInstalled = ($distinct | Measure-Object -Maximum).Maximum
            if ($distinct.Count -gt 1 -and $maxInstalled -gt $targetMajor) {
                $needsExclude = $true
                [void]$actions.Add("exclude ${id}: mixed majors [$($distinct -join ',')] locking to $targetMajor")
            }
        }

        if ($needsExclude -and -not $dynamicExcludes.Contains($id)) {
            [void]$dynamicExcludes.Add($id)
        }
    }

    # Series maps (KeePass Classic): if 1.x is installed, exclude the 2.x winget id always.
    # Prefer ARP/registry detection — winget list under SYSTEM often misses machine ARP rows.
    $seriesMaps = @(Get-WingetPatchingSeriesMaps -Config $Config)
    $modsDir = $null
    try {
        $pathsBag = Get-WingetPatchingPathBag
        $modsDir = $pathsBag.ModsDirectory
    }
    catch { $modsDir = $null }

    foreach ($map in $seriesMaps) {
        $wingetVers = @(Get-WingetPatchingInstalledVersionsForId -Id $map.FromId)
        $arpVers = @()
        if ($map.DisplayNameMatch) {
            $arpVers = @(Get-WingetPatchingArpVersions -DisplayNameMatch $map.DisplayNameMatch)
        }
        $allVers = @($wingetVers + $arpVers | Select-Object -Unique)
        $hasWhenMajor = $false
        foreach ($ver in $allVers) {
            $m = Get-WingetPatchingVersionMajor -Version ([string]$ver)
            if ($null -ne $m -and $m -eq [int]$map.WhenMajor) {
                $hasWhenMajor = $true
                break
            }
        }
        # Also treat "KeePass Password Safe 1.xx" style names as whenMajor even if DisplayVersion parse fails
        if (-not $hasWhenMajor -and $map.DisplayNameMatch) {
            $paths = @(
                'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
            )
            $hit = Get-ItemProperty -Path $paths -ErrorAction SilentlyContinue |
                Where-Object { $_.DisplayName -and ($_.DisplayName -match $map.DisplayNameMatch) -and ($_.DisplayName -match ('\b' + [int]$map.WhenMajor + '\.')) } |
                Select-Object -First 1
            if ($hit) { $hasWhenMajor = $true }
        }

        if ($hasWhenMajor) {
            if (-not $dynamicExcludes.Contains($map.FromId)) {
                [void]$dynamicExcludes.Add($map.FromId)
                [void]$actions.Add("exclude $($map.FromId): series map -> $($map.ToId) when major=$($map.WhenMajor) (installed=$($allVers -join ','))")
            }
            # Never exclude the canonical series id (Classic stays upgradable within whenMajor).
            while ($dynamicExcludes.Contains($map.ToId)) {
                [void]$dynamicExcludes.Remove($map.ToId)
                [void]$actions.Add("series map: keep $($map.ToId) out of excludes")
            }
            if ($Config.ContainsKey('excludedApps') -and $Config.excludedApps) {
                $cleaned = @($Config.excludedApps | Where-Object { $_ -and ([string]$_).Trim() -ne $map.ToId })
                if (@($cleaned).Count -ne @($Config.excludedApps).Count) {
                    $Config.excludedApps = $cleaned
                    [void]$actions.Add("series map: removed $($map.ToId) from config excludedApps")
                }
            }

            # Gating pin on fromId to whenMajor.* (defense in depth)
            if (-not $SkipWingetPin) {
                $pinSpec = "$($map.WhenMajor).*"
                try {
                    $null = & winget.exe pin remove --id $map.FromId --exact --disable-interactivity --accept-source-agreements 2>$null
                    $pinOut = & winget.exe pin add --id $map.FromId --exact --version $pinSpec --force --accept-source-agreements --disable-interactivity 2>&1 | Out-String
                    [void]$actions.Add("series pin $($map.FromId) -> $pinSpec : $($pinOut.Trim() -replace '\r?\n',' | ')")
                    if ($pinOut -match 'Pin added successfully|Pin already exists') {
                        [void]$appliedPins.Add("$($map.FromId)@$pinSpec")
                    }
                }
                catch {
                    [void]$actions.Add("series pin $($map.FromId) failed: $($_.Exception.Message)")
                }
            }

            # Register upgrades under the canonical id when winget has not listed it yet
            # (e.g. Inno KeePass 1.x correlated only to DominikReichl.KeePass).
            $toVers = @(Get-WingetPatchingInstalledVersionsForId -Id $map.ToId)
            if ($toVers.Count -eq 0 -and $PSCmdlet.ShouldProcess($map.ToId, 'winget install canonical series id')) {
                try {
                    $instOut = & winget.exe install --id $map.ToId --exact --source winget `
                        --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1 | Out-String
                    [void]$actions.Add("series map install $($map.ToId): $($instOut.Trim() -replace '\r?\n',' | ')")
                }
                catch {
                    [void]$actions.Add("series map install $($map.ToId) failed: $($_.Exception.Message)")
                }
            }
            elseif ($toVers.Count -gt 0 -and -not $SkipWingetPin) {
                $pinSpecTo = "$($map.WhenMajor).*"
                try {
                    $null = & winget.exe pin remove --id $map.ToId --exact --disable-interactivity --accept-source-agreements 2>$null
                    $pinTo = & winget.exe pin add --id $map.ToId --exact --version $pinSpecTo --force --accept-source-agreements --disable-interactivity 2>&1 | Out-String
                    [void]$actions.Add("series pin $($map.ToId) -> $pinSpecTo : $($pinTo.Trim() -replace '\r?\n',' | ')")
                    if ($pinTo -match 'Pin added successfully|Pin already exists') {
                        [void]$appliedPins.Add("$($map.ToId)@$pinSpecTo")
                    }
                }
                catch {
                    [void]$actions.Add("series pin $($map.ToId) failed: $($_.Exception.Message)")
                }
            }

            # WAU per-app preinstall mod: hard-skip upgrade/install of fromId (SYSTEM-safe)
            if ($modsDir) {
                if (-not (Test-Path -LiteralPath $modsDir)) {
                    New-Item -ItemType Directory -Path $modsDir -Force | Out-Null
                }
                $pre = Join-Path $modsDir ($map.FromId + '-preinstall.ps1')
                $preBody = @"
# Auto-generated by Winget Patching series map: $($map.FromId) major $($map.WhenMajor) -> $($map.ToId)
# Return `$false so WAU Update-App skips this package (blocks side-install of next major).
`$false
"@
                [System.IO.File]::WriteAllText($pre, $preBody)
                [void]$actions.Add("wrote series skip mod $pre")
            }
        }
    }

    $removeIds = @(Get-WingetPatchingRemoveAppIds -Config $Config)
    foreach ($rid in $removeIds) {
        if (-not $dynamicExcludes.Contains($rid)) {
            [void]$dynamicExcludes.Add($rid)
            [void]$actions.Add("exclude ${rid}: on removeApps list (block WAU reinstall)")
        }
    }

    $null = Merge-WingetPatchingExcludeIds -Config $Config -ExtraIds @($dynamicExcludes.ToArray())
    if ($PSCmdlet.ShouldProcess($ExcludedAppsPath, 'Rewrite excluded_apps.txt with major-lock/removeApps merges')) {
        $null = Write-WingetPatchingExcludedAppsFile -Config $Config -Path $ExcludedAppsPath
        [void]$actions.Add("excluded_apps rewritten ($(@($Config.excludedApps).Count) entries)")
    }

    return [pscustomobject]@{
        AppliedPins     = @($appliedPins.ToArray())
        DynamicExcludes = @($dynamicExcludes.ToArray())
        Actions         = @($actions.ToArray())
    }
}

function Get-WingetPatchingPaused {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )

    $v = $Config['paused']
    if ($v -is [bool]) { return $v }
    if ($v -eq 1 -or "$v" -eq 'true') { return $true }
    if ($v -eq 0 -or "$v" -eq 'false') { return $false }
    return $false
}

function Get-WingetPatchingExcludedAppsContent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config,

        [string]$ListVersion = $null
    )

    $versionLabel = if ($ListVersion) { $ListVersion } else { [string]$Config.configVersion }
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('# excluded_apps.txt — GENERATED; do not edit by hand')
    $lines.Add("# GeneratedFrom: config.json configVersion=$versionLabel")
    $lines.Add("# GeneratedAtUtc: $([DateTime]::UtcNow.ToString('o'))")
    $lines.Add('# Team edits config.json only (excludedApps).')

    $apps = @()
    if ($Config.ContainsKey('excludedApps') -and $null -ne $Config.excludedApps) {
        $rawApps = $Config.excludedApps
        if ($rawApps -is [string]) {
            $rawApps = @([string]$rawApps)
        }
        else {
            $rawApps = @($rawApps)
        }
        $apps = @(
            $rawApps | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        )
    }

    if ($apps.Count -eq 0) {
        $lines.Add('# (empty = update everything winget can detect)')
    }
    else {
        foreach ($id in $apps) {
            $lines.Add($id.Trim())
        }
    }

    return ($lines -join [Environment]::NewLine) + [Environment]::NewLine
}

function ConvertTo-WingetPatchingConfigPlainHashtable {
    <#
    .SYNOPSIS
      Flatten live config to a PS 5.1–safe hashtable for JSON rewrite (preserves seriesMaps/removeApps/schedule).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config,

        [string[]]$RemoveAppsOverride = $null
    )

    $updateMode = 'all'
    if ($Config.ContainsKey('updateMode') -and -not [string]::IsNullOrWhiteSpace([string]$Config.updateMode)) {
        $updateMode = [string]$Config.updateMode
    }
    elseif ($Config.ContainsKey('mode') -and [string]$Config.mode -eq 'allowlist') {
        $updateMode = 'selected'
    }
    $mode = if ($updateMode -eq 'selected') { 'allowlist' } else {
        if ($Config.ContainsKey('mode') -and $Config.mode) { [string]$Config.mode } else { 'blocklist' }
    }

    $plain = @{
        schemaVersion     = $Config.schemaVersion
        configVersion     = $Config.configVersion
        ring              = $Config.ring
        paused            = [bool](Get-WingetPatchingPaused -Config $Config)
        mode              = $mode
        updateMode        = $updateMode
        includedApps      = @()
        excludedApps      = @($Config.excludedApps)
        pinnedApps        = @()
        lockMajorVersion  = [bool]$Config.lockMajorVersion
        majorLockedApps   = @()
        seriesMaps        = @()
        removeApps        = @()
        notificationLevel = $Config.notificationLevel
        removalNotify     = $null
        configUrl         = $(if ($Config.ContainsKey('configUrl') -and $Config.configUrl) { [string]$Config.configUrl } else { '' })
    }
    if ($Config.ContainsKey('removalNotify') -and $Config.removalNotify) {
        $rn = ConvertTo-WingetPatchingHashtable $Config.removalNotify
        if ($rn) {
            $plain.removalNotify = @{}
            foreach ($k in @('enabled', 'title', 'messageBefore', 'messageAfter', 'notifyAfter', 'notifyTitle', 'notifyMessage')) {
                if ($rn.ContainsKey($k) -and $null -ne $rn[$k]) { $plain.removalNotify[$k] = $rn[$k] }
            }
        }
    }
    if ($Config.ContainsKey('includedApps') -and $null -ne $Config.includedApps) {
        $inc = New-Object System.Collections.ArrayList
        $rawInc = $Config.includedApps
        if ($rawInc -is [string]) { $rawInc = @([string]$rawInc) }
        foreach ($x in @($rawInc)) {
            if ($x -and -not [string]::IsNullOrWhiteSpace([string]$x)) {
                [void]$inc.Add([string]$x.Trim())
            }
        }
        $plain.includedApps = @($inc.ToArray())
    }
    if ($Config.ContainsKey('pinnedApps') -and $Config.pinnedApps) {
        $pins = New-Object System.Collections.ArrayList
        foreach ($p in @($Config.pinnedApps)) {
            $h = ConvertTo-WingetPatchingHashtable $p
            if ($h -and $h.id) {
                [void]$pins.Add(@{ id = [string]$h.id; version = [string]$h.version })
            }
        }
        $plain.pinnedApps = @($pins.ToArray())
    }
    if ($Config.ContainsKey('majorLockedApps') -and $null -ne $Config.majorLockedApps) {
        $maj = New-Object System.Collections.ArrayList
        foreach ($m in @($Config.majorLockedApps)) {
            if ($m -is [string]) {
                [void]$maj.Add([string]$m)
                continue
            }
            $h = ConvertTo-WingetPatchingHashtable $m
            if ($h -and $h.id) {
                $row = @{ id = [string]$h.id }
                if ($h.ContainsKey('maxMajor') -and $null -ne $h.maxMajor) {
                    $row.maxMajor = [int]$h.maxMajor
                }
                [void]$maj.Add($row)
            }
        }
        $plain.majorLockedApps = @($maj.ToArray())
    }
    $mapRows = New-Object System.Collections.ArrayList
    foreach ($map in @(Get-WingetPatchingSeriesMaps -Config $Config)) {
        $row = @{
            fromId    = $map.FromId
            toId      = $map.ToId
            whenMajor = [int]$map.WhenMajor
        }
        if ($map.DisplayNameMatch) { $row.displayNameMatch = [string]$map.DisplayNameMatch }
        [void]$mapRows.Add($row)
    }
    $plain.seriesMaps = @($mapRows.ToArray())
    if ($null -ne $RemoveAppsOverride) {
        $plain.removeApps = @($RemoveAppsOverride)
    }
    else {
        $plain.removeApps = @(Get-WingetPatchingRemoveAppIds -Config $Config)
    }
    if ($Config.ContainsKey('schedule') -and $Config.schedule) {
        $s = ConvertTo-WingetPatchingHashtable $Config.schedule
        if ($s) {
            $plain.schedule = @{}
            foreach ($k in @('frequency', 'monthlyWeek', 'weekday', 'localTime', 'randomDelayMax', 'atLogon')) {
                if ($s.ContainsKey($k)) { $plain.schedule[$k] = $s[$k] }
            }
        }
    }
    return $plain
}

function Write-WingetPatchingConfigFile {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config,

        [Parameter(Mandatory)]
        [string]$Path,

        [string[]]$RemoveAppsOverride = $null
    )

    if (-not $PSCmdlet.ShouldProcess($Path, 'Write config.json')) {
        return $Path
    }
    $plain = ConvertTo-WingetPatchingConfigPlainHashtable -Config $Config -RemoveAppsOverride $RemoveAppsOverride
    Add-Type -AssemblyName System.Web.Extensions -ErrorAction SilentlyContinue
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $ser.MaxJsonLength = 32MB
    [System.IO.File]::WriteAllText($Path, $ser.Serialize($plain))
    return $Path
}

function Write-WingetPatchingExcludedAppsFile {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config,

        [Parameter(Mandatory)]
        [string]$Path
    )

    if (-not $PSCmdlet.ShouldProcess($Path, 'Write excluded_apps.txt')) {
        return $Path
    }

    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    $content = Get-WingetPatchingExcludedAppsContent -Config $Config
    # WAU expects ANSI/UTF8 without BOM typically; UTF8 no BOM is fine cross-platform
    [System.IO.File]::WriteAllText($Path, $content)
    return $Path
}

function Get-WingetPatchingStatusObject {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config,

        [Parameter(Mandatory)]
        [ValidateSet('Success', 'Paused', 'ConfigInvalid', 'Failed', 'Skipped')]
        [string]$RunResult,

        [string]$Message = '',

        [string]$PackageVersion = '',

        [string]$WauVersion = '',

        [string]$ScriptVersion = '',

        [int]$OutdatedNonExcludedCount = 0,

        [object[]]$OutdatedNonExcluded = @(),

        [bool]$UserContextRan = $false,

        [string]$ConfigPath = '',

        [string]$ExcludedAppsPath = ''
    )

    $excludedCount = 0
    if ($Config.ContainsKey('excludedApps') -and $null -ne $Config.excludedApps) {
        $excludedCount = @($Config.excludedApps).Count
    }

    return [ordered]@{
        SchemaVersion             = 1
        LastRunUtc                = [DateTime]::UtcNow.ToString('o')
        RunResult                 = $RunResult
        Message                   = $Message
        ConfigVersion             = $Config.configVersion
        Ring                      = $(if ($Config.ContainsKey('ring')) { $Config.ring } else { '' })
        Paused                    = (Get-WingetPatchingPaused -Config $Config)
        ExcludedAppsCount         = $excludedCount
        PackageVersion            = $PackageVersion
        WauVersion                = $WauVersion
        ScriptVersion             = $ScriptVersion
        UserContextRan            = $UserContextRan
        OutdatedNonExcludedCount  = $OutdatedNonExcludedCount
        OutdatedNonExcluded       = @($OutdatedNonExcluded)
        ConfigPath                = $ConfigPath
        ExcludedAppsPath          = $ExcludedAppsPath
    }
}

function Write-WingetPatchingStatusFile {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Status,

        [Parameter(Mandatory)]
        [string]$Path
    )

    if (-not $PSCmdlet.ShouldProcess($Path, 'Write status.json')) {
        return $Path
    }

    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    $json = $Status | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($Path, $json + [Environment]::NewLine)
    return $Path
}

function Invoke-WingetPatchingConfigPrep {
    <#
    .SYNOPSIS
      Load + validate config, write excluded_apps.txt, return whether upgrades should run.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ConfigPath,

        [Parameter(Mandatory)]
        [string]$ExcludedAppsPath
    )

    $config = Read-WingetPatchingConfig -Path $ConfigPath
    $validation = Test-WingetPatchingConfig -Config $config
    if (-not $validation.IsValid) {
        return [pscustomobject]@{
            Ok              = $false
            ShouldUpgrade   = $false
            Paused          = $false
            Config          = $config
            Validation      = $validation
            ExcludedAppsPath = $null
            Reason          = 'ConfigInvalid'
            Message         = ($validation.Errors -join '; ')
        }
    }

    $null = Write-WingetPatchingExcludedAppsFile -Config $config -Path $ExcludedAppsPath
    $paused = Get-WingetPatchingPaused -Config $config

    $majorLock = $null
    $onWindows = ($env:OS -eq 'Windows_NT') -or ($PSVersionTable.PSEdition -eq 'Desktop') -or ($IsWindows -eq $true)
    if ($onWindows -and -not $paused) {
        try {
            $majorLock = Invoke-WingetPatchingMajorLockRefresh -Config $config -ExcludedAppsPath $ExcludedAppsPath
        }
        catch {
            $majorLock = [pscustomobject]@{
                AppliedPins     = @()
                DynamicExcludes = @()
                Actions         = @("major lock refresh error: $($_.Exception.Message)")
            }
        }
    }

    if ($paused) {
        return [pscustomobject]@{
            Ok               = $true
            ShouldUpgrade    = $false
            Paused           = $true
            Config           = $config
            Validation       = $validation
            ExcludedAppsPath = $ExcludedAppsPath
            MajorLock        = $majorLock
            Reason           = 'Paused'
            Message          = 'Config paused=true; upgrades skipped'
        }
    }

    $msg = 'Config applied; upgrades allowed'
    if ($majorLock -and $majorLock.DynamicExcludes -and @($majorLock.DynamicExcludes).Count -gt 0) {
        $msg = "Config applied; major-lock excludes: $($majorLock.DynamicExcludes -join ', ')"
    }

    return [pscustomobject]@{
        Ok               = $true
        ShouldUpgrade    = $true
        Paused           = $false
        Config           = $config
        Validation       = $validation
        ExcludedAppsPath = $ExcludedAppsPath
        MajorLock        = $majorLock
        Reason           = 'Ready'
        Message          = $msg
    }
}

function Get-WingetPatchingWauAbortJson {
    [CmdletBinding()]
    param(
        [string]$Message = 'Winget Patching paused via config.json'
    )

    return (@{
            Action   = 'Abort'
            Message  = $Message
            LogLevel = 'Yellow'
            ExitCode = 1602
        } | ConvertTo-Json -Compress)
}
