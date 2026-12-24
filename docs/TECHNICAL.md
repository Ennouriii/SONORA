# How SawTone works

## Signal path

```
apps ──► process taps ──► private aggregate device ──► SawToneIO (real-time callback)
                                                          │
   per app:  gain, mute, own preset / main preset / volume only
                                                          ▼
   EQ ► effects ► headphone correction ► convolution ► spatial ► master ► limiter
                                                          │
                                                          ▼
                                              your output device
```

A **process tap** gives SawTone the sound other apps play and can mute the original. The taps and the real output device are combined in a **private aggregate device**, visible only to SawTone. One callback reads the taps and writes the output, so both sides share a clock.

One tap covers all apps. An app with its own volume or preset gets its own tap. Excluded apps are left out and play untouched.

### Compared with a driver

eqMac's published design installs a virtual sound device, makes it the system output, and plays the processed sound to the real one. SawTone reaches the same result through macOS itself. What that changes:

| | Virtual driver | SawTone (taps) |
|---|---|---|
| Installation | Driver in `/Library/Audio`, administrator password | None |
| System output device | Switched to the driver | Unchanged |
| macOS volume keys | Must be passed on by the app | Keep working |
| If the app crashes | Output may be left on a silent device | macOS restores the original sound |
| Permission | None | System Audio Recording |
| macOS | Older versions too | 14.4 or later |

## Never silent

1. Taps start *unmuted* while SawTone outputs nothing. Until real samples arrive, macOS plays normally.
2. With the first real sample, the originals are muted and SawTone's output opens.
3. Stopping, a crash or a forced quit removes the taps, and macOS plays the original again.

A watchdog rebuilds the path if callbacks stop for 1.5 seconds. Device changes, sample-rate changes, sleep and restarts of the audio service all trigger a rebuild. After six failed attempts SawTone stops and says so. After five minutes without sound the engine pauses, so SawTone does not keep the Mac awake. The next sound resumes it. That takes up to half a second, during which macOS plays the original.

## Equalizer

Ten peaking filters in series, after the RBJ Audio EQ Cookbook, in 64-bit arithmetic. The curve on screen comes from the same coefficient function as the sound. Parameters are smoothed. Frequencies above the limit of the current sample rate are held just below it.

## Presets, effects and headphones

A preset brings its curve and the effects it needs, such as the compressor in *Podcast*. They come on top of the user's own effects instead of replacing them, and leave with the preset. The headphone correction belongs to the output device and is never part of a preset. The bold line in the graph is what is heard: the equalizer, the corrections and the gains together.

The bundled profiles are the results AutoEQ recommends, one for each model: ten filters and a preamp. `scripts/make-headphones.py` rebuilds the list.

## Real-time rules

The audio thread never allocates, locks, reads files or calls Swift. The interface publishes complete parameter sets through a lock-free slot. Impulse responses are prepared elsewhere and swapped in with a crossfade.

## Latency

macOS schedules one buffer and one safety margin in each direction. The limiter adds 1.5 ms. SawTone can take the sound in three ways:

| Route | Taps | Margin on the test machine | Limits |
|---|---|---|---|
| Standard | A stereo mix macOS makes of all apps, on any device | 1024 frames each way | None. The default |
| Direct | The output device's own stream, on its own clock | 100 frames each way on macOS 26, 1024 on macOS 15 | The output must be the macOS default device, not an aggregate, with left and right as its first two channels |
| Split | Like Direct, but captured and played by two callbacks with a small ring between them | 100 frames each way on macOS 26; 1024 in and 100 out on macOS 15 | Same |

Apps cannot change the margin, only choose the route. If a short route cannot be used, SawTone takes the standard one and says why in Settings. After repeated dropouts it doubles the buffer.

**Measure Latency…** tries ten combinations. `afplay` plays soft noise, SawTone processes it, and further taps record the player and SawTone together. Shifting one recording onto the other gives the added delay and shows every damaged piece. This is done twice at once: the device's own stream is exact to the frame but can go deaf when something stutters, and the mix is reliable but its timing is not. One clean recording proves that the output was clean. The fastest clean setup has to stay clean for 12 seconds, and then keep or regain the sound after the player was held up on purpose. It is stored for that output device only. The short test in the main window tries fewer setups and no buffer below 128 frames. The full table is saved as `Latency Report.txt` in SawTone's data folder.

### Sound that goes missing or arrives in pieces

On macOS 26 an app that stutters for a moment can lose its connection to every tap that exists at that time. On the test machine, 60 to 400 ms were enough, on every route. [Others report](https://developer.apple.com/forums/thread/825780) taps that fall silent after some minutes of normal use. Callbacks and timestamps look normal, and because the original is muted, nobody hears that app any more. macOS 15 did not do this.

A tap made afterwards does hear the app. So when the received sound drops suddenly, and every 30 seconds as a routine, a guard opens a new, unmuted tap for one to four seconds and compares how much energy arrives there and at the engine. If sound is missing, SawTone

1. switches the muting of its taps off and on, which makes macOS connect the app again and costs a short click,
2. checks again if the sound is not back within a second, and then builds new taps,
3. changes to the standard route or a larger buffer if it still does not help, or if it happens more than five times in ten minutes.

**Pieces.** After a moment in which the whole Mac was overloaded, a tap on macOS 26 can also deliver every buffer with a part of it missing, and go on like that. This crackles, and it may cost too little energy for the comparison to show. The audio callback therefore counts holes: at least 8 samples of exact silence with sound cut off on both sides. Four of them within 0.4 seconds start a check. If the new tap receives the same sound without holes, SawTone reconnects as above. Sound that has such holes of its own is left alone, and after a few checks it is hardly looked at again. The new tap can be damaged as well. It then receives less than the engine, which is impossible otherwise, and the check is repeated.

Except for this, there are at least five seconds between two checks, and a drop that happens in between or during a check is remembered. A tap can also be deaf from the start, so silence right after a start is looked into after 1.5 seconds if an app is playing. A complete loss is noticed after about a second or two, a lost app under steady sound usually after two seconds and at most after about eight. If a quiet app goes missing under a loud one, it is noticed when the loud one pauses. Every time is listed in the latency report. On the short routes the guard stands back while an app plays on another output device, because it cannot tell the two cases apart.

## Drawing

Meters and spectra are Core Animation layers updated outside SwiftUI, and only while they are visible. With SwiftUI drawing them, each update made macOS lay out the whole window again, which cost far more than the audio.

## Source map

| Folder | Content |
|---|---|
| `AudioCapture`, `AudioRouting`, `AudioEngine` | Taps, aggregate device, callback, state machine |
| `Filters`, `Equalizer`, `Effects`, `SpatialAudio`, `DSP` | Signal processing, no macOS dependencies |
| `Presets`, `HeadphoneProfiles`, `Automation`, `Persistence`, `Core` | Data model and storage |
| `ViewModels`, `Views`, `MenuBar`, `App` | Interface |

Settings are versioned JSON, written atomically. A file from an older version is backed up before it is converted. A damaged file is set aside and the last good backup is loaded.
