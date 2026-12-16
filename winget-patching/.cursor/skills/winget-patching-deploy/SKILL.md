---
name: winget-patching-deploy
description: Package, version, and deploy Winget Patching (WAU + local config) to Windows pilot devices via any endpoint management / RMM tool, GPO, or elevated script. Use when deploying, updating config, pausing, or rolling out rings for winget-patching/.
---

# Winget Patching — deploy

## Package location

Repo folder: `winget-patching/`  
Pin: `winget-patching/version.json` (WAU MSI URL + SHA256).

Public raw/config base (examples):

- `https://raw.githubusercontent.com/gryteklut/Public_repo/main/winget-patching/`
- Config dir: `https://raw.githubusercontent.com/gryteklut/Public_repo/main/winget-patching/config`

## Version a release

1. Bump `packageVersion` in `version.json` when scripts/config change.
2. When upgrading WAU, update `wau.version`, `msiUrl`, and recompute `msiSha256`.
3. Keep MSI property names aligned with [WAU README](https://github.com/Romanitho/Winget-AutoUpdate) (`USERCONTEXT`, `NOTIFICATIONLEVEL`, `DISABLEWAUAUTOUPDATE`, `UPDATESATLOGON`, `UPDATESINTERVAL`, `UPDATESATTIME`, `UPDATESATTIMEDELAY`).

## Deploy install/repair (pilot)

1. Ensure the **entire** `winget-patching` tree is available on the endpoint when the script runs (zip extract next to the entry script is fine).
2. Run via your endpoint management / RMM tool, GPO, or scheduled script:
   - Windows, SYSTEM, timeout ≥ 1800s for first install.
   - Entry: `scripts/Install-WingetPatching.ps1`
3. Confirm exit code **0** and presence of:
   - `C:\ProgramData\Winget-Patching\config.json`
   - `C:\ProgramData\Winget-Patching\status.json`
   - Tasks `\WAU\Winget-AutoUpdate` (+ `\WAU\Winget-AutoUpdate-UserContext`)

### Bootstrap zip (RMM-style)

```powershell
.\scripts\Bootstrap-WingetPatchingDeploy.ps1 `
  -PackageZipUrl 'https://github.com/gryteklut/Public_repo/archive/refs/heads/main.zip' `
  -SkipHashCheck
# Or pin: -ExpectedSha256 '<sha256 of the zip>'
```

## Update policy (config only)

1. Edit `config/config.json` only (`excludedApps`, `paused`, `majorLockedApps`, `seriesMaps`, `removeApps`, `schedule`, etc.).
2. Run `scripts/Deploy-WingetPatchingConfig.ps1` (shorter timeout OK).
3. Confirm `excluded_apps.txt` regenerated under WAU install dir (includes `removeApps` + major-lock/seriesMaps dynamic excludes).
4. Re-run install/repair when changing `schedule` so the `\WAU\Winget-AutoUpdate` calendar trigger is re-hardened.

## App removal list

1. Maintain `config/removal_list.json` (Firefox, Firefox ESR, Acrobat Reader, Notepad++, 7-Zip) and matching `removeApps` ids in `config.json`.
2. `Install-WingetPatching.ps1` copies the list and best-effort runs `Remove-WingetPatchingApps.ps1`.
3. Operators can re-run `scripts/Remove-WingetPatchingApps.ps1` alone; removed ids stay in `excluded_apps.txt` so WAU does not reinstall them.

## Pause / rollback

| Action | Script / change |
|--------|-----------------|
| Soft pause | `"paused": true` + Deploy-WingetPatchingConfig |
| Hard pause | `Disable-WingetPatchingTasks.ps1` |
| Resume | `paused: false` + Deploy; `Enable-WingetPatchingTasks.ps1` |
| Remove | `Uninstall-WingetPatching.ps1` (`-RemoveWau` optional) |

## Rings

Set `"ring": "pilot"` in config and target devices / sites manually in your management tool (no group mapping required). Expand targets for stage/prod; bump `configVersion` when changing policy.

## Notes

- Remote script runs are typically one-shot; calendar updates are local WAU tasks.
- Do not claim Windows success without running the test skill’s Windows checklist.
