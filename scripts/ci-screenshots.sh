#!/bin/bash
# Renders every screen of a debug build to PNG. Usage: ci-screenshots.sh <folder>
set -uo pipefail
mkdir -p "$1"
# Something to look at: filtered noise with a slow pulse, played by afplay.
python3 - <<'PY'
import array, math, random, wave
random.seed(4); rate = 48000; out = array.array("h"); a = b = c = d = 0.0
for i in range(rate * 60):
    w, v = random.gauss(0, 1), random.gauss(0, 1); a += 0.02 * (w - a); b += 0.25 * (w - b); c += 0.02 * (v - c); d += 0.3 * (v - d)
    e = 0.55 + 0.45 * math.exp(-((i / rate * 2) % 1) * 4); bass = 0.18 * math.sin(2 * math.pi * 55 * i / rate) * e
    out.append(int(max(-1, min(1, bass + e * (a * 0.9 + b * 0.10))) * 32000)); out.append(int(max(-1, min(1, bass + e * (c * 0.8 + a * 0.3 + d * 0.09))) * 32000))
f = wave.open("/tmp/program.wav", "wb"); f.setnchannels(2); f.setsampwidth(2); f.setframerate(rate); f.writeframes(out.tobytes())
PY
(for _ in 1 2 3 4 5; do afplay /tmp/program.wav; done) & PLAYER=$!; trap 'kill $PLAYER 2>/dev/null; killall afplay 2>/dev/null' EXIT
defaults write -g AppleShowScrollBars -string WhenScrolling      # as with a trackpad
APP=build/dd/Build/Products/Debug/SawTone.app; DATA=$(mktemp -d)
open -n --stdout /tmp/shots.txt --env SAWTONE_SNAPSHOTS="$1" --env SAWTONE_DATA_DIR="$DATA" "$APP"
# macOS 26 ignores the permission that ci-audio.sh grants, so it is granted in the dialog, like a user does.
if [[ $(sw_vers -productVersion) == 26.* ]]; then /tmp/ci-allow "another build of the app"; fi
sleep 6; screencapture -x "$1/desktop.png"
PID=$(pgrep -x SawTone | head -1); [[ -n "$PID" ]] || { echo "app did not start"; exit 0; }
for _ in $(seq 330); do kill -0 $PID 2>/dev/null || break; sleep 1; done
if kill -0 $PID 2>/dev/null; then echo "still running after 330 s"; sample $PID 2 -mayDie | head -60; kill -9 $PID; fi
ls -la "$1"
grep MEASURED /tmp/shots.txt; cp "$1/latency-report.txt" "$(dirname "$1")/" 2>/dev/null
sips -Z 1400 "$1/desktop.png" >/dev/null 2>&1; ls ~/Library/Logs/DiagnosticReports 2>/dev/null
CR=$(ls -t ~/Library/Logs/DiagnosticReports/SawTone* 2>/dev/null | head -1); [[ -n "$CR" ]] && head -c 6000 "$CR"
exit 0
