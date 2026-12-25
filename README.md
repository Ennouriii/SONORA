<p align="center"><img src="docs/images/icon.png" width="128" alt="SawTone icon"></p>

<h1 align="center">SawTone</h1>

<p align="center"><b>A ten-band equalizer for everything your Mac plays.</b><br>
Music, films, calls, games — tuned to your ears and your headphones,<br>
with no audio driver to install and nothing to restart.</p>

<p align="center">
  <a href="../../releases/tag/v1.1.4"><img src="docs/images/download.png" width="236" alt="Download SawTone 1.1.4 for macOS"></a>
</p>
<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.4%2B-24292f" alt="macOS 14.4 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon%20%26%20Intel-supported-24292f" alt="Apple silicon and Intel">
  <img src="https://img.shields.io/badge/license-PolyForm%20Noncommercial%201.0.0-24292f" alt="License: PolyForm Noncommercial 1.0.0">
</p>
<p align="center">Free for personal and educational use · No account · No tracking · No network code</p>

<p align="center"><b>Current stable release: SawTone 1.1.4.</b> Development builds are not releases — see <a href="#build-it-yourself">Build it yourself</a>.</p>

<p align="center"><img src="docs/images/main.png" width="520" alt="The SawTone window: volume and balance, separate switches for the equalizer and the headphone correction, the combined curve, and ten faders"></p>
<p align="center"><i>The main window: two sound rows with their own switches, a bold total curve, a thin headphone line, and ten faders.</i></p>

---

## Why SawTone

- **Your headphones, corrected.** Pick your model from 4,738 included profiles and hear it the way it was measured to sound — automatically, for every output you use.
- **Fast when it matters.** A built-in test finds the quickest path to your output. On a MacBook Pro with M1 and wired headphones, SawTone adds **8.3 ms** instead of about 65 ms.
- **It watches over your sound.** If macOS ever stops delivering an app — or delivers it damaged — SawTone notices within about a second and reconnects it. No silence you have to diagnose.
- **Nothing to install.** SawTone uses the system-audio taps built into macOS. No driver, no administrator password, no restart. Quit the app and your Mac plays natively again.
- **Light on your Mac.** Under 1 % of one core in the background on the test machines; with its window open, roughly five times less than version 1.0.0 needed.

## Made for your headphones

Every headphone has its own character. SawTone evens it out with correction profiles measured from real headphones — **4,738 models** from the AutoEQ project, ready to pick.

- Each output **remembers its own headphone choice**: plug in your headphones and the correction is there; switch to speakers and it is gone.
- The equalizer and the headphone correction have **separate switches**, so you can hear exactly what each one does.
- On the graph, the **bold line is the total** you hear; the thin line is the headphone correction alone.
- Your headphone isn't listed? Import a `ParametricEQ.txt` file from AutoEQ, or build a profile of your own.

<p align="center"><img src="docs/images/headphones.png" width="820" alt="Studio, Headphones page: a searchable list of 4,738 models with the correction curve"></p>
<p align="center"><i>4,738 headphone profiles, searchable. Each output keeps its own.</i></p>

## A studio in five pages

Open **Studio** when you want more. Five pages, and the small window stays your everyday control:

| Page | What's inside |
|---|---|
| **Sound** | Ten-band equalizer, effects, live spectrum, levels and spatial simulation |
| **Apps** | Volume, mute and presets per app — or leave an app out entirely |
| **Headphones** | 4,738 profiles, custom profiles, per-output memory |
| **Devices** | Output routing, device profiles and automation rules |
| **Settings** | Shortcuts, appearance, startup, backups |

**The equalizer.** Exactly ten bands, 31 Hz to 16 kHz by default — and every band's frequency can be set anywhere from 20 Hz to 20 kHz, with gain up to ±24 dB and Q from 0.1 to 10. Drag the faders, drag the curve, or type a number. The curve you see is computed from the actual filters, so it never lies. Double-click a fader to return it to 0 dB.

