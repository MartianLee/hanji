#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
unset SIGN_ID NOTARY_APPLE_ID NOTARY_TEAM_ID NOTARY_PASSWORD MACOS_CERT_P12_BASE64 MACOS_CERT_PASSWORD REQUIRE_NOTARIZATION
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
reject() {
  local reason=$1
  shift
  if "$@" >"$work/log" 2>&1; then echo "Expected rejection: $reason" >&2; exit 1; fi
  grep -Fq "$reason" "$work/log"
  if grep -Fq 'test-private-value' "$work/log"; then echo "Secret leaked" >&2; exit 1; fi
}
check=./Scripts/check-signing.sh
[[ "$("$check" --ci)" == adhoc ]]
reject 'Missing release settings' env REQUIRE_NOTARIZATION=true "$check" --ci
export NOTARY_PASSWORD=test-private-value
reject 'SIGN_ID' "$check"
export SIGN_ID='Developer ID Application: Example (TESTTEAM01)' NOTARY_TEAM_ID=TESTTEAM01 NOTARY_APPLE_ID=example@example.invalid
reject 'MACOS_CERT_P12_BASE64' "$check" --ci
export MACOS_CERT_P12_BASE64=test-private-value MACOS_CERT_PASSWORD=test-private-value
[[ "$("$check" --ci)" == notarized ]]
reject 'NOTARY_TEAM_ID' env NOTARY_TEAM_ID=OTHER "$check" --ci
if [[ -d Hanji.app ]]; then
  version=$(plutil -extract CFBundleShortVersionString raw Hanji.app/Contents/Info.plist)
  zip="$work/check.zip"
  ditto -c -k --keepParent Hanji.app "$zip"
  shasum -a 256 "$zip" > "$zip.sha256"
  ./Scripts/verify-release.sh "$zip" "$version" adhoc
  reject 'Wrong release version' ./Scripts/verify-release.sh "$zip" wrong adhoc
  printf x >> "$zip"
  reject 'checksum mismatch' ./Scripts/verify-release.sh "$zip" "$version" adhoc
fi
echo "Release checks passed"
