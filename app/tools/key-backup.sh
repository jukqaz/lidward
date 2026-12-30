#!/bin/sh
set -eu
umask 077
case "$#:${1-}" in
  2:save) [ ! -e "$2" ] || { echo "$2 already exists." >&2; exit 1; } ;;
  2:restore) [ -s "$2" ] || { echo "No backup at $2." >&2; exit 1; } ;;
  *) echo "Usage: sh app/tools/key-backup.sh save|restore FILE" >&2; exit 64 ;;
esac
service=io.github.jukqaz.lidward.release
account="Lidward release signing"
published=$(sed -n 's/.*publishedKey = "\(.*\)"/\1/p' "$(dirname "$0")/verify-update.swift")

check() {
  [ "$(printf '%s\n' "$1" | swift -e '
    import CryptoKit
    import Foundation
    let hex = Array(readLine() ?? "")
    let raw = stride(from: 0, to: hex.count - 1, by: 2).compactMap { UInt8(String(hex[$0...$0 + 1]), radix: 16) }
    let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: Data(raw))
    print(key?.publicKey.rawRepresentation.base64EncodedString() ?? "")
  ')" = "$published" ] || { echo "$2" >&2; exit 1; }
}
cipher() { /usr/bin/openssl enc -aes-256-cbc -pbkdf2 -iter 1000000 -md sha256 -a "$@"; }

if [ "$1" = save ]; then
  key=$(/usr/bin/security find-generic-password -s "$service" -a "$account" -w)
  check "$key" "The key in the keychain is not the one published versions trust."
  printf '%s' "$key" | cipher -salt -out "$2"
  echo "Enter the passphrase once more to check the backup."
fi
key=$(cipher -d -in "$2") || { echo "Wrong passphrase or damaged file." >&2; exit 1; }
check "$key" "Wrong passphrase, or not the key published versions trust."
if [ "$1" = save ]; then
  echo "Saved and checked. Keep $2 and its passphrase in two places away from this Mac."
else
  printf 'add-generic-password -s "%s" -a "%s" -l "Lidward update signing" -X %s\n' "$service" "$account" "$key" |
    /usr/bin/security -i
  echo "Restored. Now run: sh app/tools/update-sign.sh init"
fi
