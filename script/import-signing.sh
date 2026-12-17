#!/usr/bin/env bash
# Put the Developer ID certificate and the notary key a GitHub runner was given
# where script/package.sh can use them. Run by .github/workflows/release.yml.
#
# DEVELOPER_ID_P12           the certificate and its private key, base64
# DEVELOPER_ID_P12_PASSWORD  the password of that file
# NOTARY_KEY                 the text of an App Store Connect API key (.p8)
# NOTARY_KEY_ID, NOTARY_ISSUER_ID
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true ]] || { echo "This changes the keychain list. Run it only on a GitHub runner." >&2; exit 2; }
missing=()
for name in DEVELOPER_ID_P12 DEVELOPER_ID_P12_PASSWORD NOTARY_KEY NOTARY_KEY_ID NOTARY_ISSUER_ID; do
    [[ -n "${!name:-}" ]] || missing+=("$name")
done
if [[ ${#missing[@]} -gt 0 ]]; then
    echo "Missing secrets in the release environment: ${missing[*]}" >&2
    exit 1
fi
umask 077
keychain="$RUNNER_TEMP/signing.keychain-db"
password="$(uuidgen)"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
base64 --decode <<< "$DEVELOPER_ID_P12" > "$RUNNER_TEMP/signing.p12"
security import "$RUNNER_TEMP/signing.p12" -P "$DEVELOPER_ID_P12_PASSWORD" -k "$keychain" -T /usr/bin/codesign
rm "$RUNNER_TEMP/signing.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" > /dev/null
security list-keychains -d user -s "$keychain" "$HOME/Library/Keychains/login.keychain-db"
identity="$(security find-identity -v -p codesigning "$keychain" | awk '/Developer ID Application/ {print $2; exit}')"
[[ -n "$identity" ]] || { echo "The certificate is not a valid Developer ID Application certificate." >&2; exit 1; }
printf '%s\n' "$NOTARY_KEY" > "$RUNNER_TEMP/notary.p8"
{
    echo "MERIDIAN_SIGN_IDENTITY=$identity"
    echo "MERIDIAN_NOTARY_KEY=$RUNNER_TEMP/notary.p8"
    echo "MERIDIAN_NOTARY_KEY_ID=$NOTARY_KEY_ID"
    echo "MERIDIAN_NOTARY_ISSUER=$NOTARY_ISSUER_ID"
} >> "$GITHUB_ENV"
