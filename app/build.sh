#!/bin/sh
# Build Lidward.app (menu bar front end) into app/build/, ad-hoc signed.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out="$here/build/Lidward.app"
version=$(sed -n 's/^version = "\(.*\)"/\1/p' "$here/../Cargo.toml" | head -1)

# Overwrite in place (no recursive delete); codesign --force re-signs.
mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources"

# Compile the independent Rust and Swift binaries in parallel. Join both
# before signing, including when the Swift build fails.
(
  # Keep the local registry path out of panic messages unless flags were supplied.
  if [ -z "${RUSTFLAGS:-}${CARGO_ENCODED_RUSTFLAGS:-}" ]; then
    export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo"
  fi
  cargo build --release --locked --manifest-path "$here/../Cargo.toml" >/dev/null
) &
service=$!
trap 'wait "$service" || :' EXIT
# Unsafe code must be marked; only Services/Brightness.swift and FileSwap.swift
# have any (see tests/run.sh).
swiftc -Osize -wmo -swift-version 5 -parse-as-library \
  -strict-memory-safety -Werror StrictMemorySafety \
  -target arm64-apple-macos26.0 \
  "$here"/Lidward/*/*.swift -o "$out/Contents/MacOS/Lidward"
trap - EXIT
wait "$service"

# Drop the local symbol table: names only, nothing the app reads at run time.
strip -x "$out/Contents/MacOS/Lidward"

# The icon and the accent colour, from tools/make-icon.swift.
cp "$here/Lidward/Resources/AppIcon.icns" "$here/Lidward/Resources/Assets.car" "$out/Contents/Resources/"

# Ship the CLI inside the app so the menu can install the daemon. Sign it
# first so the app's signature seals a signed helper.
cp "$here/../target/release/lidward" "$out/Contents/MacOS/lidward-cli"
codesign --force --sign - --identifier io.github.jukqaz.lidward "$out/Contents/MacOS/lidward-cli"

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

# Only the public update key enters the sealed bundle. A build without it
# cannot replace the installed app.
keyfile=${LIDWARD_UPDATE_PUBLIC_KEY_FILE:-"$HOME/Library/Application Support/Lidward/UpdateKey.pub"}
if [ -f "$keyfile" ]; then
  key=$(cat "$keyfile")
  printf '%s\n' "$key" | grep -Eq '^[A-Za-z0-9+/]{43}=$' || { echo "Invalid update key" >&2; exit 1; }
  plutil -insert LidwardUpdateKey -string "$key" "$out/Contents/Info.plist"
fi
codesign --force --sign - "$out"
codesign --verify --deep --strict "$out"
echo "$out"
