#!/bin/sh
# Model tests and isolated app-update fixtures (no Xcode project needed).
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/lidward-app-tests.XXXXXXXX")
cleanup() {
  for binary in menus brightness-policy brightness-session status updates; do
    rm -f "$out/$binary"
  done
  rmdir "$out"
}
trap cleanup EXIT
if [ "${1-}" = --menus ]; then
  # Dispatch real NSMenu actions to a recorder, with no service or device access.
  swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos26.0 \
    Lidward/Models/*.swift Lidward/Services/*.swift Lidward/Stores/*.swift \
    Lidward/Support/*.swift Lidward/Views/*.swift tests/menus.swift -o "$out/menus"
  "$out/menus"
  exit 0
fi
python3 -B tests/test_design.py
# Only two app files may contain unsafe code: DisplayServices has no public
# API (Brightness.swift), and renamex_np has no safe wrapper (FileSwap.swift).
# The build makes every use explicit.
allowed='^Lidward/Services/(Brightness|FileSwap)\.swift$'
outside=$(grep -rlw unsafe Lidward --include='*.swift' | grep -Ev "$allowed" || true)
if [ -n "$outside" ]; then
  echo "FAIL  unsafe code outside Brightness.swift and FileSwap.swift: $outside"
  exit 1
fi
echo "PASS  unsafe code only in Brightness.swift and FileSwap.swift"
swiftc Lidward/Services/BrightnessPolicy.swift tests/brightness-policy/main.swift -o "$out/brightness-policy"
"$out/brightness-policy"
swiftc Lidward/Services/BrightnessPolicy.swift Lidward/Services/BrightnessSession.swift \
  Lidward/Models/DaemonStatus.swift Lidward/Services/LidwardCLI.swift \
  tests/brightness-session/main.swift -o "$out/brightness-session"
"$out/brightness-session"
swiftc Lidward/Models/DaemonStatus.swift Lidward/Models/LogEvent.swift Lidward/Services/LidwardCLI.swift Lidward/Support/MenuBarIcon.swift tests/status/main.swift -o "$out/status"
"$out/status"
swiftc Lidward/Services/LidwardCLI.swift Lidward/Services/AppUpdate.swift Lidward/Services/FileSwap.swift \
  tests/updates/main.swift -o "$out/updates"
"$out/updates"
