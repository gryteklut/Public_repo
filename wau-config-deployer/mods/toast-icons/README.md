# Toast icons

Standalone overlay for stock Winget-AutoUpdate toast badges. Apply copies these PNG files over:

`C:\Program Files\Winget-AutoUpdate\icons\`

WAU scripts are not patched. Toast XML still loads `{InstallLocation}\icons\<MessageType>.png`.

| File | Look | Used by |
| --- | --- | --- |
| `success.png` | Green filled circle, white check | Removal success; summary finish when every app updated |
| `error.png` | Orange filled circle, white exclamation | Removal still present |
| `info.png` | Green filled circle, white lowercase i | Summary start (`N apps updating`) |
| `warning.png` | Same orange exclamation as `error.png` | Summary finish when any app failed |

The badges are solid filled circles with no white ring. Each white glyph is about two-thirds of the circle, with padding inside the fill. Finish-fail still looks up `warning.png`, so that file matches `error.png`. The red X is not used for fail toasts.

All files are 128×128 PNG with alpha. Pixels outside the circle are transparent.

A WAU self-update can restore the stock MSI icons. The next Apply, or the next `\WauConfigDeployer\Remove-UnwantedApps` run, copies these files again from `ProgramData\WauConfigDeployer\mods\toast-icons`.
