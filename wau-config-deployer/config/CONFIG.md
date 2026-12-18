# WAU Config Deployer config

Edit `config/config.json` for WAU policy and `config/removal_list.json` for uninstalls. There is no GUI in this package; edit the JSON by hand.

Operator refresh paths (prefer package-root `Deploy-*.ps1`):

| Change | Run |
|--------|-----|
| Core with settings (lists / pins / schedule / pause) | `Deploy-Core.ps1` or `scripts/Apply-WauConfigDeployer.ps1 -Layer Core` |
| Toast Mod (summary toasts / SuccessOnly / toast icons) | `Deploy-ToastMod.ps1` or `Apply -Layer ToastMod` |
| Simplistic (cleaner Toast Mod copy; default on WAU + notifications) | Included in `Deploy-All` / Bootstrap / `Deploy-CoreAndToastMod`; refresh with `Deploy-Simplistic.ps1` or `Apply -Layer Simplistic` (requires Toast Mod) |
| Uninstall addon list or `removalSchedule` | `Deploy-UninstallAddon.ps1` (Apply UninstallAddon + `Register-RemovalTask.ps1`) |
| Everything (Core → Toast Mod → Simplistic → Uninstall addon register) | `Deploy-All.ps1` (Bootstrap uses this) |
| Core with settings + Toast Mod + Simplistic (**no** Uninstall addon) | `Deploy-CoreAndToastMod.ps1` |
| Toast Mod only (classic summary; **no** Simplistic) | `Deploy-ToastMod.ps1` |

`notificationLevel` (sample **`SuccessOnly`**) is applied only by **Toast Mod**. That is the default operator toast policy: success-only stock WAU toasts (not Full failure/partial noise, not None). Core with settings alone leaves MSI `NOTIFICATIONLEVEL=Full` until Toast Mod is applied.

`simplisticShowVersions` (sample **`false`**) is read only when **Simplistic** is applied. It writes `ProgramData\WauConfigDeployer\presentation.json`. `Deploy-All` / Bootstrap / `Deploy-CoreAndToastMod` apply Simplistic after Toast Mod by default. `Deploy-ToastMod` alone keeps classic Toast Mod copy + sample SuccessOnly. Simplistic uses a static ToastGeneric `<progress>` element (`Updating N / M apps`); WAU `Winget-AutoUpdate-Notify` cannot live-update via `UpdateAsync`. Simplistic sets `WAU_NotificationLevel=None` so stock per-app success cards are muted. Empty Simplistic body text is coerced before toast helpers (Mandatory Message rejects `''`).

Exclusions live only in `excludedApps` (plus `seriesMaps.fromId`). Apply generates `C:\Program Files\Winget-AutoUpdate\excluded_apps.txt` from that JSON. Do not keep or edit a package copy of `excluded_apps.txt` or `included_apps.txt`.

`removal_list.json` is the only uninstall list. `config.json` has no `removeApps` field. A leftover `removeApps` key in an older `config.json` is ignored.

The apply script generates stock WAU files:

| Config field | Stock WAU file / setting |
|---------------|--------------------------|
| `excludedApps` + `seriesMaps.fromId` | `excluded_apps.txt` (one ID per line). A custom file **replaces** WAU `default_excluded_apps.txt`; it does not merge. Removal-list IDs are not copied in just because they are uninstalled. |
| `updateMode`: `all` | blacklist mode (`USEWHITELIST=0`) |
| `updateMode`: `selected` + `includedApps` | `included_apps.txt` (one ID per line) + `USEWHITELIST=1` |
| `pinnedApps` `{id, version}` | `mods/<id>-arguments.txt` with `--version` |
| `schedule.frequency` | MSI `UPDATESINTERVAL` Daily / BiDaily / Weekly / BiWeekly / Monthly / Never |
| `schedule.localTime` | MSI `UPDATESATTIME`. Sample: weekly Sunday `11:30:00`. On weekly / biweekly / monthly, Apply retargets the existing WAU trigger to this time without reinstalling the MSI. |
| `schedule.randomDelayMax` | MSI `UPDATESATTIMEDELAY` (`HH:MM:SS`). When Apply retargets the WAU task, RandomDelay is written as ISO-8601 (`PT2H`) |
| `schedule.atLogon` | MSI `UPDATESATLOGON` and registry `WAU_UpdatesAtLogon`. Sample: `true` (`UPDATESATLOGON=1`). Weekly stays on the chosen weekday and does not roll to Monday. If Sunday 11:30 was missed, the next boot (`StartWhenAvailable`) or next logon is the catch-up. On weekly / biweekly / monthly, Apply adds the WAU logon trigger and writes the registry value. |
| `schedule.weekday` | After install, Apply retargets the existing WAU task trigger (stock Weekly default is Tuesday) |
| `paused`: `true` | Disables `\WAU\Winget-AutoUpdate` tasks (does not wrap WAU) |
| (install default) | MSI `DISABLEWAUAUTOUPDATE=0` — WAU self-update ON. Core Apply also sets registry `WAU_DisableAutoUpdate=0`. The removal scheduled task re-syncs weekday and logon settings from `config.json` on each run. WAU Config Deployer files under `ProgramData\WauConfigDeployer` are unaffected. |
| `notificationLevel` | Toast Mod only: registry `WAU_NotificationLevel` plus summary-toast mods. Sample **`SuccessOnly`** (default operator path). Core-only MSI uses `NOTIFICATIONLEVEL=Full`. |
| `simplisticShowVersions` | Simplistic only: when `true`, summary toast bodies use per-app version lines (`Updating WinRAR from … to …`). Sample **`false`** (newline name list). |
| `removal_list.json` + `removalSchedule` | Uninstall addon: separate task `\WauConfigDeployer\Remove-UnwantedApps`. `frequency` / `localTime` set the calendar trigger. `atLogon`: `true` also starts the task at logon. Sample: weekly Sunday 11:00 plus logon. Weekly does not roll to Monday; logon is the catch-up if Sunday was missed. Run `Deploy-UninstallAddon.ps1` (or Apply UninstallAddon + `Register-RemovalTask.ps1`) to rebuild the task. |

