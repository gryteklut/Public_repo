#Requires -Version 5.1
<#
.SYNOPSIS
  Summary update toasts for stock WAU runs.
.DESCRIPTION
  Parses WAU logs\updates.log for the current run, builds English start/finish toast text,
  writes WAU_NotificationLevel, and copies the official WAU pre/post mod hooks.
  Does not patch winget-upgrade.ps1. Safe to unit-test the parsers on Linux pwsh.
#>

function Get-WauConfigDeployerUpdatesLogPath {
    param([string]$WauInstallDir = '')
    if ([string]::IsNullOrWhiteSpace($WauInstallDir)) {
        $WauInstallDir = Resolve-WauConfigDeployerWauInstallDir
    }
    return (Join-Path $WauInstallDir 'logs\updates.log')
}

function Get-WauConfigDeployerSummaryStatePath {
    $programData = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    return (Join-Path $programData 'WauConfigDeployer\summary-toast-state.json')
}

function Get-WauConfigDeployerSummaryLogPath {
    $programData = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    return (Join-Path $programData 'WauConfigDeployer\logs\summary-toast.log')
}

function ConvertTo-WauConfigDeployerLogMessage {
    param([string]$Line)
    if ([string]::IsNullOrWhiteSpace($Line)) { return '' }
    $text = [string]$Line
    if ($text -match '^\d{1,2}:\d{2}:\d{2}\s+-\s+(.*)$') { return [string]$Matches[1] }
    return $text.Trim()
}

function Get-WauConfigDeployerSummaryRunSlice {
    param([string[]]$Lines = @())
    $list = @($Lines)
    if ($list.Count -eq 0) { return @() }
    $start = 0
    $systemStart = -1
    $anyStart = -1
    for ($i = 0; $i -lt $list.Count; $i++) {
        $line = [string]$list[$i]
        if ($line -notmatch 'CHECK FOR APP UPDATES') { continue }
        $anyStart = $i
        if ($line -notmatch 'User context') { $systemStart = $i }
    }
    if ($systemStart -ge 0) { $start = $systemStart }
    elseif ($anyStart -ge 0) { $start = $anyStart }
    return @($list[$start..($list.Count - 1)])
}

function Add-WauConfigDeployerUniqueName {
    param(
        [System.Collections.Generic.List[string]]$List,
        [string]$Name
    )
    if ([string]::IsNullOrWhiteSpace($Name)) { return }
    $trim = $Name.Trim()
    foreach ($existing in $List) {
        if ($existing -eq $trim) { return }
    }
    [void]$List.Add($trim)
}

function Add-WauConfigDeployerUniqueDetail {
    param(
        [System.Collections.ArrayList]$List,
        [string]$Name,
        [string]$From = '',
        [string]$To = ''
    )
    if ([string]::IsNullOrWhiteSpace($Name)) { return }
    $trim = $Name.Trim()
    foreach ($existing in $List) {
        if ([string]$existing.Name -eq $trim) { return }
    }
    [void]$List.Add([pscustomobject]@{
            Name = $trim
            From = $(if ($null -eq $From) { '' } else { [string]$From.Trim() })
            To   = $(if ($null -eq $To) { '' } else { [string]$To.Trim() })
        })
}

