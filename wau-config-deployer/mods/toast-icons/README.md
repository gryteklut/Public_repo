# Toast icons

Standalone overlay for stock Winget-AutoUpdate toast badges. The **notifications** layer (`Deploy-Notifications.ps1` / `Apply-WauConfigDeployer.ps1 -Layer Notifications`) copies these PNG files over:

`C:\Program Files\Winget-AutoUpdate\icons\`

WAU scripts are not patched. Toast XML still loads `{InstallLocation}\icons\<MessageType>.png`.

| File | Look | Used by |
| --- | --- | --- |
| `success.png` | Green filled circle, white check | Removal success; summary finish when every app updated |
| `error.png` | Orange filled circle, white exclamation | Removal still present |
| `info.png` | Cyan filled circle, white sync arrows | Summary start (`N apps updating`) |
| `warning.png` | Same orange exclamation as `error.png` | Summary finish when any app failed |

These badges come from the supplied 96×96 sources, scaled to 128×128. Finish-fail still looks up `warning.png`, so that file matches `error.png`.

All files are 128×128 PNG with alpha. Pixels outside the circle are transparent.

A WAU self-update can restore the stock MSI icons. Re-run `Deploy-Notifications.ps1` (or `Apply-WauConfigDeployer.ps1 -Layer Notifications`) to copy these files again from `ProgramData\WauConfigDeployer\mods\toast-icons`. The removal task does not restore icons.
