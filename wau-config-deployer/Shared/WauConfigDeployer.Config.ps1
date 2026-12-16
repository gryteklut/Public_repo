#Requires -Version 5.1
<#
.SYNOPSIS
  Parse WAU Config Deployer JSON and emit stock WAU config files (lists, pin mods, MSI properties).
.DESCRIPTION
  Safe to unit-test on Linux pwsh. Does not call WAU or rewrite WAU scripts.
#>

function ConvertTo-WauConfigDeployerHashtable {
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
                $h[$p.Name] = ConvertTo-WauConfigDeployerHashtable $p.Value
            }
            return $h
        }
        if ($InputObject -is [System.Collections.IEnumerable] -and -not ($InputObject -is [string])) {
            $list = @()
            foreach ($item in $InputObject) { $list += ,(ConvertTo-WauConfigDeployerHashtable $item) }
            return $list
        }
        return $InputObject
    }
}

function ConvertTo-WauConfigDeployerStringList {
    param($Value)
    if ($null -eq $Value) { return @() }
    if ($Value -is [string]) {
        if ([string]::IsNullOrWhiteSpace($Value)) { return @() }
        return @([string]$Value)
    }
    $out = @()
    foreach ($item in @($Value)) {
        if ($null -eq $item) { continue }
        if ($item -is [hashtable] -or $item -is [System.Collections.IDictionary] -or $item -is [pscustomobject]) {
            $id = $null
            if ($item -is [hashtable] -or $item -is [System.Collections.IDictionary]) {
                if ($item.ContainsKey('id')) { $id = [string]$item['id'] }
            }
            elseif ($item.PSObject.Properties['id']) {
                $id = [string]$item.id
            }
            if (-not [string]::IsNullOrWhiteSpace($id)) { $out += $id }
            continue
        }
        $s = [string]$item
        if (-not [string]::IsNullOrWhiteSpace($s)) { $out += $s }
    }
    return @($out)
}

function Read-WauConfigDeployerJsonFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "File not found: $Path"
    }
    $raw = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "File is empty: $Path"
    }
    try {
        $obj = $raw | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "JSON parse failed ($Path): $($_.Exception.Message)"
    }
    return (ConvertTo-WauConfigDeployerHashtable $obj)
}

function Read-WauConfigDeployerConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )
    $config = Read-WauConfigDeployerJsonFile -Path $Path
    if ($null -eq $config) {
        throw "Config JSON did not deserialize to an object: $Path"
    }

    foreach ($listKey in @('excludedApps', 'includedApps', 'pinnedApps', 'majorLockedApps', 'seriesMaps')) {
        if (-not $config.ContainsKey($listKey) -or $null -eq $config[$listKey]) {
            $config[$listKey] = @()
            continue
        }
        if ($config[$listKey] -is [string]) {
            $config[$listKey] = @([string]$config[$listKey])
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

    if (-not $config.ContainsKey('updateMode') -or [string]::IsNullOrWhiteSpace([string]$config['updateMode'])) {
        if ($config.ContainsKey('mode') -and [string]$config['mode'] -eq 'allowlist') {
            $config['updateMode'] = 'selected'
        }
        else {
            $config['updateMode'] = 'all'
        }
    }
    if (-not $config.ContainsKey('paused') -or $null -eq $config['paused']) {
        $config['paused'] = $false
    }
    elseif ($config['paused'] -isnot [bool]) {
        $config['paused'] = ($config['paused'] -in @($true, 1, 'true', 'True'))
    }
    if (-not $config.ContainsKey('notificationLevel') -or [string]::IsNullOrWhiteSpace([string]$config['notificationLevel'])) {
        $config['notificationLevel'] = 'Full'
    }
    return $config
}

function Test-WauConfigDeployerConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )
    $errors = [System.Collections.Generic.List[string]]::new()
    foreach ($required in @('schemaVersion', 'configVersion', 'excludedApps')) {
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
    if ($Config.ContainsKey('updateMode') -and $Config.updateMode -and ($Config.updateMode -notin @('all', 'selected'))) {
        $errors.Add("updateMode must be 'all' or 'selected'")
    }
    if ("$($Config.updateMode)" -eq 'selected') {
        $inc = @(ConvertTo-WauConfigDeployerStringList $Config.includedApps)
        if ($inc.Count -eq 0) {
            $errors.Add('updateMode=selected requires at least one includedApps entry')
        }
    }
    $freq = Get-WauConfigDeployerScheduleIntent -Config $Config
    if ($freq.Frequency -notin @('daily', 'bidaily', 'weekly', 'biweekly', 'monthly', 'never')) {
        $errors.Add("schedule.frequency must be daily, bidaily, weekly, biweekly, monthly, or never")
    }
    return [pscustomobject]@{
        IsValid = ($errors.Count -eq 0)
        Errors  = @($errors)
    }
}

