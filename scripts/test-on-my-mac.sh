#!/usr/bin/env bash
# Runs the real-input test on your own Mac. Takes over the keyboard and mouse for ~4 minutes.
# Needs: Tiles running and allowed in Accessibility, and Terminal allowed in Accessibility.
set -euo pipefail
cd "$(dirname "$0")/.."

if pgrep -x TextEdit >/dev/null || [ "$(osascript -e 'tell application "Finder" to count Finder windows')" != "0" ]; then
  echo "Please quit TextEdit and close all Finder windows first (the test counts them), then run this again."
  exit 1
fi

docs="$(mktemp -d)"
for i in 1 2 3; do printf 'Tiles test %s\n' "$i" > "$docs/doc$i.txt"; done
open /Applications/Tiles.app
open -a TextEdit "$docs/doc1.txt" "$docs/doc2.txt" "$docs/doc3.txt"
open "$HOME"
sleep 4

mkdir -p out
# Clean up after ourselves: close the test documents without saving, so TextEdit
# doesn't reopen them next time, and delete them. Your Tiles settings come back even if you stop halfway.
settings="$HOME/.config/tiles/config.json"
cp "$settings" "$docs/config.json" 2>/dev/null || true
cleanup() {
  if [ -f "$docs/config.json" ]; then cp "$docs/config.json" "$settings"; fi
  osascript -e 'tell application "TextEdit" to close (every document whose path contains "'"$docs"'") saving no' >/dev/null 2>&1 || true
  osascript -e 'tell application "TextEdit" to if (count of documents) is 0 then quit' >/dev/null 2>&1 || true
  rm -rf "$docs" "${TMPDIR:-/tmp}/rule-test.txt"
}
trap cleanup EXIT
swiftc -O scripts/e2e.swift -o "$docs/tiles-e2e"
# A pretend monitor for the plug-in and unplug tests. They're skipped if it can't be built.
clang -fobjc-arc -framework AppKit -framework CoreGraphics scripts/virtual-display.m -o "$docs/virtual-display" 2>/dev/null || true
"$docs/tiles-e2e"
