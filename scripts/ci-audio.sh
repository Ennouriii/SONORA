#!/bin/bash
# End-to-end audio tests on a disposable CI machine. No extra audio driver is installed: SONORA and the tests use
# only macOS audio taps. The one thing changed is the system-audio permission, which a user grants in a dialog.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == "true" ]] || { echo "ci-audio: refuses to change privacy settings outside CI. On your own Mac, run the SystemAudioTests with TEST_RUNNER_SONORA_E2E=1 and allow the permission dialog."; exit 1; }
# Before permission is granted, macOS shows its dialog and Core Audio blocks. The app must still quit when asked.
APP=build/dd/Build/Products/Debug/SONORA.app
# Started like from Finder, so that macOS asks for SONORA itself.
open -n --env SONORA_DATA_DIR="$(mktemp -d)" "$APP"
sleep 8; PID=$(pgrep -x SONORA | head -1); mkdir -p build/ci/shots; screencapture -x build/ci/shots/permission.png || true
osascript -e 'with timeout of 5 seconds' -e 'tell application id "app.sonora.SONORA" to quit' -e 'end timeout' || echo "ci-audio: quit event failed"
for i in $(seq 50); do kill -0 $PID 2>/dev/null || break; sleep 0.1; done
if kill -0 $PID 2>/dev/null; then echo "ci-audio: error: app does not quit while the permission dialog is open"; sample $PID 1 -mayDie 2>/dev/null | head -60; kill -9 $PID; else echo "ci-audio: app quits while the permission dialog is open"; fi
for DB in "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "/Library/Application Support/com.apple.TCC/TCC.db"; do
  for C in "0|app.sonora.SONORA" "1|/bin/bash"; do
    sudo sqlite3 "$DB" "insert or replace into access(service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier,flags) values('kTCCServiceAudioCapture','${C#*|}',${C%%|*},2,3,1,'UNUSED',0)" || echo "ci-audio: could not grant access to $C"
  done
done
# The dialog above was never answered. Restart the audio service, which would otherwise keep waiting for it.
sudo killall tccd coreaudiod || true; sleep 3
DMG=$(ls build/SONORA-*.dmg 2>/dev/null | head -1 || true)
if [[ -n "$DMG" ]]; then M=$(mktemp -d); hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$M" >/dev/null; ditto "$M/SONORA.app" /Applications/SONORA.app; hdiutil detach "$M" >/dev/null; echo "ci-audio: installed the app from $DMG"; fi
if [[ "${LOOPBACK:-0}" == 1 ]]; then      # test equipment for one experiment; the app never needs a driver
  for DB in "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "/Library/Application Support/com.apple.TCC/TCC.db"; do sudo sqlite3 "$DB" "insert or replace into access(service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier,flags) values('kTCCServiceMicrophone','/bin/bash',1,2,3,1,'UNUSED',0)" || true; done
  brew install --cask blackhole-2ch 2>&1 | tail -2 | sed 's/^/ci-audio: /'; sudo killall tccd coreaudiod || true; sleep 4
  swiftc -O scripts/ci-loopback.swift -o /tmp/ci-loopback; /tmp/ci-loopback prepare; /tmp/ci-loopback record /tmp/loop.raw & sleep 2; ls -la /tmp/loop.raw | sed 's/^/ci-audio: /'
fi
T=(); for t in ${ONLY:-all}; do [[ $t == all ]] && T+=(-only-testing:SONORATests/SystemAudioTests) || T+=("-only-testing:SONORATests/SystemAudioTests/$t"); done
TEST_RUNNER_SONORA_APP=/Applications/SONORA.app TEST_RUNNER_SONORA_PROBE="${PROBE:-0}" TEST_RUNNER_SONORA_E2E=1 xcodebuild test-without-building -project SONORA.xcodeproj -scheme SONORA -destination 'platform=macOS,arch=arm64' -derivedDataPath build/dd "${T[@]}" \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 90 -maximum-test-execution-time-allowance 600 || R=$?
killall ci-loopback 2>/dev/null || true
cp /tmp/window-sample.txt build/ci/window-sample.txt 2>/dev/null || true
exit ${R:-0}
