#!/bin/bash
# End-to-end audio tests on a disposable CI machine only: installs the BlackHole loopback driver and
# grants the test build the system-audio permission a user would normally give in a dialog.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == "true" ]] || { echo "ci-audio: refuses to change privacy settings outside CI. Install BlackHole 2ch, make it the default output and run the SystemAudioTests with TEST_RUNNER_SONORA_E2E=1."; exit 1; }
brew install --cask blackhole-2ch 2>&1 | tail -3
sudo killall coreaudiod || true; sleep 4
cat > build/select.swift <<'SWIFT'
import CoreAudio
import Foundation
func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain) }
var a = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size)
var ids = [AudioObjectID](repeating: 0, count: Int(size) / 4); AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids)
var found = false
for id in ids {
    var n = address(kAudioObjectPropertyName), s: UInt32 = 8, name: Unmanaged<CFString>?; AudioObjectGetPropertyData(id, &n, 0, nil, &s, &name)
    let title = name?.takeRetainedValue() as String? ?? "?"; print("ci-audio: device \(id) \(title)")
    guard title == "BlackHole 2ch" else { continue }
    found = true; var rate = 48000.0, r = address(kAudioDevicePropertyNominalSampleRate); AudioObjectSetPropertyData(id, &r, 0, nil, 8, &rate)
    var d = id; for sel in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice] { var o = address(sel); print("ci-audio: select", AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &o, 0, nil, 4, &d)) }
}
exit(found ? 0 : 1)
SWIFT
swift build/select.swift
# Without the permission macOS shows its dialog and Core Audio blocks. The app must still quit when asked.
APP=build/dd/Build/Products/Debug/SONORA.app
SONORA_DATA_DIR="$(mktemp -d)" "$APP/Contents/MacOS/SONORA" & PID=$!
sleep 8; osascript -e 'tell application id "app.sonora.SONORA" to quit' || echo "ci-audio: quit event failed"
for i in $(seq 50); do kill -0 $PID 2>/dev/null || break; sleep 0.1; done
if kill -0 $PID 2>/dev/null; then echo "ci-audio: error: app does not quit while the permission dialog is open"; kill -9 $PID; else echo "ci-audio: app quits while the permission dialog is open (about $((i * 100)) ms)"; fi
wait $PID 2>/dev/null || true
for DB in "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "/Library/Application Support/com.apple.TCC/TCC.db"; do
  COLS=$(sudo sqlite3 "$DB" "select group_concat(name) from pragma_table_info('access')"); echo "ci-audio: tcc columns $COLS"
  for S in kTCCServiceAudioCapture kTCCServiceMicrophone kTCCServiceScreenCapture; do
    for C in "0|app.sonora.SONORA" "1|/bin/bash" "1|$PWD/build/dd/Build/Products/Debug/SONORA.app/Contents/MacOS/SONORA" "0|com.apple.dt.Xcode" "0|com.apple.dt.xctest.tool"; do
      sudo sqlite3 "$DB" "insert or replace into access(service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier,flags) values('$S','${C#*|}',${C%%|*},2,3,1,'UNUSED',0)" || echo "ci-audio: could not grant $S to $C"
    done
  done
done
sudo killall tccd || true; sleep 1
DMG=$(ls build/SONORA-*.dmg 2>/dev/null | head -1 || true)
if [[ -n "$DMG" ]]; then M=$(mktemp -d); hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$M" >/dev/null; ditto "$M/SONORA.app" /Applications/SONORA.app; hdiutil detach "$M" >/dev/null; echo "ci-audio: installed the app from $DMG"; fi
TEST_RUNNER_SONORA_APP=/Applications/SONORA.app TEST_RUNNER_SONORA_E2E=1 xcodebuild test-without-building -project SONORA.xcodeproj -scheme SONORA -destination 'platform=macOS,arch=arm64' -derivedDataPath build/dd -only-testing:SONORATests/SystemAudioTests
