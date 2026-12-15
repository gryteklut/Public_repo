#Requires -Version 5.1
<#
.SYNOPSIS
  Shared helpers for Windows end-to-end tests of winget-patching.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'E2E helper progress output')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseApprovedVerbs', '', Justification = 'Test helper naming')]

$ErrorActionPreference = 'Stop'

function Assert-IsAdministrator {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Windows tests must run elevated (Administrator).'
    }
}

function Get-PackageRootFromTest {
    param([string]$Hint = '')
    if ($Hint -and (Test-Path -LiteralPath (Join-Path $Hint 'version.json'))) {
        return (Resolve-Path -LiteralPath $Hint).Path
    }
    $here = $PSScriptRoot
    $candidates = @(
        (Join-Path $here '..\..'),
        (Join-Path $here '..\..\..'),
        (Join-Path (Get-Location).Path '.')
    )
    foreach ($c in $candidates) {
        try {
            $full = [System.IO.Path]::GetFullPath($c)
        }
        catch {
            continue
        }
        if (Test-Path -LiteralPath (Join-Path $full 'version.json')) {
            return $full
        }
    }
    throw 'Could not locate package root (version.json). Pass -PackageRoot.'
}

function New-TestResultCollector {
    param(
        [Parameter(Mandatory)][string]$ResultsDir,
        [Parameter(Mandatory)][string]$RunId
    )
    if (-not (Test-Path -LiteralPath $ResultsDir)) {
        New-Item -ItemType Directory -Path $ResultsDir -Force | Out-Null
    }
    $evidenceDir = Join-Path $ResultsDir "evidence-$RunId"
    New-Item -ItemType Directory -Path $evidenceDir -Force | Out-Null

    $obj = [pscustomobject]@{
        ResultsDir  = $ResultsDir
        RunId       = $RunId
        EvidenceDir = $evidenceDir
        StartedUtc  = [DateTime]::UtcNow
        EndedUtc    = $null
        Scenarios   = New-Object System.Collections.ArrayList
    }
    return $obj
}

function Write-ScenarioEvidence {
    param(
        [Parameter(Mandatory)]$Collector,
        [Parameter(Mandatory)][string]$ScenarioId,
        [Parameter(Mandatory)][string]$Name,
        [string]$Content
    )
    $safe = ($ScenarioId -replace '[^\w\-]+', '_')
    $path = Join-Path $Collector.EvidenceDir "$safe.txt"
    $header = @"
Scenario: $ScenarioId - $Name
CapturedUtc: $([DateTime]::UtcNow.ToString('o'))
---
"@
    Set-Content -LiteralPath $path -Value ($header + "`r`n" + $Content) -Encoding UTF8
    return $path
}

function Add-ScenarioResult {
    param(
        [Parameter(Mandatory)]$Collector,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][ValidateSet('PASS', 'FAIL', 'SKIP')]$Status,
        [string]$Evidence = '',
        [string]$EvidencePath = '',
        [string]$Notes = '',
        [double]$DurationSeconds = 0
    )
    $item = [ordered]@{
        id              = $Id
        name            = $Name
        status          = $Status
        notes           = $Notes
        evidenceSummary = if ($Evidence.Length -gt 2000) { $Evidence.Substring(0, 2000) + '...(truncated)' } else { $Evidence }
        evidencePath    = $EvidencePath
        durationSeconds = [Math]::Round($DurationSeconds, 2)
    }
    [void]$Collector.Scenarios.Add([pscustomobject]$item)
    $color = switch ($Status) {
        'PASS' { 'Green' }
        'FAIL' { 'Red' }
        default { 'Yellow' }
    }
    Write-Host ("[{0}] {1} - {2}" -f $Status, $Id, $Name) -ForegroundColor $color
    if ($Notes) { Write-Host ("         {0}" -f $Notes) }
}

