# Troubleshooting

**No sound at all.** Press ⇧⌘Esc (Emergency Bypass) or quit SONORA. macOS then plays every app directly. If it is still silent, the cause is outside SONORA.

**Sound plays but the equalizer does nothing.** SONORA is missing its permission. Open **System Settings → Privacy & Security → Screen & System Audio Recording**, find SONORA under *System Audio Recording Only* and switch it on. Quit and reopen SONORA. If it is already on, switch it off and on again: after an update macOS can treat SONORA as a different app, because it is not signed with a paid Apple certificate.

**"Starting…" stays.** macOS is waiting for an answer to its permission dialog. It may be behind another window.

**macOS refuses to open the app.** See step 2 of the installation in the README.

**One app should not be processed.** Studio → Application Mixer → set it to *Excluded*. Useful for music software, calls or anything that needs the shortest delay.

**Sound lags behind video.** Studio → Settings → Audio → *Measure Latency…* finds the fastest setup for your output. You can also choose a smaller buffer there, or exclude the video app. Bluetooth adds its own delay.

**Crackling.** After using a measured setup, press *Use Standard* in Studio → Settings → Audio. Otherwise choose a larger buffer there, or switch on *Low CPU*. Check *Audio thread load* on the Dashboard. Plugins are the usual cause: bypass them one at a time.

**An app goes quiet for a few seconds, then returns with a click.** macOS 26 sometimes stops passing an app to SONORA after that app stuttered. SONORA notices and reconnects it. Every time is listed at the end of `Latency Report.txt`. If it happens often, press *Use Standard* in Studio → Settings → Audio.

**Distortion.** Lower *Global*, or press *Auto* next to it, which makes room for the boosted bands. Keep the limiter on.

**A plugin crashes SONORA.** At the next start the plugin is skipped and SONORA tells you which one it was.

**Start over.** Studio → Settings → Reset, or quit SONORA and remove `~/Library/Application Support/SONORA/`.

**Remove SONORA.** Quit it, then delete the app and that folder. Nothing else was installed.

**Logs.** `log show --last 10m --predicate 'subsystem == "app.sonora.SONORA"'`
