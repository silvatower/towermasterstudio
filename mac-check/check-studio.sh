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

# 4. Started directly, so its output and exit code are kept, then used: make a project, search, build and play it.
settings="$HOME/Library/Application Support/TowerMaster"; games="$HOME/Documents/MacCheck"
mkdir -p "$settings" "$games"
printf '{"LastProjectFolder":"%s","lastProjectFolder":"%s"}' "$games" "$games" > "$settings/settings.json"

# Runs AppleScript lines against the Studio's process. $1 = step name, the rest = lines inside its "tell process".
act() {
  local step=$1 line args=(); shift
  for line in "$@"; do args+=(-e "$line"); done
  osascript -e 'tell application "System Events"' -e "tell (first process whose unix id is $pid)" -e 'set frontmost to true' \
    "${args[@]}" -e 'end tell' -e 'end tell' >> "$out/using-it-script.txt" 2>&1 || say "using it: step '$step' could not be done"
  sleep 2; shot "use-$step"
  kill -0 "$pid" 2>/dev/null || { say "using it: CLOSED BY ITSELF at step '$step'"; return 1; }
}
# Clicks with the real mouse pointer, like a person: asking the accessibility system to press a button instead also
# presses disabled ones, which closes the Studio (an Avalonia fault no mouse can reach).
# $1 = step name, $2 = class of the thing to click (button, text field), $3 = its name, or "" for the first one.
press() {
  local at
  at=$(osascript -e 'tell application "System Events"' -e "tell (first process whose unix id is $pid)" -e 'set frontmost to true' \
    -e 'repeat with e in (get entire contents of window 1)' -e "if class of e is $2 and (\"$3\" is \"\" or name of e is \"$3\") then" \
    -e 'set p to position of e' -e 'set s to size of e' \
    -e 'return ((item 1 of p) + (item 1 of s) div 2 as text) & " " & ((item 2 of p) + (item 2 of s) div 2 as text)' \
    -e 'end if' -e 'end repeat' -e 'end tell' -e 'end tell' 2>> "$out/using-it-script.txt")
  [ -n "$at" ] || { say "using it: step '$1' found no $2 '$3'"; shot "use-$1"; return 1; }
  osascript -l JavaScript -e 'ObjC.import("CoreGraphics"); function run(a) { const p = $.CGPointMake(+a[0], +a[1]);
    for (const e of [$.kCGEventMouseMoved, $.kCGEventLeftMouseDown, $.kCGEventLeftMouseUp]) {
      $.CGEventPost($.kCGHIDEventTap, $.CGEventCreateMouseEvent($(), e, p, $.kCGMouseButtonLeft)); delay(0.15); } }' $at \
    >> "$out/using-it-script.txt" 2>&1
  act "$1" 'delay 0.1'
}

use_it() {
  press 1-new-project button "New Project…" &&
  press 2-name-box "text field" "" &&
  act 3-name 'keystroke "MacCheck"' &&
  press 4-create button "Create" &&
  act 5-search 'keystroke "k" using command down' 'delay 2' 'keystroke "palette"' &&
  act 6-close-search 'key code 53' &&
  act 7-build-and-play 'key code 96' &&
  watch "$pid" 25 playing
}
"$exe" > "$out/using-it-output.txt" 2>&1 & pid=$!
if watch "$pid" 12 direct; then use_it || failed=1; else failed=1; fi
[ -d "$games/MacCheck" ] && say "using it: the project was made" || say "using it: NO PROJECT was made (look at the screenshots)"
if kill -0 "$pid" 2>/dev/null; then kill "$pid"; wait "$pid" 2>/dev/null
else wait "$pid"; say "using it: exit code $?"; fi

# 5. Downloaded with a browser: macOS marks the file and, as the Studio is not notarized, shows its warning. That is
# expected; the words matter ("could not verify" can be allowed in System Settings, "is damaged" cannot).
mkdir "$work/downloaded"
ditto -x -k "$work/$zip" "$work/downloaded"
xattr -r -w com.apple.quarantine "0083;$(printf %x "$(date +%s)");Safari;$(uuidgen)" "$work/downloaded/TowerMaster.app"
open "$work/downloaded/TowerMaster.app" > "$out/downloaded.txt" 2>&1 & opener=$!   # waits for an answer to the warning
sleep 15; shot downloaded; kill $opener 2>/dev/null
pgrep -fl "downloaded/TowerMaster.app" > /dev/null && say "downloaded copy: started (the warning may still be up, see downloaded.png)" || say "downloaded copy: macOS held it back (see downloaded.png)"
pkill -f "downloaded/TowerMaster.app"

# 6. What macOS and the Studio wrote down about it. A crash report takes a moment to appear.
sleep 10
for r in "$reports"/TowerMaster*; do [ -e "$r" ] && { cp "$r" "$out/"; say "Crash report: $(basename "$r")"; failed=1; }; done
cp -R "$HOME/Library/Application Support/TowerMaster/logs" "$out/studio-logs" 2>/dev/null && say "The Studio wrote its own crash log."
log show --last 5m --style compact --predicate 'process == "TowerMaster" OR eventMessage CONTAINS "TowerMaster"' \
  2>/dev/null | tail -3000 > "$out/system-log.txt"
[ -s "$out/using-it-output.txt" ] && { echo "--- the Studio's output"; tail -60 "$out/using-it-output.txt"; }
rm -rf "$work"
[ $failed -eq 0 ] && say "RESULT: the Studio stays open" || say "RESULT: PROBLEM FOUND"
exit $failed
