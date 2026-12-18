#Requires -Version 5.1
<#
.SYNOPSIS
  Optional Simplistic presentation for Toast Mod summary toasts.
.DESCRIPTION
  Kim layout (MS progress-style, static <progress> in notif.xml):
    In progress: top text "Software update"; progress title = app names;
    status "Updating"; valueStringOverride "Updating N / M apps".
    Finish: "Updated X apps" (successful count only; failures omitted).
  ASCII-only. Watcher uses -NoIcon (no check / ! / X glyphs).
  Limit: WAU-Notify only Show()s notif.xml — no live UpdateAsync.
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

function ConvertTo-WauConfigDeployerCommaNameList {
    param([string[]]$Names = @())
    $clean = @($Names | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { ([string]$_).Trim() })
    return ($clean -join ', ')
}

function ConvertTo-WauConfigDeployerNewlineNameList {
    param([string[]]$Names = @())
    $clean = @($Names | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { ([string]$_).Trim() })
    return ($clean -join [Environment]::NewLine)
}

function Limit-WauConfigDeployerSimplisticNameList {
    param([string]$Text, [int]$MaxLength = 120)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    if ($Text.Length -le $MaxLength) { return $Text }
    $keep = [Math]::Max($MaxLength - 3, 1)
    return ($Text.Substring(0, $keep) + '...')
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

function Get-WauConfigDeployerSimplisticNameBody {
    param(
        [string[]]$Names = @(),
        [object[]]$Details = @(),
        [bool]$ShowVersions = $false,
        [ValidateSet('updating', 'updated')]$Kind = 'updating'
    )
    if ($ShowVersions -and @($Details).Count -gt 0) {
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
            $joined = $lines -join [Environment]::NewLine
            if (Get-Command Limit-WauConfigDeployerToastBody -ErrorAction SilentlyContinue) {
                return (Limit-WauConfigDeployerToastBody -Text $joined)
            }
            return $joined
        }
    }
    return (ConvertTo-WauConfigDeployerNewlineNameList -Names $Names)
}

function Get-WauConfigDeployerSimplisticRemovalToastText {
    <#
    .SYNOPSIS
      Simplistic progress-style copy for a single removal outcome toast.
    .DESCRIPTION
      Same layout as WAU update summaries: top "Software update", mid app name on
      <progress title>, status Removed/Failed, valueStringOverride = English body.
      Callers pass -NoIcon into Send-WauConfigDeployerWauToast / RemovalNotify.
    #>
    param(
        [Parameter(Mandatory)][string]$AppName,
        [Parameter(Mandatory)][bool]$Removed,
        [string]$MessageAfter = 'Removed from your computer',
        [string]$MessageFail = 'Could not be removed from your computer'
    )
    $name = ([string]$AppName).Trim()
    if ([string]::IsNullOrWhiteSpace($name)) { $name = 'software' }
    $nameTitle = Limit-WauConfigDeployerSimplisticNameList -Text $name
    if ($Removed) {
        $status = 'Removed'
        $value = '1'
        $override = if (-not [string]::IsNullOrWhiteSpace($MessageAfter)) { [string]$MessageAfter } else { 'Removed from your computer' }
    }
    else {
        $status = 'Failed'
        $value = '0'
        $override = if (-not [string]::IsNullOrWhiteSpace($MessageFail)) { [string]$MessageFail } else { 'Could not be removed from your computer' }
    }
    return [pscustomobject]@{
        Title      = 'Software update'
        Message    = ''
        ShouldSend = $true
        Progress   = @{
            Title               = $nameTitle
            Status              = $status
            Value               = $value
            ValueStringOverride = $override
        }
    }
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

    # Finish: successful apps only — never mention failures.
    if ($Phase -eq 'finish') {
        $ok = @($UpdatedNames)
        if ($ok.Count -le 0 -and @($FailedNames).Count -le 0) {
            $fallback = @($UpdatingNames)
            if ($fallback.Count -le 0) {
                return [pscustomobject]@{ Title = ''; Message = ''; ShouldSend = $false; Progress = $null }
            }
            # No outcome lines yet; treat planned names as the finish list only when nothing failed/succeeded tracked.
            $ok = $fallback
        }
        if ($ok.Count -le 0) {
            # All failed: Kim asked for success-only copy — skip toast rather than advertise failures.
            return [pscustomobject]@{ Title = ''; Message = ''; ShouldSend = $false; Progress = $null }
        }

        $headline = 'Updated {0} apps' -f $ok.Count
        $nameTitle = Limit-WauConfigDeployerSimplisticNameList -Text (ConvertTo-WauConfigDeployerCommaNameList -Names $ok)
        # Names live on progress title (mid). Optional version lines only when enabled.
        $message = ''
        if ($ShowVersions) {
            $message = Get-WauConfigDeployerSimplisticNameBody -Names $ok -Details $UpdatedDetails -ShowVersions:$true -Kind updated
        }
        $progress = @{
            Title               = $nameTitle
            Status              = 'Updated'
            Value               = '1'
            ValueStringOverride = $headline
        }
        return [pscustomobject]@{
            Title      = 'Software update'
            Message    = $message
            ShouldSend = $true
            Progress   = $progress
        }
    }

    # In progress (start / progress): Software update + names + Updating + N / M.
    $names = @($UpdatingNames)
    $total = $names.Count
    if ($total -le 0) {
        return [pscustomobject]@{ Title = ''; Message = ''; ShouldSend = $false; Progress = $null }
    }
    $completed = if ($CompletedCount -ge 0) { $CompletedCount } else { 0 }
    if ($completed -gt $total) { $completed = $total }

    $nameTitle = Limit-WauConfigDeployerSimplisticNameList -Text (ConvertTo-WauConfigDeployerCommaNameList -Names $names)
    $message = ''
    if ($ShowVersions) {
        $message = Get-WauConfigDeployerSimplisticNameBody -Names $names -Details $UpdatingDetails -ShowVersions:$true -Kind updating
    }
    $progress = @{
        Title               = $nameTitle
        Status              = 'Updating'
        Value               = (Get-WauConfigDeployerSimplisticProgressValue -Completed $completed -Total $total)
        ValueStringOverride = ('Updating {0} / {1} apps' -f $completed, $total)
    }
    return [pscustomobject]@{
        Title      = 'Software update'
        Message    = $message
        ShouldSend = $true
        Progress   = $progress
    }
}
