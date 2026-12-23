#!/bin/bash
# Renders every screen of a debug build to PNG. Usage: ci-screenshots.sh <folder>
set -uo pipefail
mkdir -p "$1"; APP=build/dd/Build/Products/Debug/SONORA.app/Contents/MacOS/SONORA
SONORA_SNAPSHOTS="$1" SONORA_DATA_DIR="$(mktemp -d)" "$APP" & PID=$!
for _ in $(seq 90); do kill -0 $PID 2>/dev/null || break; sleep 1; done
if kill -0 $PID 2>/dev/null; then echo "still running after 90 s"; sample $PID 2 -mayDie | head -60; kill -9 $PID; fi
wait $PID; echo "exit code $?"; ls -la "$1"
for f in "$1"/*.png; do sips -Z 1400 "$f" >/dev/null 2>&1; done; ls ~/Library/Logs/DiagnosticReports 2>/dev/null
CR=$(ls -t ~/Library/Logs/DiagnosticReports/SONORA* 2>/dev/null | head -1); [[ -n "$CR" ]] && head -c 6000 "$CR"
exit 0