function Get-WauConfigDeployerSummaryRunState {
    param([string[]]$Lines = @())
    $slice = @(Get-WauConfigDeployerSummaryRunSlice -Lines $Lines)
    $updating = New-Object System.Collections.Generic.List[string]
    $updated = New-Object System.Collections.Generic.List[string]
    $failed = New-Object System.Collections.Generic.List[string]
    $available = New-Object System.Collections.Generic.List[string]
    $skipped = New-Object System.Collections.Generic.List[string]
    $updatingDetails = New-Object System.Collections.ArrayList
    $updatedDetails = New-Object System.Collections.ArrayList
    $userContextStarted = $false
    $userContextHeader = $false
    $endAfterUserHeader = $false
    $systemEnd = $false
    $sawUserHeader = $false

    foreach ($raw in $slice) {
        $line = [string]$raw
        $msg = ConvertTo-WauConfigDeployerLogMessage -Line $line

        if ($line -match 'CHECK FOR APP UPDATES \(User context\)') {
            $userContextHeader = $true
            $sawUserHeader = $true
        }
        if ($msg -eq 'Starting WAU in User context...') { $userContextStarted = $true }
        if ($msg -eq 'End of process!') {
            if ($sawUserHeader) { $endAfterUserHeader = $true }
            else { $systemEnd = $true }
        }

        if ($msg -match '^-> Available update : (.+)\. Current version : ') {
            Add-WauConfigDeployerUniqueName -List $available -Name $Matches[1]
            continue
        }
        if ($msg -match '^(.+) : Skipped upgrade ') {
            Add-WauConfigDeployerUniqueName -List $skipped -Name $Matches[1]
            continue
        }
        if ($msg -match '^Updating (.+) from (.+) to (.+)\.\.\.$') {
            Add-WauConfigDeployerUniqueName -List $updating -Name $Matches[1]
            Add-WauConfigDeployerUniqueDetail -List $updatingDetails -Name $Matches[1] -From $Matches[2] -To $Matches[3]
            continue
        }
        if ($msg -match '^(.+) updated to (.+)!$') {
            Add-WauConfigDeployerUniqueName -List $updated -Name $Matches[1]
            Add-WauConfigDeployerUniqueDetail -List $updatedDetails -Name $Matches[1] -To $Matches[2]
            continue
        }
        if ($msg -match '^(.+) update failed\.$') {
            Add-WauConfigDeployerUniqueName -List $failed -Name $Matches[1]
        }
    }

    # Available lines are written before the upgrade loop. Updating lines appear one app
    # at a time, so start-toast names use available minus skipped, then add any Updating names.
    $planned = New-Object System.Collections.Generic.List[string]
    foreach ($name in @($available)) {
        if ($skipped -notcontains $name) {
            Add-WauConfigDeployerUniqueName -List $planned -Name $name
        }
    }
    foreach ($name in @($updating)) {
        Add-WauConfigDeployerUniqueName -List $planned -Name $name
    }
    if ($planned.Count -eq 0) {
        foreach ($name in @($updated + $failed)) {
            Add-WauConfigDeployerUniqueName -List $planned -Name $name
        }
    }

    $userContextPending = $userContextStarted -and -not ($userContextHeader -and $endAfterUserHeader)
    $finished = $false
    if ($userContextStarted) {
        $finished = ($userContextHeader -and $endAfterUserHeader)
    }
    elseif ($systemEnd) {
        $finished = $true
    }

    # Keep detail rows aligned with planned/updated names (unique by name already).
    $plannedDetails = New-Object System.Collections.ArrayList
    foreach ($name in @($planned)) {
        $match = $null
        foreach ($d in $updatingDetails) {
            if ([string]$d.Name -eq $name) { $match = $d; break }
        }
        if ($match) {
            [void]$plannedDetails.Add($match)
        }
        else {
            [void]$plannedDetails.Add([pscustomobject]@{ Name = $name; From = ''; To = '' })
        }
    }

    return [pscustomobject]@{
        UpdatingNames      = @($planned)
        UpdatedNames       = @($updated)
        FailedNames        = @($failed)
        AvailableNames     = @($available)
        SkippedNames       = @($skipped)
        UpdatingDetails    = @($plannedDetails.ToArray())
        UpdatedDetails     = @($updatedDetails.ToArray())
        UserContextPending = [bool]$userContextPending
        SystemEnded        = [bool]($systemEnd -or $userContextStarted)
        Finished           = [bool]$finished
        Slice              = @($slice)
    }
}

function ConvertTo-WauConfigDeployerNameList {
    param([string[]]$Names = @())
    $clean = @($Names | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { ([string]$_).Trim() })
    return ($clean -join ', ')
}

function Limit-WauConfigDeployerToastBody {
    param([string]$Text, [int]$MaxLength = 220)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    if ($Text.Length -le $MaxLength) { return $Text }
    $keep = [Math]::Max($MaxLength - 3, 1)
    return ($Text.Substring(0, $keep) + '...')
}

function Get-WauConfigDeployerNonEmptyToastMessage {
    <#
    .SYNOPSIS
      PowerShell Mandatory [string] rejects ''. Simplistic often has empty body (names live in <progress>).
      Returns a non-empty Message safe for toast helpers; whitespace alone is omitted from notif.xml body when Progress is set.
    #>
    param([AllowEmptyString()][string]$Message = '')
    if (-not [string]::IsNullOrEmpty($Message)) { return $Message }
    return ' '
}

