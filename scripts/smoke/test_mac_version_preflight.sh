#!/usr/bin/env bash
# Headless test (#994): smoke::preflight_macos_beta and run-mac.sh verify that
# Couch Tour Beta's CFBundleShortVersionString matches --tag, exiting 2 on
# mismatch or missing/unreadable Info.plist. Stubs pgrep/lsappinfo/osascript/swiftc;
# needs no app and runs on both macOS and Linux CI.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

failures=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; failures=$((failures + 1)); }

mkdir -p "$TMP/bin" "$TMP/app/Contents"
printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/pgrep"
printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/lsappinfo"
cat > "$TMP/osa" <<'OSA'
#!/bin/sh
echo "Couch Tour Beta"
exit 0
OSA
cat > "$TMP/bin/swiftc" <<'SWIFTC'
#!/bin/sh
out=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    *) shift ;;
  esac
done
if [ -n "$out" ]; then
  printf '#!/bin/sh\nexit 0\n' > "$out"
  chmod +x "$out"
fi
exit 0
SWIFTC
chmod +x "$TMP/bin/"* "$TMP/osa"

write_plist() {
  local version="$1"
  cat > "$TMP/app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key>
  <string>dev.mike.couchtour.mac.beta</string>
  <key>CFBundleShortVersionString</key>
  <string>${version}</string>
</dict>
</plist>
PLIST
}

run_lib() {
  local tag="${1-}"
  OUT="$(PATH="$TMP/bin:$PATH" \
    CCTV_SMOKE_OSASCRIPT="$TMP/osa" \
    CCTV_SMOKE_MAC_APP_DIR="$TMP/app" \
    bash -c 'source "$1/lib.sh"; smoke::preflight_macos_beta "${2-}"' _ "$DIR" "$tag" 2>&1)"
  RC=$?
}

run_mac_cli() {
  OUT="$(PATH="$TMP/bin:$PATH" \
    TMPDIR="$TMP" \
    CCTV_SMOKE_OSASCRIPT="$TMP/osa" \
    CCTV_SMOKE_MAC_APP_DIR="$TMP/app" \
    "$DIR/run-mac.sh" "$@" 2>&1)"
  RC=$?
}

# 1. Mismatch: installed 0.101-beta vs --tag v0.103 -> exit 2 with clear message
write_plist "0.101-beta"
run_lib "v0.103"
if [[ $RC == 2 && "$OUT" == *"0.101-beta"* && "$OUT" == *"0.103-beta"* && "$OUT" == *"v0.103"* ]]; then
  ok "lib: mismatch 0.101-beta vs v0.103 exits 2 with versions and tag"
else
  bad "lib: mismatch 0.101-beta vs v0.103 (rc=$RC: $OUT)"
fi

run_mac_cli --tag v0.103 --journey launch-cold-start --no-input
if [[ $RC == 2 && "$OUT" == *"0.101-beta"* && "$OUT" == *"0.103-beta"* && "$OUT" == *"v0.103"* ]]; then
  ok "run-mac.sh: mismatch 0.101-beta vs --tag v0.103 exits 2 with versions and tag"
else
  bad "run-mac.sh: mismatch 0.101-beta vs --tag v0.103 (rc=$RC: $OUT)"
fi

# 2. Match: installed 0.103-beta vs v0.103 and v0.103-beta -> exit 0
write_plist "0.103-beta"
run_lib "v0.103"
if [[ $RC == 0 ]]; then
  ok "lib: match 0.103-beta vs v0.103 exits 0"
else
  bad "lib: match 0.103-beta vs v0.103 (rc=$RC: $OUT)"
fi

run_lib "v0.103-beta"
if [[ $RC == 0 ]]; then
  ok "lib: match 0.103-beta vs v0.103-beta exits 0"
else
  bad "lib: match 0.103-beta vs v0.103-beta (rc=$RC: $OUT)"
fi

run_mac_cli --tag v0.103 --journey launch-cold-start --no-input
if [[ $RC == 0 ]]; then
  ok "run-mac.sh: match 0.103-beta vs --tag v0.103 exits 0"
else
  bad "run-mac.sh: match 0.103-beta vs --tag v0.103 (rc=$RC: $OUT)"
fi

# 3. Missing Info.plist with tag -> exit 2
rm -f "$TMP/app/Contents/Info.plist"
run_lib "v0.103"
if [[ $RC == 2 && "$OUT" == *"Info.plist"* ]]; then
  ok "lib: missing Info.plist with v0.103 exits 2"
else
  bad "lib: missing Info.plist with v0.103 (rc=$RC: $OUT)"
fi

run_mac_cli --tag v0.103 --journey launch-cold-start --no-input
if [[ $RC == 2 && "$OUT" == *"Info.plist"* ]]; then
  ok "run-mac.sh: missing Info.plist with --tag v0.103 exits 2"
else
  bad "run-mac.sh: missing Info.plist with --tag v0.103 (rc=$RC: $OUT)"
fi

# 4. Omitted tag preserves existing behavior -> exit 0 even without Info.plist
run_lib ""
if [[ $RC == 0 ]]; then
  ok "lib: omitted tag exits 0 without Info.plist"
else
  bad "lib: omitted tag exits 0 without Info.plist (rc=$RC: $OUT)"
fi

(( failures == 0 )) && echo "all ok" || exit 1
