#!/bin/bash
# Builds and runs the DSP kernel tests without Xcode. Works on macOS and Linux.
# Usage: scripts/test-kernel.sh [--sanitize]
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${TMPDIR:-/tmp}/sawtone-kernel-tests"
FLAGS=(-std=c++17 -O2 -Wall -Wextra)
[[ "${1:-}" == "--sanitize" ]] && FLAGS=(-std=c++17 -O1 -g -Wall -Wextra -fsanitize=address,undefined -fno-omit-frame-pointer)
[[ "$(uname)" == "Darwin" ]] && FLAGS+=(-framework Accelerate)
c++ --version | grep -q clang || FLAGS+=(-Wno-mismatched-new-delete -Wno-misleading-indentation)
INCLUDES=(); for d in AudioEngine Filters DSP Equalizer Effects SpatialAudio; do INCLUDES+=("-ISawTone/$d"); done
c++ "${INCLUDES[@]}" SawTone/AudioEngine/SawToneKernel.cpp SawTone/Filters/Biquad.cpp Tests/Kernel/kernel_tests.cpp "${FLAGS[@]}" -o "$OUT"
"$OUT"
