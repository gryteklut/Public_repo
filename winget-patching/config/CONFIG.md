# `config.json` schema

Operators edit **only** this file. `excluded_apps.txt` is generated automatically.

| Field | Type | Required | Notes |
|-------|------|----------|-------|
| `schemaVersion` | int | yes | Currently `1` |
| `configVersion` | int | yes | Bump when you change policy (for status/tracking) |
| `ring` | string | no | e.g. `pilot`, `alle`, `stage`, `prod` |
| `paused` | bool | yes | `true` = skip all upgrades |
| `mode` | string | no | `blocklist` (default) or `allowlist` (mirrors `updateMode`; WAU still uses the blocklist file) |
| `updateMode` | string | no | `all` (default) or `selected`. GUI field; `selected` requires `includedApps` |
| `includedApps` | string[] | no | Winget IDs to update when `updateMode` is `selected` (default `[]`) |
| `configUrl` | string | no | Optional remote URL for this config (informational / GUI export). Device sync uses `ProgramData\Winget-Patching\sync.json` |
| `excludedApps` | string[] | yes | Winget package IDs to skip (may be `[]`). On agent/lab VMs exclude tooling WAU must not rewrite (e.g. `Git.Git`) — silent Git for Windows upgrades can leave a broken install (registry present, Git Bash missing) until repaired. |
| `pinnedApps` | object[] | no | `{ "id": "Vendor.App", "version": "1.2.3" }` — written as WAU `mods/<id>-arguments.txt` with `--version` |
| `lockMajorVersion` | bool | no | When `true`, lock **every** installed winget package to its currently installed major (`N.*`) |
| `majorLockedApps` | (string\|object)[] | no | Per-app major locks. String = package id (lock to installed major). Object = `{ "id": "Vendor.App", "maxMajor": 1 }`. |
| `seriesMaps` | object[] | no | Remap miscorrelated series. Example: KeePass 1.x must use `DominikReichl.KeePass.Classic`; `{ "fromId": "DominikReichl.KeePass", "toId": "DominikReichl.KeePass.Classic", "whenMajor": 1, "displayNameMatch": "KeePass" }` excludes the 2.x id and writes a WAU `-preinstall.ps1` skip mod. |
| `removeApps` | (string\|object)[] | no | Winget ids to uninstall via `Remove-WingetPatchingApps.ps1` and to keep excluded from WAU. Detailed entries live in `config/removal_list.json`. Per-app toast overrides: `notify`, `notifyTitle`, `notifyMessage` / `notificationMessage` (alias), `notifyAfter` — English; title defaults to `{AppName}`, body to `Being removed from your computer`. |
| `schedule` | object | no | Applied on install to `\WAU\Winget-AutoUpdate`. Fields: `frequency` (`weekly` / `biweekly` / `monthly`), `weekday` (string or string[] of Sunday–Saturday), `monthlyWeek` (`First`–`Fourth` / `Last`, used when monthly), `localTime` (`HH:MM:SS`), `randomDelayMax`, `atLogon`. Default: weekly Sunday 11:00 + logon + ≤2h delay. Old single-string `weekday` still accepted. |
| `notificationLevel` | string | no | WAU installed with `Full` |
| `removalNotify` | object | no | Toast to interactive user when `Remove-WingetPatchingApps.ps1` runs. Defaults (English): title `{AppName}`, body `Being removed from your computer` / `Removed from your computer`. Fields: `enabled`, `title`, `messageBefore`, `messageAfter`, `notifyAfter`. Aliases `notifyTitle` / `notifyMessage` accepted. Per-app overrides in `removal_list.json`: `notify`, `notifyTitle`, `notifyMessage`, `notifyMessageAfter`, `notifyAfter`. No session → no toast; never fails uninstall. Uses WAU `Winget-AutoUpdate-Notify` first. |

## Major-version lock

Goal: a `1.x` install must only move within `1.x`, never to `2.x` (and similarly for other majors).

On each config prep / WAU pre-mod run the package:

1. Applies a gating winget pin: `winget pin add --id <id> --version <major>.*` (winget rejects combining `--version` with `--blocking`; WAU upgrades by explicit `--id`, so pins alone are not enough).
2. When the winget catalog’s latest major is **greater** than the locked major, also adds the id to `excluded_apps.txt` for that run so WAU cannot `upgrade`/`install` across series.
3. **`seriesMaps`**: when an installed major lives under another winget id (KeePass 1.x ARP often correlates to `DominikReichl.KeePass`), map that series to the canonical id (`DominikReichl.KeePass.Classic`), exclude the wrong id, write a WAU `-preinstall.ps1` skip mod, and register upgrades under the canonical id.

Use `DominikReichl.KeePass.Classic` for intentional KeePass **1.x** updates; `DominikReichl.KeePass` is the **2.x** package id.

## Pause

Set `"paused": true` and redeploy this file via `Deploy-WingetPatchingConfig.ps1` (using your endpoint management / RMM tool, GPO, or elevated script), **and/or** run `Disable-WingetPatchingTasks.ps1`.
