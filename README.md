# SawTone

A native macOS equalizer for everything your Mac plays: ten bands, per-app volume, effects, headphone correction and Audio Unit plugins. Swift, SwiftUI and Core Audio, with a real-time engine in C++. For personal and educational use.

**No audio driver.** SawTone does not need BlackHole, Soundflower or a driver of its own. It uses the system-audio taps that macOS has offered since 14.4, so there is no installer, no administrator password and no restart. Your selected output device is never changed.

## Install

1. Download the DMG from the [latest release](https://github.com/Ennouriii/SONORA/releases/latest), open it and drag SawTone to Applications.
2. Open it. The app is not notarized by Apple, so macOS blocks it the first time. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
3. Play something. macOS asks whether SawTone may record system audio. Click **Allow**. Without this permission SawTone hears nothing, and your Mac keeps playing normally.

Requires macOS 14.4 or later, on Apple silicon or Intel.

If macOS says the app is damaged, run `xattr -dr com.apple.quarantine /Applications/SawTone.app` in Terminal once.

## Use

The main window holds volume, balance, presets, headphone correction, the ten faders and the output device. **Studio** opens the rest: mixer, effects, spatial audio, headphone correction, analyzer, device profiles, plugins and automation. Closing the windows leaves SawTone running in the menu bar.

| | |
|---|---|
| Click a frequency, gain or Q value | Type an exact number |
| Double-click a fader | Back to 0 dB |
| Arrow keys on a fader | Fine steps |
| ⌘B | Compare with the original sound |
| ⇧⌘P | Turn SawTone on or off |
| ⇧⌘Esc | Emergency Bypass: disconnects at once, macOS plays directly |
| Studio → Settings → Measure Latency… | Finds the fastest route that runs cleanly on your output device |

Shortcuts that work in every app can be assigned in Studio → Settings.

## Privacy

Sound is processed in memory on your Mac. SawTone has no network code, no account and no tracking, and it never writes audio to disk. Settings are in `~/Library/Application Support/SawTone/`.

## Build it yourself

Open `SawTone.xcodeproj` in Xcode 16 or later and press Run, or:

```bash
scripts/build-dmg.sh                 # universal app, packaged as build/SawTone-<version>.dmg
scripts/test-kernel.sh --sanitize    # signal-processing tests
xcodebuild test -project SawTone.xcodeproj -scheme SawTone -destination 'platform=macOS'
```

With an Apple Developer account, `SIGN_ID="Developer ID Application: …" scripts/build-dmg.sh` signs with your certificate, ready for notarization.

## More

- [How it works](docs/TECHNICAL.md)
- [Troubleshooting](docs/TROUBLESHOOTING.md)
- [Compatibility, test results and open points](docs/STATUS.md)

Headphone corrections come from [AutoEq](https://github.com/jaakkopasanen/AutoEq) (MIT License, © 2018–2022 Jaakko Pasanen), based on measurements by oratory1990. SawTone is not affiliated with eqMac, Apple or any headphone maker.
