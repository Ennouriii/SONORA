# Troubleshooting

**No sound at all.** Press ⇧⌘Esc (Emergency Bypass) or quit SawTone. macOS then plays every app directly. If it is still silent, the cause is outside SawTone.

**Sound plays but the equalizer does nothing.** SawTone is missing its permission. Open **System Settings → Privacy & Security → Screen & System Audio Recording**, find SawTone under *System Audio Recording Only* and switch it on. Quit and reopen SawTone. If it is already on, switch it off and on again: after an update macOS can treat SawTone as a different app, because it is not signed with a paid Apple certificate.

**"Starting…" stays.** macOS is waiting for an answer to its permission dialog. It may be behind another window.

**macOS refuses to open the app.** See step 2 of the installation in the README.

**One app should not be processed.** Studio → Apps → set it to *Excluded*. Useful for music software, calls or anything that needs the shortest delay.

**Sound lags behind video.** Click *Test* in the bar at the top of the main window. If the bar is gone, Studio → Settings → Audio → *Measure Latency…* finds the fastest setup for your output. You can also choose a smaller buffer there, or exclude the video app. Bluetooth adds its own delay.

**Crackling.** A crackle of about a second while the Mac is very busy ends by itself. If it comes back often: after using a measured setup, press *Use Standard* in Studio → Settings → Audio. Otherwise choose a larger buffer there, or switch on *Low CPU*. *Audio thread load* in Studio → Devices should stay far below 100 %.

**An app goes quiet for a few seconds, then returns with a click.** macOS 26 sometimes stops passing an app to SawTone after that app stuttered. SawTone notices and reconnects it. Every time is listed at the end of `Latency Report.txt`. If it happens often, press *Use Standard* in Studio → Settings → Audio.

**Distortion.** Lower *Global*, or press *Auto* next to it, which makes room for the boosted bands. Keep the limiter on.

**My headphone correction is gone.** Every output has its own. Choose it once while the headphones are connected, and it returns with them.

**Everything sounds doubled or echoes.** Another equalizer or the old SONORA is running too. Quit it.

**Start over.** Studio → Settings → Reset, or quit SawTone and remove `~/Library/Application Support/SawTone/`.

**Remove SawTone.** Quit it, then delete the app and that folder. Nothing else was installed.

**Logs.** `log show --last 10m --predicate 'subsystem == "app.sawtone.SawTone"'`
