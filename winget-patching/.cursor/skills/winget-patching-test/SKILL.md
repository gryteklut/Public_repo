---
name: winget-patching-test
description: Test Winget Patching — Linux Pester/static checks and a Windows VM manual runbook (scheduled tasks, config, pause, exclude list, status.json, logs). Use when verifying winget-patching/ changes or a pilot deploy.
---

# Winget Patching — test

## A. Static checks (Linux or Windows pwsh)

From the package root (`winget-patching/`):

```powershell
# Parser
Get-ChildItem -Recurse -Filter *.ps1 | ForEach-Object {
  $e = $null
  [void][System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$null, [ref]$e)
  if ($e) { "FAIL $($_.FullName): $e" } else { "OK $($_.Name)" }
}

# PSScriptAnalyzer (Warning+Error; package settings exclude BOM noise)
Get-ChildItem -Recurse -Filter *.ps1 | ForEach-Object {
  Invoke-ScriptAnalyzer -Path $_.FullName -Settings ./PSScriptAnalyzerSettings.psd1 -Severity Warning,Error
}
```

## B. Pester + GUI (cross-platform)

```powershell
pwsh -NoProfile -File tests/Run-Tests.ps1
node gui/test-gui.mjs
```

Covers: config parse/validate, exclude generation, paused handling, status.json shape, Abort JSON, fail-closed invalid config, GUI export/RMM/schedule helpers. Windows task/MSI paths are **not** executed here.

## C. Windows VM verification (required for full verification)

> Do not mark Windows steps verified unless you ran them on a real Windows 10/11 endpoint.

### C0. Automated suite (preferred)

Elevated on the VM (reports under `C:\wp-test\results` by default):

```powershell
cd C:\path\to\winget-patching
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\windows\Invoke-WindowsTests.ps1
```

Scenarios: clean install, verify (`\WAU\` task path, schedule from config, StartWhenAvailable, logon, config/mods/status), idempotent repair, config exclude deploy, disable/enable, real winget update + exclude (`Git.Git` / `WinSCP.WinSCP` — not on the removal list), uninstall, reinstall, third-party app delete → reinstall old → WAU update (`i-app-delete-reinstall-update`), KeePass Classic series map (`k-keepass-classic-major-lock`), removal list uninstall + no WAU reinstall (`l-app-removal-list`: Firefox, Acrobat, NPP, 7-Zip; unlisted control untouched), removal notify (`m-removal-notify`), bootstrap zip install.

### C1. Install (manual)

1. Copy `winget-patching/` to the VM (e.g. `C:\Temp\winget-patching`).
2. Elevated PowerShell:

```powershell
cd C:\Temp\winget-patching
.\scripts\Install-WingetPatching.ps1
echo $LASTEXITCODE
```

3. Expect exit `0`.

### C2. Verify scheduled tasks

WAU 2.12 registers under **TaskPath `\WAU\`** (full name `\WAU\Winget-AutoUpdate`).

```powershell
Get-ScheduledTask -TaskPath '\WAU\' -TaskName 'Winget-AutoUpdate','Winget-AutoUpdate-UserContext' |
  Format-List TaskName,TaskPath,State
(Get-ScheduledTask -TaskPath '\WAU\' -TaskName 'Winget-AutoUpdate').Triggers
(Get-ScheduledTask -TaskPath '\WAU\' -TaskName 'Winget-AutoUpdate').Settings.StartWhenAvailable
```

Check: calendar trigger matches `config.schedule` (default weekly **Sunday** ~11:00 **local**), random delay up to 2h, StartWhenAvailable True, logon trigger present when `atLogon` is true.

### C3. Config + exclude list

```powershell
Get-Content C:\ProgramData\Winget-Patching\config.json
Get-Content 'C:\Program Files\Winget-AutoUpdate\excluded_apps.txt'
```

Edit package `config.json` → add an `excludedApps` ID → run `Deploy-WingetPatchingConfig.ps1` → confirm exclude file lists it.

### C4. Pause via config

Set `"paused": true`, deploy config, then:

```powershell
Start-ScheduledTask -TaskName 'Winget-AutoUpdate'
# Inspect WAU log under Program Files\Winget-AutoUpdate\logs
Get-Content C:\ProgramData\Winget-Patching\status.json
```

Expect mods Abort / no upgrades; status shows paused.

### C5. Pause via tasks

```powershell
.\scripts\Disable-WingetPatchingTasks.ps1
(Get-ScheduledTask -TaskName 'Winget-AutoUpdate').State  # Disabled
.\scripts\Enable-WingetPatchingTasks.ps1
```

### C6. Logs / status / exit codes

- `C:\ProgramData\Winget-Patching\logs\install.log`
- `C:\ProgramData\Winget-Patching\status.json` fields: `RunResult`, `ConfigVersion`, `Paused`, `ExcludedAppsCount`
- Install/deploy scripts exit `0` on success; deploy exits `2` on invalid config

### C7. USERCONTEXT (manual)

With a logged-on user, after a non-paused SYSTEM run, confirm UserContext task was started (WAU log: “Starting WAU in User context”). Prefer single-user machines when validating USERCONTEXT.

## Verified vs unverified reporting

When finishing a change or handoff, explicitly list:

- **Verified:** parser, PSScriptAnalyzer, Pester, GUI `test-gui.mjs` on Linux (or Windows).
- **Unverified:** anything in section C not executed on Windows.
