# Toast icons

Standalone overlay for stock Winget-AutoUpdate toast badges. Apply copies these PNG files over:

`C:\Program Files\Winget-AutoUpdate\icons\`

WAU scripts are not patched. Toast XML still loads `{InstallLocation}\icons\<MessageType>.png`.

| File | Look | Used by |
| --- | --- | --- |
| `success.png` | Green circle, white ring, white check | Removal success; summary finish when every app updated |
| `error.png` | Orange circle, white ring, white exclamation | Removal still present |
| `info.png` | Green circle, white ring, white dashed and solid sync arrow | Summary start (`N apps updating`) |
| `warning.png` | Same orange exclamation as `error.png` | Summary finish when any app failed |

The in-progress badge uses the same green as the success check. Finish-fail and removal failure use the orange exclamation. All three badges use the same white ring and stroke weight.

All files are 128×128 PNG with alpha. Pixels outside the circle are transparent.

A WAU self-update can restore the stock MSI icons. The next Apply, or the next `\WauConfigDeployer\Remove-UnwantedApps` run, copies these files again from `ProgramData\WauConfigDeployer\mods\toast-icons`.
