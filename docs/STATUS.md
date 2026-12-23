# Compatibility, test results and open points

Each version is built and tested on GitHub-hosted Macs: macOS 15.8.3 and 26.7.3, Apple M2 Pro virtual machines, Apple's virtual sound device, no additional audio driver installed. The app under test is the one inside the DMG.

## Measured there

A test sound is played by Apple's `afplay`. The test listens to the player and to SONORA at the same time and compares them. Figures are for 1.1.0 test build 1.

| | macOS 15.8 | macOS 26.7 |
|---|---|---|
| +12 dB and −18 dB at 1 kHz, on system audio | within 0.01 dB | within 0.01 dB |
| All ten bands at ±6 and ±24 dB, 44.1 to 192 kHz (offline) | within 0.02 dB | same code |
| 40 s run, interruptions caused by SONORA | 0 | 0 in two runs, 1 in a third |
| Standard route, 512 frames (default) | 65.5 ms scheduled, click heard after 78 ms | 65.5 ms scheduled, click heard after 68 ms |
| Standard route, 128 frames | 49.5 ms scheduled, click heard after 54 ms | 49.5 ms scheduled, click heard after 51 ms |
| CPU in the background | 0.5 to 0.6 % of one core, 65 MB | 0.8 to 1.2 %, 80 MB |
| CPU with the main window open (14.9 % in 1.0.0) | 3.8 to 3.9 % | 1.5 to 3.1 % |
| Recovery when the audio callback stops | 2.1 s | 2.1 s |
| Quitting | 0.05 s | 0.05 s |

The delay is mostly a safety margin macOS sets for the device. On a real Mac it can differ.

### Short routes on macOS 26 (after test build 1)

| | Added delay, exact to the frame |
|---|---|
| Direct, 256 frames | 12.8 ms, plus 1.5 ms for the limiter |
| Direct, 128 frames | 7.4 ms, plus 1.5 ms for the limiter |

Both ran without a fault in most runs of up to 25 seconds, not in all. At 64 frames this virtual Mac loses buffers regularly.

**Open question.** In some runs of the direct route the recording of SONORA's output stayed different from the original, sometimes after a dropout, although the engine received intact sound. Whether that is audible or only affects the recording is not known. Until it is, the standard route stays the default.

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
- **Automatic updates.** SONORA has no network code.
- **Sound during the first moments.** After five silent minutes, up to half a second plays unprocessed while the engine resumes.

SHA-256 of `release/SONORA-1.0.0.dmg`: `be40f02203d4058224d46e1bef383e60ee74d803263306d36202a58364f1cfad`

SHA-256 of `test-builds/SONORA-1.1.0-test1.dmg`: `0a296b11c7aa00d83fce4e6913838d46fd8b2b96e9f0e7dcf3eb7a7a6ba104ef`. Its *Measure Latency…* is not reliable on macOS 26: the listening part can lose the test sound. That is fixed in the source, which has not been packaged yet.
