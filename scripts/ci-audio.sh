#!/bin/bash
# End-to-end audio tests on a disposable CI machine. No extra audio driver is installed: SawTone and the tests use
# only macOS audio taps. The one thing changed is the system-audio permission, which a user grants in a dialog.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == "true" ]] || { echo "ci-audio: refuses to change privacy settings outside CI. On your own Mac, run the SystemAudioTests with TEST_RUNNER_SAWTONE_E2E=1 and allow the permission dialog."; exit 1; }
# Before permission is granted, macOS shows its dialog and Core Audio blocks. The app must still quit when asked.
APP=build/dd/Build/Products/Debug/SawTone.app
# Started like from Finder, so that macOS asks for SawTone itself.
open -n --env SAWTONE_DATA_DIR="$(mktemp -d)" "$APP"
sleep 8; PID=$(pgrep -x SawTone | head -1); mkdir -p build/ci/shots; screencapture -x build/ci/shots/permission.png || true
osascript -e 'with timeout of 5 seconds' -e 'tell application id "app.sawtone.SawTone" to quit' -e 'end timeout' || echo "ci-audio: quit event failed"
for i in $(seq 50); do kill -0 $PID 2>/dev/null || break; sleep 0.1; done
if kill -0 $PID 2>/dev/null; then echo "ci-audio: error: app does not quit while the permission dialog is open"; sample $PID 1 -mayDie 2>/dev/null | head -60; kill -9 $PID; else echo "ci-audio: app quits while the permission dialog is open"; fi
for DB in "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "/Library/Application Support/com.apple.TCC/TCC.db"; do
  for C in "0|app.sawtone.SawTone" "1|/bin/bash"; do
    sudo sqlite3 "$DB" "insert or replace into access(service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier,flags) values('kTCCServiceAudioCapture','${C#*|}',${C%%|*},2,3,1,'UNUSED',0)" || echo "ci-audio: could not grant access to $C"
  done
done
# The dialog above was never answered. Restart the audio service, which would otherwise keep waiting for it.
sudo killall tccd coreaudiod || true; sleep 3
DMG=$(ls build/SawTone-*.dmg 2>/dev/null | head -1 || true)
if [[ -n "$DMG" ]]; then M=$(mktemp -d); hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$M" >/dev/null; ditto "$M/SawTone.app" /Applications/SawTone.app; hdiutil detach "$M" >/dev/null; echo "ci-audio: installed the app from $DMG"; fi
T=(); for t in ${ONLY:-all}; do [[ $t == all ]] && T+=(-only-testing:SawToneTests/SystemAudioTests) || T+=("-only-testing:SawToneTests/SystemAudioTests/$t"); done
TEST_RUNNER_SAWTONE_APP=/Applications/SawTone.app TEST_RUNNER_SAWTONE_E2E=1 xcodebuild test-without-building -project SawTone.xcodeproj -scheme SawTone -destination 'platform=macOS,arch=arm64' -derivedDataPath build/dd "${T[@]}" ${AGAIN:-} \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 90 -maximum-test-execution-time-allowance 600 || R=$?
cp /tmp/window-sample.txt build/ci/window-sample.txt 2>/dev/null || true
exit ${R:-0}
