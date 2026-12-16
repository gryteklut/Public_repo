# Optional WAU mods (stock feature)

Stock Winget-AutoUpdate already reads files in its `mods` folder. Winget WAU uninstall addon writes version pins as WAU `*-arguments.txt` files from `config.json` `pinnedApps`:

```
--version 1.2.3
```

You may drop extra official WAU mods here (`AppID-arguments.txt`, `AppID-preinstall.ps1`, and so on). `Apply-WauUninstallAddon.ps1` copies them into the WAU install `mods` directory.

This addon does **not** install `_WAU-mods.ps1` and does not wrap WAU's update loop.
