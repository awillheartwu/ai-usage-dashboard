#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(node -p 'require("./package.json").version')
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 2
for target in App Widget; do
  [[ "$(plutil -extract CFBundleShortVersionString raw "macos/Config/$target.plist")" == "$version" ]] || {
    echo "Version mismatch: $target" >&2; exit 1;
  }
done
tag="v$version"
name="AIUsage-$version-macOS-arm64.dmg"
out="$PWD/macos/dist/$tag"
case "${1:-}" in
  prepare|draft) ;;
  *) echo "Usage: $0 prepare | draft OWNER/REPO" >&2; exit 2 ;;
esac
[[ -z "$(git status --porcelain)" ]] || { echo "Release requires a clean checkout." >&2; exit 1; }
python3 scripts/check-privacy.py
sha=$(git rev-parse HEAD)
if [[ "$1" == draft ]]; then
  repo=${2:?Specify OWNER/REPO}
  [[ "$(cat "$out/commit")" == "$sha" ]]
  [[ "$(gh api "repos/$repo/commits/$tag" --jq .sha)" == "$sha" ]] || exit 1
  cd "$out"
  [[ "$(shasum -a 256 "$name")" == "$(cat SHA256SUMS)" ]] || { echo "Checksum mismatch" >&2; exit 1; }
  exec gh release create "$tag" --repo "$repo" --verify-tag --draft --notes-file "$OLDPWD/docs/RELEASE.md" --title "AI Usage $tag" "$name" SHA256SUMS
fi
[[ ! -e "$out" ]] || { echo "Existing candidate: $out" >&2; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git archive "$sha" | tar -xf - -C "$tmp"
cd "$tmp"
npm test
unset USAGE_GROUP
bash macos/build.sh --dmg
mkdir mount
hdiutil attach -readonly -nobrowse -mountpoint "$tmp/mount" "macos/dist/$name"
trap 'hdiutil detach "$tmp/mount" && rm -rf "$tmp"' EXIT
codesign --verify --strict --deep mount/AIUsage.app
python3 scripts/check-privacy.py mount
hdiutil detach "$tmp/mount"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$(dirname "$out")"
mkdir "$out"
cp "macos/dist/$name" "$out/"
cd "$out"
shasum -a 256 "$name" > SHA256SUMS
echo "$sha" > commit
echo "$out"
