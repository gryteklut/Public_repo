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
    foreach ($listKey in @('excludedApps', 'pinnedApps')) {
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

    if ($Config.ContainsKey('pinnedApps') -and $null -ne $Config.pinnedApps) {
        foreach ($pin in @($Config.pinnedApps)) {
            $pinHash = ConvertTo-WingetPatchingHashtable $pin
            if (-not $pinHash -or -not $pinHash.ContainsKey('id') -or -not $pinHash.ContainsKey('version')) {
                $errors.Add('pinnedApps entries require id and version')
                break
            }
        }
    }

    return [pscustomobject]@{
        IsValid = ($errors.Count -eq 0)
        Errors  = @($errors)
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

    if ($paused) {
        return [pscustomobject]@{
            Ok               = $true
            ShouldUpgrade    = $false
            Paused           = $true
            Config           = $config
            Validation       = $validation
            ExcludedAppsPath = $ExcludedAppsPath
            Reason           = 'Paused'
            Message          = 'Config paused=true; upgrades skipped'
        }
    }

    return [pscustomobject]@{
        Ok               = $true
        ShouldUpgrade    = $true
        Paused           = $false
        Config           = $config
        Validation       = $validation
        ExcludedAppsPath = $ExcludedAppsPath
        Reason           = 'Ready'
        Message          = 'Config applied; upgrades allowed'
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
