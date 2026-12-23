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
APP=build/dd/Build/Products/Debug/SONORA.app; DATA=$(mktemp -d)
# macOS 26 ignores the permission granted to the app by ci-audio.sh. Started from this shell, it uses the shell's.
if [[ $(sw_vers -productVersion) == 26.* ]]; then SONORA_SNAPSHOTS="$1" SONORA_DATA_DIR="$DATA" "$APP/Contents/MacOS/SONORA" >/tmp/shots.txt 2>/dev/null &
else open -n --stdout /tmp/shots.txt --env SONORA_SNAPSHOTS="$1" --env SONORA_DATA_DIR="$DATA" "$APP"; fi
sleep 6; screencapture -x "$1/desktop.png"
PID=$(pgrep -x SONORA | head -1); [[ -n "$PID" ]] || { echo "app did not start"; exit 0; }
for _ in $(seq 270); do kill -0 $PID 2>/dev/null || break; sleep 1; done
if kill -0 $PID 2>/dev/null; then echo "still running after 270 s"; sample $PID 2 -mayDie | head -60; kill -9 $PID; fi
ls -la "$1"
grep MEASURED /tmp/shots.txt; cp "$1/latency-report.txt" "$(dirname "$1")/" 2>/dev/null
for f in "$1"/*.png; do sips -Z 1400 "$f" >/dev/null 2>&1; done; ls ~/Library/Logs/DiagnosticReports 2>/dev/null
CR=$(ls -t ~/Library/Logs/DiagnosticReports/SONORA* 2>/dev/null | head -1); [[ -n "$CR" ]] && head -c 6000 "$CR"
exit 0
