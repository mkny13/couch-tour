#!/bin/bash
# Asserts a built Debug .app is signed with the stable "Couch Tour Signing" identity rather
# than ad-hoc (#1072). Ad-hoc signatures pin the designated requirement to a cdhash, so TCC
# re-prompts on every rebuild. Skips (exit 0) when the identity isn't available, since then
# Debug builds fall back to Automatic by design (detect-debug-signing.sh).
#
# Usage: check-debug-signing.sh <path/to/App.app> [keychain]   (or KEYCHAIN=<path>)
set -uo pipefail

identity="Couch Tour Signing"
app="${1:-}"
keychain="${2:-${KEYCHAIN:-}}"

if [ -z "$app" ]; then
    echo "usage: $0 <path/to/App.app> [keychain]" >&2
    exit 2
fi

if ! security find-identity -p codesigning ${keychain:+"$keychain"} 2>/dev/null \
    | grep -q "\"$identity\""; then
    echo "SKIP: \"$identity\" not in keychain; Debug builds fall back to Automatic signing."
    exit 0
fi

if [ ! -d "$app" ]; then
    echo "FAIL: $app does not exist." >&2
    exit 1
fi

details="$(codesign -dvvv "$app" 2>&1)" || {
    echo "FAIL: $app is not signed:" >&2
    echo "$details" >&2
    exit 1
}
if ! grep -qx "Authority=$identity" <<<"$details"; then
    echo "FAIL: $app is not signed by \"$identity\":" >&2
    grep -E '^(Authority|Signature)=' <<<"$details" >&2
    exit 1
fi

requirement="$(codesign -d -r- "$app" 2>&1)"
if grep -q 'cdhash' <<<"$requirement"; then
    echo "FAIL: $app designated requirement still pins a cdhash:" >&2
    echo "$requirement" >&2
    exit 1
fi

echo "OK: $app signed by \"$identity\" with a stable designated requirement."
