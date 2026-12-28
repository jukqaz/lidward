#!/bin/sh
set -eu
umask 077
cd "$(dirname "$0")/../.."
case "$#:${1-}" in
  1:init) ;;
  1:package)
    version=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
    if [ -e "app/build/releases/$version" ] || git show-ref --quiet --verify "refs/tags/v$version"; then
      echo "This version is already packaged or tagged. Preserve the existing release." >&2
      exit 1
    fi
    [ "$(cat app/build/commit)" = "$(git rev-parse HEAD)" ] ||
      { echo "The app wasn't built from a clean checkout of this commit. Run app/build.sh again." >&2; exit 1; }
    python3 -B app/tools/check-service.py
    set -- package "$version"
    ;;
  *) echo "Usage: sh app/tools/update-sign.sh init|package" >&2; exit 64 ;;
esac

source_hash=$(/usr/bin/shasum -a 256 app/tools/update-sign.swift)
cache="$HOME/Library/Application Support/Lidward/Signing/${source_hash%% *}"
out="$cache/lidward-sign"
if [ ! -f "$out" ]; then
  mkdir -p "$cache"
  staging=$(mktemp -d "$cache/build.XXXXXXXX")
  swiftc -Osize -swift-version 5 app/tools/update-sign.swift -o "$staging/lidward-sign"
  /usr/bin/codesign --force --sign - --identifier io.github.jukqaz.lidward.release "$staging/lidward-sign"
  mv "$staging/lidward-sign" "$out"
  rmdir "$staging"
fi
[ ! -L "$out" ] && [ -x "$out" ] || { echo "Invalid local signing tool." >&2; exit 1; }
/usr/bin/codesign --verify --strict -R='identifier "io.github.jukqaz.lidward.release"' "$out"
export DITTONORSRC=1
"$out" "$@"
[ "$1" != package ] || git rev-parse HEAD > "app/build/releases/$version/commit"
