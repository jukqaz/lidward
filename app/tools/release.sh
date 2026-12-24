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
[ "$1" != compile ] || exec swiftc -typecheck -swift-version 5 -parse-as-library $verifier
work=$(mktemp -d "${TMPDIR:-/tmp}/lidward-release.XXXXXXXX")
if [ "$1" != check ]; then
  cp "$source_dir/$archive" "$source_dir/$archive.sig" "$work/"
fi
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
[ "$(cat "$source_dir/commit")" = "$sha" ] ||
  { echo "The archive is from another commit. Raise the version and package again." >&2; exit 1; }
public=$(github api "repos/$repo/git/matching-refs/tags/$tag" --jq ".[] | select(.ref == \"refs/tags/$tag\") | .ref")
[ -z "$public" ] || { echo "$tag is already public. Run only: sh app/tools/release.sh check" >&2; exit 1; }
finish() { github run watch "$1" --repo "$repo" --compact --exit-status --interval 10; }
ci=$(github api "repos/$repo/actions/workflows/ci.yml/runs?head_sha=$sha&branch=main&per_page=1" --jq '.workflow_runs[0].id // empty')
[ -n "$ci" ] && finish "$ci" || { echo "CI on this main commit has not passed." >&2; exit 1; }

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
run=$(github workflow run publish.yml --repo "$repo" --ref main -f draft="$draft" \
  -f archive="$(digest "$work/$archive")" -f signature="$(digest "$work/$archive.sig")")
finish "${run##*/}"
[ "$(github api "repos/$repo/git/ref/tags/$tag" --jq .object.sha)" = "$sha" ] ||
  { echo "$tag is not this commit, or GitHub did not answer." >&2; exit 1; }
# GitHub can name the previous release for about a minute.
for wait in 0 30 30 30; do
  sleep "$wait"
  ! sh "$0" check || exit 0
done
exit 1
