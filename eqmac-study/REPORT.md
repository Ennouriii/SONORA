# eqMac — Architecture & Behaviour Study

Subject: `bitgapp/eqMac` (macOS system-wide EQ / volume mixer), Apache-2.0.
Source studied: public clone of `master` (the public tree corresponds to **v1.3.2**; newer
releases are on a private fork, so anything Pro-only is out of scope here).

Purpose: educational / personal understanding and re-implementation of the core ideas.

---

## 1. Architecture at a glance

| Layer | Path | Language / tech | Role |
|---|---|---|---|
| **App** (native backend) | `native/app/Source/` | Swift, Cocoa, AVFoundation, AudioToolbox | Audio graph, device management, lifecycle, state, bridge to UI |
| **Driver** | `native/driver/Source/` | Swift, CoreAudio `AudioServerPlugIn` (HAL) | Virtual "eqMac" output device, captures system audio |
| **Shared** | `native/shared/Source/` | Swift package (depends on `swift-atomics`) | Circular buffer, volume conversion, constants, mutex, client model |
| **UI** | `ui/` | Angular + TypeScript | Settings/EQ front-end, hosted in a WebView, OTA-updatable (`ui.zip` embedded) |
| Build | `native/Podfile` | CocoaPods | AMCoreAudio, ReSwift 6, EmitterKit 5, SwiftyJSON, SwiftyUserDefaults, WebViewJavascriptBridge 6, Sparkle 1.24, Sentry 7 |

Source of the architecture claims: the top-level README/feature list (`github.com/bitgapp/eqMac`),
and the directory tree + Podfile in the clone.

**Key design decision:** the Driver is a *user-space* HAL plug-in (no kext), modelled on Apple's
"Null Audio Server Driver" sample. The App reads the Driver's input as a normal input device,
processes it, and writes it to the real hardware. This is the "loopback" pattern.

---

## 2. The main audio pipeline (end-to-end)

```
  Apps ──► "eqMac" virtual device (Driver, HAL plug-in)           [native/driver]
              │  writeMix: sums app audio into a ring buffer (16384 frames)
              ▼
  App: AVAudioEngine  input = eqMac device                         [Engine.swift]
              │  → AVAudioUnitEQ (10 bands / Basic 3-band)          [Equalizer.swift]
              │  → mainMixerNode (outputVolume = 0, silent sink)
              │  render-notify (PostRender) copies PCM ──►
              ▼
  App: CircularBuffer<Float> (2 ch, framesPerSample*2048)          [CircularBuffer.swift]
              │  read(from: sampleTime + sampleOffset − safetyOffset)
              ▼
  App: Output AVAudioEngine  AVAudioUnitVarispeed (PID-corrected)  [Output.swift]
              │  → AVAudioMixerNode (volume / balance)              [Volume.swift]
              ▼
  Real hardware output device (built-in, USB, HDMI, Bluetooth…)
```

### 2.1 Driver — the virtual device (`EQMDevice.swift`, `EQMDriver.swift`, `EQMInterface.swift`)
- `EQM_*` C-style functions form the `AudioServerPlugInDriverInterface` vtable (`EQMDriver.createRef`).
- Device is `kAudioDeviceTransportTypeVirtual`, owns one input and one output stream
  (`EQMDevice.getPropertyData`, `kAudioObjectPropertyOwnedObjects`).
- `ringBufferSize = 16384` frames, `float32`, stereo (`EQMDevice.swift`, `static let ringBufferSize`).
- **Writes** (`doIO`, `writeMix`): the HAL mixes all client output into `buffer[sampleTime % size]`
  and clears the slot 8192 frames ahead, so the buffer is reused as a sliding window.
- **Reads** (`doIO`, `readInput`): the input stream copies `buffer[sampleTime % size]` out and zeroes
  behind the read head. The App's engine then "hears" the system mix as an input device.
- Clock: `getZeroTimeStamp` advances `sampleTime` by `ringBufferSize` every `hostTicksPerFrame × ringBufferSize`
  host ticks (computed from `mach_timebase_info`, `EQMDriver.calculateHostTicksPerFrame`).
- Sample-rate changes are negotiated via `RequestDeviceConfigurationChange` (async) — the HAL
  will not let a sample rate change mid-IO. Supported rates: 44.1, 48, 88.2, 96, 176.4, 192 kHz
  (`SharedConstants.swift: kEQMDeviceSupportedSampleRates`).
