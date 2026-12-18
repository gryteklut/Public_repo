#Requires -Version 5.1
<#
.SYNOPSIS
  Optional Simplistic presentation for Toast Mod summary toasts.
.DESCRIPTION
  Cleaner English titles (Updating/Updated - N Applications) and newline name lists.
  Optional per-app version lines. Does not change default Toast Mod text when inactive.
  Titles use ASCII separators only so WAU notif.xml never mojibakes UTF-8 punctuation.
  Watcher sends Simplistic summary toasts with -NoIcon (no check / ! / X glyphs).
  Safe to unit-test on Linux pwsh.
#>

function Get-WauConfigDeployerPresentationPath {
    $programData = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    return (Join-Path $programData 'WauConfigDeployer\presentation.json')
}

function Read-WauConfigDeployerPresentation {
    param([string]$Path = '')
    if ([string]::IsNullOrWhiteSpace($Path)) { $Path = Get-WauConfigDeployerPresentationPath }
    $empty = @{
        style        = 'default'
        showVersions = $false
    }
    if (-not (Test-Path -LiteralPath $Path)) { return $empty }
    try {
        $obj = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
        $style = 'default'
        if ($obj.PSObject.Properties['style'] -and -not [string]::IsNullOrWhiteSpace([string]$obj.style)) {
            $style = ([string]$obj.style).Trim().ToLowerInvariant()
        }
        if ($style -notin @('default', 'simplistic')) { $style = 'default' }
        return @{
            style        = $style
            showVersions = [bool]($obj.PSObject.Properties['showVersions'] -and $obj.showVersions)
        }
    }
    catch {
        return $empty
    }
}

