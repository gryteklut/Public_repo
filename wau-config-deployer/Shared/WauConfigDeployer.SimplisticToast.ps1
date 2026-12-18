#Requires -Version 5.1
<#
.SYNOPSIS
  Optional Simplistic presentation for Toast Mod summary toasts.
.DESCRIPTION
  MS-style progress toast copy (static <progress> in notif.xml): valueStringOverride like
  "Updating 2 / 6 apps". Newline name list as body text. ASCII-only titles/strings.
  Watcher sends Simplistic toasts with -NoIcon (no check / ! / X glyphs).
  Limit: WAU-Notify only Show()s notif.xml — no live UpdateAsync binding. Mid-run
  progress re-fires a new toast with updated static value (closest fit).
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

function Get-WauConfigDeployerSimplisticProgressValue {
    param(
        [int]$Completed,
        [int]$Total
    )
    if ($Total -le 0) { return 'indeterminate' }
    if ($Completed -le 0) { return '0' }
    if ($Completed -ge $Total) { return '1' }
    $v = [Math]::Round(([double]$Completed) / [double]$Total, 4)
    return ([string]$v)
}

function Get-WauConfigDeployerSimplisticToastText {
    param(
        [Parameter(Mandatory)]
        [ValidateSet('start', 'progress', 'finish')]
        [string]$Phase,
        [string[]]$UpdatingNames = @(),
        [string[]]$UpdatedNames = @(),
        [string[]]$FailedNames = @(),
        [object[]]$UpdatingDetails = @(),
        [object[]]$UpdatedDetails = @(),
        [bool]$ShowVersions = $false,
        [int]$CompletedCount = -1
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

    $buildNamesMessage = {
        param([string[]]$Names, [object[]]$Details, [bool]$Versions, [ValidateSet('updating', 'updated')]$Kind)
        if ($Versions -and @($Details).Count -gt 0) {
            $lines = New-Object System.Collections.Generic.List[string]
            foreach ($d in @($Details)) {
                $name = [string]$d.Name
                if ([string]::IsNullOrWhiteSpace($name)) { continue }
                if ($Kind -eq 'updating') {
                    $from = [string]$d.From
                    $to = [string]$d.To
                    if (-not [string]::IsNullOrWhiteSpace($from) -and -not [string]::IsNullOrWhiteSpace($to)) {
                        [void]$lines.Add(('Updating {0} from {1} to {2}' -f $name.Trim(), $from.Trim(), $to.Trim()))
                    }
                    else {
                        [void]$lines.Add($name.Trim())
                    }
                }
                else {
                    $to = [string]$d.To
                    if (-not [string]::IsNullOrWhiteSpace($to)) {
                        [void]$lines.Add(('Updated {0} to {1}' -f $name.Trim(), $to.Trim()))
                    }
                    else {
                        [void]$lines.Add($name.Trim())
                    }
                }
            }
            if ($lines.Count -gt 0) {
                return (& $limit ($lines -join [Environment]::NewLine))
            }
        }
        return (& $limit (ConvertTo-WauConfigDeployerNewlineNameList -Names $Names))
    }

    if ($Phase -eq 'start' -or $Phase -eq 'progress') {
        $names = @($UpdatingNames)
        $total = $names.Count
        if ($total -le 0) {
            return [pscustomobject]@{ Title = ''; Message = ''; ShouldSend = $false; Progress = $null }
        }
        $completed = if ($CompletedCount -ge 0) { $CompletedCount } else { 0 }
        if ($completed -gt $total) { $completed = $total }
        $message = & $buildNamesMessage $names $UpdatingDetails $ShowVersions 'updating'
        $progress = @{
            Title               = 'Application updates'
            Status              = 'Updating...'
            Value               = (Get-WauConfigDeployerSimplisticProgressValue -Completed $completed -Total $total)
            ValueStringOverride = ('Updating {0} / {1} apps' -f $completed, $total)
        }
        return [pscustomobject]@{
            Title      = 'Application updates'
            Message    = $message
            ShouldSend = $true
            Progress   = $progress
        }
    }

    $ok = @($UpdatedNames)
    $bad = @($FailedNames)
    $total = $ok.Count + $bad.Count
    if ($total -le 0) {
        $total = @($UpdatingNames).Count
    }
    if ($total -le 0) {
        return [pscustomobject]@{ Title = ''; Message = ''; ShouldSend = $false; Progress = $null }
    }

    $completed = $ok.Count + $bad.Count
    if ($completed -le 0) { $completed = $total }

    if ($bad.Count -eq 0) {
        $shown = if ($ok.Count -gt 0) { $ok } else { @($UpdatingNames) }
        $message = & $buildNamesMessage $shown $UpdatedDetails $ShowVersions 'updated'
        $progress = @{
            Title               = 'Application updates'
            Status              = 'Done'
            Value               = '1'
            ValueStringOverride = ('Updated {0} / {1} apps' -f $shown.Count, $shown.Count)
        }
        return [pscustomobject]@{
            Title      = 'Application updates'
            Message    = $message
            ShouldSend = $true
            Progress   = $progress
        }
    }

    $parts = New-Object System.Collections.Generic.List[string]
    if ($ok.Count -gt 0) {
        $okMsg = & $buildNamesMessage $ok $UpdatedDetails $ShowVersions 'updated'
        [void]$parts.Add(('Updated:{0}{1}' -f [Environment]::NewLine, $okMsg))
    }
    [void]$parts.Add(('Failed:{0}{1}' -f [Environment]::NewLine, (ConvertTo-WauConfigDeployerNewlineNameList -Names $bad)))
    $progress = @{
        Title               = 'Application updates'
        Status              = 'Completed with errors'
        Value               = (Get-WauConfigDeployerSimplisticProgressValue -Completed $ok.Count -Total $total)
        ValueStringOverride = ('Updated {0} / {1} apps' -f $ok.Count, $total)
    }
    return [pscustomobject]@{
        Title      = 'Application updates'
        Message    = (& $limit ($parts -join ([Environment]::NewLine + [Environment]::NewLine)))
        ShouldSend = $true
        Progress   = $progress
    }
}
