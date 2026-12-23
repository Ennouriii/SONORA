# How SONORA works

## Signal path

```
apps ──► process taps ──► private aggregate device ──► SonoraIO (real-time callback)
                                                          │
   per app:  gain, mute, own preset / main preset / volume only
                                                          ▼
   EQ ► effects ► Audio Units ► headphone correction ► convolution ► spatial ► master ► limiter
                                                          │
                                                          ▼
                                              your output device
```

A **process tap** gives SONORA the sound other apps play and can mute the original. The taps and the real output device are combined in a **private aggregate device**, visible only to SONORA. One callback reads the taps and writes the output, so both sides share a clock.

One tap covers all apps. An app with its own volume or preset gets its own tap. Excluded apps are left out and play untouched.

### Compared with a driver

eqMac's published design installs a virtual sound device, makes it the system output, and plays the processed sound to the real one. SONORA reaches the same result through macOS itself. What that changes:

| | Virtual driver | SONORA (taps) |
|---|---|---|
| Installation | Driver in `/Library/Audio`, administrator password | None |
| System output device | Switched to the driver | Unchanged |
| macOS volume keys | Must be passed on by the app | Keep working |
| If the app crashes | Output may be left on a silent device | macOS restores the original sound |
| Permission | None | System Audio Recording |
| macOS | Older versions too | 14.4 or later |

## Never silent

1. Taps start *unmuted* while SONORA outputs nothing. Until real samples arrive, macOS plays normally.
2. With the first real sample, the originals are muted and SONORA's output opens.
3. Stopping, a crash or a forced quit removes the taps, and macOS plays the original again.

A watchdog rebuilds the path if callbacks stop for 1.5 seconds. Device changes, sample-rate changes, sleep and restarts of the audio service all trigger a rebuild. After six failed attempts SONORA stops and says so. After five minutes without sound the engine pauses, so SONORA does not keep the Mac awake. The next sound resumes it. That takes up to half a second, during which macOS plays the original.

## Equalizer

Ten peaking filters in series, after the RBJ Audio EQ Cookbook, in 64-bit arithmetic. The curve on screen comes from the same coefficient function as the sound. Parameters are smoothed. Frequencies above the limit of the current sample rate are held just below it.

## Real-time rules

The audio thread never allocates, locks, reads files or calls Swift. The interface publishes complete parameter sets through a lock-free slot. Impulse responses and plugins are prepared elsewhere and swapped in with a crossfade.

## Latency

macOS schedules one buffer and one safety margin in each direction. For aggregate devices with taps that margin can be much larger than the device's own: 1024 frames on the test machine. The limiter adds about 1.5 ms. The value shown in the Dashboard is what macOS schedules for your device, plus the hardware's own delay. macOS does not let apps reduce that margin. Buffer size is set in Studio → Settings.

## Source map

| Folder | Content |
|---|---|
| `AudioCapture`, `AudioRouting`, `AudioEngine` | Taps, aggregate device, callback, state machine |
| `Filters`, `Equalizer`, `Effects`, `SpatialAudio`, `DSP` | Signal processing, no macOS dependencies |
| `AudioUnits` | Plugin hosting |
| `Presets`, `HeadphoneProfiles`, `Automation`, `Persistence`, `Core` | Data model and storage |
| `ViewModels`, `Views`, `MenuBar`, `App` | Interface |

Settings are versioned JSON, written atomically. A file from an older version is backed up before it is converted. A damaged file is set aside and the last good backup is loaded.