function Write-WauConfigDeployerPresentation {
    param(
        [ValidateSet('default', 'simplistic')]
        [string]$Style = 'simplistic',
        [bool]$ShowVersions = $false,
        [string]$Path = '',
        [string]$LogPath = ''
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { $Path = Get-WauConfigDeployerPresentationPath }
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $payload = [ordered]@{
        style        = $Style.ToLowerInvariant()
        showVersions = [bool]$ShowVersions
        updatedUtc   = [DateTime]::UtcNow.ToString('o')
    }
    ($payload | ConvertTo-Json -Compress) | Set-Content -LiteralPath $Path -Encoding utf8
    if (Get-Command Write-WauConfigDeployerLog -ErrorAction SilentlyContinue) {
        Write-WauConfigDeployerLog ("Presentation style={0} showVersions={1}" -f $payload.style, $payload.showVersions) -Level 'INFO' -LogPath $LogPath
    }
}

function ConvertTo-WauConfigDeployerNewlineNameList {
    param([string[]]$Names = @())
    $clean = @($Names | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { ([string]$_).Trim() })
    return ($clean -join [Environment]::NewLine)
}

function Get-WauConfigDeployerSimplisticApplicationNoun {
    param([int]$Count)
    if ($Count -eq 1) { return 'Application' }
    return 'Applications'
}

function Get-WauConfigDeployerSimplisticToastText {
    param(
        [Parameter(Mandatory)]
        [ValidateSet('start', 'finish')]
        [string]$Phase,
        [string[]]$UpdatingNames = @(),
        [string[]]$UpdatedNames = @(),
        [string[]]$FailedNames = @(),
        [object[]]$UpdatingDetails = @(),
        [object[]]$UpdatedDetails = @(),
        [bool]$ShowVersions = $false
    )

    $limit = {
        param([string]$Text)
        if (Get-Command Limit-WauConfigDeployerToastBody -ErrorAction SilentlyContinue) {
            return (Limit-WauConfigDeployerToastBody -Text $Text)
        }
        if ([string]::IsNullOrEmpty($Text)) { return '' }
        if ($Text.Length -le 220) { return $Text }
        return ($Text.Substring(0, 217) + '...')
    }

    if ($Phase -eq 'start') {
        $names = @($UpdatingNames)
        $n = $names.Count
        if ($n -le 0) {
            return [pscustomobject]@{ Title = ''; Message = ''; ShouldSend = $false }
        }
        $noun = Get-WauConfigDeployerSimplisticApplicationNoun -Count $n
        $title = 'Updating - {0} {1}' -f $n, $noun
        $message = ''
        if ($ShowVersions -and @($UpdatingDetails).Count -gt 0) {
            $lines = New-Object System.Collections.Generic.List[string]
            foreach ($d in @($UpdatingDetails)) {
                $name = [string]$d.Name
                $from = [string]$d.From
                $to = [string]$d.To
                if ([string]::IsNullOrWhiteSpace($name)) { continue }
                if (-not [string]::IsNullOrWhiteSpace($from) -and -not [string]::IsNullOrWhiteSpace($to)) {
                    [void]$lines.Add(('Updating {0} from {1} to {2}' -f $name.Trim(), $from.Trim(), $to.Trim()))
                }
                else {
                    [void]$lines.Add($name.Trim())
                }
            }
            if ($lines.Count -gt 0) {
                $message = & $limit ($lines -join [Environment]::NewLine)
            }
        }
        if ([string]::IsNullOrEmpty($message)) {
            $message = & $limit (ConvertTo-WauConfigDeployerNewlineNameList -Names $names)
        }
        return [pscustomobject]@{
            Title      = $title
            Message    = $message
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
        $noun = Get-WauConfigDeployerSimplisticApplicationNoun -Count $count
        $title = 'Updated - {0} {1}' -f $count, $noun
        $message = ''
        if ($ShowVersions -and @($UpdatedDetails).Count -gt 0) {
            $lines = New-Object System.Collections.Generic.List[string]
            foreach ($d in @($UpdatedDetails)) {
                $name = [string]$d.Name
                $to = [string]$d.To
                if ([string]::IsNullOrWhiteSpace($name)) { continue }
                if (-not [string]::IsNullOrWhiteSpace($to)) {
                    [void]$lines.Add(('Updated {0} to {1}' -f $name.Trim(), $to.Trim()))
                }
                else {
                    [void]$lines.Add($name.Trim())
                }
            }
            if ($lines.Count -gt 0) {
                $message = & $limit ($lines -join [Environment]::NewLine)
            }
        }
        if ([string]::IsNullOrEmpty($message)) {
            $message = & $limit (ConvertTo-WauConfigDeployerNewlineNameList -Names $shown)
        }
        return [pscustomobject]@{
            Title      = $title
            Message    = $message
            ShouldSend = $true
        }
    }

    $noun = Get-WauConfigDeployerSimplisticApplicationNoun -Count $n
    $title = 'Updated - {0} of {1} {2}' -f $ok.Count, $n, $noun
    $parts = New-Object System.Collections.Generic.List[string]
    if ($ok.Count -gt 0) {
        if ($ShowVersions -and @($UpdatedDetails).Count -gt 0) {
            $okLines = New-Object System.Collections.Generic.List[string]
            foreach ($d in @($UpdatedDetails)) {
                $name = [string]$d.Name
                if ([string]::IsNullOrWhiteSpace($name)) { continue }
                if ($ok -notcontains $name.Trim()) { continue }
                $to = [string]$d.To
                if (-not [string]::IsNullOrWhiteSpace($to)) {
                    [void]$okLines.Add(('Updated {0} to {1}' -f $name.Trim(), $to.Trim()))
                }
                else {
                    [void]$okLines.Add($name.Trim())
                }
            }
            if ($okLines.Count -gt 0) {
                [void]$parts.Add(($okLines -join [Environment]::NewLine))
            }
            else {
                [void]$parts.Add(('Updated:{0}{1}' -f [Environment]::NewLine, (ConvertTo-WauConfigDeployerNewlineNameList -Names $ok)))
            }
        }
        else {
            [void]$parts.Add(('Updated:{0}{1}' -f [Environment]::NewLine, (ConvertTo-WauConfigDeployerNewlineNameList -Names $ok)))
        }
    }
    [void]$parts.Add(('Failed:{0}{1}' -f [Environment]::NewLine, (ConvertTo-WauConfigDeployerNewlineNameList -Names $bad)))
    return [pscustomobject]@{
        Title      = $title
        Message    = (& $limit ($parts -join ([Environment]::NewLine + [Environment]::NewLine)))
        ShouldSend = $true
    }
}