function Invoke-Scenario {
    param(
        [Parameter(Mandatory)]$Collector,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Script,
        [switch]$ContinueOnFail
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $evidence = New-Object System.Collections.Generic.List[string]
    try {
        $result = & $Script -Evidence $evidence
        $sw.Stop()
        $text = ($evidence -join "`r`n")
        if (-not $text -and $result -is [string]) { $text = [string]$result }
        $path = Write-ScenarioEvidence -Collector $Collector -ScenarioId $Id -Name $Name -Content $text
        $status = 'PASS'
        $notes = ''
        # Hashtable Status/Notes are keys, not PSObject properties (PS 5.1).
        if ($result -is [hashtable] -or $result -is [System.Collections.IDictionary]) {
            if ($result.Contains('Status')) { $status = [string]$result['Status'] }
            if ($result.Contains('Notes')) { $notes = [string]$result['Notes'] }
            if ($result.Contains('Evidence') -and $result['Evidence']) {
                $text = [string]$result['Evidence']
                $path = Write-ScenarioEvidence -Collector $Collector -ScenarioId $Id -Name $Name -Content $text
            }
        }
        elseif ($result -is [pscustomobject]) {
            if ($result.PSObject.Properties['Status']) { $status = [string]$result.Status }
            if ($result.PSObject.Properties['Notes']) { $notes = [string]$result.Notes }
            if ($result.PSObject.Properties['Evidence'] -and $result.Evidence) {
                $text = [string]$result.Evidence
                $path = Write-ScenarioEvidence -Collector $Collector -ScenarioId $Id -Name $Name -Content $text
            }
        }
        Add-ScenarioResult -Collector $Collector -Id $Id -Name $Name -Status $status -Evidence $text -EvidencePath $path -Notes $notes -DurationSeconds $sw.Elapsed.TotalSeconds
        if ($status -eq 'FAIL' -and -not $ContinueOnFail) {
            throw "Scenario $Id failed: $notes"
        }
        return $status
    }
    catch {
        $sw.Stop()
        $msg = $_.Exception.Message
        if ($evidence.Count -gt 0) {
            [void]$evidence.Add("EXCEPTION: $msg")
            if ($_.ScriptStackTrace) { [void]$evidence.Add($_.ScriptStackTrace) }
        }
        else {
            [void]$evidence.Add("EXCEPTION: $msg")
            if ($_.ScriptStackTrace) { [void]$evidence.Add($_.ScriptStackTrace) }
        }
        $text = ($evidence -join "`r`n")
        $path = Write-ScenarioEvidence -Collector $Collector -ScenarioId $Id -Name $Name -Content $text
        Add-ScenarioResult -Collector $Collector -Id $Id -Name $Name -Status 'FAIL' -Evidence $text -EvidencePath $path -Notes $msg -DurationSeconds $sw.Elapsed.TotalSeconds
        if (-not $ContinueOnFail) { throw }
        return 'FAIL'
    }
}

function Invoke-PackageScript {
    param(
        [Parameter(Mandatory)][string]$PackageRoot,
        [Parameter(Mandatory)][string]$RelativeScript,
        [string[]]$ArgumentList = @(),
        [int]$TimeoutSeconds = 1800
    )
    $scriptPath = Join-Path $PackageRoot $RelativeScript
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        throw "Script not found: $scriptPath"
    }
    $argLine = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $scriptPath) + $ArgumentList
    $stdoutPath = Join-Path $env:TEMP ("wp-test-out-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    $stderrPath = Join-Path $env:TEMP ("wp-test-err-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    try {
        $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argLine `
            -Wait -PassThru -NoNewWindow `
            -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        $out = if (Test-Path -LiteralPath $stdoutPath) { Get-Content -LiteralPath $stdoutPath -Raw -ErrorAction SilentlyContinue } else { '' }
        $err = if (Test-Path -LiteralPath $stderrPath) { Get-Content -LiteralPath $stderrPath -Raw -ErrorAction SilentlyContinue } else { '' }
        return [pscustomobject]@{
            ExitCode = $p.ExitCode
            StdOut   = $out
            StdErr   = $err
            Script   = $scriptPath
        }
    }
    finally {
        Remove-Item -LiteralPath $stdoutPath, $stderrPath -Force -ErrorAction SilentlyContinue
    }
}

function Get-WauTask {
    param(
        [string]$TaskName = 'Winget-AutoUpdate',
        [string]$TaskPath = '\WAU\'
    )
    $task = Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction SilentlyContinue
    if (-not $task) {
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue |
            Where-Object { ($_.TaskPath -replace '\\', '') -eq ($TaskPath -replace '\\', '') } |
            Select-Object -First 1
    }
    return $task
}

