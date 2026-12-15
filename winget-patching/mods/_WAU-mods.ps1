#Requires -Version 5.1
<#
.SYNOPSIS
  WAU pre-mod: apply local Winget Patching config before upgrades.
  Abort WAU when config.paused is true (JSON Action=Abort per WAU mods template).
#>

$ErrorActionPreference = 'Stop'

# Resolve package Shared/ next to this file when deployed under WAU\mods,
# or from the winget-patching repo layout during development.
$policyRoot = Join-Path $env:ProgramData 'Winget-Patching'
$sharedCandidate = Join-Path $policyRoot 'Shared'
if (-not (Test-Path -LiteralPath (Join-Path $sharedCandidate 'WingetPatching.Config.ps1'))) {
    $sharedCandidate = Join-Path $PSScriptRoot '..\Shared'
}

. (Join-Path $sharedCandidate 'WingetPatching.Paths.ps1')
. (Join-Path $sharedCandidate 'WingetPatching.Config.ps1')

$paths = Get-WingetPatchingPathBag
$prep = Invoke-WingetPatchingConfigPrep -ConfigPath $paths.ConfigPath -ExcludedAppsPath $paths.ExcludedAppsPath

if (-not $prep.Ok) {
    $result = @{
        Action   = 'Abort'
        Message  = "Winget Patching config invalid: $($prep.Message)"
        LogLevel = 'Red'
        ExitCode = 1603
    } | ConvertTo-Json -Compress
    Write-Output $result
    exit 0
}

if ($prep.Paused) {
    Write-Output (Get-WingetPatchingWauAbortJson -Message $prep.Message)
    exit 0
}

# Apply exact version pins as WAU argument mods (best-effort)
$config = $prep.Config
if ($config.ContainsKey('pinnedApps') -and $config.pinnedApps) {
    $modsDir = $paths.ModsDirectory
    if (-not (Test-Path -LiteralPath $modsDir)) {
        New-Item -ItemType Directory -Path $modsDir -Force | Out-Null
    }
    foreach ($pin in @($config.pinnedApps)) {
        $pinHash = ConvertTo-WingetPatchingHashtable $pin
        if (-not $pinHash -or -not $pinHash.id -or -not $pinHash.version) { continue }
        $safeName = [string]$pinHash.id
        $argFile = Join-Path $modsDir ($safeName + '-arguments.txt')
        [System.IO.File]::WriteAllText($argFile, "--version $($pinHash.version)`n")
    }
}

# Major-lock refresh already ran inside Invoke-WingetPatchingConfigPrep (blocking winget pins + dynamic excludes).
$lockNote = ''
if ($prep.MajorLock -and $prep.MajorLock.DynamicExcludes -and @($prep.MajorLock.DynamicExcludes).Count -gt 0) {
    $lockNote = " majorLockExcludes=$($prep.MajorLock.DynamicExcludes -join ',')"
}
elseif ($prep.MajorLock -and $prep.MajorLock.AppliedPins -and @($prep.MajorLock.AppliedPins).Count -gt 0) {
    $lockNote = " majorLockPins=$($prep.MajorLock.AppliedPins -join ',')"
}

$result = @{
    Action   = 'Continue'
    Message  = "Winget Patching config v$($config.configVersion) applied (excludedApps regenerated).$lockNote"
    LogLevel = 'Green'
} | ConvertTo-Json -Compress
Write-Output $result
exit 0