function Get-WauConfigDeployerWeekdayList {
    param($Weekday)
    $allowed = @('Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday')
    $raw = @()
    if ($null -eq $Weekday) {
        return @('Sunday')
    }
    if ($Weekday -is [string]) {
        $raw = @($Weekday)
    }
    else {
        $raw = @($Weekday)
    }
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($d in $raw) {
        $name = [string]$d
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $match = $allowed | Where-Object { $_ -eq $name -or $_.Substring(0, 3) -eq $name.Substring(0, [Math]::Min(3, $name.Length)) }
        if ($match) {
            $canon = @($match)[0]
            if (-not $out.Contains($canon)) { [void]$out.Add($canon) }
        }
    }
    if ($out.Count -eq 0) { return @('Sunday') }
    return @($out)
}

function ConvertTo-WauConfigDeployerTimeSpan {
    <#
    .SYNOPSIS
      Parse WAU Config Deployer delay values (HH:MM:SS, HH:MM, ISO-8601 PnDTnHnMnS) to TimeSpan.
    #>
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return [TimeSpan]::Zero }
    $v = $Value.Trim()
    if ($v -match '^(?i)P') {
        try { return [System.Xml.XmlConvert]::ToTimeSpan($v.ToUpperInvariant()) } catch { return [TimeSpan]::Zero }
    }
    try { return [TimeSpan]::Parse($v) } catch { }
    if ($v -match '^(\d{1,2}):(\d{2})(?::(\d{2}))?$') {
        $h = [int]$Matches[1]
        $m = [int]$Matches[2]
        $s = if ($Matches[3]) { [int]$Matches[3] } else { 0 }
        return (New-TimeSpan -Hours $h -Minutes $m -Seconds $s)
    }
    return [TimeSpan]::Zero
}

function ConvertTo-WauConfigDeployerTaskDuration {
    <#
    .SYNOPSIS
      Task Scheduler RandomDelay / duration must be ISO-8601 (for example PT2H), not HH:MM:SS.
    #>
    param([string]$Value)
    $ts = ConvertTo-WauConfigDeployerTimeSpan -Value $Value
    if ($ts.TotalSeconds -le 0) { return 'PT0S' }
    return [System.Xml.XmlConvert]::ToString($ts)
}

function Get-WauConfigDeployerScheduleIntent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )
    $frequency = 'weekly'
    $localTime = '11:00:00'
    $randomDelay = '02:00:00'
    $atLogon = $true
    $weekday = @('Sunday')
    $monthlyWeek = 'Second'

    if ($Config.ContainsKey('schedule') -and $Config.schedule) {
        $s = ConvertTo-WauConfigDeployerHashtable $Config.schedule
        if ($s.ContainsKey('frequency') -and $s.frequency) {
            $f = ([string]$s.frequency).ToLowerInvariant()
            switch -Regex ($f) {
                '^(daily|day)$' { $frequency = 'daily' }
                '^(bidaily|every2days)$' { $frequency = 'bidaily' }
                '^(biweekly|fortnightly|every2weeks)$' { $frequency = 'biweekly' }
                '^(monthly|month)$' { $frequency = 'monthly' }
                '^(never|none)$' { $frequency = 'never' }
                default { $frequency = 'weekly' }
            }
        }
        if ($s.ContainsKey('localTime') -and $s.localTime) { $localTime = [string]$s.localTime }
        if ($s.ContainsKey('randomDelayMax') -and $s.randomDelayMax) { $randomDelay = [string]$s.randomDelayMax }
        if ($s.ContainsKey('atLogon')) {
            $atLogon = [bool]($s.atLogon -in @($true, 1, 'true', 'True'))
        }
        if ($s.ContainsKey('weekday')) { $weekday = @(Get-WauConfigDeployerWeekdayList $s.weekday) }
        if ($s.ContainsKey('monthlyWeek') -and $s.monthlyWeek) { $monthlyWeek = [string]$s.monthlyWeek }
    }

    $wauInterval = switch ($frequency) {
        'daily' { 'Daily' }
        'bidaily' { 'BiDaily' }
        'biweekly' { 'BiWeekly' }
        'monthly' { 'Monthly' }
        'never' { 'Never' }
        default { 'Weekly' }
    }

    return [pscustomobject]@{
        Frequency     = $frequency
        WauInterval   = $wauInterval
        LocalTime     = $localTime
        RandomDelay   = $randomDelay
        AtLogon       = $atLogon
        Weekday       = @($weekday)
        MonthlyWeek   = $monthlyWeek
    }
}