function Get-WauTaskInfo {
    param([string]$TaskName = 'Winget-AutoUpdate')
    $task = Get-WauTask -TaskName $TaskName
    if (-not $task) { return $null }
    $info = Get-ScheduledTaskInfo -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction SilentlyContinue
    $weekly = @($task.Triggers) | Where-Object {
        $_.CimClass -and $_.CimClass.CimClassName -match 'Weekly'
    } | Select-Object -First 1
    $logon = @($task.Triggers) | Where-Object {
        $_.CimClass -and $_.CimClass.CimClassName -match 'Logon'
    } | Select-Object -First 1
    # DaysOfWeek bitmask: Sunday=1, Monday=2, Tuesday=4, ...
    $days = if ($weekly) { [int]$weekly.DaysOfWeek } else { 0 }
    [pscustomobject]@{
        TaskName           = $task.TaskName
        TaskPath           = $task.TaskPath
        FullName           = "$($task.TaskPath)$($task.TaskName)"
        State              = [string]$task.State
        StartWhenAvailable = [bool]$task.Settings.StartWhenAvailable
        HasWeeklyTrigger   = [bool]$weekly
        HasLogonTrigger    = [bool]$logon
        DaysOfWeekMask     = $days
        IsSunday           = (($days -band 1) -eq 1)
        StartBoundary      = if ($weekly) { [string]$weekly.StartBoundary } else { '' }
        RandomDelay        = if ($weekly) { [string]$weekly.RandomDelay } else { '' }
        LastRunTime        = if ($info) { $info.LastRunTime } else { $null }
        LastTaskResult     = if ($info) { $info.LastTaskResult } else { $null }
    }
}

function Test-InstallArtifacts {
    . (Join-Path (Get-PackageRootFromTest) 'Shared\WingetPatching.Paths.ps1')
    $paths = Get-WingetPatchingPathBag
    $wauDir = Resolve-WingetPatchingWauInstallDir -Preferred $paths.WauInstallDir
    $checks = [ordered]@{
        PolicyRootExists      = (Test-Path -LiteralPath $paths.PolicyRoot)
        ConfigJsonExists      = (Test-Path -LiteralPath $paths.ConfigPath)
        StatusJsonExists      = (Test-Path -LiteralPath $paths.StatusPath)
        WauUpgradeScript      = (Test-Path -LiteralPath (Join-Path $wauDir 'winget-upgrade.ps1'))
        ExcludedAppsExists    = (Test-Path -LiteralPath (Join-Path $wauDir 'excluded_apps.txt'))
        ModsPreExists         = (Test-Path -LiteralPath (Join-Path $wauDir 'mods\_WAU-mods.ps1'))
        ModsPostExists        = (Test-Path -LiteralPath (Join-Path $wauDir 'mods\_WAU-mods-postsys.ps1'))
        SharedConfigModule    = (Test-Path -LiteralPath (Join-Path $paths.PolicyRoot 'Shared\WingetPatching.Config.ps1'))
        SystemTaskPresent     = [bool](Get-WauTask -TaskName 'Winget-AutoUpdate')
        UserContextTaskPresent = [bool](Get-WauTask -TaskName 'Winget-AutoUpdate-UserContext')
    }
    $sys = Get-WauTaskInfo -TaskName 'Winget-AutoUpdate'
    return [pscustomobject]@{
        Paths   = $paths
        WauDir  = $wauDir
        Checks  = $checks
        SysTask = $sys
        AllOk   = (-not ($checks.Values -contains $false)) -and $sys -and $sys.IsSunday -and $sys.StartWhenAvailable -and $sys.HasLogonTrigger
    }
}

