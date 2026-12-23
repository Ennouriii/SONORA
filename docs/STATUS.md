# Compatibility, test results and open points

Every push builds the app and tests it on a GitHub-hosted Mac: macOS 15.8, Apple M2 Pro virtual machine, Apple's virtual sound device, no additional audio driver installed. The app under test is the one inside the DMG.

## Measured there

A tone is played by Apple's `afplay`. The test listens to the player and to SONORA at the same time and compares them.

| | Result |
|---|---|
| +12 dB band at 1 kHz, on system audio | +12.000 dB |
| −18 dB band at 1 kHz, on system audio | −18.000 dB |
| Same +12 dB setting in the packaged app | +11.99 to +12.00 dB |
| All ten bands at ±6 and ±24 dB, 44.1 to 192 kHz (offline) | within 0.02 dB |
| 30 s continuous recording | No interruption caused by SONORA |
| Added delay, 512-frame buffer (default) | 65.5 ms scheduled by macOS, click heard after 78 ms |
| Added delay, 128-frame buffer | 49.5 ms scheduled by macOS, click heard after 54 to 64 ms |
| CPU in the background | 1.0 to 1.4 % of one core, 64 MB |
| CPU with the main window open | 14 to 15 % of one core (no graphics hardware in this machine) |
| Recovery when the audio callback stops | 2.1 s |
| Quitting | 0.05 s |

The delay is mostly a safety margin macOS sets for this device. On your Mac it can differ: the Dashboard shows the value. The listener works in 10.7 ms blocks, which explains the spread.

## What was tested

| Area | How |
|---|---|
| System-wide EQ, bypass, mute | Real system audio |
| Per-app volume, mute, own preset, exclusion | Real system audio |
| Output device change, sample-rate change, watchdog, start and stop | Real system audio, virtual devices |
| Restart after a crash, quitting while the permission dialog is open, pausing without sound | Real app |
| Audio Unit hosting | Apple's low-pass filter on real system audio |
| Effects, limiter, spatial audio, convolution, headphone correction | Generated signals, offline |
| Presets, storage, migration, backups, AutoEQ import, automation rules | Unit tests |
| Windows and menu bar | Screenshots with live audio, reviewed by eye |

## Not tested

- Physical speakers, wired headphones, Bluetooth, USB, HDMI and AirPlay. Other tap-based equalizers report that AirPlay often cannot be processed.
- Intel Macs. The app contains an Intel version, but only the Apple silicon version has been run.
- macOS versions other than 15.8.
- Sleep and wake, open at login, notifications and global shortcuts.
- Third-party plugins and AUv3 plugins.
- Every control by hand. Buttons and menus were checked in code and on screenshots, not clicked through.

## Compatibility

| | |
|---|---|
| macOS 14.4 and later | Supported by design, tested on 15.8 |
| macOS 14.3 and earlier | Not possible: the capture interface does not exist |
| Apple silicon | Tested |
| Intel | Built, not run |
| More than two output channels | Plays on the two main channels |
| Safari and other WebKit apps | Appear as one app: macOS plays them through a shared process |
| Protected audio | macOS may keep it from being captured. Untested |

## Not included

- **Notarization.** Needs a paid Apple Developer account. macOS therefore asks for confirmation at the first start, and may ask for the audio permission again after an update.
- **Surround processing.** Sources are mixed to stereo. Virtual surround is a simulation, not Dolby Atmos.
- **More bundled headphones.** 60 models are included. Others can be imported as AutoEQ `ParametricEQ.txt` files.
- **Automatic updates.** SONORA has no network code.
- **Sound during the first moments.** After five silent minutes, up to half a second plays unprocessed while the engine resumes.

SHA-256 of `release/SONORA-1.0.0.dmg`: `be40f02203d4058224d46e1bef383e60ee74d803263306d36202a58364f1cfad`
