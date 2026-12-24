# Compatibility, test results and open points

Each version is built and tested on GitHub-hosted Macs: macOS 15.8.3 and 26.7.3, Apple M2 Pro virtual machines, Apple's virtual sound device, no additional audio driver installed. The app under test is the one inside the DMG.

## Measured there

A test sound is played by Apple's `afplay`. The test listens to the player and to SawTone at the same time and compares them. Figures are for 1.1.0 test build 2, unless noted.

| | macOS 15.8 | macOS 26.7 |
|---|---|---|
| +12 dB and −18 dB at 1 kHz, on system audio | within 0.01 dB | within 0.01 dB |
| All ten bands at ±6 and ±24 dB, 44.1 to 192 kHz (offline) | within 0.02 dB | same code |
| 40 s run, interruptions caused by SawTone | 0 | 0 in most runs, 1 in some |
| Standard route, 512 frames (default) | 65.5 ms scheduled, click heard after 78 ms | 65.5 ms scheduled, click heard after 68 ms |
| Standard route, 128 frames | 49.5 ms scheduled, click heard after 54 ms | 49.5 ms scheduled, click heard after 51 ms |
| CPU in the background | 0.8 to 0.9 % of one core, 63 MB | 0.7 to 1.0 %, 81 MB |
| CPU with the main window open (14.9 % in 1.0.0) | 2.5 to 3.5 % | 1.2 to 2.0 % |
| Recovery when the audio callback stops | 2.1 s | 2.1 s |
| Quitting | 0.05 s | 0.05 s |

The delay is mostly a safety margin macOS sets for the device. On a real Mac it can differ.

### Short routes

| | macOS 15.8 | macOS 26.7 |
|---|---|---|
| Direct, 128 frames, limiter included | 54 ms | 8.9 ms |
| Split, 256 frames, limiter included | 67 to 70 ms | 17 to 22 ms |
| Split, 64 frames, limiter included | not clean | 7.3 to 8.8 ms, not always clean |

These virtual Macs lose a buffer now and then on the short routes: 2 to 20 times in 25 seconds at 128 frames. The latency test therefore picks a different setup from run to run, and sometimes none. Only a measurement on a real Mac tells what is possible there. Until one is chosen, SawTone uses the standard route with 512 frames.

### Apps that stutter

One of two playing apps is stopped for 50 to 400 ms, four times on each setup.

- **macOS 15.8:** the app came back by itself every time, on all four setups.
- **macOS 26.7:** macOS often stops delivering the app. In the last run SawTone had to fetch it back 5 of 8 times on the two short routes, and it was heard again after 2.2 to 7 seconds. The standard route was checked by the latency test only: 2 of 2 losses, back within 2 seconds.
- **Reconnections without a clear reason:** once in that run, while apps were starting and stopping. A reconnection is a short click.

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
- macOS versions other than 15.8 and 26.7.
- Sleep and wake, open at login, notifications and global shortcuts.
- The latency test and the CPU use on a real Mac.
- Third-party plugins and AUv3 plugins.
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
- **Surround processing.** Sources are mixed to stereo. Virtual surround is a simulation, not Dolby Atmos.
- **More bundled headphones.** 60 models are included. Others can be imported as AutoEQ `ParametricEQ.txt` files.
- **Automatic updates.** SawTone has no network code.
- **Sound during the first moments.** After five silent minutes, up to half a second plays unprocessed while the engine resumes.

SHA-256 of `release/SawTone-1.0.0.dmg`: `be40f02203d4058224d46e1bef383e60ee74d803263306d36202a58364f1cfad`

SHA-256 of `test-builds/SawTone-1.1.0-test1.dmg`: `0a296b11c7aa00d83fce4e6913838d46fd8b2b96e9f0e7dcf3eb7a7a6ba104ef`. Its *Measure Latency…* is not reliable on macOS 26. Use test build 2.

SHA-256 of `test-builds/SawTone-1.1.0-test2.dmg`: `79dde40e7883ca025ebbd04cf298bbd5044c31cd0f9532d62060aa039f678263`, built from `1b50d06`. Audio tests passed: 18 of 18 on macOS 15.8, 17 of 18 on macOS 26.7 (the reconnection above).
