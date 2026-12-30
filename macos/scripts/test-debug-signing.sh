#!/bin/bash
# Headless tests for detect-debug-signing.sh and check-debug-signing.sh (#1072).
# Uses throwaway keychains in a temp dir so the real login keychain is never read or changed,
# and an ephemeral self-signed "Couch Tour Signing" cert made with openssl.
set -u

script_dir="$(cd "$(dirname "$0")" && pwd)"
detect="$script_dir/detect-debug-signing.sh"
check="$script_dir/check-debug-signing.sh"

work="$(mktemp -d "${TMPDIR:-/tmp}/debug-signing-test.XXXXXX")"
empty_kc="$work/empty.keychain-db"
cert_kc="$work/cert.keychain-db"
kc_pass="test"
cleanup() {
    security delete-keychain "$empty_kc" 2>/dev/null
    security delete-keychain "$cert_kc" 2>/dev/null
    rm -rf "$work"
}
trap cleanup EXIT

# codesign needs the signing keychain in the user search list on a machine that has no other
# copy of the identity (CI runners). The list lives under $HOME, so a private HOME lets the test
# set it without touching the real one, and hides any real "Couch Tour Signing" cert that
# would otherwise let this pass locally but fail in CI.
export HOME="$work/home"
mkdir -p "$HOME/Library/Preferences"

fails=0
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; fails=$((fails + 1)); }

# --- Keychains -----------------------------------------------------------------------------
security create-keychain -p "$kc_pass" "$empty_kc"
security create-keychain -p "$kc_pass" "$cert_kc"
security list-keychains -d user -s "$cert_kc"   # private list: see HOME above
security unlock-keychain -p "$kc_pass" "$cert_kc"
security set-keychain-settings "$cert_kc"   # no auto-lock timeout during the run

cat > "$work/cert.cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = Couch Tour Signing
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -config "$work/cert.cnf" \
    -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
openssl pkcs12 -export -legacy -inkey "$work/key.pem" -in "$work/cert.pem" \
    -out "$work/cert.p12" -passout pass:p12 2>/dev/null \
  || openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" \
    -out "$work/cert.p12" -passout pass:p12
security import "$work/cert.p12" -k "$cert_kc" -P p12 -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$kc_pass" "$cert_kc" >/dev/null 2>&1

if security find-identity -p codesigning "$cert_kc" | grep -q '"Couch Tour Signing"'; then
    pass "fixture: ephemeral identity visible in isolated keychain"
else
    fail "fixture: ephemeral identity not visible; remaining results are meaningless"
fi

# --- detect-debug-signing.sh ---------------------------------------------------------------
out="$work/DebugSigning.xcconfig"

DEBUG_SIGNING_XCCONFIG="$out" "$detect" "$empty_kc" >/dev/null 2>&1
if [ -f "$out" ] && grep -qx 'CODE_SIGN_STYLE = Automatic' "$out" \
   && ! grep -q 'CODE_SIGN_IDENTITY' "$out"; then
    pass "detect: no identity -> Automatic fallback"
else
    fail "detect: no identity -> Automatic fallback"
fi

rm -f "$out"
DEBUG_SIGNING_XCCONFIG="$out" "$detect" "$cert_kc" >/dev/null 2>&1
if [ -f "$out" ] && grep -qx 'CODE_SIGN_STYLE = Manual' "$out" \
   && grep -qx 'CODE_SIGN_IDENTITY = Couch Tour Signing' "$out" \
   && grep -qx 'DEVELOPMENT_TEAM =' "$out"; then
    pass "detect: identity present -> Manual + Couch Tour Signing"
else
    fail "detect: identity present -> Manual + Couch Tour Signing"
fi

rm -f "$out"
KEYCHAIN="$cert_kc" DEBUG_SIGNING_XCCONFIG="$out" "$detect" >/dev/null 2>&1
if [ -f "$out" ] && grep -qx 'CODE_SIGN_STYLE = Manual' "$out"; then
    pass "detect: KEYCHAIN env var is honoured"
else
    fail "detect: KEYCHAIN env var is honoured"
fi

# --- check-debug-signing.sh ----------------------------------------------------------------
make_app() {
    local app="$1"
    mkdir -p "$app/Contents/MacOS"
    cp /usr/bin/true "$app/Contents/MacOS/Fake"
    cat > "$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Fake</string>
<key>CFBundleIdentifier</key><string>dev.mike.couchtour.signing-test</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
EOF
}

adhoc_app="$work/AdHoc.app"
signed_app="$work/Signed.app"
make_app "$adhoc_app"
make_app "$signed_app"
codesign --force --sign - "$adhoc_app" 2>/dev/null
codesign --force --keychain "$cert_kc" --sign "Couch Tour Signing" "$signed_app" \
  || fail "fixture: could not sign with ephemeral identity"

if "$check" "$adhoc_app" "$cert_kc" >/dev/null 2>&1; then
    fail "check: ad-hoc bundle must fail when identity is present"
else
    pass "check: ad-hoc bundle fails when identity is present"
fi

if "$check" "$signed_app" "$cert_kc" >/dev/null 2>&1; then
    pass "check: Couch Tour Signing bundle passes"
else
    fail "check: Couch Tour Signing bundle passes"
fi

skip_out="$("$check" "$adhoc_app" "$empty_kc" 2>&1)"; rc=$?
if [ $rc -eq 0 ] && echo "$skip_out" | grep -qi 'skip'; then
    pass "check: identity absent -> skips with exit 0"
else
    fail "check: identity absent -> skips with exit 0"
fi

if "$check" "$work/Missing.app" "$cert_kc" >/dev/null 2>&1; then
    fail "check: missing bundle must fail"
else
    pass "check: missing bundle fails"
fi

echo
if [ $fails -ne 0 ]; then
    echo "$fails test(s) failed."
    exit 1
fi
echo "All debug-signing tests passed."
