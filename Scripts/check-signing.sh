#!/usr/bin/env bash
# Print only the selected release mode on stdout. Never print credentials.
set -euo pipefail
case "${1:-}" in
  --ci) required=(SIGN_ID NOTARY_APPLE_ID NOTARY_TEAM_ID NOTARY_PASSWORD MACOS_CERT_P12_BASE64 MACOS_CERT_PASSWORD) ;;
  "") required=(SIGN_ID NOTARY_APPLE_ID NOTARY_TEAM_ID NOTARY_PASSWORD) ;;
  *) echo "Usage: $0 [--ci]" >&2; exit 2 ;;
esac
case "${REQUIRE_NOTARIZATION:-false}" in
  true|false) ;;
  *) echo "REQUIRE_NOTARIZATION must be true or false" >&2; exit 2 ;;
esac
missing=()
for key in "${required[@]}"; do
  if [[ -z "${!key:-}" ]]; then missing+=("$key"); fi
done
if [[ ${#missing[@]} == ${#required[@]} && ${REQUIRE_NOTARIZATION:-false} == false ]]; then
  echo adhoc
  exit 0
fi
if (( ${#missing[@]} )); then
  echo "Missing release settings: ${missing[*]}" >&2
  exit 1
fi
if [[ "$SIGN_ID" != "Developer ID Application: "* || "$SIGN_ID" != *" ($NOTARY_TEAM_ID)" ]]; then
  echo "SIGN_ID must name a Developer ID Application certificate for NOTARY_TEAM_ID" >&2
  exit 1
fi
if [[ ${1:-} != --ci ]]; then
  identities=$(security find-identity -v -p codesigning)
  if ! grep -Fq -- "\"$SIGN_ID\"" <<< "$identities"; then
    echo "No valid matching signing identity in the keychain" >&2
    exit 1
  fi
  xcrun --find notarytool >/dev/null
  xcrun --find stapler >/dev/null
fi
echo notarized