**Presets.** 18 built in, plus your own: create, rename, duplicate, delete, import and export. Changing a preset leaves your headphone profile and your effects exactly as they are — only the equalizer curve changes.

**Effects.** Bass, clarity, treble, loudness, voice and night modes, compressor, automatic level, stereo width and crossfeed — and a limiter that prevents clipping. A spatial simulation is included, honestly labelled as a simulation and off by default.

**Per-app sound.** Turn one app down without touching the others, mute it, give it its own preset, or exclude it from processing.

**Convolution.** Shape the sound with your own impulse responses (WAV/AIFF).

<p align="center"><img src="docs/images/equalizer.png" width="820" alt="Studio Sound page: the equalizer curve drawn over the live spectrum"></p>
<p align="center"><i>The equalizer curve over the live spectrum, from the sound itself.</i></p>

## Quick enough for video and games

The first time you open SawTone, it may tell you that sound arrives late. Click **Test**: in about half a minute SawTone plays a test tone through itself, measures the delay it really adds, and chooses the fastest setup that runs cleanly on your output. The result is remembered per device.

Measured on a MacBook Pro 13″ with M1, wired headphones, 48 kHz — every setup played cleanly:

| Route | Buffer | Delay SawTone adds |
|---|---|---:|
| Standard (the default before testing) | 512 frames | 67.5 ms |
| Direct | 256 frames | 13.6 ms |
| **Direct — what the quick test chooses** | **128 frames** | **8.3 ms** |
| Direct | 32 frames | 4.3 ms |

Most of the standard route's delay is a safety margin that macOS sets and no app can change. The test simply finds the shortest path around it that your Mac can sustain. Full measurements: [Compatibility and test results](docs/STATUS.md).

## It looks after your sound

macOS sometimes stops passing on an app's sound — after the app stutters, after the Mac wakes, or after a moment when the whole machine was overloaded — and because SawTone sits in between, you would hear nothing from that app.

So SawTone watches. It compares the sound it receives with what a freshly opened test tap receives — first by loudness, and also waveform by waveform, so it catches sound that arrives with pieces missing. When they disagree, SawTone reconnects the app by itself. A short click is the worst of it, and the repair is recorded in the app's own latency report.

And if anything ever goes wrong with SawTone itself, the wiring is fail-safe: the original sound is muted only once processed sound actually flows, and stopping, failing or crashing restores native playback. **Emergency Bypass** (⇧⌘Esc) disconnects instantly, from any app.

## Install