function Get-WauConfigDeployerPresentedToastText {
    <#
    .SYNOPSIS
      Dispatch summary toast copy: Simplistic when presentation.json says so, else classic Toast Mod.
    #>
    param(
        [Parameter(Mandatory)]
        [ValidateSet('start', 'progress', 'finish')]
        [string]$Phase,
        [string[]]$UpdatingNames = @(),
        [string[]]$UpdatedNames = @(),
        [string[]]$FailedNames = @(),
        [object[]]$UpdatingDetails = @(),
        [object[]]$UpdatedDetails = @(),
        [int]$CompletedCount = -1
    )

    $presentation = @{ style = 'default'; showVersions = $false }
    if (Get-Command Read-WauConfigDeployerPresentation -ErrorAction SilentlyContinue) {
        $presentation = Read-WauConfigDeployerPresentation
    }
    elseif (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'WauConfigDeployer.SimplisticToast.ps1')) {
        . (Join-Path $PSScriptRoot 'WauConfigDeployer.SimplisticToast.ps1')
        if (Get-Command Read-WauConfigDeployerPresentation -ErrorAction SilentlyContinue) {
            $presentation = Read-WauConfigDeployerPresentation
        }
    }

    if ($presentation.style -eq 'simplistic' -and (Get-Command Get-WauConfigDeployerSimplisticToastText -ErrorAction SilentlyContinue)) {
        return Get-WauConfigDeployerSimplisticToastText `
            -Phase $Phase `
            -UpdatingNames $UpdatingNames `
            -UpdatedNames $UpdatedNames `
            -FailedNames $FailedNames `
            -UpdatingDetails $UpdatingDetails `
            -UpdatedDetails $UpdatedDetails `
            -ShowVersions:([bool]$presentation.showVersions) `
            -CompletedCount $CompletedCount
    }

    # Classic Toast Mod has no progress phase / Progress payload.
    if ($Phase -eq 'progress') {
        return [pscustomobject]@{ Title = ''; Message = ''; ShouldSend = $false; Progress = $null }
    }
    $classic = Get-WauConfigDeployerSummaryToastText `
        -Phase $Phase `
        -UpdatingNames $UpdatingNames `
        -UpdatedNames $UpdatedNames `
        -FailedNames $FailedNames
    return [pscustomobject]@{
        Title      = $classic.Title
        Message    = $classic.Message
        ShouldSend = $classic.ShouldSend
        Progress   = $null
    }
}

function Get-WauConfigDeployerSummaryToastText {
    param(
        [Parameter(Mandatory)]
        [ValidateSet('start', 'finish')]
        [string]$Phase,
        [string[]]$UpdatingNames = @(),
        [string[]]$UpdatedNames = @(),
        [string[]]$FailedNames = @()
    )

    if ($Phase -eq 'start') {
        $names = @($UpdatingNames)
        $n = $names.Count
        if ($n -le 0) {
            return [pscustomobject]@{ Title = ''; Message = ''; ShouldSend = $false }
        }
        $noun = if ($n -eq 1) { 'app' } else { 'apps' }
        return [pscustomobject]@{
            Title      = ('{0} {1} updating' -f $n, $noun)
            Message    = (Limit-WauConfigDeployerToastBody -Text (ConvertTo-WauConfigDeployerNameList -Names $names))
            ShouldSend = $true
        }
    }

    $ok = @($UpdatedNames)
    $bad = @($FailedNames)
    $n = $ok.Count + $bad.Count
    if ($n -le 0) {
        $n = @($UpdatingNames).Count
    }
    if ($n -le 0) {
        return [pscustomobject]@{ Title = ''; Message = ''; ShouldSend = $false }
    }

    if ($bad.Count -eq 0) {
        $shown = if ($ok.Count -gt 0) { $ok } else { @($UpdatingNames) }
        $count = $shown.Count
        $noun = if ($count -eq 1) { 'app' } else { 'apps' }
        return [pscustomobject]@{
            Title      = ('{0} {1} updated' -f $count, $noun)
            Message    = (Limit-WauConfigDeployerToastBody -Text (ConvertTo-WauConfigDeployerNameList -Names $shown))
            ShouldSend = $true
        }
    }

    $parts = New-Object System.Collections.Generic.List[string]
    if ($ok.Count -gt 0) {
        [void]$parts.Add(('Updated: {0}' -f (ConvertTo-WauConfigDeployerNameList -Names $ok)))
    }
    [void]$parts.Add(('Failed: {0}' -f (ConvertTo-WauConfigDeployerNameList -Names $bad)))
    return [pscustomobject]@{
        Title      = ('{0} of {1} apps updated' -f $ok.Count, $n)
        Message    = (Limit-WauConfigDeployerToastBody -Text ($parts -join '. '))
        ShouldSend = $true
    }
}

