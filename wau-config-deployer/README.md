# WAU Config Deployer

Thin add-on for [Winget-AutoUpdate (WAU)](https://github.com/Romanitho/Winget-AutoUpdate). Install the **official** WAU MSI, then write WAU-native list and pin files. WAU's update engine (`winget-upgrade.ps1` and related scripts) is left as upstream published it. Optional layers add Toast Mod and Uninstall addon.

A thicker `winget-autoupdate-deploy/` package (policy generated on every WAU run via `_WAU-mods.ps1`, major-lock helpers, and a combined install) is maintained separately from **Public_repo**. This folder is the lean **WAU Config Deployer** package.

**Package version:** see `version.json` (first install uses official **WAU 2.12.0** MSI + SHA256; WAU self-update is ON).

## Layers and composition entrypoints

One Intune package for now. Logical layers (product order) behind composition scripts at the package root:

| # | Layer | Stamp (`layers.json`) | Responsibility |
|---|-------|------------------------|----------------|
| 1 | **Core with settings** | `core` | Stock WAU MSI + lists, pins, schedule, pause. No uninstall task. No Toast Mod. |
| 2 | **Toast Mod** | `toastMod` | Summary-toast mods (`_WAU-mods*.ps1`), `mods/toast-icons` overlay, `WAU_NotificationLevel` (sample **SuccessOnly**). Default copy: `N apps updating` / `N apps updated`. |
| 3 | **Simplistic** | `simplistic` | Progress toast: top `Software update`, mid app names, status `Updating`, override `Updating N / M apps`; finish `Updated X apps` (successes only). No glyphs. Default on Deploy-All / Bootstrap / Deploy-CoreAndToastMod. |
| 4 | **Uninstall addon** | `uninstallAddon` | `removal_list.json`, ProgramData removal scripts, `\WauConfigDeployer\Remove-UnwantedApps` task registration only. |

| Script | What it deploys |
|--------|-----------------|
| `Deploy-Core.ps1` | Core with settings only |
| `Deploy-ToastMod.ps1` | Toast Mod only (requires WAU already installed) |
| `Deploy-Simplistic.ps1` | Simplistic presentation only (requires Toast Mod; layer refresh — already in Deploy-All / Deploy-CoreAndToastMod) |
| `Deploy-UninstallAddon.ps1` | Uninstall addon only (registers the task; does not run removal immediately) |
| `Deploy-All.ps1` | Core with settings → Toast Mod → Simplistic → Uninstall addon (Bootstrap uses this) |
| `Deploy-CoreAndToastMod.ps1` | Core with settings + Toast Mod + Simplistic (**never** registers or runs Uninstall addon) |

Re-running one layer refreshes only that layer. That avoids the Apply side effect where a Core / Toast Mod refresh re-registered removal and uninstalled apps.

Layer presence is stamped in `ProgramData\WauConfigDeployer\layers.json`.

## What this package does

1. **Core with settings:** Install stock WAU from the official MSI (or apply onto an existing WAU install). Write `excluded_apps.txt` / `included_apps.txt` (`excludedApps` plus `seriesMaps.fromId` only), pin mods, MSI properties for interval/time/logon/whitelist/self-update, and optional weekday trigger retarget. Stock WAU Weekly default is Tuesday; the task action stays WAU's own script.
2. **Toast Mod (optional):** Install `_WAU-mods.ps1` / `_WAU-mods-postsys.ps1`, copy toast icons onto WAU `icons\`, set `WAU_NotificationLevel` from `notificationLevel` (sample **`SuccessOnly`** — not Full, not None — to limit helpdesk noise from per-app failure/partial toasts).
3. **Simplistic (on Toast Mod):** MS-style static `<progress>` summary toasts (`Updating N / M apps` / `Updated N / M apps`) plus a newline name list. Optional per-app version lines when `simplisticShowVersions` is true. No check / ! / X status glyphs. WAU notif.xml cannot live-update via UpdateAsync; mid-run re-fires a new toast. Default after Toast Mod in `Deploy-All` / Bootstrap / `Deploy-CoreAndToastMod`; refresh alone with `Deploy-Simplistic.ps1`. `Deploy-ToastMod` alone stays Toast Mod only (classic summary copy + SuccessOnly).
4. **Uninstall addon (optional):** Register `\WauConfigDeployer\Remove-UnwantedApps` from `removal_list.json`. Sample `removalSchedule` is weekly Sunday 11:00 plus logon. Independent of WAU's update cycle.

## What operators edit

Edit `config/config.json` for WAU policy and `config/removal_list.json` for uninstalls (no GUI in this package). `removal_list.json` is the only uninstall list. Exclusions live only in `excludedApps` (plus `seriesMaps.fromId`). Apply generates the WAU install-dir `excluded_apps.txt` from that JSON. See `config/CONFIG.md`.

Sample policy:

- Apply writes `excluded_apps.txt`, and that custom file **replaces** WAU’s `config\default_excluded_apps.txt`. The sample therefore copies the WAU 2.12.0 defaults (wildcards kept), then applies the package exceptions.
- `excludedApps`: `Google.Chrome*`, `Microsoft.Edge*`, `Microsoft.Office`, `Microsoft.OneDrive`, `Microsoft.RemoteDesktopClient`, `Microsoft.WindowsApp`, `Microsoft.WindowsAppRuntime*`, `Microsoft.VCRedist*`, `Microsoft.Teams*`, `KnifMelti.WAU-Settings-GUI`, `Git.Git`, `Microsoft.Windows.Terminal`, `TeamViewer.TeamViewer`, `TeamViewer.TeamViewer.Host`.
- `Microsoft.RemoteDesktopClient` is the older Remote Desktop MSI client from the WAU default list. Windows App (the current AVD / Windows 365 / remote PC client) is `Microsoft.WindowsApp`.
- `Microsoft.WindowsAppRuntime*` and `Microsoft.VCRedist*` stay on the WAU exclude list only. Winget updates for those runtimes fail; Windows Update covers them. They are not uninstall-list entries.
- Omitted so WAU can update them: `Romanitho.Winget-AutoUpdate`, `Mozilla.Firefox*`, `Brave.Brave*`, and `Opera.Opera*`. Firefox, Brave, and Opera stay updatable. TeamViewer stays excluded with the exact IDs `TeamViewer.TeamViewer` and `TeamViewer.TeamViewer.Host` (not the WAU default wildcard `TeamViewer.TeamViewer*`).
- Keep `Git.Git` excluded (silent Git upgrades can leave a broken install). KeePass 2.x is excluded via `seriesMaps` (`DominikReichl.KeePass`) so 1.x stays on `DominikReichl.KeePass.Classic`.
- WAU updates: weekly Sunday 11:30 + logon (`schedule.atLogon`: true / `UPDATESATLOGON=1`) + up to 2 hours random delay.
- Removal: weekly Sunday 11:00 + logon (`removalSchedule.atLogon`: true).
- Weekly does not roll to Monday. If the Sunday start was missed, catch-up is the next boot (`StartWhenAvailable`) or the next logon.
- Removal list: Acrobat Reader (`Adobe.Acrobat.Reader.64-bit`), Store/MSIX Acrobat Reader (`XPDP273C0XHQH2` / Appx `AdobeAcrobatReaderCoreApp` / winget `MSIX\AdobeAcrobatReaderCoreApp_…`), Adobe Express Photos (`Adobe.ExpressPhotos`), Notepad++, 7-Zip (`7zip.7zip`), WinRAR (`RARLab.WinRAR`), with toast schema (`removalNotify`). Uninstall-list membership does **not** add an ID to `excluded_apps.txt`. Acrobat, Express Photos, Notepad++, 7-Zip, and WinRAR stay updatable until the removal task uninstalls them. Microsoft.AppInstaller stays off the uninstall list.
- Firefox (`Mozilla.Firefox`, including Store/MSIX and ESR) is not on the removal list because silent uninstall is unreliable (often opens Firefox / fails).
- Acrobat removal targets free Reader only. If Acrobat Pro or Standard is present, the removal task skips Adobe Reader and logs that skip.

## Scripts

| Script | Purpose |
|--------|---------|
| `Deploy-*.ps1` (package root) | Composition entrypoints — prefer these |
| `scripts/Install-StockWau.ps1` | MSI only (official WAU), then thin winget failsafe (probe / repair App Installer; WAR 1.8 only if register needs it). Does not Apply or Register. `-ToastMod` only when a composition path also deploys Toast Mod |
| `scripts/Apply-WauConfigDeployer.ps1` | Layer apply (`-Layer Core`, `ToastMod`, `Simplistic`, and/or `UninstallAddon`; default Core). Does not register or run removal |
| `scripts/Register-RemovalTask.ps1` | Register or remove the Uninstall addon scheduled task |
| `scripts/Remove-UnwantedApps.ps1` | Silent uninstall from `removal_list.json` only; skip if already gone (ARP/winget/Appx); silent `winget uninstall --id`; winget list name search (all matching IDs, including MSIX); Appx fallback; SYSTEM-safe winget path; English success or failure toast except Microsoft* / Windows* ids. Does not re-apply Toast Mod |
| `scripts/Bootstrap-WauConfigDeployer.ps1` | RMM bootstrap: fetch/extract the package, then run `Deploy-All.ps1` |

## Toast Mod

Sample `notificationLevel` is **`SuccessOnly`**. That policy applies only when **Toast Mod** is deployed (`Deploy-ToastMod`, `Deploy-All`, or `Deploy-CoreAndToastMod`). It is the default operator path: stock WAU per-app toasts on success only, not Full (failures/partials) and not None (fully muted). Core with settings alone leaves stock WAU at `NOTIFICATIONLEVEL=Full` on the MSI until Toast Mod is applied.

Toast Mod installs `_WAU-mods.ps1` and `_WAU-mods-postsys.ps1` plus a hidden watcher that reads `updates.log`. Each update batch then shows one English Windows start toast (`N apps updating` plus names) and one finish toast (`N apps updated`, or `X of N apps updated` with Updated vs Failed names). The Uninstall addon still shows an English toast after a successful or failed uninstall. Both appear in the Windows notification center as **Application Update**.

**Simplistic (default on WAU + notifications paths):** part of `Deploy-All` / Bootstrap / `Deploy-CoreAndToastMod` (after Toast Mod). Layout: top `Software update`, mid app names, status `Updating`, progress `Updating N / M apps`; finish `Updated X apps` (successful count only — failures omitted). ASCII-only; no status glyph icons. Limit: WAU Notify only Show()s `notif.xml` (no UpdateAsync). Stock per-app toasts muted (`WAU_NotificationLevel=None`) so only the summary shows. Empty Simplistic body text is coerced so Mandatory Message never binds `''`. Removal outcome toasts are always text-only (no status glyph / `appLogoOverride`). When Simplistic is stamped in `layers.json`, removal also uses the same header / `<progress>` layout as update summaries (status `Removed` / `Failed`, override text stays `Removed from your computer` / `Could not be removed from your computer`). Without Simplistic, removal keeps the classic `{AppName}` title and English body, still with no glyph. `Deploy-ToastMod` alone stays SuccessOnly without Simplistic; refresh Simplistic with `Deploy-Simplistic.ps1`.

`Deploy-ToastMod` copies `mods/toast-icons` over the stock WAU `icons` folder. Success uses a green circle and a white check. Removal failure uses an orange circle and a white exclamation. The start toast uses `info.png`: a cyan circle and white sync arrows. Summary finish-fail still looks up `warning.png`; that file is the same orange exclamation as `error.png`. After a WAU self-update restores stock icons, re-run `Deploy-ToastMod`. Details: `mods/toast-icons/README.md`.

![Windows notification center with Application Update toasts: Adobe Express Photos removed, Autodesk Access and 7-Zip pending updates, and Notepad++ updated.](docs/wau-config-deployer-toasts.png)

*Notification center: Adobe Express Photos removed, Autodesk Access and 7-Zip pending updates, Notepad++ updated.*

## Deploy

Run elevated (SYSTEM or Administrator). Timeout ≥ 1800 s on first install (WAU MSI download). Prefer the package-root `Deploy-*.ps1` scripts.

Intune platform scripts run in 32-bit PowerShell unless **Run script in 64 bit PowerShell host** is enabled. `Bootstrap-WauConfigDeployer.ps1` and `Install-StockWau.ps1` re-launch themselves under 64-bit PowerShell via Sysnative when they detect a 32-bit host on a 64-bit OS.

After stock WAU MSI install (App Installer / winget prereqs), `Install-StockWau.ps1` runs a thin failsafe (`Shared/WauConfigDeployer.Winget.ps1`): probe `winget --version`; on failure re-register or reinstall App Installer; install Windows App Runtime 1.8 quietly only if AppX registration fails for a missing dependency. Bootstrap → `Deploy-All` hits this before Apply / Register continue.

`PackageZipUrl` is the clear operator setting at the top of `scripts/Bootstrap-WauConfigDeployer.ps1`. It is the package zip path or URL. Leave it at the default, or edit it before a local or uploaded run. No `-PackageZipUrl` argument is required when that default is what you want.

- Default: pinned GitHub **release** asset `wau-config-deployer-v<packageVersion>/wau-config-deployer.zip` (not floating `main.zip`).
- `ExpectedSha256` — default is the SHA256 of that release zip; always checked when set.
- `SkipHashCheck` — default `$false` (production). Set `$true` only for local unsigned zips.
- Rebuild and re-pin after each package bump: `pwsh -File scripts/New-WauConfigDeployerReleaseZip.ps1`, publish the zip as a release asset, then update the three Bootstrap defaults.
- Also accepts a local zip path or a local package folder (hash still required unless `SkipHashCheck` is true).
- Work folders are `ProgramData\WauConfigDeployer-Bootstrap\<guid>` and `ProgramData\WauConfigDeployer\staging\<guid>`. Both are reset to SYSTEM/Administrators-only write access on each run. User-task toast scripts stage under `ProgramData\WauConfigDeployer\toast-staging\` (not `%TEMP%`).

**Remote one-liner.** Downloads only `Bootstrap-WauConfigDeployer.ps1` from `Public_repo` `main`, then runs `Deploy-All` from the **pinned release zip** (Core → Toast Mod → Simplistic → Uninstall register). The one-liner does not pass `PackageZipUrl`; the script uses the top defaults (URL + SHA256).

```powershell
$f = Join-Path $env:TEMP 'Bootstrap-WauConfigDeployer.ps1'; Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/gryteklut/Public_repo/main/wau-config-deployer/scripts/Bootstrap-WauConfigDeployer.ps1' -OutFile $f -UseBasicParsing; powershell.exe -NoProfile -ExecutionPolicy Bypass -File $f
```

**Upload the bootstrap script.** Upload that same file alone. Edit `PackageZipUrl` at the top first when the package host is not the default archive, then run it as SYSTEM / Administrator. No extra arguments are required.

1. Copy `scripts/Bootstrap-WauConfigDeployer.ps1` from the package.
2. Edit `PackageZipUrl` (and hash settings if you pin) at the top of that file when needed.
3. Upload the script to the RMM / endpoint tool and run it.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Bootstrap-WauConfigDeployer.ps1
```

Command-line values override the top defaults when supplied (`-PackageZipUrl`, `-ExpectedSha256`, `-SkipHashCheck:$false`).

Local package (choose the composition you need):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Deploy-All.ps1 -PackageRoot .
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Deploy-CoreAndToastMod.ps1 -PackageRoot .
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Deploy-Core.ps1 -PackageRoot .
```

Layer refresh (WAU already installed):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Apply-WauConfigDeployer.ps1 -PackageRoot . -Layer Core
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Deploy-ToastMod.ps1 -PackageRoot .
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Deploy-Simplistic.ps1 -PackageRoot .
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Deploy-UninstallAddon.ps1 -PackageRoot .
```

## Stock WAU vs thicker package

| | Stock WAU + WAU Config Deployer | Thicker package |
|--|-------------------------------|-----------------|
| Update engine | Official WAU MSI / scripts, plus summary-toast mods | Official WAU MSI, plus `_WAU-mods.ps1` on every run |
| Exclusions / allow list | Native `excluded_apps.txt` / `included_apps.txt` | Generated from `config.json` inside WAU mods |
| Pins | Native `mods\<id>-arguments.txt` `--version` | Same files, regenerated each run |
| Major lock / series maps | Exclude series IDs; pin or exclude by hand | Runtime major-lock + winget pins in mods |
| Pause | Disable WAU tasks | Mods `Abort` on next WAU run |
| Uninstall unwanted apps | Separate task + `Remove-UnwantedApps.ps1` | Combined with install / package helpers |
| GUI | Edit JSON by hand | Static HTML GUI |

## On-disk layout

| Path | Content |
|------|---------|
| `C:\Program Files\Winget-AutoUpdate\` | Stock WAU |
| `C:\Program Files\Winget-AutoUpdate\excluded_apps.txt` | WAU Config Deployer blocklist |
| `C:\Program Files\Winget-AutoUpdate\included_apps.txt` | WAU Config Deployer allow list (selected mode) |
| `C:\Program Files\Winget-AutoUpdate\mods\` | Pin argument files |
| `C:\ProgramData\WauConfigDeployer\` | Package config, removal list, scripts, logs |
| `\WAU\Winget-AutoUpdate` | Stock WAU update task |
| `\WauConfigDeployer\Remove-UnwantedApps` | Independent removal task |

WAU Program Files path is unchanged.

## Migrate an existing fleet

Scripts in this package target a **fresh** install of WAU Config Deployer. They write `C:\ProgramData\WauConfigDeployer\` and register `\WauConfigDeployer\Remove-UnwantedApps`. They do not look for, copy, or delete previous live names.

Machines already deployed under an older name need a re-bootstrap or a one-time migrate. Cover every previous live name that still exists:

| Previous live name | Who has it |
|--------------------|------------|
| `C:\ProgramData\WauConfigDeploy\` and `\WauConfigDeploy\Remove-UnwantedApps` | Machines on current `main` after PR #38 (WAU Config Deploy) |
| `C:\ProgramData\WauOverlay\` and `\WauOverlay\Remove-UnwantedApps` | Production fleet on the overlay package |
| `C:\ProgramData\WauUninstallAddon\` and `\WauUninstallAddon\Remove-UnwantedApps` | Machines that ran the PR #38 test branch |

1. Unregister old removal tasks and leftover toast tasks:
   - `Unregister-ScheduledTask -TaskPath '\WauConfigDeploy\' -TaskName 'Remove-UnwantedApps' -Confirm:$false`
   - `Unregister-ScheduledTask -TaskPath '\WauOverlay\' -TaskName 'Remove-UnwantedApps' -Confirm:$false`
   - `Unregister-ScheduledTask -TaskPath '\WauUninstallAddon\' -TaskName 'Remove-UnwantedApps' -Confirm:$false`
   - Also unregister leftover toast tasks under `\WauConfigDeploy\`, `\WauOverlay\`, and `\WauUninstallAddon\` if present.
2. Re-run bootstrap (`Deploy-All`), or run `Deploy-Core.ps1` then `Deploy-ToastMod.ps1`, `Deploy-Simplistic.ps1`, and `Deploy-UninstallAddon.ps1` as needed.
3. Confirm `\WauConfigDeployer\Remove-UnwantedApps` and `C:\ProgramData\WauConfigDeployer\`. Optionally delete leftover `C:\ProgramData\WauConfigDeploy\`, `C:\ProgramData\WauOverlay\`, and `C:\ProgramData\WauUninstallAddon\`.

WAU itself (`C:\Program Files\Winget-AutoUpdate\` and `\WAU\`) stays. Reinstalling the WAU MSI is not required for the rename.

## Tests

```powershell
pwsh -NoProfile -File tests/Run-Tests.ps1
```

Parser and PSScriptAnalyzer are the minimum checks. Pester covers config parse, list generation, pin mods, schedule mapping, removal-task logon intent, and skip-if-absent removal presence.

## Notes

- WAU self-update is enabled at install (`DISABLEWAUAUTOUPDATE=0`). Core Apply also sets registry `WAU_DisableAutoUpdate=0` on machines that were previously installed with self-update off.
- After a WAU self-update, the MSI may restore WAU's default Tuesday task. Each run of the scheduled `Remove-UnwantedApps` task re-syncs the WAU weekday trigger and `WAU_UpdatesAtLogon` from `config.json`. Pin files in `mods` and list files are kept by WAU on upgrade. Re-run `Deploy-ToastMod` to restore toast icons after a WAU self-update. WAU Config Deployer files under `ProgramData\WauConfigDeployer` are unaffected.
- After editing JSON: Core with settings → `Apply -Layer Core` or `Deploy-Core`; Toast Mod → `Deploy-ToastMod`; Simplistic → `Deploy-Simplistic`; Uninstall addon → `Deploy-UninstallAddon`. Change uninstall apps in `removal_list.json` only; `config.json` has no `removeApps` list.
- Package version **0.1.38** (`version.json`); sample `configVersion` is **36** (`notificationLevel`: `SuccessOnly`; `simplisticShowVersions`: false). Deploy-All / Bootstrap / Deploy-CoreAndToastMod include Simplistic by default. Bootstrap pins release zip `wau-config-deployer-v0.1.38`. Thin winget App Installer failsafe after stock WAU MSI. Removal toasts are text-only (no icon).
- First removal run can be started with `Remove-UnwantedApps.ps1`; the scheduled task repeats it on `removalSchedule`. Re-run `Deploy-UninstallAddon` (or `Register-RemovalTask.ps1`) after changing that schedule. `atLogon`: true registers both the calendar trigger and an at-logon trigger. Weekly Sunday does not roll to Monday; logon is the catch-up if that Sunday run was missed.