1. [Download the DMG](../../releases/tag/v1.1.4), open it and drag SawTone to **Applications**.
2. Open SawTone. macOS blocks it the first time, because the app is not notarized by Apple. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. ([Apple's instructions](https://support.apple.com/en-us/102445))
3. Play something. macOS asks whether SawTone may record system audio. Click **Allow**.
4. If a bar at the top of the window says that sound arrives late, click **Test**. It takes about half a minute.

Updating from an older version: replace the app in **Applications** the same way — your presets, headphones and settings are kept. You can verify a download by comparing its SHA-256 with the value on the [release page](../../releases/tag/v1.1.4) and in [Compatibility and test results](docs/STATUS.md).

That's all — no driver, no restart, no account.

## Requirements

| | |
|---|---|
| macOS | 14.4 or later (the capture interface does not exist before it) |
| Mac | Apple silicon (tested) or Intel (built, not yet run) |
| Output | Any built-in, wired, USB, Thunderbolt or Bluetooth output; AirPlay may not work — see the FAQ |
| Space | About 4 MB download |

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

Your sound never leaves your Mac. SawTone is processed entirely in memory: **there is no network code in the app at all** — no analytics, no tracking, no account, nothing uploaded, and audio is never written to disk. That is also why there are no automatic updates: *Check for Updates* in the menu opens the download page, and you decide.

Your settings live in `~/Library/Application Support/SawTone/` and nowhere else.

## Questions

<details><summary><b>Why does macOS warn me about the app?</b></summary><br>
Notarization by Apple needs a paid developer account, which this free project does not have. The complete source code is here, and you can <a href="#build-it-yourself">build the app yourself</a>. The SHA-256 of each download is printed in its release notes and in <a href="docs/STATUS.md">Compatibility and test results</a>, so you can verify your file is the one that was tested.
</details>
<details><summary><b>Why does it need permission to record?</b></summary><br>
An equalizer has to receive the sound before it can change it, and macOS calls that recording. The recording mark in the menu bar comes from the same permission. Without it SawTone hears nothing, and your Mac plays as usual.
</details>
<details><summary><b>Does it replace my output device, like other equalizers?</b></summary><br>
No. It uses the system-audio taps that macOS has offered since version 14.4. There is no driver, no administrator password and no restart. The volume keys keep working, and if SawTone quits, macOS plays the original sound again.
</details>
<details><summary><b>What if an app suddenly goes silent?</b></summary><br>
That can happen on macOS 26 after an app stutters: macOS stops delivering its sound to every tap. SawTone notices — by loudness and by comparing waveforms with a fresh tap — and reconnects the app automatically. In automated tests every induced case came back, with no false alarms on pulsing or starting/stopping sound. If it ever happens anyway, Emergency Bypass always gives you the original sound back.
</details>
<details><summary><b>Does it work with AirPods and other Bluetooth headphones?</b></summary><br>
It is built for them, but not tested with them yet. Bluetooth adds its own delay, which no app can remove. AirPlay outputs often cannot be processed by tapped apps at all, SawTone included. What was tested — and what was not — is listed honestly in <a href="docs/STATUS.md">Compatibility and test results</a>.
</details>
<details><summary><b>My headphones are not in the list.</b></summary><br>
Import a <code>ParametricEQ.txt</code> file from <a href="https://github.com/jaakkopasanen/AutoEq">AutoEQ</a> with the import button next to the headphone name, create one with the **New Profile** button in the headphone picker, or build a profile of your own in Studio → Headphones.
</details>
<details><summary><b>I used SONORA. What happens to my settings?</b></summary><br>
SONORA is the old name. SawTone takes over your presets, headphones and settings when it first starts, and opens preset files that SONORA exported. macOS asks for the permission once more. You can then delete SONORA.
</details>
<details><summary><b>How do I remove it?</b></summary><br>
Quit SawTone, delete the app and the folder <code>~/Library/Application Support/SawTone/</code>. Nothing else was installed.
</details>

Something not working? See [Troubleshooting](docs/TROUBLESHOOTING.md) or [report a problem](../../issues/new/choose).

## Build it yourself

A native app in Swift, SwiftUI and Core Audio, with a real-time audio engine in C++. Apps built this way are development builds for testing only; the official stable downloads are the versioned releases on the [releases page](../../releases). Open `SawTone.xcodeproj` in Xcode 16 or later and press Run, or:

```bash
scripts/build-dmg.sh                 # universal app, packaged as build/SawTone-<version>.dmg
scripts/test-kernel.sh --sanitize    # signal-processing tests
xcodebuild test -project SawTone.xcodeproj -scheme SawTone -destination 'platform=macOS'
```

[How it works](docs/TECHNICAL.md) · [Compatibility and test results](docs/STATUS.md) · [Changelog](CHANGELOG.md)

## License and credits

Free to use, to learn from and to change, but **not to sell**: [PolyForm Noncommercial 1.0.0](LICENSE). If you want to use SawTone in a commercial product, please ask first.

The headphone profiles come from [AutoEQ](https://github.com/jaakkopasanen/AutoEq) (MIT License, © 2018–2022 Jaakko Pasanen), based on measurements by crinacle, Innerfidelity, Super Review, ToneDeafMonk and [many others](SawTone/Resources/Licenses.txt). AutoEq's MIT license covers its code only and does not by itself license the underlying measurements; see [Licenses.txt](SawTone/Resources/Licenses.txt) for how the remaining sources are credited. SawTone is not affiliated with Apple, eqMac or any headphone maker.

<p align="center"><i>SawTone 1.1.4 — made for personal, educational, non-commercial use.</i></p>