- **Custom properties** (four-char codes, `SharedConstants.swift`): `vrsn` version, `shwn` shown/hidden,
  `cltc` latency, `eqmn` name. Only a client whose `bundleId == "com.bitgapp.eqmac"` may set
  `shwn`, `cltc`, `eqmn` (`EQMDevice.setPropertyData`). This is how the App hides the virtual device
  when it isn't running, and how it mirrors the real device's name, e.g. `"MacBook Air Speakers (eqMac)"`
  (`Application.swift: startPassthrough → Driver.name = "\(…) (eqMac)"`).
- Client tracking: `EQM_AddDeviceClient` / `EQM_RemoveDeviceClient` → `EQMClients`. When the last
  App client disappears, the driver hides itself after 5 s (`EQM_Initialize`, `EQM_RemoveDeviceClient`).
- Ref-counted IO: `EQMDevice.startIO / stopIO` only allocate/free the ring buffer on the 0↔1 transition.

### 2.2 App — engine and graph (`Engine.swift`, `Output.swift`)
- `Engine.init`: `AVAudioEngine` with `inputNode` set to the eqMac driver device, chained
  `inputNode → equalizer → mainMixerNode`, mixer output volume forced to **0** (silent sink — the
  engine exists only to *run* the graph and expose samples).
- A render-notify callback is attached to the EQ unit (`AudioUnitAddRenderNotify`). On
  `unitRenderAction_PostRender` it writes the processed block into `CircularBuffer` keyed by
  `mSampleTime` (`Engine.renderCallback`).
- `Output.init`: a second `AVAudioEngine` bound to the *real* device. Its source is an
  `AVAudioUnitVarispeed` with a **render callback** (`setupCallback`) that reads from the
  `CircularBuffer` at `sampleTime + sampleOffset − safetyOffset`.
- `safetyOffset = inputSafety + outputSafety + inputBuffer + outputBuffer` (`computeOffset`).
  It is the latency margin that keeps the reader behind the writer.
- **Clock drift compensation:** two devices run on different crystals. `Output.computeVarispeedRate`
  runs 10×/s on a utility queue; it measures the actual buffer distance, computes an error vs
  `safetyOffset`, and nudges `varispeed.rate` through a PID (`Kp = Kd = 1e-4`, `Ki = 0`).
  The rate is hard-clamped to **±0.2 %** of the initial ratio (`Output.init`, `bounds = 0.002`).
  `resetOffsets()` re-syncs when an underrun/overrun occurs (`read` returns non-`noError`).
- Stereo output format is forced to `standardFormatWithSampleRate: device.nominalSampleRate(), channels: 2`.
- `matchDriverSampleRateToOutput` snaps the driver rate to the nearest supported rate of the output device
  (`Application.swift`).

