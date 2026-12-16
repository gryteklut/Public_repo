# Overlay config

Edit `config/config.json` (and optionally `config/removal_list.json`). Then run `scripts/Apply-WauOverlay.ps1`. There is no GUI in this fork; edit the JSON by hand.

The apply script generates stock WAU files:

| Overlay field | Stock WAU file / setting |
|---------------|--------------------------|
| `excludedApps` + `seriesMaps.fromId` | `excluded_apps.txt` (one ID per line). Removal-list IDs are not excluded. |
| `updateMode`: `all` | blacklist mode (`USEWHITELIST=0`) |
| `updateMode`: `selected` + `includedApps` | `included_apps.txt` (one ID per line) + `USEWHITELIST=1` |
| `pinnedApps` `{id, version}` | `mods/<id>-arguments.txt` with `--version` |
| `schedule.frequency` | MSI `UPDATESINTERVAL` Daily / BiDaily / Weekly / BiWeekly / Monthly / Never |
| `schedule.localTime` | MSI `UPDATESATTIME` |
| `schedule.randomDelayMax` | MSI `UPDATESATTIMEDELAY` (`HH:MM:SS`). When overlay retargets the WAU task, RandomDelay is written as ISO-8601 (`PT2H`) |
| `schedule.atLogon` | MSI `UPDATESATLOGON` |
| `schedule.weekday` | After install, overlay retargets the existing WAU task trigger (stock Weekly default is Tuesday) |
| `paused`: `true` | Disables `\WAU\Winget-AutoUpdate` tasks (does not wrap WAU) |
| `removal_list.json` + `removalSchedule` | Separate task `\WauOverlay\Remove-UnwantedApps` |

## Major locks

Stock WAU has no dedicated major-lock engine. This overlay maps the existing fields as far as WAU files allow:

- `seriesMaps` excludes `fromId` (sample: keep KeePass 1.x from jumping to the 2.x id `DominikReichl.KeePass`).
- `majorLockedApps` is recorded in config. To freeze a series, pin an exact version in `pinnedApps` or add the ID to `excludedApps`.
- Re-apply overlay after policy changes. WAU itself is left unmodified.

## `removalNotify`

English toast defaults: title `{AppName}`, body `Being removed from your computer` / `Removed from your computer`. Per-app overrides: `notify`, `notifyTitle`, `notifyMessage` / `notificationMessage`, `notifyAfter`.