function Set-WauConfigDeployerNotificationLevelRegistry {
    param(
        [string]$Level = 'SuccessOnly',
        [string]$LogPath = ''
    )
    $allowed = @('Full', 'SuccessOnly', 'ErrorsOnly', 'None')
    if ($Level -notin $allowed) { $Level = 'SuccessOnly' }
    $regPath = 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate'
    if (-not (Test-Path -LiteralPath $regPath)) {
        if (Get-Command Write-WauConfigDeployerLog -ErrorAction SilentlyContinue) {
            Write-WauConfigDeployerLog 'WAU registry key missing; skip WAU_NotificationLevel' -Level 'WARN' -LogPath $LogPath
        }
        return
    }
    try {
        New-ItemProperty -LiteralPath $regPath -Name 'WAU_NotificationLevel' -Value $Level -PropertyType String -Force | Out-Null
        if (Get-Command Write-WauConfigDeployerLog -ErrorAction SilentlyContinue) {
            Write-WauConfigDeployerLog ("Set WAU_NotificationLevel={0}" -f $Level) -Level 'INFO' -LogPath $LogPath
        }
    }
    catch {
        if (Get-Command Write-WauConfigDeployerLog -ErrorAction SilentlyContinue) {
            Write-WauConfigDeployerLog "Could not set WAU_NotificationLevel: $($_.Exception.Message)" -Level 'WARN' -LogPath $LogPath
        }
    }
}

function Install-WauConfigDeployerSummaryMods {
    param(
        [Parameter(Mandatory)][string]$PackageRoot,
        [string]$WauInstallDir = '',
        [string]$LogPath = ''
    )
    if ([string]::IsNullOrWhiteSpace($WauInstallDir)) {
        $WauInstallDir = Resolve-WauConfigDeployerWauInstallDir
    }
    $programData = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    $srcCandidates = @(
        (Join-Path $PackageRoot 'mods'),
        (Join-Path $programData 'WauConfigDeployer\mods')
    )
    $srcDir = $null
    foreach ($candidate in $srcCandidates) {
        if (Test-Path -LiteralPath (Join-Path $candidate '_WAU-mods.ps1')) {
            $srcDir = $candidate
            break
        }
    }
    $dstDir = Join-Path $WauInstallDir 'mods'
    if (-not (Test-Path -LiteralPath $dstDir)) {
        New-Item -ItemType Directory -Path $dstDir -Force | Out-Null
    }
    foreach ($name in @('_WAU-mods.ps1', '_WAU-mods-postsys.ps1')) {
        $src = if ($srcDir) { Join-Path $srcDir $name } else { '' }
        if (-not $src -or -not (Test-Path -LiteralPath $src)) {
            if (Get-Command Write-WauConfigDeployerLog -ErrorAction SilentlyContinue) {
                Write-WauConfigDeployerLog "Summary mod missing: $name" -Level 'WARN' -LogPath $LogPath
            }
            continue
        }
        Copy-Item -LiteralPath $src -Destination (Join-Path $dstDir $name) -Force
        if (Get-Command Write-WauConfigDeployerLog -ErrorAction SilentlyContinue) {
            Write-WauConfigDeployerLog "Installed WAU summary mod $name" -Level 'INFO' -LogPath $LogPath
        }
    }
}

function Read-WauConfigDeployerSummaryState {
    param([string]$Path = '')
    if ([string]::IsNullOrWhiteSpace($Path)) { $Path = Get-WauConfigDeployerSummaryStatePath }
    $empty = @{
        logOffset  = [int64]0
        startSent  = $false
        finishSent = $false
        watcherPid = 0
    }
    if (-not (Test-Path -LiteralPath $Path)) { return $empty }
    try {
        $obj = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        return @{
            logOffset  = [int64]$obj.logOffset
            startSent  = [bool]$obj.startSent
            finishSent = [bool]$obj.finishSent
            watcherPid = [int]$obj.watcherPid
        }
    }
    catch {
        return $empty
    }
}

function Write-WauConfigDeployerSummaryState {
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [string]$Path = ''
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { $Path = Get-WauConfigDeployerSummaryStatePath }
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $payload = [ordered]@{
        logOffset  = [int64]$State.logOffset
        startSent  = [bool]$State.startSent
        finishSent = [bool]$State.finishSent
        watcherPid = [int]$State.watcherPid
    }
    ($payload | ConvertTo-Json -Compress) | Set-Content -LiteralPath $Path -Encoding utf8
}

