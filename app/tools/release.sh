#!/bin/sh
# Run from the repository root on the signing Mac. Only 'publish' writes to GitHub.
set -eu
case "$#:${1-}" in
  1:compile|1:verify|1:check) ;;
  2:publish) test -s "$2" || { echo "Supply a nonempty release notes file." >&2; exit 1; } ;;
  *) echo "Usage: sh app/tools/release.sh verify | check | publish NOTES_FILE" >&2; exit 64 ;;
esac
repo=jukqaz/lidward
version=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
tag=v$version
archive=Lidward-macOS-arm64.zip
source_dir=app/build/releases/$version
verifier="app/Lidward/Services/LidwardCLI.swift app/Lidward/Services/AppUpdate.swift
  app/Lidward/Services/FileSwap.swift app/Lidward/Support/Language.swift app/tools/verify-update.swift"
# The app tests use this to notice a source file missing from the list above.
# shellcheck disable=SC2086
[ "$1" != compile ] || exec swiftc -typecheck -swift-version 5 -parse-as-library $verifier
if [ "$1" != check ]; then
  python3 -B app/tools/check-service.py
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/lidward-release.XXXXXXXX")
if [ "$1" != check ]; then
  cp "$source_dir/$archive" "$source_dir/$archive.sig" "$work/"
fi
# shellcheck disable=SC2086
swiftc -swift-version 5 -parse-as-library $verifier -o "$work/verify"
"$work/verify" "$1" "$version" "$work"
if [ "$1" = check ] && [ -f "$source_dir/$archive" ]; then
  cmp "$source_dir/$archive" "$work/$archive"
  cmp "$source_dir/$archive.sig" "$work/$archive.sig"
  echo "Downloaded files match the local signed pair."
fi
[ "$1" = publish ] || exit 0

# The updater uses the personal gh login. Use the same isolated environment for writes.
github() {
  env -i HOME="$HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin GH_HOST=github.com GH_PROMPT_DISABLED=1 \
    GH_NO_UPDATE_NOTIFIER=1 /opt/homebrew/bin/gh "$@"
}
[ "$(github api user --jq .login)" = jukqaz ] || { echo "Wrong GitHub account." >&2; exit 1; }
sha=$(git rev-parse HEAD)
[ -z "$(git status --porcelain)" ] && [ "$(github api "repos/$repo/branches/main" --jq .commit.sha)" = "$sha" ] ||
  { echo "Publish a clean checkout of the current main commit." >&2; exit 1; }
[ "$(github api "repos/$repo/actions/workflows/ci.yml/runs?head_sha=$sha&branch=main&per_page=1" --jq '.workflow_runs[0].conclusion')" = success ] ||
  { echo "Wait for CI on this main commit to pass." >&2; exit 1; }

# Resume an interrupted dispatch without overwriting an existing draft or published file.
draft_id() {
  github api "repos/$repo/releases?per_page=100" --jq ".[] | select(.draft and .tag_name == \"$tag\" and .target_commitish == \"$sha\") | .id"
}
draft=$(draft_id)
if [ -z "$draft" ]; then
  github release create "$tag" --repo "$repo" --draft --target "$sha" --title "Lidward $version" \
    --notes-file "$2" "$work/$archive" "$work/$archive.sig"
  draft=$(draft_id)
fi
case "$draft" in ''|*[!0-9]*) echo "Expected one matching draft." >&2; exit 1 ;; esac
digest() { shasum -a 256 "$1" | awk '{print $1}'; }
github workflow run publish.yml --repo "$repo" --ref main -f draft="$draft" \
  -f archive="$(digest "$work/$archive")" -f signature="$(digest "$work/$archive.sig")"
