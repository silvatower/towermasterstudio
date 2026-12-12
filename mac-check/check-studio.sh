#!/bin/bash
# Opens a released TowerMaster Studio on a real Mac, uses it for a minute and keeps what happened.
#
#   check-studio.sh <release tag, e.g. v0.1.126> <outDir>
#
# Writes to <outDir>: screenshots, the app's output, its logs, the system log about it and any crash report.
# Exit code: 0 = the Studio stayed open, 1 = it did not start or closed by itself.
set -uo pipefail
tag=${1:?release tag}; out=${2:?output folder}
case "$(uname -m)" in arm64) zip=TowerMaster-macos-arm64.zip ;; *) zip=TowerMaster-macos-x64.zip ;; esac
mkdir -p "$out"; out=$(cd "$out" && pwd)
work=$(mktemp -d); app="$work/TowerMaster.app"; exe="$app/Contents/MacOS/TowerMaster"
reports="$HOME/Library/Logs/DiagnosticReports"
failed=0

say() { echo "$*" | tee -a "$out/summary.txt"; }
shot() { screencapture -x "$out/$1.png" 2>/dev/null || say "(no screenshot: $1)"; }

say "Mac: macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)), $(uname -m)"
say "Studio: $tag, $zip"
curl -fsSL --retry 3 -o "$work/$zip" \
  "https://github.com/silvatower/towermasterstudio/releases/download/$tag/$zip" || { say "FAILED: no download"; exit 1; }
ditto -x -k "$work/$zip" "$work"

# 1. Is the bundle one macOS accepts as undamaged?
if codesign --verify --deep --strict --verbose=2 "$app" > "$out/codesign.txt" 2>&1; then say "Signature: valid"
else say "Signature: NOT VALID"; cat "$out/codesign.txt"; failed=1; fi
spctl --assess --verbose=4 "$app" > "$out/gatekeeper.txt" 2>&1   # refused is expected: it is not notarized
say "Gatekeeper: $(tr '\n' ' ' < "$out/gatekeeper.txt")"

# 2. The built-in check, which opens no window.
"$exe" --verify-startup > "$out/verify-startup.txt" 2>&1; code=$?
say "--verify-startup: exit code $code, $(tail -1 "$out/verify-startup.txt")"
[ $code -eq 0 ] || failed=1

# Watches a running Studio; says when and how it closed if it does. $1 = process id, $2 = seconds, $3 = run name
watch() {
  local i
  for ((i = 1; i <= $2; i++)); do
    sleep 1
    if ! kill -0 "$1" 2>/dev/null; then say "$3: CLOSED BY ITSELF after about $i s"; return 1; fi
    case $i in 3|10|25) shot "$3-$i-s"; say "$3: open at $i s, $(($(ps -o rss= -p "$1") / 1024)) MB" ;; esac
  done
  shot "$3-end"; say "$3: still open after $2 s, $(($(ps -o rss= -p "$1") / 1024)) MB"
}

# 3. Opened the way a person does, from Finder, and left alone.
open "$app" || { say "open: refused"; failed=1; }
sleep 1; pid=$(pgrep -f "$exe" | head -1)
if [ -z "$pid" ]; then say "finder: did not start"; failed=1
else watch "$pid" 45 finder || failed=1; pkill -f "$exe"; sleep 3; fi

# 4. Started directly, so its output and exit code are kept, then typed into: the command palette is a text field.
"$exe" > "$out/typing-output.txt" 2>&1 & pid=$!
if watch "$pid" 12 typing; then
  osascript -e 'tell application "System Events"' \
            -e 'set frontmost of (first process whose unix id is '"$pid"') to true' -e 'delay 1' \
            -e 'keystroke "k" using command down' -e 'delay 2' -e 'keystroke "new project"' -e 'end tell' \
            > "$out/typing-script.txt" 2>&1 || say "typing: macOS did not allow the test to type: $(cat "$out/typing-script.txt")"
  watch "$pid" 20 typed || failed=1
else failed=1; fi
if kill -0 "$pid" 2>/dev/null; then kill "$pid"; wait "$pid" 2>/dev/null
else wait "$pid"; say "typing: exit code $?"; fi

# 5. What macOS and the Studio wrote down about it. A crash report takes a moment to appear.
sleep 10
for r in "$reports"/TowerMaster*; do [ -e "$r" ] && { cp "$r" "$out/"; say "Crash report: $(basename "$r")"; failed=1; }; done
cp -R "$HOME/Library/Application Support/TowerMaster/logs" "$out/studio-logs" 2>/dev/null && say "The Studio wrote its own crash log."
log show --last 5m --style compact --predicate 'process == "TowerMaster" OR eventMessage CONTAINS "TowerMaster"' \
  2>/dev/null | tail -3000 > "$out/system-log.txt"
[ -s "$out/typing-output.txt" ] && { echo "--- the Studio's output"; tail -60 "$out/typing-output.txt"; }
rm -rf "$work"
[ $failed -eq 0 ] && say "RESULT: the Studio stays open" || say "RESULT: PROBLEM FOUND"
exit $failed
