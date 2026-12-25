# Changelog

## 1.1.4

- **New Profile in the main window.** The headphone picker in the main window now has the New Profile button under its search field, as well as on the Studio Headphones page.

## 1.1.3

- **New Profile button.** On the Headphones page, next to Import AutoEQ Profile. It creates a blank profile of your own: name it, then set its preamp and filters. It is saved like imported and copied profiles.

## 1.1.2

- **Headphone correction: two sources removed.** Profiles measured by Rtings (562) and oratory1990 (733) are no longer included, because their measurement terms do not permit redistribution. 4,738 profiles from 21 other sources remain. A record of every removed profile is in `docs/audit/` in the repository.
- **Preset changes now move the sliders.** Selecting a preset immediately updates the equalizer bands, faders and preamp on screen, not only after you touch a control by hand.

## 1.1.1

**SONORA is now SawTone.** Your presets, headphones and settings move over at the first start, and exported preset files still open. macOS asks for the audio permission once more.

- **Less delay.** A short test in the main window finds the fastest path to your output. On a MacBook Pro with M1 and wired headphones it is 8.3 ms, before about 65 ms.
- **Far less CPU.** With the window open about a fifth of what 1.0.0 needed, measured on the test machines.
- **6,033 headphones** instead of 60, and they can be chosen in the main window. Every output remembers its own.
- **Equalizer and headphones have their own switch.** The curve shows the total as a bold line and the headphone correction as a thin one.
- **Changing a preset keeps your headphones and effects.**
- **Studio has five pages** instead of eleven: Sound, Apps, Headphones, Devices, Settings.
- **Apps that go silent are fetched back.** macOS 26 sometimes stops passing on the sound of an app, or passes it on in pieces after the Mac was overloaded. SawTone notices and reconnects it.
- **Check for Updates**, Help and Report a Problem are in the menus.
- Removed: Audio Unit plugins.

1.1.0 existed only as two test builds.

## 1.0.0

First version, under the name SONORA.