function Get-WauConfigDeployerUpdatesLogOffset {
    param([string]$LogPath)
    if (-not $LogPath -or -not (Test-Path -LiteralPath $LogPath)) { return [int64]0 }
    try {
        return [int64](Get-Item -LiteralPath $LogPath).Length
    }
    catch {
        return [int64]0
    }
}

function Read-WauConfigDeployerUpdatesLogBytes {
    param([Parameter(Mandatory)][string]$LogPath)
    if (-not (Test-Path -LiteralPath $LogPath)) { return [byte[]]@() }
    $fs = $null
    $ms = $null
    try {
        $fs = [System.IO.File]::Open($LogPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $ms = New-Object System.IO.MemoryStream
        $fs.CopyTo($ms)
        return $ms.ToArray()
    }
    finally {
        if ($ms) { $ms.Dispose() }
        if ($fs) { $fs.Dispose() }
    }
}

function Test-WauConfigDeployerBytePrefix {
    param(
        [byte[]]$Bytes,
        [byte[]]$Prefix
    )
    if ($null -eq $Bytes -or $null -eq $Prefix) { return $false }
    if ($Bytes.Length -lt $Prefix.Length) { return $false }
    for ($i = 0; $i -lt $Prefix.Length; $i++) {
        if ($Bytes[$i] -ne $Prefix[$i]) { return $false }
    }
    return $true
}

function Get-WauConfigDeployerUpdatesLogEncoding {
    <#
    .SYNOPSIS
      Detect updates.log encoding from the start of the file, not from a seek position.
    #>
    param([byte[]]$Bytes = @())
    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return [System.Text.Encoding]::UTF8 }
    if (Test-WauConfigDeployerBytePrefix -Bytes $Bytes -Prefix ([byte[]](0xFF, 0xFE))) {
        return [System.Text.Encoding]::Unicode
    }
    if (Test-WauConfigDeployerBytePrefix -Bytes $Bytes -Prefix ([byte[]](0xFE, 0xFF))) {
        return [System.Text.Encoding]::BigEndianUnicode
    }
    if (Test-WauConfigDeployerBytePrefix -Bytes $Bytes -Prefix ([byte[]](0xEF, 0xBB, 0xBF))) {
        return [System.Text.Encoding]::UTF8
    }

    $sample = [Math]::Min($Bytes.Length, 64)
    $pairs = 0
    $leZeros = 0
    $beZeros = 0
    for ($i = 0; $i -lt ($sample - 1); $i += 2) {
        $pairs++
        if ($Bytes[$i + 1] -eq 0 -and $Bytes[$i] -ne 0) { $leZeros++ }
        if ($Bytes[$i] -eq 0 -and $Bytes[$i + 1] -ne 0) { $beZeros++ }
    }
    if ($pairs -gt 0 -and $leZeros -ge [Math]::Ceiling($pairs * 0.6)) {
        return [System.Text.Encoding]::Unicode
    }
    if ($pairs -gt 0 -and $beZeros -ge [Math]::Ceiling($pairs * 0.6)) {
        return [System.Text.Encoding]::BigEndianUnicode
    }
    return [System.Text.Encoding]::UTF8
}

function Get-WauConfigDeployerEncodingBomLength {
    param(
        [Parameter(Mandatory)]$Encoding,
        [byte[]]$Bytes = @()
    )
    $preamble = @($Encoding.GetPreamble())
    if ($preamble.Count -eq 0) { return 0 }
    if (Test-WauConfigDeployerBytePrefix -Bytes $Bytes -Prefix ([byte[]]$preamble)) {
        return [int]$preamble.Count
    }
    return 0
}

function Test-WauConfigDeployerUtf16Encoding {
    param($Encoding)
    if ($null -eq $Encoding) { return $false }
    return ($Encoding.CodePage -in @(1200, 1201))
}

function ConvertFrom-WauConfigDeployerLogBytes {
    param(
        [byte[]]$Bytes = @(),
        [int64]$Offset = 0
    )
    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return '' }
    $encoding = Get-WauConfigDeployerUpdatesLogEncoding -Bytes $Bytes
    $bom = Get-WauConfigDeployerEncodingBomLength -Encoding $encoding -Bytes $Bytes
    if ($Offset -lt 0 -or $Offset -gt $Bytes.Length) { $Offset = 0 }
    if ((Test-WauConfigDeployerUtf16Encoding -Encoding $encoding) -and (($Offset % 2) -eq 1)) {
        $Offset--
    }
    if ($Offset -lt $bom) { $Offset = $bom }
    $count = [int]($Bytes.Length - $Offset)
    if ($count -le 0) { return '' }
    return $encoding.GetString($Bytes, [int]$Offset, $count)
}

