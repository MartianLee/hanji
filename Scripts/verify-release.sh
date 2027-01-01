#!/usr/bin/env bash
# Verify the actual downloaded payload, including its nested helper.
set -euo pipefail
zip=${1:?Usage: verify-release.sh ZIP VERSION adhoc|notarized}
version=${2:?Missing version}
mode=${3:?Missing mode}
case "$mode" in adhoc|notarized) ;; *) echo "Invalid verification mode" >&2; exit 2 ;; esac
expected=$(awk 'NR==1 {print $1}' "$zip.sha256")
actual=$(shasum -a 256 "$zip" | awk '{print $1}')
[[ "$expected" == "$actual" ]] || { echo "ZIP checksum mismatch" >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ditto -x -k "$zip" "$work"
app="$work/Hanji.app"
info="$app/Contents/Info.plist"
[[ "$(plutil -extract CFBundleIdentifier raw "$info")" == io.hanji.app ]] || { echo "Wrong bundle ID" >&2; exit 1; }
[[ "$(plutil -extract CFBundleShortVersionString raw "$info")" == "$version" ]] || { echo "Wrong release version" >&2; exit 1; }
codesign --verify --strict "$app/Contents/Helpers/hanji-cli"
codesign --verify --deep --strict "$app"
if [[ "$mode" == notarized ]]; then
  xcrun stapler validate "$app"
  spctl --assess --type execute --verbose "$app"
fi
echo "Verified Hanji $version ($mode)"
