#!/bin/sh
# Every check before a commit, side by side. Keeps the output of what failed.
#   check.sh [folder]   also saves pictures of the windows there
[ $# = 0 ] || { mkdir -p "$1" && set -- "$(cd "$1" && pwd)"; } || exit
cd "$(dirname "$0")/.." || exit
out=$(mktemp -d "${TMPDIR:-/tmp}/lidward-check.XXXXXXXX")
check() {
  log=$out/$1
  {
    if "$@" > "$log" 2>&1; then rm "$log" && echo "PASS  $1"; else echo "FAIL  $1  $log"; fi
  } &
}
format() { cargo fmt --check && swift format lint --strict -r app/Lidward app/tests app/tools/make-icon.swift app/tools/verify-update.swift; }
dependencies() { cargo deny --locked check; }
scripts() { python3 -B scripts/logreport_test.py && python3 -B app/tools/check-service.py; }
service() { cargo clippy --locked --all-targets -- -D warnings && cargo test --locked; }
# The weekly run on GitHub plays the scenarios in real time.
simulation() { sh app/build.sh && SPEED=5 python3 -B scripts/field-sim.py app/build/Lidward.app/Contents/MacOS/lidward-cli; }
app() { sh app/tests/run.sh; }
windows() { sh app/tests/run.sh --panel "$@"; }
for name in format dependencies scripts service simulation app; do check $name; done
check windows "$@"
wait
rmdir "$out" 2>/dev/null
