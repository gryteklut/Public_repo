# Winget Patching

Automated third-party app updates using [Winget-AutoUpdate (WAU)](https://github.com/Romanitho/Winget-AutoUpdate) on Windows endpoints. Deploy with any endpoint management / RMM tool, GPO, or scheduled script that can run PowerShell as SYSTEM.

**Package version:** see `version.json` (pins **WAU 2.12.0**).

## What operators edit

Edit **only** `config/config.json` (see `config/CONFIG.md`), or use the static GUI:

- Open `gui/index.html` in a browser (no build step). Configure rings, export `config.json` / `removal_list.json` / RMM install script, then upload the files to your storage manually.

- `excludedApps`: winget package IDs to skip (empty = update everything, including browsers). Default includes `Git.Git` — silent Git for Windows upgrades can leave a broken install (registry present, Git Bash missing).
- `updateMode` / `includedApps`: `all` (default) or `selected` with an allow-intent list (WAU still applies the generated blocklist; keep exclusions for apps that must never upgrade).
- `paused`: `true` skips upgrades on the next WAU run.
- `pinnedApps`: optional `{ "id", "version" }` pins.
- `majorLockedApps` / `lockMajorVersion` / `seriesMaps`: keep upgrades within the installed major. KeePass 1.x maps to `DominikReichl.KeePass.Classic` (never the 2.x id `DominikReichl.KeePass`).
- `removeApps` + `config/removal_list.json`: uninstall and block reinstall (Firefox, Firefox ESR, Acrobat Reader, Notepad++, 7-Zip). `Install-WingetPatching.ps1` runs removal best-effort after policy deploy; operators can also run `scripts/Remove-WingetPatchingApps.ps1` alone (optional English user toast via `config.removalNotify`).
- `schedule`: `frequency` (`weekly` / `biweekly` / `monthly`), one or more `weekday` values, optional `monthlyWeek`, `localTime`, `randomDelayMax`, `atLogon`.
- `ring` / `configUrl`: ring label and optional remote URL (device sync settings live in `ProgramData\Winget-Patching\sync.json`).

`excluded_apps.txt` is **generated** on install/config deploy and at the start of each WAU run — do not hand-edit it.

### Config schema (short)

Backward compatible with existing `config.json`. New optional fields default safely:

| Field | Default | Notes |
|-------|---------|-------|
| `updateMode` | `all` | `selected` requires `includedApps` |
| `includedApps` | `[]` | Winget IDs for selected mode |
| `configUrl` | `""` | Informational; sync uses `sync.json` |
| `ring` | e.g. `pilot` | Already supported |
| `schedule.frequency` | `weekly` | Also `biweekly`, `monthly` |
| `schedule.weekday` | `["Sunday"]` | String or string[]; old single-string still accepted |

Older clients ignore unknown fields; `Shared/WingetPatching.Config.ps1` normalizes missing ones.

## Scripts

| Script | Purpose |
|--------|---------|
| `scripts/Install-WingetPatching.ps1` | Install/repair: download pinned WAU MSI (SHA256), install with MSI props, harden calendar task from `config.schedule`, deploy config + mods; optional `-ConfigUrl` registers sync task |
| `scripts/Deploy-WingetPatchingConfig.ps1` | Overwrite `config.json` only + regenerate exclude list |
| `scripts/Sync-WingetPatchingConfig.ps1` | Pull remote config/removal list from `sync.json`, verify optional SHA256, deploy only when changed |
| `scripts/Disable-WingetPatchingTasks.ps1` | Emergency pause: disable WAU scheduled tasks |
| `scripts/Enable-WingetPatchingTasks.ps1` | Re-enable WAU tasks after emergency pause |
| `scripts/Uninstall-WingetPatching.ps1` | Remove policy folder; optional `-RemoveWau` |
| `scripts/Bootstrap-WingetPatchingDeploy.ps1` | RMM-style: download/copy package zip, extract, run Install elevated |
| `scripts/Remove-WingetPatchingApps.ps1` | Uninstall apps from `removal_list.json` / `removeApps`; verify gone; exclude from WAU; optional English user toast via WAU Notify (`config.removalNotify`) |
| `gui/index.html` | Static config GUI (English UI) — export JSON + self-contained RMM scripts per ring |

### WAU MSI properties used (upstream README)

`USERCONTEXT=1`, `NOTIFICATIONLEVEL=Full`, `DISABLEWAUAUTOUPDATE=1`, `UPDATESATLOGON=1`, `UPDATESINTERVAL=Weekly`, `UPDATESATTIME=11:00:00`, `UPDATESATTIMEDELAY=02:00:00`.

After install, the script hardens the calendar trigger from `config.schedule` (frequency: weekly / biweekly / monthly; one or more weekdays; local time; random delay; optional logon) and **StartWhenAvailable**.

### On-disk layout (Windows)

| Path | Content |
|------|---------|
| `C:\ProgramData\Winget-Patching\config.json` | Policy |
| `C:\ProgramData\Winget-Patching\status.json` | Last run status |
| `C:\ProgramData\Winget-Patching\Shared\` | Config helpers for WAU mods |
| `C:\Program Files\Winget-AutoUpdate\excluded_apps.txt` | Generated blocklist |
| `C:\Program Files\Winget-AutoUpdate\mods\_WAU-mods.ps1` | Config prep + pause Abort |
| `C:\Program Files\Winget-AutoUpdate\mods\_WAU-mods-postsys.ps1` | Status write |

## Deployment (tool-agnostic)

Run these scripts as **SYSTEM** (or another elevated local admin context) on Windows 10/11 devices. Typical delivery options: your endpoint management / RMM tool’s script runner, a GPO startup script, an MDM Win32/app package, or a one-time scheduled task.

**One-liner install** (elevated; pulls this repo’s main archive and installs the package):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\Bootstrap-WingetPatchingDeploy.ps1 -PackageZipUrl 'https://github.com/gryteklut/Public_repo/archive/refs/heads/main.zip' -SkipHashCheck
```

Or from a machine that does not have the tree yet:

```powershell
$u='https://raw.githubusercontent.com/gryteklut/Public_repo/main/winget-patching/scripts/Bootstrap-WingetPatchingDeploy.ps1'; $f="$env:TEMP\Bootstrap-WingetPatchingDeploy.ps1"; Invoke-WebRequest -Uri $u -OutFile $f -UseBasicParsing; powershell.exe -NoProfile -ExecutionPolicy Bypass -File $f -PackageZipUrl 'https://github.com/gryteklut/Public_repo/archive/refs/heads/main.zip' -SkipHashCheck
```

1. **Stage the package** on the device so the entry script can resolve siblings (`Shared/`, `config/`, `mods/`, `version.json`).
   - Practical approach: zip this folder → extract next to the entry script, **or** copy the tree via your usual artifact/content distribution pattern.
   - Recommended: run `Install-WingetPatching.ps1` as the entry script with the parent package folder intact so `$PSScriptRoot\..` resolves Shared/config/mods/version.json.
   - GUI Storage view: set package zip URL and config base URL (for example `https://raw.githubusercontent.com/gryteklut/Public_repo/main/winget-patching/config` for raw config files) before exporting a self-contained RMM installer.

2. **Execution settings** (whatever tool you use):
   - OS: **Windows**
   - Context: elevated (**SYSTEM**)
   - Timeout: **≥ 1800** seconds for first install (MSI download + install)
   - Target: start with a few pilot devices / sites

3. **Install / repair:** run `Install-WingetPatching.ps1`  
   Exit **0** = success.

4. **Change policy / config pause:** edit `config/config.json` in the package → run `Deploy-WingetPatchingConfig.ps1`  
   - `"paused": true` → next WAU run aborts upgrades (mods `Action=Abort`).

5. **Emergency task pause:** run `Disable-WingetPatchingTasks.ps1`  
   **Resume tasks:** `Enable-WingetPatchingTasks.ps1` (and set `paused` false if you used config pause).

6. Management-tool script runs are typically **one-shot**. Calendar upgrades are the **local** WAU scheduled tasks, not recurring remote jobs. Re-run install/repair periodically for offline or newly enrolled devices.

## Pause cheat sheet

| Goal | Action |
|------|--------|
| Soft pause | `"paused": true` + `Deploy-WingetPatchingConfig.ps1` |
| Hard stop now | `Disable-WingetPatchingTasks.ps1` |
| Resume | `paused: false` redeploy + `Enable-WingetPatchingTasks.ps1` |

## Tests

```powershell
# Cross-platform config unit tests (Pester 5; needs pwsh)
pwsh -NoProfile -File tests/Run-Tests.ps1

# GUI smoke (Node)
node gui/test-gui.mjs

# Windows VM end-to-end suite (elevated Windows PowerShell 5.1+)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\windows\Invoke-WindowsTests.ps1 -ResultsDir C:\wp-test\results
```

Suite includes `i-app-delete-reinstall-update`, `k-keepass-classic-major-lock`, `l-app-removal-list`, and `m-removal-notify`.

See `.cursor/skills/winget-patching-test/SKILL.md` for the Windows checklist and automated runner details.

## Skills

- `.cursor/skills/winget-patching-deploy/SKILL.md`
- `.cursor/skills/winget-patching-test/SKILL.md`