function Get-WauConfigDeployerRemovalScheduleIntent {
    <#
    .SYNOPSIS
      Read removalSchedule for the independent uninstall task.
    .DESCRIPTION
      Calendar trigger always comes from frequency / localTime / weekday.
      When removalSchedule.atLogon is true, Register-RemovalTask also adds an at-logon trigger.
      Missing atLogon keeps the previous calendar-only behaviour.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )
    $frequency = 'weekly'
    $localTime = '12:00:00'
    $weekday = 'Sunday'
    $atLogon = $false

    if ($Config.ContainsKey('removalSchedule') -and $Config.removalSchedule) {
        $rs = ConvertTo-WauConfigDeployerHashtable $Config.removalSchedule
        if ($rs.ContainsKey('frequency') -and $rs.frequency) {
            $frequency = ([string]$rs.frequency).ToLowerInvariant()
        }
        if ($rs.ContainsKey('localTime') -and $rs.localTime) {
            $localTime = [string]$rs.localTime
        }
        if ($rs.ContainsKey('weekday') -and $rs.weekday) {
            $weekday = @(Get-WauConfigDeployerWeekdayList $rs.weekday)[0]
        }
        if ($rs.ContainsKey('atLogon')) {
            $atLogon = [bool]($rs.atLogon -in @($true, 1, 'true', 'True'))
        }
    }

    $weeksInterval = 1
    if ($frequency -eq 'biweekly') { $weeksInterval = 2 }
    elseif ($frequency -eq 'monthly') { $weeksInterval = 4 }

    return [pscustomobject]@{
        Frequency     = $frequency
        LocalTime     = $localTime
        Weekday       = $weekday
        WeeksInterval = $weeksInterval
        AtLogon       = $atLogon
        Daily         = ($frequency -eq 'daily')
    }
}

function Get-WauConfigDeployerMsiPropertyMap {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )
    $intent = Get-WauConfigDeployerScheduleIntent -Config $Config
    $useWhite = if ("$($Config.updateMode)" -eq 'selected') { '1' } else { '0' }
    $level = [string]$Config.notificationLevel
    if ($level -notin @('Full', 'SuccessOnly', 'ErrorsOnly', 'None')) { $level = 'Full' }
    return [ordered]@{
        USERCONTEXT            = '1'
        NOTIFICATIONLEVEL      = $level
        DISABLEWAUAUTOUPDATE   = '0'
        UPDATESATLOGON         = $(if ($intent.AtLogon) { '1' } else { '0' })
        UPDATESINTERVAL        = $intent.WauInterval
        UPDATESATTIME          = $intent.LocalTime
        UPDATESATTIMEDELAY     = $intent.RandomDelay
        USEWHITELIST           = $useWhite
    }
}

function Get-WauConfigDeployerRemovalIds {
    param($RemovalList)
    $ids = @()
    if ($null -eq $RemovalList) { return @() }
    $apps = @()
    if ($RemovalList -is [hashtable] -or $RemovalList -is [System.Collections.IDictionary]) {
        if ($RemovalList.ContainsKey('apps')) { $apps = @($RemovalList.apps) }
    }
    elseif ($RemovalList.PSObject -and $RemovalList.PSObject.Properties['apps']) {
        $apps = @($RemovalList.apps)
    }
    foreach ($app in $apps) {
        $id = $null
        if ($app -is [hashtable] -or $app -is [System.Collections.IDictionary]) {
            if ($app.ContainsKey('id')) { $id = [string]$app['id'] }
        }
        elseif ($app -is [pscustomobject] -and $app.PSObject.Properties['id']) {
            $id = [string]$app.id
        }
        elseif ($app -is [string]) {
            $id = [string]$app
        }
        if (-not [string]::IsNullOrWhiteSpace($id)) { $ids += $id }
    }
    return @($ids | Select-Object -Unique)
}

function Get-WauConfigDeployerExcludedIds {
    <#
    .SYNOPSIS
      Build WAU excluded_apps.txt from the explicit exclude list plus seriesMaps fromId.
    .DESCRIPTION
      Removal-list IDs from removal_list.json are not excluded. Stock WAU may still update those
      apps until the independent removal task uninstalls them.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config,
        $RemovalList = $null
    )
    $ids = New-Object System.Collections.Generic.List[string]
    function Add-Id([string]$Id) {
        if ([string]::IsNullOrWhiteSpace($Id)) { return }
        if (-not $ids.Contains($Id)) { [void]$ids.Add($Id) }
    }
    foreach ($id in @(ConvertTo-WauConfigDeployerStringList $Config.excludedApps)) { Add-Id $id }

    foreach ($map in @($Config.seriesMaps)) {
        if ($null -eq $map) { continue }
        $fromId = $null
        if ($map -is [hashtable] -or $map -is [System.Collections.IDictionary]) {
            if ($map.ContainsKey('fromId')) { $fromId = [string]$map['fromId'] }
        }
        elseif ($map.PSObject -and $map.PSObject.Properties['fromId']) {
            $fromId = [string]$map.fromId
        }
        Add-Id $fromId
    }
    return @($ids)
}

