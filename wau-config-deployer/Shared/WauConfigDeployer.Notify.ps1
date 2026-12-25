#Requires -Version 5.1
<#
.SYNOPSIS
  Best-effort user toast from SYSTEM (RMM) for removal notifications.
  The removal task toasts success and failure for apps whose id does not start with Microsoft or Windows.
  Microsoft* and Windows* package ids stay silent. Absent apps are skipped with no toast.
.DESCRIPTION
  Prefer WAU's Winget-AutoUpdate-Notify task + config\notif.xml (same path as Start-NotifTask).
  Removal outcome toasts are always text-only (-NoIcon: no status glyph / appLogoOverride).
  When the Simplistic layer is stamped in layers.json, removal also uses the Software update /
  static progress layout (same as WAU update summaries).
  Fallback: one-shot scheduled task in the interactive user session, then msg.exe.
  Never throws to the caller; timeouts and missing sessions are silent no-ops.
#>

function Test-WauConfigDeployerInteractiveSession {
    <#
    .SYNOPSIS
      True when a console/RDP session has an active logged-on user (not Session 0 alone).
    #>
    try {
        $rows = @(query.exe user 2>$null)
        foreach ($line in $rows) {
            if ($line -match '^\s*>(\S+)\s+(\S+)\s+(\d+)\s+Aktiv' -or
                $line -match '^\s*>(\S+)\s+(\S+)\s+(\d+)\s+Active' -or
                $line -match '^\s+(\S+)\s+(\S+)\s+(\d+)\s+Aktiv' -or
                $line -match '^\s+(\S+)\s+(\S+)\s+(\d+)\s+Active') {
                return $true
            }
        }
        # English qwinsta: STATE Active on console
        $q = @(qwinsta.exe 2>$null)
        foreach ($line in $q) {
            if ($line -match '^\s*>?\s*console\s+\S+\s+\d+\s+Active' -or
                $line -match '^\s*>?\s*rdp-tcp#\d+\s+\S+\s+\d+\s+Active') {
                return $true
            }
        }
    }
    catch { }
    return $false
}

function Get-WauConfigDeployerActiveSessionUser {
    <#
    .SYNOPSIS
      Returns DOMAIN\User for the active console/RDP session, or $null.
    #>
    try {
        $q = @(qwinsta.exe 2>$null)
        foreach ($line in $q) {
            # >console  vagrant  1  Active
            if ($line -match '^\s*>?\s*(console|rdp-tcp#\d+)\s+(\S+)\s+(\d+)\s+Active') {
                $user = $Matches[2]
                if ($user -and $user -ne 'USERNAME') {
                    if ($user -notmatch '\\') {
                        return "$env:COMPUTERNAME\$user"
                    }
                    return $user
                }
            }
        }
        $rows = @(query.exe user 2>$null)
        foreach ($line in $rows) {
            if ($line -match '^\s*>?\s*(\S+)\s+') {
                $u = $Matches[1]
                if ($u -and $u -ne 'USERNAME') {
                    if ($u -notmatch '\\') { return "$env:COMPUTERNAME\$u" }
                    return $u
                }
            }
        }
    }
    catch { }
    return $null
}

function Test-WauConfigDeployerNotifySuppressedId {
    <#
    .SYNOPSIS
      True when the package id starts with Microsoft or Windows (case-insensitive).
      MSIX\ and ARP\ prefixes are ignored so Store/ARP ids still match.
    #>
    param([string]$Id)
    if ([string]::IsNullOrWhiteSpace($Id)) { return $false }
    $normalized = [string]$Id
    if ($normalized -match '^(?i)MSIX\\(.+)$') { $normalized = $Matches[1] }
    elseif ($normalized -match '^(?i)ARP\\(?:[^\\]+\\)*(.*)$') { $normalized = $Matches[1] }
    return ($normalized -match '^(?i)(Microsoft|Windows)')
}