function Invoke-WingetNonInteractive {
    param(
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [int]$TimeoutSeconds = 900
    )
    $verb = ''
    if ($ArgumentList.Count -gt 0) { $verb = [string]$ArgumentList[0] }
    $extras = @('--disable-interactivity')
    # list/show/search/uninstall reject --accept-package-agreements on current winget.
    if ($verb -in @('install', 'upgrade', 'download')) {
        $extras = @('--accept-source-agreements', '--accept-package-agreements') + $extras
    }
    elseif ($verb -in @('list', 'show', 'search', 'source', 'uninstall')) {
        $extras = @('--accept-source-agreements') + $extras
    }
    else {
        $extras = @('--accept-source-agreements') + $extras
    }
    $all = $ArgumentList + $extras
    $stdoutPath = Join-Path $env:TEMP ("winget-out-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    $stderrPath = Join-Path $env:TEMP ("winget-err-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    try {
        $p = Start-Process -FilePath 'winget.exe' -ArgumentList $all `
            -Wait -PassThru -NoNewWindow `
            -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        $out = if (Test-Path -LiteralPath $stdoutPath) { Get-Content -LiteralPath $stdoutPath -Raw -ErrorAction SilentlyContinue } else { '' }
        $err = if (Test-Path -LiteralPath $stderrPath) { Get-Content -LiteralPath $stderrPath -Raw -ErrorAction SilentlyContinue } else { '' }
        return [pscustomobject]@{
            ExitCode = $p.ExitCode
            StdOut   = $out
            StdErr   = $err
        }
    }
    finally {
        Remove-Item -LiteralPath $stdoutPath, $stderrPath -Force -ErrorAction SilentlyContinue
    }
}

function Get-WingetPackageVersion {
    param(
        [Parameter(Mandatory)][string]$Id,
        [ValidateSet('machine', 'user', 'any')]$Scope = 'any'
    )
    $args = @('list', '--id', $Id, '--exact')
    if ($Scope -eq 'machine') { $args += @('--scope', 'machine') }
    elseif ($Scope -eq 'user') { $args += @('--scope', 'user') }
    $r = Invoke-WingetNonInteractive -ArgumentList $args
    $raw = [string]$r.StdOut
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    # Prefer structured parse: line containing exact Id, then version as next multi-space column.
    foreach ($line in ($raw -split "`r?`n")) {
        if ($line -notmatch [regex]::Escape($Id)) { continue }
        if ($line -match '^\s*Name\s+Id\s+Version') { continue }
        if ($line -match '^-+') { continue }
        $parts = @($line -split '\s{2,}' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        for ($i = 0; $i -lt $parts.Count; $i++) {
            if ($parts[$i] -eq $Id -and ($i + 1) -lt $parts.Count) {
                $ver = $parts[$i + 1]
                if ($ver -and $ver -ne 'Unknown' -and $ver -ne '-') { return $ver }
            }
        }
        # Fallback: Id followed by whitespace then a version-like token
        if ($line -match ("{0}\s+(\S+)" -f [regex]::Escape($Id))) {
            $ver = $Matches[1]
            if ($ver -and $ver -ne 'Unknown') { return $ver }
        }
    }
    return $null
}

function Install-WingetPackageVersion {
    param(
        [Parameter(Mandatory)][string]$Id,
        [AllowEmptyString()][string]$Version = '',
        [ValidateSet('machine', 'user')]$Scope = 'machine'
    )
    $args = @(
        'install', '--id', $Id, '--exact',
        '--source', 'winget', '--scope', $Scope, '-e', '--force'
    )
    if (-not [string]::IsNullOrWhiteSpace($Version)) {
        $args = @(
            'install', '--id', $Id, '--version', $Version, '--exact',
            '--source', 'winget', '--scope', $Scope, '-e', '--force'
        )
    }
    return Invoke-WingetNonInteractive -ArgumentList $args -TimeoutSeconds 1200
}

function Uninstall-WingetPackageId {
    param(
        [Parameter(Mandatory)][string]$Id,
        [ValidateSet('machine', 'user', 'any')]$Scope = 'any'
    )
    # Do not pass --accept-package-agreements (invalid for uninstall on current winget).
    $args = @('uninstall', '--id', $Id, '--exact', '--source', 'winget', '--silent', '--disable-interactivity', '--force')
    if ($Scope -eq 'machine') { $args += @('--scope', 'machine') }
    elseif ($Scope -eq 'user') { $args += @('--scope', 'user') }
    return Invoke-WingetNonInteractive -ArgumentList $args -TimeoutSeconds 900
}

function Get-ThirdPartyAppFootprint {
    <#
    .SYNOPSIS
      Probe winget list + common install dirs + Uninstall registry for a known test package.
      Used to prove a third-party app is fully gone (not Winget-Patching / WAU uninstall).
    #>
    param(
        [Parameter(Mandatory)][string]$Id,
        [string[]]$InstallPathHints = @(),
        [string]$DisplayNameMatch = ''
    )

    $version = Get-WingetPackageVersion -Id $Id -Scope any
    $pathsPresent = @()
    foreach ($p in $InstallPathHints) {
        if ($p -and (Test-Path -LiteralPath $p)) { $pathsPresent += $p }
    }

    $regHits = @()
    if ($DisplayNameMatch) {
        $uninstKeys = @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
        )
        $regHits = @(
            Get-ItemProperty -Path $uninstKeys -ErrorAction SilentlyContinue |
                Where-Object { $_.DisplayName -and ($_.DisplayName -match $DisplayNameMatch) } |
                ForEach-Object { [pscustomobject]@{ Key = $_.PSChildName; DisplayName = $_.DisplayName; DisplayVersion = $_.DisplayVersion } }
        )
    }

    [pscustomobject]@{
        Id              = $Id
        WingetVersion   = $version
        WingetPresent   = [bool]$version
        PathsPresent    = $pathsPresent
        RegistryHits    = $regHits
        FullyAbsent     = (-not $version) -and ($pathsPresent.Count -eq 0) -and ($regHits.Count -eq 0)
    }
}

function Get-DefaultThirdPartyProbe {
    param([Parameter(Mandatory)][string]$Id)
    switch ($Id) {
        '7zip.7zip' {
            return @{
                InstallPathHints = @(
                    (Join-Path ${env:ProgramFiles} '7-Zip'),
                    (Join-Path ${env:ProgramFiles(x86)} '7-Zip')
                )
                DisplayNameMatch = '7-Zip'
            }
        }
        'Notepad++.Notepad++' {
            return @{
                InstallPathHints = @(
                    (Join-Path ${env:ProgramFiles} 'Notepad++'),
                    (Join-Path ${env:ProgramFiles(x86)} 'Notepad++')
                )
                DisplayNameMatch = 'Notepad\+\+'
            }
        }
        'DominikReichl.KeePass.Classic' {
            return @{
                InstallPathHints = @(
                    (Join-Path ${env:ProgramFiles} 'KeePass Password Safe'),
                    (Join-Path ${env:ProgramFiles(x86)} 'KeePass Password Safe')
                )
                DisplayNameMatch = 'KeePass'
            }
        }
        'DominikReichl.KeePass' {
            return @{
                InstallPathHints = @(
                    (Join-Path ${env:ProgramFiles} 'KeePass Password Safe'),
                    (Join-Path ${env:ProgramFiles(x86)} 'KeePass Password Safe'),
                    (Join-Path ${env:ProgramFiles} 'KeePass Password Safe 2'),
                    (Join-Path ${env:ProgramFiles(x86)} 'KeePass Password Safe 2')
                )
                DisplayNameMatch = 'KeePass'
            }
        }
        'Git.Git' {
            return @{
                InstallPathHints = @(
                    (Join-Path ${env:ProgramFiles} 'Git'),
                    (Join-Path ${env:ProgramFiles(x86)} 'Git')
                )
                DisplayNameMatch = '^Git$'
            }
        }
        'WinSCP.WinSCP' {
            return @{
                InstallPathHints = @(
                    (Join-Path ${env:ProgramFiles} 'WinSCP'),
                    (Join-Path ${env:ProgramFiles(x86)} 'WinSCP')
                )
                DisplayNameMatch = 'WinSCP'
            }
        }
        'Mozilla.Firefox' {
            return @{
                InstallPathHints = @(
                    (Join-Path ${env:ProgramFiles} 'Mozilla Firefox'),
                    (Join-Path ${env:ProgramFiles(x86)} 'Mozilla Firefox')
                )
                DisplayNameMatch = 'Mozilla Firefox'
            }
        }
        'Adobe.Acrobat.Reader.64-bit' {
            return @{
                InstallPathHints = @(
                    (Join-Path ${env:ProgramFiles} 'Adobe\Acrobat DC'),
                    (Join-Path ${env:ProgramFiles(x86)} 'Adobe\Acrobat Reader DC')
                )
                DisplayNameMatch = 'Adobe Acrobat'
            }
        }
        default {
            return @{
                InstallPathHints = @()
                DisplayNameMatch = ''
            }
        }
    }
}

function Get-KeePassArpRows {
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    return @(
        Get-ItemProperty -Path $paths -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -and ($_.DisplayName -match 'KeePass') } |
            ForEach-Object {
                [pscustomobject]@{
                    DisplayName    = [string]$_.DisplayName
                    DisplayVersion = [string]$_.DisplayVersion
                    Key            = [string]$_.PSChildName
                    UninstallString = [string]$_.UninstallString
                }
            }
    )
}