function Get-WauConfigDeployerIncludedIds {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )
    if ("$($Config.updateMode)" -ne 'selected') { return @() }
    return @(ConvertTo-WauConfigDeployerStringList $Config.includedApps)
}

function Get-WauConfigDeployerPinEntries {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )
    $pins = @()
    foreach ($item in @($Config.pinnedApps)) {
        if ($null -eq $item) { continue }
        $id = $null
        $version = $null
        if ($item -is [string]) { continue }
        if ($item -is [hashtable] -or $item -is [System.Collections.IDictionary]) {
            if ($item.ContainsKey('id')) { $id = [string]$item['id'] }
            if ($item.ContainsKey('version')) { $version = [string]$item['version'] }
        }
        elseif ($item.PSObject) {
            if ($item.PSObject.Properties['id']) { $id = [string]$item.id }
            if ($item.PSObject.Properties['version']) { $version = [string]$item.version }
        }
        if (-not [string]::IsNullOrWhiteSpace($id) -and -not [string]::IsNullOrWhiteSpace($version)) {
            $pins += [pscustomobject]@{ Id = $id; Version = $version; Kind = 'exact' }
        }
    }
    return @($pins)
}

function Get-WauConfigDeployerMajorLockEntries {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Config
    )
    $locks = @()
    foreach ($item in @($Config.majorLockedApps)) {
        if ($null -eq $item) { continue }
        if ($item -is [string]) {
            if (-not [string]::IsNullOrWhiteSpace($item)) {
                $locks += [pscustomobject]@{ Id = [string]$item; MaxMajor = $null }
            }
            continue
        }
        $id = $null
        $max = $null
        if ($item -is [hashtable] -or $item -is [System.Collections.IDictionary]) {
            if ($item.ContainsKey('id')) { $id = [string]$item['id'] }
            if ($item.ContainsKey('maxMajor')) { $max = $item['maxMajor'] }
        }
        elseif ($item.PSObject) {
            if ($item.PSObject.Properties['id']) { $id = [string]$item.id }
            if ($item.PSObject.Properties['maxMajor']) { $max = $item.maxMajor }
        }
        if (-not [string]::IsNullOrWhiteSpace($id)) {
            $locks += [pscustomobject]@{ Id = $id; MaxMajor = $max }
        }
    }
    return @($locks)
}

function Write-WauConfigDeployerListFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [string[]]$Ids = @()
    )
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $lines = @($Ids | Where-Object { $_ } | ForEach-Object { [string]$_ })
    $text = if ($lines.Count -gt 0) { ($lines -join "`r`n") + "`r`n" } else { '' }
    [System.IO.File]::WriteAllText($Path, $text)
    return $Path
}

function Write-WauConfigDeployerPinMods {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ModsDirectory,
        [object[]]$Pins = @()
    )
    if (-not (Test-Path -LiteralPath $ModsDirectory)) {
        New-Item -ItemType Directory -Path $ModsDirectory -Force | Out-Null
    }
    $written = @()
    foreach ($pin in @($Pins)) {
        if (-not $pin -or -not $pin.Id -or -not $pin.Version) { continue }
        $safe = [string]$pin.Id
        $path = Join-Path $ModsDirectory ("{0}-arguments.txt" -f $safe)
        $content = "--version {0}`r`n" -f $pin.Version
        [System.IO.File]::WriteAllText($path, $content)
        $written += $path
    }
    return @($written)
}

function Test-WauConfigDeployerRemovalList {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$RemovalList
    )
    $errors = [System.Collections.Generic.List[string]]::new()
    if (-not $RemovalList.ContainsKey('apps')) {
        $errors.Add('removal_list.json must contain apps[]')
    }
    else {
        foreach ($app in @($RemovalList.apps)) {
            $id = $null
            if ($app -is [string]) { $id = $app }
            elseif ($app -is [hashtable] -or $app -is [System.Collections.IDictionary]) {
                if ($app.ContainsKey('id')) { $id = [string]$app['id'] }
            }
            elseif ($app.PSObject -and $app.PSObject.Properties['id']) {
                $id = [string]$app.id
            }
            if ([string]::IsNullOrWhiteSpace($id)) {
                $errors.Add('each removal app needs an id')
                break
            }
        }
    }
    return [pscustomobject]@{
        IsValid = ($errors.Count -eq 0)
        Errors  = @($errors)
    }
}