function Get-WauConfigDeployerRemovalNotifySettings {
    <#
    .SYNOPSIS
      Merge config.removalNotify defaults with optional per-app fields from removal_list entry.
    #>
    param(
        $Config,
        $AppEntry,
        [string]$AppDisplayName = '',
        [string]$AppId = ''
    )
    $defaults = @{
        enabled      = $true
        title        = '{AppName}'
        messageAfter = 'Removed from your computer'
        messageFail  = 'Could not be removed from your computer'
        notifyAfter  = $true
    }
    $cfg = @{}
    if ($Config -is [hashtable] -and $Config.ContainsKey('removalNotify') -and $Config.removalNotify) {
        $rn = $Config.removalNotify
        if ($rn -is [hashtable] -or $rn -is [System.Collections.IDictionary]) {
            foreach ($k in @('enabled', 'title', 'messageAfter', 'messageFail', 'notifyAfter', 'notifyTitle', 'notifyMessageFail')) {
                if ($rn.ContainsKey($k) -and $null -ne $rn[$k]) { $cfg[$k] = $rn[$k] }
            }
        }
        elseif ($rn.PSObject) {
            foreach ($p in $rn.PSObject.Properties) { $cfg[$p.Name] = $p.Value }
        }
    }
    # Alias for notifyTitle
    if ($cfg.ContainsKey('notifyTitle') -and -not $cfg.ContainsKey('title')) { $cfg['title'] = $cfg['notifyTitle'] }

    $app = @{}
    if ($AppEntry -is [hashtable] -or $AppEntry -is [System.Collections.IDictionary]) {
        foreach ($k in @('notify', 'notifyTitle', 'notifyMessageAfter', 'notifyMessageFail', 'notifyAfter')) {
            if ($AppEntry.ContainsKey($k) -and $null -ne $AppEntry[$k]) { $app[$k] = $AppEntry[$k] }
        }
    }
    elseif ($AppEntry -and $AppEntry.PSObject) {
        foreach ($p in $AppEntry.PSObject.Properties) {
            if ($p.Name -match '^notify') { $app[$p.Name] = $p.Value }
        }
    }

    $enabled = $defaults.enabled
    if ($cfg.ContainsKey('enabled')) { $enabled = [bool]$cfg.enabled }
    if ($app.ContainsKey('notify')) { $enabled = [bool]$app.notify }

    $title = [string]$defaults.title
    if ($cfg.ContainsKey('title') -and $cfg.title) { $title = [string]$cfg.title }
    if ($app.ContainsKey('notifyTitle') -and $app.notifyTitle) { $title = [string]$app.notifyTitle }

    $after = [string]$defaults.messageAfter
    if ($cfg.ContainsKey('messageAfter') -and $cfg.messageAfter) { $after = [string]$cfg.messageAfter }
    if ($app.ContainsKey('notifyMessageAfter') -and $app.notifyMessageAfter) { $after = [string]$app.notifyMessageAfter }

    $fail = [string]$defaults.messageFail
    if ($cfg.ContainsKey('messageFail') -and $cfg.messageFail) { $fail = [string]$cfg.messageFail }
    if ($cfg.ContainsKey('notifyMessageFail') -and $cfg.notifyMessageFail) { $fail = [string]$cfg.notifyMessageFail }
    if ($app.ContainsKey('notifyMessageFail') -and $app.notifyMessageFail) { $fail = [string]$app.notifyMessageFail }

    if (Test-WauConfigDeployerNotifySuppressedId -Id $AppId) { $enabled = $false }

    $notifyAfter = [bool]$defaults.notifyAfter
    if ($cfg.ContainsKey('notifyAfter')) { $notifyAfter = [bool]$cfg.notifyAfter }
    if ($app.ContainsKey('notifyAfter')) { $notifyAfter = [bool]$app.notifyAfter }

    $name = $AppDisplayName
    if ([string]::IsNullOrWhiteSpace($name)) { $name = $AppId }
    if ([string]::IsNullOrWhiteSpace($name)) { $name = 'software' }

    $expand = {
        param([string]$Template, [string]$AppName, [string]$Id)
        if ([string]::IsNullOrEmpty($Template)) { return $Template }
        return ($Template -replace '\{AppName\}', $AppName -replace '\{AppId\}', $Id)
    }

    return [pscustomobject]@{
        Enabled       = $enabled
        Title         = (& $expand $title $name $AppId)
        MessageAfter  = (& $expand $after $name $AppId)
        MessageFail   = (& $expand $fail $name $AppId)
        NotifyAfter   = $notifyAfter
        AppName       = $name
        Suppressed    = (Test-WauConfigDeployerNotifySuppressedId -Id $AppId)
    }
}