function Uninstall-AllKeePass {
    <#
    .SYNOPSIS
      Remove Classic MSI + Inno KeePass 1.x/2.x leftovers so major-lock tests start clean.
    #>
    $null = Uninstall-WingetPackageId -Id 'DominikReichl.KeePass.Classic' -Scope machine
    $null = Uninstall-WingetPackageId -Id 'DominikReichl.KeePass' -Scope machine
    Start-Sleep -Seconds 2
    foreach ($hit in @(Get-KeePassArpRows)) {
        if ($hit.Key -match '^\{[0-9A-Fa-f\-]+\}$') {
            $null = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/x', $hit.Key, '/qn', '/norestart') -Wait -PassThru
        }
        elseif ($hit.UninstallString) {
            $us = [string]$hit.UninstallString
            if ($us -match '(?i)unins\d*\.exe') {
                $exe = ($us -replace '"', '').Trim()
                if ($exe -match '^(.+?unins\d*\.exe)') {
                    $exePath = $Matches[1]
                    if (Test-Path -LiteralPath $exePath) {
                        $null = Start-Process -FilePath $exePath -ArgumentList @('/VERYSILENT', '/NORESTART') -Wait -PassThru
                    }
                }
            }
        }
    }
    Start-Sleep -Seconds 2
    foreach ($p in @(
            (Join-Path ${env:ProgramFiles} 'KeePass Password Safe'),
            (Join-Path ${env:ProgramFiles(x86)} 'KeePass Password Safe'),
            (Join-Path ${env:ProgramFiles} 'KeePass Password Safe 2'),
            (Join-Path ${env:ProgramFiles(x86)} 'KeePass Password Safe 2')
        )) {
        if (Test-Path -LiteralPath $p) {
            Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Assert-WauStillInstalled {
    <#
    .SYNOPSIS
      Confirm Winget-Patching policy + WAU remain (third-party app tests must not remove them).
    #>
    $art = Test-InstallArtifacts
    $ok = $art.Checks['WauUpgradeScript'] -and $art.Checks['PolicyRootExists'] -and $art.Checks['SystemTaskPresent']
    return [pscustomobject]@{
        Ok      = [bool]$ok
        Checks  = $art.Checks
        SysTask = $art.SysTask
        WauDir  = $art.WauDir
        Paths   = $art.Paths
    }
}

function Wait-ScheduledTaskFinish {
    param(
        [Parameter(Mandatory)][string]$TaskName,
        [string]$TaskPath = '\WAU\',
        [int]$TimeoutSeconds = 1800,
        [int]$PollSeconds = 5,
        [DateTime]$NotBeforeLocal = [DateTime]::MinValue
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $sawRunning = $false
    do {
        $task = Get-WauTask -TaskName $TaskName -TaskPath $TaskPath
        if (-not $task) { throw "Task $TaskPath$TaskName not found while waiting" }
        $info = Get-ScheduledTaskInfo -TaskName $task.TaskName -TaskPath $task.TaskPath
        if ($task.State -eq 'Running') {
            $sawRunning = $true
        }
        elseif ($sawRunning -or ($info.LastRunTime -and $info.LastRunTime -ge $NotBeforeLocal)) {
            return [pscustomobject]@{
                State          = [string]$task.State
                LastRunTime    = $info.LastRunTime
                LastTaskResult = $info.LastTaskResult
                SawRunning     = $sawRunning
            }
        }
        Start-Sleep -Seconds $PollSeconds
    } while ((Get-Date) -lt $deadline)
    throw "Timed out waiting for $TaskPath$TaskName after ${TimeoutSeconds}s"
}

function Start-WauSystemTaskAndWait {
    param([int]$TimeoutSeconds = 1800)
    $task = Get-WauTask -TaskName 'Winget-AutoUpdate'
    if (-not $task) { throw 'Winget-AutoUpdate task not found under \WAU\' }
    $before = Get-Date
    Start-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath
    Start-Sleep -Seconds 2
    return Wait-ScheduledTaskFinish -TaskName $task.TaskName -TaskPath $task.TaskPath `
        -TimeoutSeconds $TimeoutSeconds -NotBeforeLocal $before.AddSeconds(-2)
}

function Write-TestReports {
    param(
        [Parameter(Mandatory)]$Collector,
        [string]$Title = 'Winget AutoUpdate Windows Test Report'
    )
    $Collector.EndedUtc = [DateTime]::UtcNow
    $pass = @($Collector.Scenarios | Where-Object { $_.status -eq 'PASS' }).Count
    $fail = @($Collector.Scenarios | Where-Object { $_.status -eq 'FAIL' }).Count
    $skip = @($Collector.Scenarios | Where-Object { $_.status -eq 'SKIP' }).Count
    $startedUtc = ([DateTime]$Collector.StartedUtc).ToString('o')
    $endedUtc = ([DateTime]$Collector.EndedUtc).ToString('o')

    $jsonPath = Join-Path $Collector.ResultsDir "windows-tests-$($Collector.RunId).json"
    $mdPath = Join-Path $Collector.ResultsDir "windows-tests-$($Collector.RunId).md"

    # Build JSON with .NET serializer - avoids PS 5.1 ConvertTo-Json quirks.
    $scenarioRows = New-Object System.Collections.ArrayList
    foreach ($s in $Collector.Scenarios) {
        $notesShort = [string]$s.notes
        if ($notesShort.Length -gt 500) { $notesShort = $notesShort.Substring(0, 500) + '...' }
        [void]$scenarioRows.Add(@{
                id              = [string]$s.id
                name            = [string]$s.name
                status          = [string]$s.status
                notes           = $notesShort
                evidencePath    = [string]$s.evidencePath
                durationSeconds = [Math]::Round([double]$s.durationSeconds, 2)
            })
    }
    $summaryObj = @{
        title       = [string]$Title
        runId       = [string]$Collector.RunId
        startedUtc  = $startedUtc
        endedUtc    = $endedUtc
        pass        = [int]$pass
        fail        = [int]$fail
        skip        = [int]$skip
        allPassed   = [bool]($fail -eq 0)
        evidenceDir = [string]$Collector.EvidenceDir
        scenarios   = $scenarioRows.ToArray()
    }
    Add-Type -AssemblyName System.Web.Extensions -ErrorAction SilentlyContinue
    $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $serializer.MaxJsonLength = 32MB
    $json = $serializer.Serialize($summaryObj)
    [System.IO.File]::WriteAllText($jsonPath, $json)

    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add("# $Title")
    [void]$lines.Add('')
    [void]$lines.Add("- RunId: $($Collector.RunId)")
    [void]$lines.Add("- Started (UTC): $startedUtc")
    [void]$lines.Add("- Ended (UTC): $endedUtc")
    [void]$lines.Add("- Result: PASS=$pass FAIL=$fail SKIP=$skip")
    [void]$lines.Add("- Evidence: $($Collector.EvidenceDir)")
    [void]$lines.Add('')
    [void]$lines.Add('| Id | Scenario | Status | Seconds | Notes |')
    [void]$lines.Add('|----|----------|--------|---------|-------|')
    foreach ($s in $Collector.Scenarios) {
        $n = ([string]$s.notes -replace '\|', '/' -replace "`r?`n", ' ')
        [void]$lines.Add("| $($s.id) | $($s.name) | $($s.status) | $($s.durationSeconds) | $n |")
    }
    [void]$lines.Add('')
    [void]$lines.Add('## Evidence paths')
    foreach ($s in $Collector.Scenarios) {
        [void]$lines.Add("- $($s.id): $($s.evidencePath)")
    }
    [System.IO.File]::WriteAllText($mdPath, ($lines -join "`r`n"))

    Copy-Item -LiteralPath $jsonPath -Destination (Join-Path $Collector.ResultsDir 'windows-tests-latest.json') -Force
    Copy-Item -LiteralPath $mdPath -Destination (Join-Path $Collector.ResultsDir 'windows-tests-latest.md') -Force

    return [pscustomobject]@{
        JsonPath  = $jsonPath
        MdPath    = $mdPath
        Pass      = $pass
        Fail      = $fail
        Skip      = $skip
        AllPassed = ($fail -eq 0)
    }
}

function Ensure-WingetSourceReady {
    $null = Invoke-WingetNonInteractive -ArgumentList @('source', 'list')
}
