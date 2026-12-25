#!/bin/bash
# Publishes logs, screenshots and the DMG through the GitHub API as a "SawTone report" check.
set -uo pipefail
OUT="$1"; R="build/report.txt"; : > "$R"
blob() { base64 -i "$1" | tr -d '\n' > build/b64; jq -n --rawfile c build/b64 '{content:$c,encoding:"base64"}' > build/blob.json; gh api "repos/$GITHUB_REPOSITORY/git/blobs" --input build/blob.json --jq .sha; }
section() { printf '\n== %s ==\n' "$1" >> "$R"; }
section versions; cat "$OUT/versions.txt" >> "$R"
section kernel; tail -n 25 "$OUT/kernel.txt" >> "$R" 2>&1; grep -E "passed|ERROR|runtime error" "$OUT/kernel-sanitized.txt" >> "$R" 2>&1
section compile; grep -E "error:|\*\* " "$OUT/compile.txt" 2>/dev/null | sed "s#$GITHUB_WORKSPACE/##" | sort -u | head -150 >> "$R"; grep -E "warning:" "$OUT/compile.txt" 2>/dev/null | sed "s#$GITHUB_WORKSPACE/##" | sort -u | head -60 >> "$R"
section unit; grep -E "error:|MEASURED|Executed|\*\* |Crash|crash" "$OUT/unit.txt" 2>/dev/null | sed "s#$GITHUB_WORKSPACE/##" | head -120 >> "$R"
section screenshots; grep MEASURED "$OUT/screenshots.txt" >> "$R" 2>/dev/null; tail -n 20 "$OUT/screenshots.txt" >> "$R" 2>/dev/null
section permission; cat "$OUT/permission.txt" >> "$R" 2>/dev/null
section audio; grep -E "error:|MEASURED|Executed|Test Case.*(passed|failed|skipped)|\*\* |ci-audio|rash" "$OUT/audio.txt" 2>/dev/null | grep -v com.apple.linkd | sed "s#$GITHUB_WORKSPACE/##" | head -150 >> "$R"
section dmg; tail -n 25 "$OUT/dmg.txt" >> "$R" 2>/dev/null
section files
for f in "$OUT"/*.txt "$OUT"/shots/*.png build/SawTone-*.dmg; do [[ -s "$f" ]] && echo "$(blob "$f") $(basename "$f")" >> "$R"; done
cut -c1-900 "$R" | head -c 60000 > build/report-short.txt; cat build/report-short.txt >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
jq -n --rawfile t build/report-short.txt --arg sha "$GITHUB_SHA" --arg name "${REPORT:-SawTone report}" '{name:$name,head_sha:$sha,status:"completed",conclusion:"neutral",output:{title:$name,summary:"Build, test and measurement results",text:$t}}' | gh api "repos/$GITHUB_REPOSITORY/check-runs" --input - --jq .id