### 2.3 `CircularBuffer` (`native/shared/Source/CircularBuffer.swift`)
A lock-free, time-indexed ring buffer (modelled on Apple's CoreAudio "CARingBuffer" sample):
- Indexed by **sample time**, not by write count: `write(from:start:end:)` and
  `read(into:from:to:)`.
- `CircularBufferTimeBounds` keeps a 32-slot queue of `(start, end, queueIndex)` snapshots in an
  atomic index, so the reader can take a consistent snapshot without locks (`get()` retries 8×).
- Gaps are zero-filled on write (`start > last`), out-of-range reads return silence, and going
  *backwards* in time resets the bounds. A read that cannot get a consistent snapshot returns
  `.cpuOverload`.
- Capacity in eqMac = `framesPerSample × 2048` (≈ 40 ms at 48 kHz × 1024 frames). `write` refuses
  blocks larger than capacity (`.tooMuch`).

### 2.4 Equalizer DSP (`Equalizer.swift`, `AdvancedEqualizer.swift`, `BasicEqualizer.swift`)
- **Not hand-written biquads.** eqMac uses Apple's `AVAudioUnitEQ`, configured as:
  - 10 bands at 32, 64, 125, 250, 500, 1k, 2k, 4k, 8k, 16k Hz (`AdvancedEqualizer.frequencies`).
  - each band `filterType = .parametric`, `bandwidth = 0.5` octave (`Equalizer.init`).
  - `globalGain` for pre-amp, `band.gain` in dB, `bypass = !enabled` for on/off.
- **Basic EQ** = the same unit, but bands are grouped into bass (0–2), mid (3–6), treble (7–9)
  (`BasicEqualizer.bassGain` writes indices 0,1,2 etc.).
- **Presets** are data: `AdvancedEqualizerDefaultPresets.swift` (name + 10 gains), user presets are
  stored in `Storage` (SwiftyUserDefaults) with UUID ids.
- **Transitions:** when a preset changes, `Transition.perform(from:to:)` interpolates each gain
  over time so the sound glides rather than jumps (`AdvancedEqualizer.selectedPreset.didSet`).
- **AutoEQ / Peak limiter:** the Basic EQ can apply `-maxGain` as `globalGain` when `peakLimiter` is on
  (`Application.switchBackToLastKnownDevice`) — a crude way to avoid clipping after boosts.

### 2.5 Volume, balance, boost (`Volume.swift`, `VolumeConverter.swift`)
- Volume is `gain` ∈ [0, 1] normally, (1, 2] for **boost**.
- For `gain ≤ 1`: if the hardware supports `VirtualMasterVolume`, set it directly (keeps the OS
  volume UI in sync); otherwise apply `mixer.outputVolume = gain` in software. Driver volume is always set.
- For `gain > 1` (boost): hardware is pinned at 1.0 and software gain = `gain.remap(1…2 → 1…6)`
  (`Volume.gain.didSet`).
- Balance: hardware balance if supported, else `mixer.pan`.
- Perceptual mapping: `VolumeConverter` uses dB with `kMinVolumeDB = -96`, `kMaxVolumeDB = 0`
  (`toScalar` / `fromScalar`), the same mapping macOS uses for the volume slider.
- Volume key events are intercepted (`EventInterceptor.swift`) and turned into `VolumeAction`s
  through the store; the OS volume events are echoed back to the store (`Application.setupDriverDeviceEvents`).

### 2.6 State management & UI bridge
- **Redux-style store** (`ReSwift 6`): `Application.store` with `ApplicationStateReducer`. Components
  subscribe to slices (`subscription.select { state in state.volume }`) — `Volume`, `Equalizers`,
  `AdvancedEqualizer` all do this (`setupStateListener`). Actions are dispatched with
  `Application.dispatchAction` (main thread by default).
- **EventEmitter bus** (`EmitterKit`): `Event<T>` objects for domain notifications
  (`Volume.gainChanged`, `Equalizers.typeChanged`, `AudioDeviceEvents.outputChanged`…).
- **Native ↔ web bridge:** `WebViewJavascriptBridge` (`UI/Bridge.swift`). Messages are `"METHOD /path"`
  event names; `DataBus` (`DataBus/DataBus.swift`) builds a route tree with middleware, so
  `GET /volume`, `POST /effects/equalizers/advanced/presets` etc. are handled in Swift.
  Replies use the envelope `{ data, error }`.
- The Angular UI is loaded from the embedded `ui.zip` (`native/app/Assets/Embedded/ui.zip`,
  built from `ui/` by the npm `build` script). Remote hosting is what enables OTA UI updates.

### 2.7 Lifecycle & device handling (`Application.swift`)
- Startup: `Driver.check` (is the HAL plug-in installed and version in `[DRIVER_MINIMUM_VERSION, 2.0)`?)
  → `Sources.getInputPermission` (microphone permission, needed to read the virtual input)
  → `setupAudio` → `setupUI`.
- `startPassthrough`: records the current default output on a **stack** (`lastKnownDeviceStack`),
  makes eqMac the default device, copies the real device's volume/balance/mute into the App state,
  sets driver latency and name, then `createAudioPipeline`.
- Device hot-plug: `AudioDeviceEvents` listens for list changes, is-alive, sample-rate and jack
  changes; on removal it falls back to the last known device on the stack. Sleep/wake is handled by
  `handleSleep` / `handleWakeUp` with retries.
- Quit restores the previous default output (`handleTermination → stopSave → switchBackToLastKnownDevice`).

---

## 3. Evidence index

| Claim | Evidence (file, symbol) |
|---|---|
| HAL user-space driver based on Apple's Null Audio Server sample | `native/driver/Source/EQMInterface.swift` header comments; README "Technology" |
| Driver ring buffer 16384 frames, float32 stereo | `EQMDevice.swift: ringBufferSize`, `getDescription(for:)` |
| Write/read clear-behind logic | `EQMDevice.swift: doIO` (writeMix / readInput branches) |
| Ref-counted start/stop of IO | `EQMDevice.swift: startIO`, `stopIO` |
| Hide driver when app is gone (5 s) | `EQMInterface.swift: EQM_Initialize`, `EQM_RemoveDeviceClient` |
| Only the eqMac app may set custom props | `EQMDevice.swift: setPropertyData` (`guard client?.bundleId == APP_BUNDLE_ID`) |
| Custom property FourCCs `vrsn shwn cltc eqmn` | `native/shared/Source/SharedConstants.swift` |
| Supported sample rates 44.1–192 kHz | `SharedConstants.swift: kEQMDeviceSupportedSampleRates` |
| Engine: input → EQ → muted mixer, render-notify to buffer | `native/app/Source/Audio/Engine.swift` |
| Output: varispeed + render callback reading buffer | `native/app/Source/Audio/Output.swift: setupCallback`, `callback` |
| PID drift control, ±0.2 % clamp, 10 Hz | `Output.swift: computeVarispeedRate`, `startComputeVarispeedRate`, `bounds = 0.002` |
| Circular buffer with time bounds + atomics | `native/shared/Source/CircularBuffer.swift` |
| 10 parametric bands, bw 0.5 oct | `AdvancedEqualizer.swift: frequencies`; `Equalizer.swift: init` |
| Basic EQ = bass/mid/treble over same unit | `BasicEqualizer.swift: bassGain / midGain / trebleGain` |
| Preset transitions interpolate gains | `Transition.perform` used in `AdvancedEqualizer.selectedPreset.didSet` |
| Boost mapping 1…2 → 1…6 | `Volume.swift: gain.didSet` |
| dB ↔ scalar with −96…0 dB | `VolumeConverter.swift`, `SharedConstants.swift` |
| Redux store + ReSwift subscriptions | `Application.swift: store`, `AdvancedEqualizer.swift: setupStateListener` |
| Native ↔ WebView bridge + routed DataBus | `UI/Bridge.swift`, `DataBus/DataBus.swift` |
| Dependencies (ReSwift, EmitterKit, AMCoreAudio, Sparkle, Sentry…) | `native/Podfile`, `native/shared/Package.swift` |
| UI is Angular, embedded as zip | `ui/package.json` (`build` script), `native/app/Assets/Embedded/ui.zip` |

Open issues in the tracker corroborate the driver-install/quarantine path
(e.g. `bitgapp/eqMac#1035`, "Driver Update fails on macOS 27.0") — useful for understanding real-world
failure modes of HAL plug-ins (install path `/Library/Audio/Plug-Ins/HAL/`, privileged helper).

---

## 4. Things that are *not* in the public v1.3.2 code
- Pro features: Expert (unlimited-band) EQ, spatial audio, AudioUnit hosting, per-app volume mixer.
  The public README says these live in a private fork.
- Some README roadmap items (virtual output, recorder, remote control) are not implemented here.

---

## 5. Recreating it (what is feasible and where)

| eqMac part | Can be recreated in pure code? | This study's version |
|---|---|---|
| 10-band parametric EQ | Yes — biquad peaking filters (RBJ cookbook) | `eqmac_study/dsp.py` |
| Time-indexed circular buffer | Yes | `eqmac_study/ringbuffer.py` |
| Drift-correcting varispeed PID | Yes (algorithm) | `eqmac_study/varispeed.py` |
| dB volume, boost, balance | Yes | `eqmac_study/dsp.py` |
| Virtual loopback HAL driver | Only on macOS, in Swift/C++ with the CoreAudio SDK, signed + notarised | Not reproduced; see notes |
| Real device I/O | Needs CoreAudio / ALSA / WASAPI / PortAudio | Not reproduced |

To build a real version on macOS you would need: Xcode, the CoreAudio `AudioServerPlugIn` sample
(Apple's "Creating an Audio Server Driver Plug-in"), a code-signing identity, and a HAL install step
(copy to `/Library/Audio/Plug-Ins/HAL/`, then `sudo killall coreaudiod`). Shipping a HAL driver
requires Apple notarisation. Keep this for personal experimentation only.
