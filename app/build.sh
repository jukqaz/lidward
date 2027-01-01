#!/bin/sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out="$here/build/Lidward.app"
version=$(sed -n 's/^version = "\(.*\)"/\1/p' "$here/../Cargo.toml" | head -1)

mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources"
rm -f "$here/build/commit"
commit=$(cd "$here/.." && [ -z "$(git status --porcelain 2>&1)" ] && git rev-parse HEAD || :)

(
  if [ -z "${RUSTFLAGS:-}${CARGO_ENCODED_RUSTFLAGS:-}" ]; then
    export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo"
  fi
  cargo build --release --locked --manifest-path "$here/../Cargo.toml" >/dev/null
) &
service=$!
trap 'wait "$service" || :' EXIT
swiftc -Osize -wmo -swift-version 5 -parse-as-library \
  -strict-memory-safety -Werror StrictMemorySafety \
  -target arm64-apple-macos26.0 \
  "$here"/Lidward/*/*.swift -o "$out/Contents/MacOS/Lidward"
trap - EXIT
wait "$service"

strip -x "$out/Contents/MacOS/Lidward"

cp "$here/Lidward/Resources/AppIcon.icns" "$here/Lidward/Resources/Assets.car" "$here"/Lidward/Resources/Mac/*.heic \
  "$here"/Lidward/Resources/Sounds/*.m4a "$out/Contents/Resources/"

cp "${CARGO_TARGET_DIR:-$here/../target}/release/lidward" "$out/Contents/MacOS/lidward-cli"
codesign --force --sign - --identifier io.github.jukqaz.lidward "$out/Contents/MacOS/lidward-cli"

cp "$(rustc --print sysroot)/share/doc/rust/COPYRIGHT-library.html" "$out/Contents/Resources/Licenses-Rust.html"
cargo tree --locked --manifest-path "$here/../Cargo.toml" -e normal,no-proc-macro --target aarch64-apple-darwin \
  --prefix none --no-dedupe --format '{p}' | sort -u | while read -r crate number _; do
  [ "$crate" != lidward ] || continue
  found=
  for file in "${CARGO_HOME:-$HOME/.cargo}"/registry/src/*/"$crate-${number#v}"/LICENSE*; do
    case "$file" in *APACHE | *\*) continue ;; esac
    printf '\n== %s %s\n\n' "$crate" "${number#v}"
    cat "$file"
    found=1
  done
  [ "$found" ] || { echo "No licence notice for $crate" >&2; exit 1; }
done > "$out/Contents/Resources/Licenses.txt"
[ -s "$out/Contents/Resources/Licenses.txt" ]

cat > "$out/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.github.jukqaz.lidward.app</string>
  <key>CFBundleName</key><string>Lidward</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>ko</string></array>
  <key>CFBundleExecutable</key><string>Lidward</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSAccentColorName</key><string>AccentColor</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF

keyfile="$HOME/Library/Application Support/Lidward/UpdateKey.pub"
if [ -f "$keyfile" ]; then
  key=$(cat "$keyfile")
  printf '%s\n' "$key" | grep -Eq '^[A-Za-z0-9+/]{43}=$' || { echo "Invalid update key" >&2; exit 1; }
  plutil -insert LidwardUpdateKey -string "$key" "$out/Contents/Info.plist"
fi
doorfile="$HOME/Library/Application Support/Lidward/LogURL"
if [ -f "$doorfile" ]; then
  door=$(cat "$doorfile")
  printf '%s\n' "$door" | grep -Eq '^https://[a-z0-9.-]+/v1/logs$' || { echo "Invalid log address" >&2; exit 1; }
  plutil -insert LidwardLogURL -string "$door" "$out/Contents/Info.plist"
fi
codesign --force --sign - "$out"
codesign --verify --deep --strict "$out"
echo "$commit" > "$here/build/commit"
echo "$out"