function Split-WauConfigDeployerLogText {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    return @($Text -split '\r?\n')
}

function Read-WauConfigDeployerUpdatesLogFromOffset {
    param(
        [Parameter(Mandatory)][string]$LogPath,
        [int64]$Offset = 0
    )
    $bytes = Read-WauConfigDeployerUpdatesLogBytes -LogPath $LogPath
    $text = ConvertFrom-WauConfigDeployerLogBytes -Bytes $bytes -Offset $Offset
    return @(Split-WauConfigDeployerLogText -Text $text)
}

function Read-WauConfigDeployerUpdatesLog {
    param([Parameter(Mandatory)][string]$LogPath)
    return @(Read-WauConfigDeployerUpdatesLogFromOffset -LogPath $LogPath -Offset 0)
}

function Get-WauConfigDeployerUpdatesLogRunOffset {
    <#
    .SYNOPSIS
      Byte offset of the last SYSTEM CHECK FOR APP UPDATES header.
      Pre-mod runs after that header is written, so EOF is the wrong start.
    #>
    param([string]$LogPath)
    if (-not $LogPath -or -not (Test-Path -LiteralPath $LogPath)) { return [int64]0 }
    $bytes = Read-WauConfigDeployerUpdatesLogBytes -LogPath $LogPath
    if ($bytes.Length -eq 0) { return [int64]0 }
    $encoding = Get-WauConfigDeployerUpdatesLogEncoding -Bytes $bytes
    $bom = Get-WauConfigDeployerEncodingBomLength -Encoding $encoding -Bytes $bytes
    $text = ConvertFrom-WauConfigDeployerLogBytes -Bytes $bytes -Offset 0
    if ([string]::IsNullOrEmpty($text)) { return [int64]$bom }

    $last = -1
    $searchFrom = 0
    while ($true) {
        $found = $text.IndexOf('CHECK FOR APP UPDATES', $searchFrom)
        if ($found -lt 0) { break }
        $lineEnd = $text.IndexOf("`n", $found)
        if ($lineEnd -lt 0) { $lineEnd = $text.Length }
        $line = $text.Substring($found, $lineEnd - $found)
        if ($line -notmatch 'User context') {
            $lineStart = $text.LastIndexOf("`n", $found)
            $last = if ($lineStart -lt 0) { 0 } else { $lineStart + 1 }
        }
        $searchFrom = $found + 1
    }
    if ($last -lt 0) { return [int64]$bom }
    $before = $text.Substring(0, $last)
    return [int64]($bom + $encoding.GetByteCount($before))
}

function Send-WauConfigDeployerSummaryToast {
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message,
        [ValidateSet('info', 'success', 'warning', 'error')]
        [string]$MessageType = 'info',
        [switch]$NoIcon,
        [hashtable]$Progress = $null
    )
    try {
        # Never forward '' — Mandatory toast helpers reject empty strings (Devbox watcher crash on Simplistic).
        $Message = Get-WauConfigDeployerNonEmptyToastMessage -Message $Message
        if (-not (Get-Command Send-WauConfigDeployerRemovalNotify -ErrorAction SilentlyContinue)) {
            $notify = Join-Path $PSScriptRoot 'WauConfigDeployer.Notify.ps1'
            if (Test-Path -LiteralPath $notify) { . $notify }
        }
        if (Get-Command Send-WauConfigDeployerRemovalNotify -ErrorAction SilentlyContinue) {
            $notifyArgs = @{
                Title       = $Title
                Message     = $Message
                MessageType = $MessageType
            }
            if ($NoIcon) { $notifyArgs['NoIcon'] = $true }
            if ($Progress) { $notifyArgs['Progress'] = $Progress }
            return Send-WauConfigDeployerRemovalNotify @notifyArgs
        }
        return [pscustomobject]@{ Ok = $false; Method = 'missing'; Detail = 'Notify helper missing' }
    }
    catch {
        return [pscustomobject]@{ Ok = $false; Method = 'exception'; Detail = $_.Exception.Message }
    }
}

function Write-WauConfigDeployerSummaryLog {
    param([string]$Message)
    try {
        $path = Get-WauConfigDeployerSummaryLogPath
        $dir = Split-Path -Parent $path
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $line = '[{0}] {1}' -f ([DateTime]::UtcNow.ToString('o')), $Message
        Add-Content -LiteralPath $path -Value $line
    }
    catch { }
}
