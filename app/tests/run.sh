#!/bin/sh
# Model tests and isolated app-update fixtures (no Xcode project needed).
#   run.sh --panel [folder]   the real windows; saves pictures of them there
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/lidward-app-tests.XXXXXXXX")
cleanup() {
  for binary in panel brightness-policy brightness-session status updates wifi; do
    rm -f "$out/$binary"
  done
  rmdir "$out"
}
trap cleanup EXIT
if [ "${1-}" = --panel ]; then
  # Send real clicks to a recorder, with no service or device access.
  shift
  sources=$(ls Lidward/*/*.swift | grep -v '^Lidward/App/')
  flags="-swift-version 5 -parse-as-library -target arm64-apple-macos26.0"
  swiftc $flags -typecheck $sources tools/make-icon.swift
  swiftc $flags $sources tests/panel/*.swift -o "$out/panel"
  "$out/panel" "$@"
  exit 0
fi
(cd .. && sh app/tools/release.sh compile)
echo "PASS  release verifier compiles"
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
status="Lidward/Models/DaemonStatus.swift Lidward/Models/Reading.swift Lidward/Models/StatusText.swift Lidward/Models/KeepMode.swift"
swiftc Lidward/Services/BrightnessPolicy.swift tests/brightness-policy/main.swift -o "$out/brightness-policy"
"$out/brightness-policy"
swiftc Lidward/Services/BrightnessPolicy.swift Lidward/Services/BrightnessSession.swift \
  $status Lidward/Services/LidwardCLI.swift Lidward/Support/Language.swift \
  tests/brightness-session/main.swift -o "$out/brightness-session"
"$out/brightness-session"
swiftc $status Lidward/Models/Choice.swift Lidward/Models/LogEvent.swift \
  Lidward/Services/LidwardCLI.swift Lidward/Services/ScreenLock.swift Lidward/Support/Language.swift \
  tests/status/main.swift -o "$out/status"
"$out/status"
swiftc Lidward/Services/WiFi.swift tests/wifi/main.swift -o "$out/wifi"
"$out/wifi"
swiftc Lidward/Services/LidwardCLI.swift Lidward/Services/AppUpdate.swift Lidward/Services/FileSwap.swift \
  Lidward/Support/Language.swift tests/updates/main.swift -o "$out/updates"
"$out/updates"
