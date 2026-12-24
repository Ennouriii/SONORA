<p align="center"><img src="docs/images/icon.png" width="128" alt=""></p>
<h1 align="center">SawTone</h1>
<p align="center"><b>A ten-band equalizer for everything your Mac plays.</b><br>Music, films, calls, games. Tuned to your headphones, with no audio driver to install.</p>
<p align="center"><a href="../../releases/latest"><img src="docs/images/download.png" width="236" alt="Download for macOS"></a></p>
<p align="center">Free · macOS 14.4 or later · Apple silicon and Intel</p>

<p align="center"><img src="docs/images/main.png" width="520" alt="The SawTone window: volume and balance knobs, equalizer and headphone rows, the curve, and ten faders"></p>

## Made for your headphones

Pick your model from **6,033 headphones** and SawTone evens out its sound. Every output remembers its own choice: plug in your headphones and the correction is there, go back to the speakers and it is gone. The equalizer and the headphone correction each have a switch, so you hear exactly what either one does.

<p align="center"><img src="docs/images/headphones.png" width="820" alt="Studio, Headphones page with a list of models and a correction curve"></p>

## The rest of the studio

- **Ten bands** with free frequency, gain up to ±24 dB and Q. Drag the faders or the curve, or type a number.
- **18 presets** and your own. Changing a preset leaves your headphones and effects alone.
- **Volume for each app.** Turn one down, mute it, give it its own preset or leave it out.
- **Effects:** bass, clarity, treble, loudness, voice, night mode, compressor, automatic level, stereo width and crossfeed. A limiter prevents clipping.
- **Live spectrum** and level meters.
- **Device profiles and rules:** switch the sound when a device connects or while an app is running.
- **Lives in the menu bar.** Close the window and it keeps working.

<p align="center"><img src="docs/images/equalizer.png" width="820" alt="Studio, Equalizer page with the curve over the live spectrum"></p>

## Quick enough for video and games

A short test finds the fastest path to your output that runs without dropouts. On a MacBook Pro with M1 and wired headphones, SawTone adds **8.3 ms**. Before the test it is about 65 ms.

## Install

1. [Download the DMG](../../releases/latest), open it and drag SawTone to **Applications**.
2. Open SawTone. macOS blocks it the first time, because the app is not notarized by Apple. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. ([Apple's instructions](https://support.apple.com/en-us/102445))
3. Play something. macOS asks whether SawTone may record system audio. Click **Allow**.
4. If a bar at the top of the window says that sound arrives late, click **Test**. It takes about half a minute.

## Shortcuts

| | |
|---|---|
| ⌘B | Compare with the original sound |
| ⇧⌘P | Turn SawTone on or off |
| ⇧⌘Esc | Emergency Bypass: disconnects at once, macOS plays directly |
| ⌘0 to ⌘5 | Main window and Studio pages |
| Double-click a fader | Back to 0 dB |
| Arrow keys on a fader | Fine steps |

Shortcuts that work in every app can be set in Studio → Settings.

## Privacy

Sound is processed in memory on your Mac. SawTone has no network code, no account and no tracking, and it never writes audio to disk. Your settings are in `~/Library/Application Support/SawTone/`.

## Questions

<details><summary><b>Why does macOS warn me about the app?</b></summary><br>
Notarization by Apple needs a paid developer account, which this free project does not have. The complete source code is here, and you can <a href="#build-it-yourself">build the app yourself</a>. The SHA-256 of each download is in its release notes.
</details>
<details><summary><b>Why does it need permission to record?</b></summary><br>
An equalizer has to receive the sound before it can change it, and macOS calls that recording. The recording mark in the menu bar comes from the same permission. Without it SawTone hears nothing, and your Mac plays as usual.
</details>
<details><summary><b>Does it replace my output device, like other equalizers?</b></summary><br>
No. It uses the system-audio taps that macOS has offered since version 14.4. There is no driver, no administrator password and no restart. The volume keys keep working, and if SawTone quits, macOS plays the original sound again.
</details>
<details><summary><b>Does it work with AirPods and other Bluetooth headphones?</b></summary><br>
It is built for them, but not tested with them yet. Bluetooth adds its own delay, which no app can remove. AirPlay may not work at all. What was tested is listed in <a href="docs/STATUS.md">Compatibility and test results</a>.
</details>
<details><summary><b>My headphones are not in the list.</b></summary><br>
Import a <code>ParametricEQ.txt</code> file from <a href="https://github.com/jaakkopasanen/AutoEq">AutoEQ</a> with the button next to the headphone name, or build a profile of your own in Studio → Headphones.
</details>
<details><summary><b>I used SONORA. What happens to my settings?</b></summary><br>
SONORA is the old name. SawTone takes over your presets, headphones and settings when it first starts, and opens preset files that SONORA exported. macOS asks for the permission once more. You can then delete SONORA.
</details>
<details><summary><b>How do I remove it?</b></summary><br>
Quit SawTone, delete the app and the folder <code>~/Library/Application Support/SawTone/</code>. Nothing else was installed.
</details>

Something not working? See [Troubleshooting](docs/TROUBLESHOOTING.md) or [report a problem](../../issues/new/choose).

## Build it yourself

A native app in Swift, SwiftUI and Core Audio, with a real-time engine in C++. Open `SawTone.xcodeproj` in Xcode 16 or later and press Run, or:

```bash
scripts/build-dmg.sh                 # universal app, packaged as build/SawTone-<version>.dmg
scripts/test-kernel.sh --sanitize    # signal-processing tests
xcodebuild test -project SawTone.xcodeproj -scheme SawTone -destination 'platform=macOS'
```

[How it works](docs/TECHNICAL.md) · [Compatibility and test results](docs/STATUS.md) · [Changelog](CHANGELOG.md)

## License and credits

Free to use, to learn from and to change, but **not to sell**: [PolyForm Noncommercial 1.0.0](LICENSE).

The headphone profiles come from [AutoEQ](https://github.com/jaakkopasanen/AutoEq) (MIT License, © 2018–2022 Jaakko Pasanen), based on measurements by crinacle, oratory1990, Innerfidelity, Super Review, Rtings and [many others](SawTone/Resources/Licenses.txt). SawTone is not affiliated with Apple, eqMac or any headphone maker.
