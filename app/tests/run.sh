#!/bin/sh
# Model tests and isolated app-update fixtures (no Xcode project needed).
#   run.sh --panel [folder [part ...]]   the real windows; saves pictures of them
#                                        there. "pictures" alone doesn't test.
set -eu
folder=
[ -z "${2-}" ] || { mkdir -p "$2"; folder=$(cd "$2" && pwd); }
cd "$(dirname "$0")/.."
out=$(mktemp -d "${TMPDIR:-/tmp}/lidward-app-tests.XXXXXXXX")
cleanup() {
  for binary in panel brightness-policy brightness-session status updates wifi; do
    rm -f "$out/$binary" "$out/$binary.log"
  done
  rmdir "$out"
}
trap cleanup EXIT
if [ "${1-}" = --panel ]; then
  # Send real clicks to a recorder, with no service or device access.
  shift
  sources=$(ls Lidward/*/*.swift | grep -v '^Lidward/App/')
  flags="-swift-version 5 -parse-as-library -target arm64-apple-macos26.0"
  swiftc $flags -typecheck Lidward/Support/Palette.swift tools/make-icon.swift &
  pids=$!
  swiftc -j 8 $flags $sources tests/panel/*.swift -o "$out/panel"
  if [ $# -gt 1 ]; then shift; else set -- looks panel general awake safety window ${folder:+pictures}; fi
  for part; do
    "$out/panel" "$part" "$folder" &
    pids="$pids $!"
  done
  for pid in $pids; do wait "$pid"; done
  exit 0
fi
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
status="Lidward/Models/DaemonStatus.swift Lidward/Models/Reading.swift Lidward/Models/StatusText.swift Lidward/Models/Choice.swift Lidward/Models/Options.swift Lidward/Support/Icon.swift"
# The tests don't depend on each other.
(cd .. && sh app/tools/release.sh compile && echo "PASS  release verifier compiles") &
pids=$!
build() {
  name=$1
  shift
  { swiftc -wmo "$@" -o "$out/$name" && "$out/$name" > "$out/$name.log"; } &
  pids="$pids $!"
}
build brightness-policy Lidward/Services/BrightnessPolicy.swift tests/brightness-policy/main.swift
build brightness-session Lidward/Services/BrightnessPolicy.swift Lidward/Services/BrightnessSession.swift \
  $status Lidward/Services/LidwardCLI.swift Lidward/Support/Language.swift tests/brightness-session/main.swift
build status $status Lidward/Models/LogEvent.swift Lidward/Models/Notice.swift Lidward/Models/Trace.swift \
  Lidward/Support/AppLog.swift Lidward/Support/Preferences.swift Lidward/Services/LidwardCLI.swift Lidward/Services/LogExport.swift Lidward/Services/ScreenLock.swift \
  Lidward/Support/Language.swift tests/status/main.swift
build wifi Lidward/Services/WiFi.swift tests/wifi/main.swift
build updates Lidward/Services/LidwardCLI.swift Lidward/Services/AppUpdate.swift Lidward/Services/FileSwap.swift \
  Lidward/Support/Language.swift tests/updates/main.swift
sh tests/handoff.sh compile &
pids="$pids $!"
failed=0
for pid in $pids; do wait "$pid" || failed=1; done
cat "$out"/*.log
exit $failed