## Sample schedules (configVersion 31)

```json
"schedule": {
  "frequency": "weekly",
  "weekday": ["Sunday"],
  "localTime": "11:30:00",
  "randomDelayMax": "02:00:00",
  "atLogon": true
},
"removalSchedule": {
  "frequency": "weekly",
  "weekday": ["Sunday"],
  "localTime": "11:00:00",
  "atLogon": true
}
```

Times are device local. Keep both `atLogon` values `true`. Weekly Sunday does not move to Monday; a missed Sunday run catches up at the next boot or logon. After changing `schedule.localTime` or `schedule.atLogon` on a weekly install, run Core Apply / `Deploy-Core`. After changing `removalSchedule`, run `Deploy-UninstallAddon`.

`schedule` and `removalSchedule` share the same `frequency` synonyms (`day`/`daily`, `fortnightly`/`biweekly`, `month`/`monthly`, and so on). In this package, `monthly` means **every 4 weeks** (`WeeksInterval` 4), not a calendar month. For `removalSchedule.weekday`, only the **first** array entry sets the removal task day.

## Sample `excludedApps` (configVersion 31)

Stock WAU loads only one exclude source. When `excluded_apps.txt` exists, WAU ignores `config\default_excluded_apps.txt`. The sample therefore copies the WAU 2.12.0 defaults, keeps upstream wildcards, and applies WAU Config Deployer policy:

```json
"excludedApps": [
  "Google.Chrome*",
  "Microsoft.Edge*",
  "Microsoft.Office",
  "Microsoft.OneDrive",
  "Microsoft.RemoteDesktopClient",
  "Microsoft.WindowsApp",
  "Microsoft.WindowsAppRuntime*",
  "Microsoft.VCRedist*",
  "Microsoft.Teams*",
  "KnifMelti.WAU-Settings-GUI",
  "Git.Git",
  "Microsoft.Windows.Terminal",
  "TeamViewer.TeamViewer",
  "TeamViewer.TeamViewer.Host"
]
```

Keep `TeamViewer.TeamViewer` and `TeamViewer.TeamViewer.Host` excluded so WAU does not auto-update TeamViewer. Omit the WAU default wildcard `TeamViewer.TeamViewer*`. Omit `Romanitho.Winget-AutoUpdate` so winget can upgrade WAU; WAU self-update remains ON separately. Omit `Mozilla.Firefox*`, `Brave.Brave*`, and `Opera.Opera*` so those browsers stay updatable. Keep `KnifMelti.WAU-Settings-GUI`. Keep `Git.Git`. Add `Microsoft.Windows.Terminal`. Add Windows App as `Microsoft.WindowsApp` (winget-pkgs PackageName `Windows App`; this is not the same ID as the older `Microsoft.RemoteDesktopClient`). Add `Microsoft.WindowsAppRuntime*` and `Microsoft.VCRedist*` so WAU does not try to update Windows App Runtime or VC++ redistributables; winget upgrades for those packages fail, and Windows Update covers them. They are not removal-list entries. `seriesMaps` still appends `DominikReichl.KeePass`.

