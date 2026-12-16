# Stock WAU + overlay

Thin add-on for [Winget-AutoUpdate (WAU)](https://github.com/Romanitho/Winget-AutoUpdate). Install the **official** WAU MSI, then drop our config files on top. WAU's update engine (`winget-upgrade.ps1` and related scripts) is left as upstream published it.

The thicker package in this repository (`winget-autoupdate-deploy/`) still exists. That package generates policy on every WAU run via `_WAU-mods.ps1`, major-lock helpers, and a combined install. This folder is the parallel **stock WAU + overlay** approach.

**Package version:** see `version.json` (first install uses official **WAU 2.12.0** MSI + SHA256; WAU self-update is ON).

## What this overlay does

1. Install stock WAU from the official MSI (or overlay onto an existing WAU install).
2. Write WAU-native files:
   - `excluded_apps.txt` / `included_apps.txt` (`excluded_apps.txt` is `excludedApps` plus `seriesMaps.fromId` only; uninstall-list IDs stay updatable until the removal task)
   - `mods/<AppID>-arguments.txt` for version pins (`--version`)
   - MSI properties for interval, time, logon, notifications, whitelist, and WAU self-update (`DISABLEWAUAUTOUPDATE=0`)
3. Optionally retarget the existing WAU scheduled-task **trigger** to the configured patch weekday(s). Stock WAU Weekly / BiWeekly / Monthly uses Tuesday; the task **action** stays WAU's own script.
4. Register a **separate** scheduled task `\WauOverlay\Remove-UnwantedApps` that runs `Remove-UnwantedApps.ps1` from `removal_list.json`. Removal is independent of WAU's update cycle. Sample `removalSchedule` is daily 11:00 plus logon (`atLogon`: true).

## What operators edit

Edit `config/config.json` and `config/removal_list.json` by hand (no GUI in this fork). See `config/CONFIG.md`.

Samples match the existing thicker package policy:

- Exclude `Git.Git` (silent Git upgrades can leave a broken install).
- Weekly Sunday 11:00 + logon + up to 2 hours random delay.
- Removal list: classic Firefox (`Mozilla.Firefox`), Store/MSIX Firefox (`9NZVDKPMR9RD` / Appx `Mozilla.Firefox` / winget `MSIX\Mozilla.Firefox_…`), Firefox ESR, Acrobat Reader, Notepad++, 7-Zip, WinRAR (`RARLab.WinRAR`), with toast schema (`removalNotify`). Those IDs are uninstalled by the separate removal task; they are not added to `excluded_apps.txt`.
- KeePass 2.x id excluded via `seriesMaps` so 1.x stays on `DominikReichl.KeePass.Classic`.

## Scripts

| Script | Purpose |
|--------|---------|
| `scripts/Install-StockWau.ps1` | Download official WAU MSI, install with documented properties, apply overlay, register removal task |
| `scripts/Apply-WauOverlay.ps1` | Write WAU list/mod files and optional weekday trigger; copy overlay to `ProgramData\WauOverlay` |
| `scripts/Register-RemovalTask.ps1` | Register or remove the independent uninstall task |
| `scripts/Remove-UnwantedApps.ps1` | Silent uninstall from `removal_list.json`; skip if already gone (ARP/winget/Appx); winget list name search (all matching IDs, including MSIX); Appx fallback; SYSTEM-safe winget path; English toast only after a successful removal |
| `scripts/Bootstrap-StockWauOverlay.ps1` | Upload-and-run RMM bootstrap: read `PackageZipUrl` from the top of the script, fetch/extract the package, install WAU, apply overlay, register removal |

## Deploy (upload and run)

Primary model: upload **this** bootstrap script to the RMM / endpoint tool and run it elevated (SYSTEM or Administrator). Do not host a second stub that downloads the bootstrap.

1. Copy `scripts/Bootstrap-StockWauOverlay.ps1` from the package.
2. Edit the operator settings at the top of that file:
   - `PackageZipUrl` — HTTPS zip URL, local zip path, or local package folder. Default is the public `main` archive (no thinner overlay zip is published yet). Until this change is on `main`, point it at this branch archive if you need the new bootstrap from GitHub: `https://github.com/gryteklut/Public_repo/archive/refs/heads/cursor/wau-overlay-bootstrap-upload-dfeb.zip`
   - `ExpectedSha256` — optional pin. When set, the zip hash is always checked.
   - `SkipHashCheck` — default `$true` because branch archives change. Set `$false` and fill `ExpectedSha256` to pin.
3. Upload the edited script and run it as SYSTEM / Administrator. Timeout ≥ 1800 s on first install (WAU MSI download). No extra arguments are required.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Bootstrap-StockWauOverlay.ps1
```

Command-line values override the top defaults when supplied (`-PackageZipUrl`, `-ExpectedSha256`, `-SkipHashCheck:$false`).

Optional secondary one-liner (only fetches **this same script**, then runs it). Change `PackageZipUrl` inside the downloaded file if the default archive is wrong:

```powershell
$u='https://raw.githubusercontent.com/gryteklut/Public_repo/main/winget-wau-overlay/scripts/Bootstrap-StockWauOverlay.ps1'; $f="$env:TEMP\Bootstrap-StockWauOverlay.ps1"; Invoke-WebRequest -Uri $u -OutFile $f -UseBasicParsing; powershell.exe -NoProfile -ExecutionPolicy Bypass -File $f
```

Until merge, fetch the same script from this branch instead of `main`:

```powershell
$u='https://raw.githubusercontent.com/gryteklut/Public_repo/cursor/wau-overlay-bootstrap-upload-dfeb/winget-wau-overlay/scripts/Bootstrap-StockWauOverlay.ps1'; $f="$env:TEMP\Bootstrap-StockWauOverlay.ps1"; Invoke-WebRequest -Uri $u -OutFile $f -UseBasicParsing; powershell.exe -NoProfile -ExecutionPolicy Bypass -File $f
```

If you use that branch one-liner, also set `PackageZipUrl` at the top of the downloaded script to the matching branch zip, or upload an edited copy.

Local package:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Install-StockWau.ps1 -PackageRoot .
```

Config-only refresh (WAU already installed):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\Apply-WauOverlay.ps1 -PackageRoot .
```

## Stock WAU vs thicker package

| | Stock WAU + this overlay | Thicker package |
|--|--------------------------|-----------------|
| Update engine | Official WAU MSI / scripts | Official WAU MSI, plus `_WAU-mods.ps1` on every run |
| Exclusions / allow list | Native `excluded_apps.txt` / `included_apps.txt` | Generated from `config.json` inside WAU mods |
| Pins | Native `mods\<id>-arguments.txt` `--version` | Same files, regenerated each run |
| Major lock / series maps | Exclude series IDs; pin or exclude by hand | Runtime major-lock + winget pins in mods |
| Pause | Disable WAU tasks | Mods `Abort` on next WAU run |
| Uninstall unwanted apps | Separate task + `Remove-UnwantedApps.ps1` | Combined with install / overlay helpers |
| GUI | Edit JSON by hand | Static HTML GUI |

## On-disk layout

| Path | Content |
|------|---------|
| `C:\Program Files\Winget-AutoUpdate\` | Stock WAU |
| `C:\Program Files\Winget-AutoUpdate\excluded_apps.txt` | Overlay blocklist |
| `C:\Program Files\Winget-AutoUpdate\included_apps.txt` | Overlay allow list (selected mode) |
| `C:\Program Files\Winget-AutoUpdate\mods\` | Pin argument files |
| `C:\ProgramData\WauOverlay\` | Overlay config, removal list, scripts, logs |
| `\WAU\Winget-AutoUpdate` | Stock WAU update task |
| `\WauOverlay\Remove-UnwantedApps` | Independent removal task |

## Tests

```powershell
pwsh -NoProfile -File tests/Run-Tests.ps1
```

Parser and PSScriptAnalyzer are the minimum checks. Pester covers config parse, list generation, pin mods, schedule mapping, removal-task logon intent, and skip-if-absent removal presence.

## Notes

- WAU self-update is enabled at install (`DISABLEWAUAUTOUPDATE=0`). `Apply-WauOverlay.ps1` also sets registry `WAU_DisableAutoUpdate=0` on machines that were previously installed with self-update off.
- After a WAU self-update, the MSI may restore WAU's default Tuesday task. Re-run `Apply-WauOverlay.ps1` if the weekday trigger or other overlay settings reset. Overlay pin files in `mods` and list files are kept by WAU on upgrade. The uninstall addon under `ProgramData\WauOverlay` is unaffected.
- Re-run `Apply-WauOverlay.ps1` after editing JSON.
- First removal run can be started with `Remove-UnwantedApps.ps1`; the scheduled task repeats it on `removalSchedule`. Re-run `Register-RemovalTask.ps1` after changing that schedule. `atLogon`: true registers both the calendar trigger and an at-logon trigger.
