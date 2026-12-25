# Compatibility, test results and open points

Each version is built and tested on GitHub-hosted Macs: macOS 15.8.3 and 26.7.3, Apple M1 virtual machines, Apple's virtual sound device, no additional audio driver installed. The app under test is the one inside the DMG. The figures here are for 1.1.1.

## On a real Mac

One set of measurements, taken with the app's own latency test on a MacBook Pro 13" with M1, macOS 26.7.3 and wired headphones at 48 kHz. It ran in the last test build, which used the same routes as 1.1.1. Every setup played cleanly.

| Route | Buffer | Delay SawTone adds |
|---|---|---|
| Standard (used before the latency test) | 512 frames | 67.5 ms |
| Standard | 128 frames | 51.5 ms |
| Direct | 256 frames | 13.6 ms |
| **Direct (what the quick test chooses there)** | **128 frames** | **8.3 ms** |
| Direct | 64 frames | 5.6 ms |
| Direct | 32 frames | 4.3 ms |

Most of the delay on the standard route is a safety margin that macOS sets and an app cannot change.

## On the test machines

A test sound is played by Apple's `afplay`. The test listens to the player and to SawTone at the same time and compares them.

| | macOS 15.8 | macOS 26.7 |
|---|---|---|
| +12 dB and −18 dB at 1 kHz, on system audio | within 0.01 dB | within 0.01 dB |
| All ten bands at ±6 and ±24 dB, 44.1 to 192 kHz (offline) | within 0.02 dB | same code |
| 40 s run, interruptions caused by SawTone | 0 in this run | 0 in this run |
| Standard route, 512 frames (default) | 65.5 ms scheduled, click heard after 78 ms | 65.5 ms scheduled, click heard after 68 ms |
| CPU in the background | 0.8 % | 0.6 % |
| CPU with the main window open (14.9 % in 1.0.0) | 2.4 % of one core | 1.5 % of one core |
| Recovery when the audio callback stops | 2.06 s | 2.09 s |
| Sound again after a pause of five minutes or more | processed after 383 ms | processed after 261 ms |
| Quitting | 0.05 s | 0.05 s |

These virtual Macs lose a buffer now and then on the short routes, above all on macOS 26. The latency test therefore picks a different setup from run to run there, and sometimes stays with the standard one. Only a measurement on a real Mac tells what is possible on it.

### Apps that stutter

One of two playing apps is stopped for 50 to 400 ms, four times on each of four setups.

- **macOS 15.8:** the app came back by itself every time, within 0.4 seconds.
- **macOS 26.7:** macOS often stops delivering the app's sound afterwards. In this run, 10 of the 16 stops needed fetching back, and every app was back within 6.1 seconds. Fetching an app back is a short click.

After the whole Mac stutters for a moment, a tap can also deliver every buffer with a piece missing. SawTone compares what it received with what a newly opened tap receives, waveform by waveform, and reconnects when they differ. In the stall test on macOS 26.7 in this run, the sound was whole again within 1.4 seconds.

## What was tested

| Area | How |
|---|---|
| System-wide EQ, bypass, mute | Real system audio |
| Per-app volume, mute, own preset, exclusion | Real system audio |
| Output device change, sample-rate change, watchdog, start and stop | Real system audio, virtual devices |
| Latency test, and the setups it chooses | Real system audio |
| Restart after a crash, permission dialog, pausing without sound | Real app |
| Effects, limiter, spatial audio, convolution, headphone correction | Generated signals, offline |
| Presets, storage, taking over SONORA's settings, backups, AutoEQ import, automation rules | Unit tests |
| Windows and menu bar, dark and light | Screenshots with live audio, reviewed by eye |

## Not tested

- Physical speakers, Bluetooth, USB, HDMI and AirPlay. Other equalizers built on system-audio taps report that AirPlay often cannot be processed.
- Intel Macs. The app contains an Intel version, but only the Apple silicon version has been run.
- macOS versions other than 15.8 and 26.7.
- Sleep and wake, open at login, notifications and global shortcuts.
- CPU use of 1.1.1 on a real Mac.
- Every control by hand. Buttons and menus were checked in code and on screenshots, not clicked through.

## Compatibility

| | |
|---|---|
| macOS 14.4 and later | Supported by design, tested on 15.8 and 26.7 |
| macOS 14.3 and earlier | Not possible: the capture interface does not exist |
| Apple silicon | Tested |
| Intel | Built, not run |
| More than two output channels | Plays on the two main channels |
| Safari and other WebKit apps | Appear as one app: macOS plays them through a shared process |
| Protected audio | macOS may keep it from being captured. Untested |

## Not included

- **Notarization.** Needs a paid Apple Developer account. macOS therefore asks for confirmation at the first start, and asks for the audio permission again after an update.
- **Audio Unit plugins.** 1.0.0 could host them. They were removed in 1.1.1.
- **Surround processing.** Sources are mixed to stereo. Virtual surround is a simulation, not Dolby Atmos.
- **Automatic updates.** SawTone has no network code. *Check for Updates* opens the download page.
- **Sound during the first moments.** After five silent minutes, up to half a second plays unprocessed while the engine resumes.

## Downloads

| Version | SHA-256 |
|---|---|
| SawTone 1.1.4 (current stable) | `43dad1cf809ea4794305e35d373f9494523f1d1d5334f777e0c25dddb7d7bb66` |
| SawTone 1.1.3 | `7f8ff808b73f50ae1b6ded04b5b66661a9fdb357aa76f50f7c711c408aa7937b` |
| SawTone 1.1.2 | `2665ba994b5f8c9faf179a31b4172e97d97d05a757ce4bfdba9f4c6c0f37131f` |
| SawTone 1.1.1 | `def928824e5c36063cf39670bd5895c01af064c44db0257a5243af730f8b14c4` |
| SONORA 1.0.0 | `be40f02203d4058224d46e1bef383e60ee74d803263306d36202a58364f1cfad` |
