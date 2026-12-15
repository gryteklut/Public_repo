# `config.json` schema

Operators edit **only** this file. `excluded_apps.txt` is generated automatically.

| Field | Type | Required | Notes |
|-------|------|----------|-------|
| `schemaVersion` | int | yes | Currently `1` |
| `configVersion` | int | yes | Bump when you change policy (for status/tracking) |
| `ring` | string | no | e.g. `pilot`, `stage`, `prod` |
| `paused` | bool | yes | `true` = skip all upgrades |
| `mode` | string | no | `blocklist` (default) or `allowlist` (emergency only; agent uses blocklist file) |
| `excludedApps` | string[] | yes | Winget package IDs to skip (may be `[]`) |
| `pinnedApps` | object[] | no | `{ "id": "Vendor.App", "version": "1.2.3" }` — written as WAU `mods/<id>-arguments.txt` with `--version` |
| `schedule` | object | no | Documented intent; MSI install uses Sunday 11:00 + logon + ≤2h delay |
| `notificationLevel` | string | no | WAU installed with `Full` |

## Pause

Set `"paused": true` and redeploy this file via `Deploy-WingetPatchingConfig.ps1` (using your endpoint management / RMM tool, GPO, or elevated script), **and/or** run `Disable-WingetPatchingTasks.ps1`.