function Send-WauConfigDeployerWauToast {
    <#
    .SYNOPSIS
      Write WAU config\notif.xml and start \WAU\Winget-AutoUpdate-Notify (same as Start-NotifTask SYSTEM path).
    #>
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message,
        [string]$MessageType = 'info',
        [string]$Tag = 'WauConfigDeployer',
        [int]$TimeoutSeconds = 8,
        [switch]$NoIcon,
        # Optional static ToastGeneric <progress> (WAU-Notify Show only — no live UpdateAsync).
        [hashtable]$Progress = $null
    )
    # Mandatory [string] rejects ''; Simplistic progress toasts often have empty body text.
    if ([string]::IsNullOrEmpty($Message)) { $Message = ' ' }
    $wauRoot = $null
    try {
        $wauRoot = [string](Get-ItemPropertyValue -Path 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate\' -Name InstallLocation -ErrorAction Stop)
    }
    catch {
        if (Test-Path -LiteralPath 'C:\Program Files\Winget-AutoUpdate') {
            $wauRoot = 'C:\Program Files\Winget-AutoUpdate'
        }
    }
    if (-not $wauRoot -or -not (Test-Path -LiteralPath $wauRoot)) {
        return [pscustomobject]@{ Ok = $false; Method = 'wau'; Detail = 'WAU not installed' }
    }
    $configDir = Join-Path $wauRoot 'config'
    $notifPath = Join-Path $configDir 'notif.xml'
    if (-not (Test-Path -LiteralPath $configDir)) {
        New-Item -ItemType Directory -Path $configDir -Force | Out-Null
    }

    # Simplistic (and other NoIcon callers) omit status glyph overlays (check / ! / X).
    $iconXml = ''
    if (-not $NoIcon) {
        $iconPath = Join-Path $wauRoot "icons\$MessageType.png"
        if (Test-Path -LiteralPath $iconPath) {
            $iconXml = "<image placement=`"appLogoOverride`" src=`"$iconPath`"/>"
        }
    }
    # Escape XML text
    function Esc([string]$s) {
        if ($null -eq $s) { return '' }
        return ($s -replace '&', '&amp;' -replace '<', '&lt;' -replace '>', '&gt;' -replace '"', '&quot;')
    }

    $progressXml = ''
    if ($Progress -and $Progress.ContainsKey('Status') -and -not [string]::IsNullOrWhiteSpace([string]$Progress['Status'])) {
        $pStatus = Esc ([string]$Progress['Status'])
        $pValue = 'indeterminate'
        if ($Progress.ContainsKey('Value') -and -not [string]::IsNullOrWhiteSpace([string]$Progress['Value'])) {
            $pValue = Esc ([string]$Progress['Value'])
        }
        $pTitleAttr = ''
        if ($Progress.ContainsKey('Title') -and -not [string]::IsNullOrWhiteSpace([string]$Progress['Title'])) {
            $pTitleAttr = " title=`"$(Esc ([string]$Progress['Title']))`""
        }
        $pOverrideAttr = ''
        if ($Progress.ContainsKey('ValueStringOverride') -and -not [string]::IsNullOrWhiteSpace([string]$Progress['ValueStringOverride'])) {
            $pOverrideAttr = " valueStringOverride=`"$(Esc ([string]$Progress['ValueStringOverride']))`""
        }
        $progressXml = "<progress$pTitleAttr status=`"$pStatus`" value=`"$pValue`"$pOverrideAttr/>"
    }

    $bodyXml = "<text>$(Esc $Title)</text>"
    if ($progressXml) {
        $bodyXml += "`n      $progressXml"
        if (-not [string]::IsNullOrWhiteSpace($Message)) {
            $bodyXml += "`n      <text hint-wrap=`"true`">$(Esc $Message)</text>"
        }
    }
    else {
        $bodyXml += "`n      <text hint-wrap=`"true`">$(Esc $Message)</text>"
    }

    $xml = @"
<?xml version="1.0" encoding="utf-8"?>
<toast>
  <visual>
    <binding template="ToastGeneric">
      $iconXml
      $bodyXml
    </binding>
  </visual>
  <actions></actions>
  <tag>$([System.Security.SecurityElement]::Escape($Tag))</tag>
</toast>
"@
    try {
        [System.IO.File]::WriteAllText($notifPath, $xml, [System.Text.UTF8Encoding]::new($false))
    }
    catch {
        return [pscustomobject]@{ Ok = $false; Method = 'wau'; Detail = "write notif.xml failed: $($_.Exception.Message)" }
    }

    $task = Get-ScheduledTask -TaskName 'Winget-AutoUpdate-Notify' -TaskPath '\WAU\' -ErrorAction SilentlyContinue
    if (-not $task) {
        $task = Get-ScheduledTask -TaskName 'Winget-AutoUpdate-Notify' -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    if (-not $task) {
        return [pscustomobject]@{ Ok = $false; Method = 'wau'; Detail = 'Winget-AutoUpdate-Notify task missing' }
    }
    try {
        Start-ScheduledTask -InputObject $task -ErrorAction Stop
    }
    catch {
        return [pscustomobject]@{ Ok = $false; Method = 'wau'; Detail = "Start-ScheduledTask: $($_.Exception.Message)" }
    }
    # Brief wait so toast can appear; never block uninstall long
    $wait = [Math]::Min([Math]::Max($TimeoutSeconds, 1), 15)
    Start-Sleep -Seconds $wait
    return [pscustomobject]@{ Ok = $true; Method = 'wau'; Detail = "notif.xml + $($task.TaskPath)$($task.TaskName)" }
}

function ConvertTo-WauConfigDeployerXmlText {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    return ($Text -replace '&', '&amp;' -replace '<', '&lt;' -replace '>', '&gt;' -replace '"', '&quot;')
}

function New-WauConfigDeployerUserTaskToastScript {
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Message
    )
    $titleEsc = ConvertTo-WauConfigDeployerXmlText -Text $Title
    $msgEsc = ConvertTo-WauConfigDeployerXmlText -Text $Message
    return @"
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
`$xml = @'
<?xml version="1.0" encoding="utf-8"?>
<toast>
  <visual>
    <binding template="ToastGeneric">
      <text>$titleEsc</text>
      <text>$msgEsc</text>
    </binding>
  </visual>
</toast>
'@
`$doc = [Windows.Data.Xml.Dom.XmlDocument]::New()
`$doc.LoadXml(`$xml)
`$toast = [Windows.UI.Notifications.ToastNotification]::New(`$doc)
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('Windows.SystemToast.WAU.Notification').Show(`$toast)
Start-Sleep -Seconds 2
"@
}

function Send-WauConfigDeployerUserTaskToast {
    <#
    .SYNOPSIS
      One-shot scheduled task that runs toast code as the interactive user.
    #>
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Message,
        [int]$TimeoutSeconds = 12
    )
    $user = Get-WauConfigDeployerActiveSessionUser
    if (-not $user) {
        return [pscustomobject]@{ Ok = $false; Method = 'usertask'; Detail = 'no interactive user' }
    }
    # Stage under hardened ProgramData (not shared %TEMP% / Windows\Temp) so a standard user
    # cannot replace the script between write and the interactive task start.
    if (Get-Command Get-WauConfigDeployerPathBag -ErrorAction SilentlyContinue) {
        $policyRoot = [string](Get-WauConfigDeployerPathBag).PolicyRoot
    }
    else {
        $programData = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
        $policyRoot = Join-Path $programData 'WauConfigDeployer'
    }
    $stageRoot = Join-Path $policyRoot 'toast-staging'
    $stageDir = Join-Path $stageRoot ([guid]::NewGuid().ToString('N'))
    $tmpPs1 = $null
    try {
        if (Get-Command New-WauConfigDeployerSecureDirectory -ErrorAction SilentlyContinue) {
            New-WauConfigDeployerSecureDirectory -Path $stageRoot
            New-WauConfigDeployerSecureDirectory -Path $stageDir -Empty
        }
        else {
            New-Item -ItemType Directory -Path $stageDir -Force | Out-Null
        }
        $tmpPs1 = Join-Path $stageDir ("wp-toast-{0}.ps1" -f [guid]::NewGuid().ToString('N'))
        $script = New-WauConfigDeployerUserTaskToastScript -Title $Title -Message $Message
        [System.IO.File]::WriteAllText($tmpPs1, $script, [System.Text.UTF8Encoding]::new($false))
        $taskName = 'WP-RemovalNotify-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$tmpPs1`""
        $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -DeleteExpiredTaskAfter (New-TimeSpan -Minutes 2)
        Register-ScheduledTask -TaskName $taskName -TaskPath '\WauConfigDeployer\' -Action $action -Principal $principal -Settings $settings -Force | Out-Null
        Start-ScheduledTask -TaskName $taskName -TaskPath '\WauConfigDeployer\' -ErrorAction Stop
        $deadline = (Get-Date).AddSeconds([Math]::Min($TimeoutSeconds, 20))
        do {
            Start-Sleep -Milliseconds 400
            $info = Get-ScheduledTaskInfo -TaskName $taskName -TaskPath '\WauConfigDeployer\' -ErrorAction SilentlyContinue
            if ($info -and $info.LastTaskResult -ne 267009) { break } # 267009 = still running
        } while ((Get-Date) -lt $deadline)
        Unregister-ScheduledTask -TaskName $taskName -TaskPath '\WauConfigDeployer\' -Confirm:$false -ErrorAction SilentlyContinue
        return [pscustomobject]@{ Ok = $true; Method = 'usertask'; Detail = "ran as $user" }
    }
    catch {
        return [pscustomobject]@{ Ok = $false; Method = 'usertask'; Detail = $_.Exception.Message }
    }
    finally {
        if ($tmpPs1) { Remove-Item -LiteralPath $tmpPs1 -Force -ErrorAction SilentlyContinue }
        if ($stageDir -and (Test-Path -LiteralPath $stageDir)) {
            Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Send-WauConfigDeployerMsgNotify {
    param(
        [Parameter(Mandatory)][string]$Message,
        [int]$TimeoutSeconds = 5
    )
    $msg = Get-Command msg.exe -ErrorAction SilentlyContinue
    if (-not $msg) {
        return [pscustomobject]@{ Ok = $false; Method = 'msg'; Detail = 'msg.exe missing' }
    }
    try {
        # msg * /TIME:n text — non-interactive auto-dismiss
        $t = [Math]::Min([Math]::Max($TimeoutSeconds, 1), 60)
        $p = Start-Process -FilePath $msg.Source -ArgumentList @('*', "/TIME:$t", $Message) -Wait -PassThru -WindowStyle Hidden
        return [pscustomobject]@{ Ok = ($p.ExitCode -eq 0); Method = 'msg'; Detail = "exit=$($p.ExitCode)" }
    }
    catch {
        return [pscustomobject]@{ Ok = $false; Method = 'msg'; Detail = $_.Exception.Message }
    }
}

function Send-WauConfigDeployerRemovalNotify {
    <#
    .SYNOPSIS
      Best-effort notify logged-in user. No-op if nobody logged in. Never throws.
    #>
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message,
        [ValidateSet('info', 'success', 'warning', 'error')]
        [string]$MessageType = 'info',
        [int]$TimeoutSeconds = 8,
        [switch]$NoIcon,
        [hashtable]$Progress = $null
    )
    try {
        if ([string]::IsNullOrEmpty($Message)) { $Message = ' ' }
        if (-not (Test-WauConfigDeployerInteractiveSession)) {
            return [pscustomobject]@{ Ok = $true; Skipped = $true; Method = 'none'; Detail = 'no interactive session' }
        }
        $wauArgs = @{
            Title          = $Title
            Message        = $Message
            MessageType    = $MessageType
            TimeoutSeconds = $TimeoutSeconds
        }
        if ($NoIcon) { $wauArgs['NoIcon'] = $true }
        if ($Progress) { $wauArgs['Progress'] = $Progress }
        $wau = Send-WauConfigDeployerWauToast @wauArgs
        if ($wau.Ok) { return $wau }
        $ut = Send-WauConfigDeployerUserTaskToast -Title $Title -Message $Message -TimeoutSeconds ([Math]::Max($TimeoutSeconds, 10))
        if ($ut.Ok) { return $ut }
        $m = Send-WauConfigDeployerMsgNotify -Message ("{0}: {1}" -f $Title, $Message) -TimeoutSeconds 5
        if ($m.Ok) { return $m }
        return [pscustomobject]@{
            Ok      = $false
            Skipped = $false
            Method  = 'failed'
            Detail  = "wau=$($wau.Detail); usertask=$($ut.Detail); msg=$($m.Detail)"
        }
    }
    catch {
        return [pscustomobject]@{ Ok = $false; Skipped = $false; Method = 'exception'; Detail = $_.Exception.Message }
    }
}

function Send-WauConfigDeployerRemovalOutcomeNotify {
    <#
    .SYNOPSIS
      Removal success/fail toast: always text-only (-NoIcon). Simplistic adds progress layout when stamped.
    #>
    param(
        [Parameter(Mandatory)]$NotifySettings,
        [Parameter(Mandatory)][bool]$Removed,
        [int]$TimeoutSeconds = 5
    )
    try {
        $msg = if ($Removed) { [string]$NotifySettings.MessageAfter } else { [string]$NotifySettings.MessageFail }
        $kind = if ($Removed) { 'success' } else { 'error' }
        $title = [string]$NotifySettings.Title
        # Preference: removal toasts are text-only (no status glyph / appLogoOverride).
        $notifyArgs = @{
            Title          = $title
            Message        = $msg
            MessageType    = $kind
            TimeoutSeconds = $TimeoutSeconds
            NoIcon         = $true
        }

        $useSimplistic = $false
        if (Get-Command Test-WauConfigDeployerSimplisticLayer -ErrorAction SilentlyContinue) {
            $useSimplistic = [bool](Test-WauConfigDeployerSimplisticLayer)
        }
        elseif (Get-Command Read-WauConfigDeployerLayers -ErrorAction SilentlyContinue) {
            $layers = Read-WauConfigDeployerLayers
            $useSimplistic = -not [string]::IsNullOrWhiteSpace([string]$layers.simplistic)
        }

        if ($useSimplistic) {
            if (-not (Get-Command Get-WauConfigDeployerSimplisticRemovalToastText -ErrorAction SilentlyContinue)) {
                $simpPath = Join-Path $PSScriptRoot 'WauConfigDeployer.SimplisticToast.ps1'
                if (Test-Path -LiteralPath $simpPath) { . $simpPath }
            }
            if (Get-Command Get-WauConfigDeployerSimplisticRemovalToastText -ErrorAction SilentlyContinue) {
                $appName = [string]$NotifySettings.AppName
                if ([string]::IsNullOrWhiteSpace($appName)) { $appName = $title }
                $text = Get-WauConfigDeployerSimplisticRemovalToastText `
                    -AppName $appName `
                    -Removed:$Removed `
                    -MessageAfter ([string]$NotifySettings.MessageAfter) `
                    -MessageFail ([string]$NotifySettings.MessageFail)
                $body = [string]$text.Message
                if ([string]::IsNullOrEmpty($body)) { $body = ' ' }
                $notifyArgs = @{
                    Title          = [string]$text.Title
                    Message        = $body
                    MessageType    = 'info'
                    TimeoutSeconds = $TimeoutSeconds
                    NoIcon         = $true
                    Progress       = $text.Progress
                }
            }
        }

        return Send-WauConfigDeployerRemovalNotify @notifyArgs
    }
    catch {
        return [pscustomobject]@{ Ok = $false; Skipped = $false; Method = 'exception'; Detail = $_.Exception.Message }
    }
}