Do not add Acrobat, Express Photos, Notepad++, 7-Zip, or WinRAR to `excludedApps` just because they are on `removal_list.json`.

## Series maps

Stock WAU has no dedicated major-lock engine. This package maps series policy onto WAU files:

- `seriesMaps` excludes `fromId` (sample: keep KeePass 1.x from jumping to the 2.x id `DominikReichl.KeePass`).
- To freeze a series, pin an exact version in `pinnedApps` or add the ID to `excludedApps`.
- Re-run Apply after policy changes. WAU itself is left unmodified.

## Uninstall list (`removal_list.json`)

Maintain uninstalls only in `config/removal_list.json`. Add or remove an app there, then run `Deploy-UninstallAddon`. The removal task reads `removal_list.json` and does not read a `removeApps` list from `config.json`. Uninstall-list membership does not write an ID to `excluded_apps.txt`.

Firefox (`Mozilla.Firefox`, including Store/MSIX and ESR) is not on the removal list because silent uninstall is unreliable (often opens Firefox / fails).

The removal task searches `winget list` by display name (same idea as `winget list | Select-String`) and uninstalls **every** matching ID, not only the first hit. Store/MSIX Acrobat Reader on a typical PC shows an ID like `MSIX\AdobeAcrobatReaderCoreApp_24.005.20320.0_x64__33qsgwvbcw8mw`. Matching is case-insensitive. After winget, remaining Appx packages are removed for all users.

WinRAR is `RARLab.WinRAR` with `displayNameMatch` / `wingetNameQuery` `WinRAR`.

Win32 Acrobat Reader is `Adobe.Acrobat.Reader.64-bit`. Store/MSIX Reader shows as `MSIX\AdobeAcrobatReaderCoreApp_…` (winget may truncate the id). The sample list uses Store product id `XPDP273C0XHQH2`, Appx name `AdobeAcrobatReaderCoreApp`, and `wingetNameQuery` `AdobeAcrobatReaderCoreAp` so both full and truncated MSIX ids match. If Acrobat Pro or Standard is present (`Adobe.Acrobat.Pro`, `Adobe.Acrobat.Standard`, or an ARP name that says Pro or Standard), the task skips Reader removal and logs `licensed Acrobat present; skipped Reader removal`. Adobe Express Photos is `Adobe.ExpressPhotos` with Appx name `AdobeSystemsIncorporated.AdobePhotoshopExpress`. `Microsoft.AppInstaller` is not on the uninstall list.

The SYSTEM scheduled task resolves `winget.exe` from the machine App Installer package under `Program Files\WindowsApps\Microsoft.DesktopAppInstaller_*`, because the per-user WindowsApps alias is not on SYSTEM's PATH. The resolved file must stay under that folder and have a valid Authenticode signature from `O=Microsoft Corporation`. A candidate that fails either check is skipped. If none pass, that app's removal fails and the task continues. Presence before and after uninstall checks ARP (HKLM and loaded user hives), Appx, and remaining winget list matches (including MSIX and id-only rows). If the app is already gone, the task skips that entry with no toast.

## `removalNotify`

English toast defaults (classic / Toast Mod only): title `{AppName}`, body `Removed from your computer` after a successful uninstall, body `Could not be removed from your computer` when the product is still present. Removal outcome toasts are always text-only (`-NoIcon`: no check / ! / X glyphs / `appLogoOverride`). When the **Simplistic** layer is stamped in `layers.json`, removal also uses the same presentation as WAU update summaries: top `Software update`, static `<progress>` (app name, status `Removed` / `Failed`, override = those English bodies). Package ids that start with `Microsoft` or `Windows` (case-insensitive) are not notified. All other removal-list apps toast on success and on failure. The removal task does not send a pre-uninstall toast. Per-app overrides: `notify`, `notifyTitle`, `notifyAfter`, `notifyMessageAfter`, `notifyMessageFail`. Optional removal fields: `appxName`, `packageFamilyName`, `wingetNameQuery`. Classic Acrobat Reader (`Adobe.Acrobat.Reader.64-bit`), Store id `XPDP273C0XHQH2`, and MSIX Acrobat Reader share one toast per outcome. Sample `notificationLevel` is **`SuccessOnly`**; Toast Mod writes `WAU_NotificationLevel` and installs `_WAU-mods.ps1` / `_WAU-mods-postsys.ps1` so a watcher shows one summary toast when updates begin and one when the batch ends. The pre-mod re-asserts the configured level (default SuccessOnly) each WAU run. The Uninstall addon does not re-apply notification level or those mods.
