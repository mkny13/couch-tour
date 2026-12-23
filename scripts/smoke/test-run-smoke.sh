#!/usr/bin/env bash
# scripts/smoke/test-run-smoke.sh
# Headless test of run-smoke.sh orchestration:
# 1. Report generation and grammar (Tag:, Smoke: PASS|FAIL, preflight exits) (#357, #358)
# 2. Bug filing via mahler add, labeling with gh, dedupe, and --no-file-bugs (#357)
# 3. Flag pass-through to platform runners and release-APK download (#610, #640)
# Uses stub runners and stub gh/mahler; no device, app or network.

set -uo pipefail

if ! command -v jq >/dev/null 2>&1; then
  echo "FAIL: jq is required for test-run-smoke.sh but is not installed"
  exit 1
fi

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export TMP="$(mktemp -d)"
TAG="v9.99-beta"
trap 'rm -rf "$TMP" "smoke-reports/$TAG"' EXIT
failures=0

ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; failures=$((failures + 1)); }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

# Stub runners for mac and android:
# - Logs argv to $CALLS_DIR/calls.<plat>
# - Can exit non-zero via STUB_<PLAT>_RC
# - Writes results from STUB_<PLAT>_RESULTS, or defaults to 1 PASS row
# - For each FAIL row, creates the local screenshot png on disk
for plat in mac android; do
  cat > "$TMP/run-$plat" << 'STUB'
#!/usr/bin/env bash
plat="$(basename "$0" | sed 's/^run-//')"
calls_dir="${CALLS_DIR:-$TMP}"
echo "$*" >> "$calls_dir/calls.$plat"

out=""
tag=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out="$2"; shift 2 ;;
    --tag) tag="$2"; shift 2 ;;
    *) shift ;;
  esac
done

uc_plat="$(echo "$plat" | tr '[:lower:]' '[:upper:]')"
rc_var="STUB_${uc_plat}_RC"
results_var="STUB_${uc_plat}_RESULTS"
err_var="STUB_${uc_plat}_ERR"

rc="${!rc_var:-0}"
if [[ "$rc" -ne 0 ]]; then
  echo "${!err_var:-ERROR: preflight failed for $plat}" >&2
  exit "$rc"
fi

if [[ -n "$out" ]]; then
  mkdir -p "$(dirname "$out")"
  if [[ -n "${!results_var:-}" ]]; then
    printf '%s\n' "${!results_var}" > "$out"
  else
    printf '%s\tlaunch-cold-start\tPASS\tstub\n' "$plat" > "$out"
  fi
  while IFS=$'\t' read -r p id st ev; do
    if [[ "$st" == "FAIL" && -n "$tag" && -n "$id" ]]; then
      mkdir -p "smoke-reports/$tag" "$(dirname "$out")"
      touch "smoke-reports/$tag/$p-$id.png"
      touch "$(dirname "$out")/$p-$id.png"
    fi
  done < "$out"
fi
exit 0
STUB
done

# Stub sync runner: logs argv, creates empty results file, exits 0.
cat > "$TMP/run-sync" << 'STUB'
#!/usr/bin/env bash
calls_dir="${CALLS_DIR:-$TMP}"
echo "$*" >> "$calls_dir/calls.sync"
out=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out="$2"; shift 2 ;;
    *) shift ;;
  esac
done
[[ -n "$out" ]] && : > "$out"
exit 0
STUB

# Stub gh:
# - Logs argv to $CALLS_DIR/calls.gh
# - 'release download' touches the asset unless GH_FAIL=1
# - 'issue list' returns STUB_GH_OPEN_ISSUES when queried for open issues, otherwise []
# - 'issue edit' / 'issue comment' succeed silently
# - 'issue create' returns a fake issue URL
cat > "$TMP/gh" << 'STUB'
#!/usr/bin/env bash
calls_dir="${CALLS_DIR:-$TMP}"
echo "$*" >> "$calls_dir/calls.gh"
case "$1 $2" in
  "release download")
    [[ "${GH_FAIL:-}" == 1 ]] && { echo "release not found" >&2; exit 1; }
    tag="$3"
    dir=""
    pattern=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --dir) dir="$2"; shift 2 ;;
        --pattern) pattern="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    if [[ "${GH_MAC_FAIL:-}" == 1 && "$pattern" == CouchTourBeta-* ]]; then
      echo "asset $pattern not found" >&2
      exit 1
    fi
    if [[ -n "$dir" ]]; then
      if [[ -n "$pattern" ]]; then
        : > "$dir/$pattern"
      else
        : > "$dir/couch-tour-$tag.apk"
      fi
    fi
    ;;
  "issue list")
    has_state_open=false
    for arg in "$@"; do
      [[ "$arg" == "open" ]] && has_state_open=true
    done
    if [[ "$has_state_open" == true && -n "${STUB_GH_OPEN_ISSUES:-}" ]]; then
      echo "$STUB_GH_OPEN_ISSUES"
    else
      echo '[]'
    fi
    ;;
  "issue edit")
    exit 0
    ;;
  "issue comment")
    exit 0
    ;;
  "issue create")
    echo "https://github.com/mkny13/couch-tour/issues/9001"
    exit 0
    ;;
esac
STUB

# Stub mahler: logs argv to $CALLS_DIR/calls.mahler, returns fake issue URL for add phish-in.
cat > "$TMP/mahler" << 'STUB'
#!/usr/bin/env bash
calls_dir="${CALLS_DIR:-$TMP}"
echo "$*" >> "$calls_dir/calls.mahler"
case "$1 $2" in
  "add phish-in")
    echo "https://github.com/mkny13/couch-tour/issues/9001"
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
STUB

chmod +x "$TMP"/run-mac "$TMP"/run-android "$TMP"/run-sync "$TMP"/gh "$TMP"/mahler

# Stub Mac install/launch/quit tools (ditto, open, pkill, ready check)
cat > "$TMP/ditto" << 'STUB'
#!/usr/bin/env bash
calls_dir="${CALLS_DIR:-$TMP}"
echo "$*" >> "$calls_dir/calls.ditto"
# ditto -x -k <zip> <dest>
dest="${*: -1}"
mkdir -p "$dest/Couch Tour Beta.app/Contents"
touch "$dest/Couch Tour Beta.app/Contents/Info.plist"
exit 0
STUB
cat > "$TMP/open" << 'STUB'
#!/usr/bin/env bash
calls_dir="${CALLS_DIR:-$TMP}"
echo "$*" >> "$calls_dir/calls.open"
exit 0
STUB
cat > "$TMP/pkill" << 'STUB'
#!/usr/bin/env bash
calls_dir="${CALLS_DIR:-$TMP}"
echo "$*" >> "$calls_dir/calls.pkill"
exit 0
STUB
cat > "$TMP/mac-ready" << 'STUB'
#!/usr/bin/env bash
calls_dir="${CALLS_DIR:-$TMP}"
echo "ready_check" >> "$calls_dir/calls.mac_ready"
[[ "${MAC_READY_FAIL:-}" == 1 ]] && exit 1
exit 0
STUB
chmod +x "$TMP/ditto" "$TMP/open" "$TMP/pkill" "$TMP/mac-ready"

# Stub adb and emulator
mkdir -p "$TMP/bin"
cat > "$TMP/bin/adb" << STUB
#!/usr/bin/env bash
if [[ "\$1" == devices ]]; then
  echo "List of devices attached"
  [[ -e "$TMP/booted" ]] && printf 'emulator-5554\tdevice\n'
  [[ -n "\${PHONE:-}" ]] && printf 'R5CT123\tdevice\n'
  exit 0
fi
[[ "\$1" == -s ]] && shift 2
case "\$1 \$2" in
  "shell getprop") [[ -e "$TMP/bootprop" ]] && echo 1 ;;
esac
exit 0
STUB
cat > "$TMP/emulator" << STUB
#!/usr/bin/env bash
echo "\$*" > "$TMP/emulator.args"
echo "\$\$" > "$TMP/emulator.pid"
[[ "\${EMU_EXIT:-}" == 1 ]] && exit 1
touch "$TMP/booted"; [[ "\${EMU_NOBOOT:-}" == 1 ]] || touch "$TMP/bootprop"
exec sleep 300
STUB
chmod +x "$TMP/bin/adb" "$TMP/emulator"

# run <name> [VAR=val...] -- <run-smoke args...>; exit code in $RC, calls in $TMP/<name>/calls.*
run() {
  local name="$1"; shift; local envs=() sync_args=(--no-sync)
  while [[ "$1" != -- ]]; do envs+=("$1"); shift; done; shift
  local args=()
  for a in "$@"; do
    if [[ "$a" == --sync ]]; then sync_args=(); else args+=("$a"); fi
  done
  mkdir -p "$TMP/$name"; rm -f "$TMP"/calls.*
  rm -f "$TMP/booted" "$TMP/bootprop" "$TMP/emulator.args" "$TMP/emulator.pid"
  CALLS_DIR="$TMP" \
  env CCTV_SMOKE_RUN_MAC="$TMP/run-mac" \
      CCTV_SMOKE_RUN_ANDROID="$TMP/run-android" \
      CCTV_SMOKE_RUN_SYNC="$TMP/run-sync" \
      CCTV_SMOKE_GH="$TMP/gh" \
      CCTV_SMOKE_MAHLER="$TMP/mahler" \
      PATH="$TMP/bin:$PATH" \
      CCTV_SMOKE_EMULATOR="$TMP/emulator" \
      CCTV_SMOKE_AVD_TIMEOUT=6 \
      CCTV_SMOKE_MAC_APP_DIR="$TMP/$name/Couch Tour Beta.app" \
      CCTV_SMOKE_DITTO="$TMP/ditto" \
      CCTV_SMOKE_OPEN="$TMP/open" \
      CCTV_SMOKE_PKILL="$TMP/pkill" \
      CCTV_SMOKE_MAC_READY_CMD="$TMP/mac-ready" \
      CCTV_SMOKE_MAC_BOOT_TIMEOUT=1 \
      ${envs[@]+"${envs[@]}"} \
      "$DIR/run-smoke.sh" --tag "$TAG" ${sync_args[@]+"${sync_args[@]}"} --out "$TMP/$name/out" "${args[@]}" \
      >"$TMP/$name/stdout" 2>"$TMP/$name/stderr"
  RC=$?
  for f in "$TMP"/calls.*; do [[ -e "$f" ]] && mv "$f" "$TMP/$name/$(basename "$f")"; done
}
called() { [[ -s "$TMP/$1/calls.$2" ]]; }
argv() { cat "$TMP/$1/calls.$2" 2>/dev/null; }

# ==============================================================================
# 1-5. Core orchestrator & bug filing contract (#357, #358)
# ==============================================================================

# Case 1: all-pass, both platforms
run all-pass -- --platform both
check "1. all-pass: exit 0" test "$RC" = 0
check "1. all-pass: report exists" test -f "$TMP/all-pass/out/$TAG.md"
check "1. all-pass: mac runner invoked" called all-pass mac
check "1. all-pass: android runner invoked" called all-pass android
check "1. all-pass: exactly one Tag: line" test "$(grep -c "^Tag: $TAG\$" "$TMP/all-pass/out/$TAG.md")" = 1
check "1. all-pass: exactly one Smoke: line" test "$(grep -c '^Smoke: ' "$TMP/all-pass/out/$TAG.md")" = 1
check "1. all-pass: Smoke: PASS" grep -q '^Smoke: PASS$' "$TMP/all-pass/out/$TAG.md"
check "1. all-pass: no mahler add in log" bash -c "! grep -q 'add phish-in' '$TMP/all-pass/calls.mahler' 2>/dev/null"

# Case 2: one FAIL, first run
fail_tsv=$'mac\tsearch-artist-hit\tFAIL\tartist not found'
run one-fail STUB_MAC_RESULTS="$fail_tsv" -- --platform both
check "2. one-fail: exit 0" test "$RC" = 0
check "2. one-fail: exactly one Smoke: line" test "$(grep -c '^Smoke: ' "$TMP/one-fail/out/$TAG.md")" = 1
check "2. one-fail: Smoke: FAIL" grep -q '^Smoke: FAIL$' "$TMP/one-fail/out/$TAG.md"
check "2. one-fail: report mentions screenshot" grep -q "smoke-reports/$TAG/mac-search-artist-hit.png" "$TMP/one-fail/out/$TAG.md"
check "2. one-fail: screenshot exists on disk" test -f "smoke-reports/$TAG/mac-search-artist-hit.png"
check "2. one-fail: exactly one mahler add call" test "$(grep -c 'add phish-in' "$TMP/one-fail/calls.mahler" 2>/dev/null)" = 1
check "2. one-fail: mahler body contains marker" grep -q 'smoke-journey:search-artist-hit' "$TMP/one-fail/calls.mahler"
check "2. one-fail: gh issue edit labels mahler" grep -Eq 'issue edit 9001 .*--add-label mahler' "$TMP/one-fail/calls.gh"

# Case 3: same FAIL, repeat run (dedupe)
existing_issue='[{"number":9001,"url":"https://github.com/mkny13/couch-tour/issues/9001","title":"Smoke journey failing: search-artist-hit","body":"<!-- smoke-journey:search-artist-hit -->"}]'
run repeat-fail STUB_MAC_RESULTS="$fail_tsv" STUB_GH_OPEN_ISSUES="$existing_issue" -- --platform both
check "3. repeat-fail: exit 0" test "$RC" = 0
check "3. repeat-fail: exactly one Smoke: line" test "$(grep -c '^Smoke: ' "$TMP/repeat-fail/out/$TAG.md")" = 1
check "3. repeat-fail: Smoke: FAIL" grep -q '^Smoke: FAIL$' "$TMP/repeat-fail/out/$TAG.md"
check "3. repeat-fail: no mahler add call" bash -c "! grep -q 'add phish-in' '$TMP/repeat-fail/calls.mahler' 2>/dev/null"
check "3. repeat-fail: gh issue comment called" grep -q 'issue comment 9001' "$TMP/repeat-fail/calls.gh"

# Case 4: --no-file-bugs
run no-file-bugs STUB_MAC_RESULTS="$fail_tsv" -- --platform both --no-file-bugs
check "4. no-file-bugs: exit 0" test "$RC" = 0
check "4. no-file-bugs: exactly one Smoke: line" test "$(grep -c '^Smoke: ' "$TMP/no-file-bugs/out/$TAG.md")" = 1
check "4. no-file-bugs: Smoke: FAIL" grep -q '^Smoke: FAIL$' "$TMP/no-file-bugs/out/$TAG.md"
check "4. no-file-bugs: no mahler add" bash -c "! grep -q 'add phish-in' '$TMP/no-file-bugs/calls.mahler' 2>/dev/null"
check "4. no-file-bugs: no gh issue edit/comment/create" bash -c "! grep -Eq 'issue (edit|comment|create)' '$TMP/no-file-bugs/calls.gh' 2>/dev/null"

# Case 5: one platform preflight-fails (stub exits 2)
run preflight-fail STUB_ANDROID_RC=2 STUB_ANDROID_ERR="ERROR: emulator boot timeout" -- --platform both
check "5. preflight-fail: exit 2" test "$RC" = 2
check "5. preflight-fail: report exists" test -f "$TMP/preflight-fail/out/$TAG.md"
check "5. preflight-fail: exactly one Tag: line" test "$(grep -c "^Tag: $TAG\$" "$TMP/preflight-fail/out/$TAG.md")" = 1
check "5. preflight-fail: exactly one Smoke: line" test "$(grep -c '^Smoke: ' "$TMP/preflight-fail/out/$TAG.md")" = 1
check "5. preflight-fail: Smoke: FAIL" grep -q '^Smoke: FAIL$' "$TMP/preflight-fail/out/$TAG.md"
check "5. preflight-fail: never Smoke: PASS" bash -c "! grep -q '^Smoke: PASS' '$TMP/preflight-fail/out/$TAG.md'"
check "5. preflight-fail: report names runner error" grep -q "emulator boot timeout" "$TMP/preflight-fail/out/$TAG.md"

# ==============================================================================
# Flag pass-through, download, and AVD logic (#610, #640)
# ==============================================================================

# (a) --allow-focus reaches mac only when given
run a1 -- --platform mac --allow-focus
check "a: --allow-focus reaches the mac runner" grep -q -- '--allow-focus' "$TMP/a1/calls.mac"
run a2 -- --platform mac
check "a: absent without the flag" bash -c "! grep -q -- --allow-focus '$TMP/a2/calls.mac'"

# (b) env var does the same
run b CCTV_SMOKE_ALLOW_FOCUS=1 -- --platform mac
check "b: CCTV_SMOKE_ALLOW_FOCUS=1 passes --allow-focus" grep -q -- '--allow-focus' "$TMP/b/calls.mac"

# (c) --apk/--serial reach android, no download
run c -- --platform android --apk /x/my.apk --serial emu-1
check "c: android gets --apk and --serial" bash -c "grep -q -- '--apk /x/my.apk' '$TMP/c/calls.android' && grep -q -- '--serial emu-1' '$TMP/c/calls.android'"
check "c: gh release download not called" bash -c "! grep -q 'release download' '$TMP/c/calls.gh' 2>/dev/null"

# (d) default: download the tag's asset and hand it to android
run d -- --platform android
check "d: gh release download <tag> --pattern couch-tour-<tag>.apk" grep -Eq "^release download $TAG .*--pattern couch-tour-$TAG.apk" "$TMP/d/calls.gh"
check "d: android gets the downloaded --apk" grep -q -- "--apk $TMP/d/out/$TAG/couch-tour-$TAG.apk" "$TMP/d/calls.android"
check "d: exit 0" test "$RC" = 0

# (e) failed download: exit 2, android not run, reason names the download
run e GH_FAIL=1 -- --platform both
check "e: exit 2" test "$RC" = 2
check "e: android runner not invoked" bash -c "[[ ! -s '$TMP/e/calls.android' ]]"
check "e: mac still ran" called e mac
check "e: report names the download" grep -q "could not download couch-tour-$TAG.apk" "$TMP/e/out/$TAG.md"

# (f) --build-apk: no --apk, no gh call
run f -- --platform android --build-apk
check "f: android gets no --apk" bash -c "! grep -q -- --apk '$TMP/f/calls.android'"
check "f: no gh call" bash -c "[[ ! -s '$TMP/f/calls.gh' ]] || ! grep -q 'release download' '$TMP/f/calls.gh'"

# (g) --apk + --build-apk is a usage error
run g -- --platform android --apk /x/a.apk --build-apk
check "g: exit 1" test "$RC" = 1

# (h) mac-only never downloads
run h -- --platform mac
check "h: no gh release download" bash -c "! grep -q 'release download' '$TMP/h/calls.gh' 2>/dev/null"

# (i) --avd / CCTV_SMOKE_AVD reach android only
run i -- --platform android --apk /x/a.apk --avd phishin_test
check "i: android gets --avd" grep -q -- '--avd phishin_test' "$TMP/i/calls.android"
run i2 CCTV_SMOKE_AVD=envavd -- --platform android --apk /x/a.apk
check "i: CCTV_SMOKE_AVD passes --avd" grep -q -- '--avd envavd' "$TMP/i2/calls.android"
run i3 -- --platform android --apk /x/a.apk
check "i: absent without the flag" bash -c "! grep -q -- --avd '$TMP/i3/calls.android'"

# (j) run-android.sh --avd boot logic with stub adb + emulator
avd_run() { # name [VAR=val...] -- args; stderr in $TMP/<name>.err
  local name="$1"; shift; local envs=()
  while [[ "$1" != -- ]]; do envs+=("$1"); shift; done; shift
  rm -f "$TMP/booted" "$TMP/bootprop" "$TMP/emulator.args" "$TMP/emulator.pid"
  env PATH="$TMP/bin:$PATH" CCTV_SMOKE_EMULATOR="$TMP/emulator" CCTV_SMOKE_AVD_TIMEOUT=6 ${envs[@]+"${envs[@]}"} \
    "$DIR/run-android.sh" --apk "$TMP/none.apk" "$@" >/dev/null 2>"$TMP/$name.err"
  RC=$?
}
avd_run j1 -- --avd phishin_test
check "j1: boots emulator headless with the AVD" grep -q -- '-avd phishin_test -no-window -no-audio -no-snapshot-save' "$TMP/emulator.args"
check "j1: uses the emulator serial" grep -q "booted as emulator-5554" "$TMP/j1.err"
check "j1: emulator killed on exit" bash -c "! kill -0 \$(cat '$TMP/emulator.pid') 2>/dev/null"
avd_run j2 EMU_NOBOOT=1 -- --avd phishin_test
check "j2: boot timeout exits 2 with ERROR" bash -c "[[ $RC == 2 ]] && grep -q 'ERROR:.*did not finish booting' '$TMP/j2.err'"
check "j2: emulator killed after timeout" bash -c "! kill -0 \$(cat '$TMP/emulator.pid') 2>/dev/null"
avd_run j3 PHONE=1 -- --avd phishin_test
check "j3: physical device not used" bash -c "! grep -q R5CT123 '$TMP/j3.err'"
avd_run j4 EMU_EXIT=1 -- --avd phishin_test
check "j4: emulator dying exits 2" bash -c "[[ $RC == 2 ]] && grep -q 'ERROR:.*exited before booting' '$TMP/j4.err'"
avd_run j5 CCTV_SMOKE_EMULATOR=/nonexistent -- --avd phishin_test
check "j5: missing emulator binary exits 2" bash -c "[[ $RC == 2 ]] && grep -q 'ERROR:.*emulator binary not found' '$TMP/j5.err'"

# (k) mac::click_retry: a click that fails once then succeeds must not fail the journey (#712)
click_retry_run() { rm -f "$TMP/click.count"; env FN="$(awk '/^mac::click_retry\(\)/{p=1} p{print} p&&/^}/{exit}' "$DIR/run-mac.sh")" COUNT="$TMP/click.count" FAILS="$1" bash -c '
    smoke::log() { :; }
    mac::click() { n=$(( $(cat "$COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$COUNT"; (( n > FAILS )); }
    eval "$FN"
    SMOKE_CLICK_RETRY_DELAY=0
    mac::click_retry sidebar.nav.search; echo "$? $(cat "$COUNT")"
  ' 2>/dev/null; }
check "k1: click fails once then succeeds -> ok on attempt 2" test "$(click_retry_run 1)" = "0 2"
check "k2: click always fails -> gives up after 3 attempts" test "$(click_retry_run 99)" = "1 3"
check "k3: both journeys use mac::click_retry for the search nav" bash -c "! grep -q 'if ! mac::click \"sidebar.nav.search\"' '$DIR/run-mac.sh'"
check "k4: mac::click_retry is callable without calling mac::click first" bash -c '
  eval "$(sed -n "/^mac::click()/,/^mac::type()/p" "'"$DIR"'/run-mac.sh" | sed "/^mac::type()/d")"
  smoke::log() { :; }
  mac::click() { return 0; }
  mac::click_retry test_id
'

# k5: nav-reaches-every-destination uses mac::click_retry for the six sidebar
# nav destinations (a single-attempt click can race window animation, #727).
check "k5: nav-reaches-every-destination uses click_retry in the loop" bash -c '
  block="$(sed -n "/^mac_run_nav_reaches_every_destination()/,/^}/p" "'"$DIR"'/run-mac.sh")"
  # The loop body must click each nav via the retrying helper.
  grep -q "mac::click_retry \"\$nav\"" <<< "$block" || { echo "no click_retry in nav loop"; exit 1; }
  # No single-attempt click of a literal sidebar.nav.* inside the loop body.
  loop_body="$(sed -n "/for pair in/,/done/p" <<< "$block")"
  if grep -q "mac::click \"sidebar\.nav\." <<< "$loop_body"; then
    echo "single-attempt click of a literal sidebar.nav.* in the loop"; exit 1
  fi
'

# k6: next-stop-chip-focus settles the app, waits for sidebar.nav.home, and uses
# mac::click_retry so it reliably reaches Home mid-suite (#728).
check "k6: next-stop-chip-focus reliably reaches Home" bash -c '
  block="$(sed -n "/^mac_run_next_stop_chip_focus()/,/^}/p" "'"$DIR"'/run-mac.sh")"
  grep -q "mac::close_auxiliary_windows" <<< "$block" || { echo "no close_auxiliary_windows"; exit 1; }
  grep -q "mac::wait_for_id \"sidebar\.nav\.home\"" <<< "$block" || { echo "no wait_for_id sidebar.nav.home"; exit 1; }
  grep -q "mac::click_retry \"sidebar\.nav\.home\"" <<< "$block" || { echo "no click_retry for sidebar.nav.home"; exit 1; }
  if grep -q "if ! mac::click \"sidebar\.nav\.home\"" <<< "$block"; then
    echo "single-attempt click of sidebar.nav.home in next-stop-chip-focus"; exit 1
  fi
'

# (l) Sync round trip forwards --serial and --avd, and keeps emulator alive across both (#741)
run l1 -- --platform both --serial emu-123 --sync
check "l1: sync gets --serial" grep -q -- '--serial emu-123' "$TMP/l1/calls.sync"
check "l1: android gets --serial" grep -q -- '--serial emu-123' "$TMP/l1/calls.android"

run l2 -- --platform both --avd phishin_test --sync
check "l2: android gets --serial" grep -q -- '--serial emulator-5554' "$TMP/l2/calls.android"
check "l2: android gets --avd" grep -q -- '--avd phishin_test' "$TMP/l2/calls.android"
check "l2: sync gets --serial" grep -q -- '--serial emulator-5554' "$TMP/l2/calls.sync"
check "l2: sync gets --avd" grep -q -- '--avd phishin_test' "$TMP/l2/calls.sync"
check "l2: emulator was running during run" test -f "$TMP/l2/calls.sync"
check "l2: emulator killed on exit" bash -c "! kill -0 \$(cat '$TMP/emulator.pid') 2>/dev/null"

# ==============================================================================
# (m) playback-reaches-playing Android journey wiring and media_session polling (#766)
# ==============================================================================
check "m1: playback-reaches-playing present in run-android.sh ALL_JOURNEYS" bash -c '
  awk "/^ALL_JOURNEYS=\\(/, /^\\)/" "'"$DIR"'/run-android.sh" | grep -q "playback-reaches-playing"
'
check "m2: android_run_playback_reaches_playing defined in run-android.sh" grep -q "^android_run_playback_reaches_playing()" "$DIR/run-android.sh"
check "m3: JOURNEYS.md specifies playback-reaches-playing referencing media_session state=3" bash -c '
  awk "/^### \`playback-reaches-playing\`/, /^---/" "'"$DIR"'/JOURNEYS.md" | grep -Eq "media_session.*state=3"
'
check "m4: check-journeys.sh agrees on playback-reaches-playing for android" bash -c '
  "'"$DIR"'/check-journeys.sh" >/dev/null 2>&1
'
check "m5: android_media_session_state parses PLAYING and BUFFERING" bash -c '
  source "'"$DIR"'/lib.sh"
  FN="$(awk "/^android_media_session_state\\(\\)/{p=1} p{print} p&&/^}/{exit}" "'"$DIR"'/run-android.sh")"
  eval "$FN"
  BETA_PKG="dev.mike.couchtour.beta"
  adb_cmd() {
    cat << "EOF"
MEDIA SESSION SERVICE (dumpsys media_session)
  Sessions Stack - have 1 sessions:
    androidx.media3.session.id. dev.mike.couchtour.beta/androidx.media3.session.id./4 (userId=0)
      ownerPid=123, ownerUid=1000, userId=0
      package=dev.mike.couchtour.beta
      state=PlaybackState {state=PLAYING(3), position=1000, speed=1.0}
EOF
  }
  st="$(android_media_session_state)"
  [[ "$st" == "PLAYING 3" ]] || { echo "expected PLAYING 3, got $st"; exit 1; }

  adb_cmd() {
    cat << "EOF"
MEDIA SESSION SERVICE (dumpsys media_session)
  Sessions Stack - have 1 sessions:
    androidx.media3.session.id. dev.mike.couchtour.beta/androidx.media3.session.id./4 (userId=0)
      ownerPid=123, ownerUid=1000, userId=0
      package=dev.mike.couchtour.beta
      state=PlaybackState {state=BUFFERING(6), position=0, speed=0.0}
EOF
  }
  st="$(android_media_session_state)"
  [[ "$st" == "BUFFERING 6" ]] || { echo "expected BUFFERING 6, got $st"; exit 1; }
'
check "m6: android_run_playback_reaches_playing passes on state=3" bash -c '
  mkdir -p "'"$TMP"'/m6"
  touch "'"$TMP"'/m6/fake.apk"
  cat > "'"$TMP"'/m6/adb" << STUB_ADB
#!/usr/bin/env bash
case "\$*" in
  devices*) printf "List of devices attached\nstub-emu\tdevice\n" ;;
  *"install"*) echo "Success" ;;
  *"shell pm list packages"*) echo "package:dev.mike.couchtour.beta" ;;
  *"dumpsys media_session"*)
    cat << "DUMP"
MEDIA SESSION SERVICE (dumpsys media_session)
  Sessions Stack - have 1 sessions:
    androidx.media3.session.id. dev.mike.couchtour.beta/androidx.media3.session.id./4 (userId=0)
      package=dev.mike.couchtour.beta
      state=PlaybackState {state=PLAYING(3), position=1000}
DUMP
    ;;
  *"exec-out cat /sdcard/cctv-ui.xml"*)
    echo "<hierarchy><node index=\"0\" resource-id=\"dev.mike.couchtour.beta:id/nav.home\" bounds=\"[0,0][100,100]\" /></hierarchy>"
    ;;
  *) exit 0 ;;
esac
exit 0
STUB_ADB
  chmod +x "'"$TMP"'/m6/adb"
  PATH="'"$TMP"'/m6:$PATH" CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG="nav.home" \
    "'"$DIR"'/run-android.sh" --serial stub-emu --apk "'"$TMP"'/m6/fake.apk" --journey playback-reaches-playing --out "'"$TMP"'/m6/out.tsv" --timeout 2 >/dev/null 2>&1
  grep -q "playback-reaches-playing	PASS" "'"$TMP"'/m6/out.tsv"
'
check "m7: android_run_playback_reaches_playing fails with logcat on buffering timeout" bash -c '
  mkdir -p "'"$TMP"'/m7"
  touch "'"$TMP"'/m7/fake.apk"
  cat > "'"$TMP"'/m7/adb" << STUB_ADB
#!/usr/bin/env bash
case "\$*" in
  devices*) printf "List of devices attached\nstub-emu\tdevice\n" ;;
  *"install"*) echo "Success" ;;
  *"shell pm list packages"*) echo "package:dev.mike.couchtour.beta" ;;
  *"dumpsys media_session"*)
    cat << "DUMP"
  Sessions Stack - have 1 sessions:
    androidx.media3.session.id. dev.mike.couchtour.beta/androidx.media3.session.id./4 (userId=0)
      package=dev.mike.couchtour.beta
      state=PlaybackState {state=BUFFERING(6), position=0}
DUMP
    ;;
  *"logcat"*)
    echo "stub_logcat_called" >> "'"$TMP"'/m7/logcat.invoked"
    ;;
  *"exec-out cat /sdcard/cctv-ui.xml"*)
    echo "<hierarchy><node index=\"0\" resource-id=\"dev.mike.couchtour.beta:id/nav.home\" bounds=\"[0,0][100,100]\" /></hierarchy>"
    ;;
  *) exit 0 ;;
esac
exit 0
STUB_ADB
  chmod +x "'"$TMP"'/m7/adb"
  PATH="'"$TMP"'/m7:$PATH" CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG="nav.home" \
    "'"$DIR"'/run-android.sh" --serial stub-emu --apk "'"$TMP"'/m7/fake.apk" --journey playback-reaches-playing --out "'"$TMP"'/m7/out.tsv" --timeout 1 >/dev/null 2>&1
  grep -q "playback-reaches-playing	FAIL" "'"$TMP"'/m7/out.tsv" && test -f "'"$TMP"'/m7/logcat.invoked"
'
check "m8: android_run_playback_reaches_playing navigates from Search to Home and opens discover row for show.play" bash -c '
  mkdir -p "'"$TMP"'/m8"
  touch "'"$TMP"'/m8/fake.apk"
  echo "search" > "'"$TMP"'/m8/state"
  : > "'"$TMP"'/m8/taps.log"
  cat > "'"$TMP"'/m8/adb" << STUB_ADB
#!/usr/bin/env bash
state_file="'"$TMP"'/m8/state"
taps_file="'"$TMP"'/m8/taps.log"
case "\$*" in
  devices*) printf "List of devices attached\nstub-emu\tdevice\n" ;;
  *"install"*) echo "Success" ;;
  *"shell pm list packages"*) echo "package:dev.mike.couchtour.beta" ;;
  *"shell input tap 10 110"*)
    echo "nav.home" >> "\$taps_file"
    echo "home" > "\$state_file"
    ;;
  *"shell input tap 50 40"*)
    echo "discover.row" >> "\$taps_file"
    echo "show" > "\$state_file"
    ;;
  *"shell input tap 50 80"*)
    echo "show.play" >> "\$taps_file"
    echo "playing" > "\$state_file"
    ;;
  *"dumpsys media_session"*)
    if [[ "\$(cat "\$state_file")" == "playing" ]]; then
      cat << "DUMP"
MEDIA SESSION SERVICE (dumpsys media_session)
  Sessions Stack - have 1 sessions:
    androidx.media3.session.id. dev.mike.couchtour.beta/androidx.media3.session.id./4 (userId=0)
      package=dev.mike.couchtour.beta
      state=PlaybackState {state=PLAYING(3), position=1000}
DUMP
    else
      cat << "DUMP"
MEDIA SESSION SERVICE (dumpsys media_session)
  Sessions Stack - have 1 sessions:
    androidx.media3.session.id. dev.mike.couchtour.beta/androidx.media3.session.id./4 (userId=0)
      package=dev.mike.couchtour.beta
      state=PlaybackState {state=PAUSED(2), position=0}
DUMP
    fi
    ;;
  *"exec-out cat /sdcard/cctv-ui.xml"*)
    st=\$(cat "\$state_file")
    case "\$st" in
      search)
        echo "<hierarchy><node index=\"0\" resource-id=\"dev.mike.couchtour.beta:id/search.results\" bounds=\"[0,0][100,100]\" /><node index=\"1\" resource-id=\"dev.mike.couchtour.beta:id/nav.home\" bounds=\"[0,100][20,120]\" /></hierarchy>" ;;
      home)
        echo "<hierarchy><node index=\"0\" resource-id=\"dev.mike.couchtour.beta:id/nav.home\" bounds=\"[0,100][20,120]\" /><node index=\"1\" resource-id=\"dev.mike.couchtour.beta:id/home.section.discover.row.1\" bounds=\"[0,20][100,60]\" /></hierarchy>" ;;
      show|playing)
        echo "<hierarchy><node index=\"0\" resource-id=\"dev.mike.couchtour.beta:id/show.play\" bounds=\"[20,60][80,100]\" /></hierarchy>" ;;
    esac
    ;;
  *) exit 0 ;;
esac
exit 0
STUB_ADB
  chmod +x "'"$TMP"'/m8/adb"
  PATH="'"$TMP"'/m8:$PATH" CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG="show.play" \
    "'"$DIR"'/run-android.sh" --serial stub-emu --apk "'"$TMP"'/m8/fake.apk" --journey playback-reaches-playing --out "'"$TMP"'/m8/out.tsv" --timeout 2 >/dev/null 2>&1
  grep -q "playback-reaches-playing	PASS" "'"$TMP"'/m8/out.tsv" && \
    grep -q "^nav.home$" "'"$TMP"'/m8/taps.log" && \
    [[ "$(head -n1 "'"$TMP"'/m8/taps.log")" == "nav.home" ]]
'

# ==============================================================================
# (n) Unattended Mac beta download, install, launch, readiness, and quit (#949)
# ==============================================================================

run n1 -- --platform mac --allow-focus
check "n1: exit 0" test "$RC" = 0
check "n1: gh downloads CouchTourBeta-<tag>.zip" grep -Eq "^release download $TAG .*--pattern CouchTourBeta-$TAG.zip" "$TMP/n1/calls.gh"
check "n1: ditto extracts CouchTourBeta-<tag>.zip" grep -q -- "-x -k .*CouchTourBeta-$TAG.zip" "$TMP/n1/calls.ditto"
check "n1: app installed to CCTV_SMOKE_MAC_APP_DIR" test -f "$TMP/n1/Couch Tour Beta.app/Contents/Info.plist"
check "n1: open launches installed app" grep -q -- "$TMP/n1/Couch Tour Beta.app" "$TMP/n1/calls.open"
check "n1: readiness check ran" test -s "$TMP/n1/calls.mac_ready"
check "n1: mac runner invoked" called n1 mac
check "n1: pkill called at least twice (before install + on exit)" test "$(grep -c -- '-x Couch Tour Beta' "$TMP/n1/calls.pkill" 2>/dev/null || echo 0)" -ge 2

run n2 GH_MAC_FAIL=1 -- --platform mac --allow-focus
check "n2: missing Mac asset exits 2" test "$RC" = 2
check "n2: mac runner not invoked" bash -c "[[ ! -s '$TMP/n2/calls.mac' ]]"
check "n2: open not called" bash -c "[[ ! -s '$TMP/n2/calls.open' ]]"
check "n2: stderr names missing zip" grep -q "could not download CouchTourBeta-$TAG.zip from release $TAG" "$TMP/n2/stderr"

run n2b GH_MAC_FAIL=1 -- --platform both --allow-focus
check "n2b: both platforms with missing Mac asset exits 2" test "$RC" = 2
check "n2b: mac runner not invoked" bash -c "[[ ! -s '$TMP/n2b/calls.mac' ]]"
check "n2b: android still ran" called n2b android
check "n2b: report names missing zip" grep -q "could not download CouchTourBeta-$TAG.zip from release $TAG" "$TMP/n2b/out/$TAG.md"

run n3 -- --platform mac
check "n3: interactive mac run exits 0" test "$RC" = 0
check "n3: no gh release download" bash -c "! grep -q 'release download' '$TMP/n3/calls.gh' 2>/dev/null"
check "n3: no ditto" bash -c "[[ ! -s '$TMP/n3/calls.ditto' ]]"
check "n3: no open" bash -c "[[ ! -s '$TMP/n3/calls.open' ]]"
check "n3: no pkill" bash -c "[[ ! -s '$TMP/n3/calls.pkill' ]]"
check "n3: mac runner invoked" called n3 mac

run n4 MAC_READY_FAIL=1 CCTV_SMOKE_MAC_BOOT_TIMEOUT=0 -- --platform both --allow-focus
check "n4: readiness timeout exits 2" test "$RC" = 2
check "n4: mac runner not invoked" bash -c "[[ ! -s '$TMP/n4/calls.mac' ]]"
check "n4: pkill quits launched app on exit" test "$(grep -c -- '-x Couch Tour Beta' "$TMP/n4/calls.pkill" 2>/dev/null || echo 0)" -ge 2
check "n4: report names readiness timeout" grep -q "Couch Tour Beta window not ready" "$TMP/n4/out/$TAG.md"

# ==============================================================================
# (o) android::open_external URL verification, retry, and error diagnostics (#1144)
# ==============================================================================
check "o1: open-url-plays-external retries text input when open-url.field drops chars and passes" bash -c '
  mkdir -p "'"$TMP"'/o1"
  touch "'"$TMP"'/o1/fake.apk"
  echo "home" > "'"$TMP"'/o1/state"
  echo "0" > "'"$TMP"'/o1/typed_count"
  cat > "'"$TMP"'/o1/adb" << STUB_ADB
#!/usr/bin/env bash
state_file="'"$TMP"'/o1/state"
typed_file="'"$TMP"'/o1/typed_count"
case "\$*" in
  devices*) printf "List of devices attached\nstub-emu\tdevice\n" ;;
  *"install"*) echo "Success" ;;
  *"shell pm list packages"*) echo "package:dev.mike.couchtour.beta" ;;
  *"shell input tap 10 10"*) echo "library" > "\$state_file" ;;
  *"shell input tap 20 20"*) echo "dialog" > "\$state_file" ;;
  *"shell input text"*)
    n=\$(cat "\$typed_file")
    n=\$((n + 1))
    echo "\$n" > "\$typed_file"
    if [[ \$n -eq 1 ]]; then
      echo "dialog_partial" > "\$state_file"
    else
      echo "dialog_full" > "\$state_file"
    fi
    ;;
  *"shell input tap 40 40"*)
    if [[ "\$(cat "\$state_file")" == "dialog_full" ]]; then
      echo "external" > "\$state_file"
    else
      echo "dialog_error" > "\$state_file"
    fi
    ;;
  *"shell input tap 50 50"*) echo "playing" > "\$state_file" ;;
  *"exec-out cat /sdcard/cctv-ui.xml"*)
    st=\$(cat "\$state_file")
    case "\$st" in
      home)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/nav.library\" bounds=\"[0,0][20,20]\" /></hierarchy>" ;;
      library)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/library.open-url\" bounds=\"[10,10][30,30]\" /></hierarchy>" ;;
      dialog)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/open-url.field\" text=\"\" bounds=\"[20,20][40,40]\" /><node resource-id=\"dev.mike.couchtour.beta:id/open-url.confirm\" bounds=\"[30,30][50,50]\" /></hierarchy>" ;;
      dialog_partial)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/open-url.field\" text=\"tps://archive.org\" bounds=\"[20,20][40,40]\" /><node resource-id=\"dev.mike.couchtour.beta:id/open-url.confirm\" bounds=\"[30,30][50,50]\" /></hierarchy>" ;;
      dialog_full)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/open-url.field\" text=\"https://archive.org/details/stnickspicks2024.flac16\" bounds=\"[20,20][40,40]\" /><node resource-id=\"dev.mike.couchtour.beta:id/open-url.confirm\" bounds=\"[30,30][50,50]\" /></hierarchy>" ;;
      dialog_error)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/open-url.field\" text=\"tps://archive.org\" bounds=\"[20,20][40,40]\" /><node resource-id=\"dev.mike.couchtour.beta:id/open-url.error\" text=\"Invalid\" bounds=\"[20,40][40,60]\" /><node resource-id=\"dev.mike.couchtour.beta:id/open-url.confirm\" bounds=\"[30,30][50,50]\" /></hierarchy>" ;;
      external)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/external.play\" bounds=\"[40,40][60,60]\" /><node resource-id=\"dev.mike.couchtour.beta:id/external.track.0\" bounds=\"[0,60][100,80]\" /></hierarchy>" ;;
      playing)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/miniplayer.row\" bounds=\"[0,80][100,100]\" /></hierarchy>" ;;
    esac
    ;;
  *) exit 0 ;;
esac
exit 0
STUB_ADB
  chmod +x "'"$TMP"'/o1/adb"
  PATH="'"$TMP"'/o1:$PATH" \
    "'"$DIR"'/run-android.sh" --serial stub-emu --apk "'"$TMP"'/o1/fake.apk" --journey open-url-plays-external --out "'"$TMP"'/o1/out.tsv" --timeout 2 >/dev/null 2>&1
  grep -q "open-url-plays-external	PASS" "'"$TMP"'/o1/out.tsv" && test "$(cat "'"$TMP"'/o1/typed_count")" -eq 2
'

check "o2: open-url-plays-external reports external.error message when source fails to load" bash -c '
  mkdir -p "'"$TMP"'/o2"
  touch "'"$TMP"'/o2/fake.apk"
  echo "home" > "'"$TMP"'/o2/state"
  cat > "'"$TMP"'/o2/adb" << STUB_ADB
#!/usr/bin/env bash
state_file="'"$TMP"'/o2/state"
case "\$*" in
  devices*) printf "List of devices attached\nstub-emu\tdevice\n" ;;
  *"install"*) echo "Success" ;;
  *"shell pm list packages"*) echo "package:dev.mike.couchtour.beta" ;;
  *"shell input tap 10 10"*) echo "library" > "\$state_file" ;;
  *"shell input tap 20 20"*) echo "dialog" > "\$state_file" ;;
  *"shell input text"*) echo "dialog_full" > "\$state_file" ;;
  *"shell input tap 40 40"*) echo "external_err" > "\$state_file" ;;
  *"exec-out cat /sdcard/cctv-ui.xml"*)
    st=\$(cat "\$state_file")
    case "\$st" in
      home)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/nav.library\" bounds=\"[0,0][20,20]\" /></hierarchy>" ;;
      library)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/library.open-url\" bounds=\"[10,10][30,30]\" /></hierarchy>" ;;
      dialog)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/open-url.field\" text=\"\" bounds=\"[20,20][40,40]\" /><node resource-id=\"dev.mike.couchtour.beta:id/open-url.confirm\" bounds=\"[30,30][50,50]\" /></hierarchy>" ;;
      dialog_full)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/open-url.field\" text=\"https://archive.org/details/stnickspicks2024.flac16\" bounds=\"[20,20][40,40]\" /><node resource-id=\"dev.mike.couchtour.beta:id/open-url.confirm\" bounds=\"[30,30][50,50]\" /></hierarchy>" ;;
      external_err)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/external.error\" text=\"HTTP 503\" bounds=\"[10,10][90,30]\" /></hierarchy>" ;;
    esac
    ;;
  *) exit 0 ;;
esac
exit 0
STUB_ADB
  chmod +x "'"$TMP"'/o2/adb"
  PATH="'"$TMP"'/o2:$PATH" \
    "'"$DIR"'/run-android.sh" --serial stub-emu --apk "'"$TMP"'/o2/fake.apk" --journey open-url-plays-external --out "'"$TMP"'/o2/out.tsv" --timeout 1 >/dev/null 2>&1
  grep -q "open-url-plays-external	FAIL	external.error shown: HTTP 503" "'"$TMP"'/o2/out.tsv"
'

check "o3: open-url-plays-external reports open-url.error when dialog shows inline error" bash -c '
  mkdir -p "'"$TMP"'/o3"
  touch "'"$TMP"'/o3/fake.apk"
  echo "home" > "'"$TMP"'/o3/state"
  cat > "'"$TMP"'/o3/adb" << STUB_ADB
#!/usr/bin/env bash
state_file="'"$TMP"'/o3/state"
case "\$*" in
  devices*) printf "List of devices attached\nstub-emu\tdevice\n" ;;
  *"install"*) echo "Success" ;;
  *"shell pm list packages"*) echo "package:dev.mike.couchtour.beta" ;;
  *"shell input tap 10 10"*) echo "library" > "\$state_file" ;;
  *"shell input tap 20 20"*) echo "dialog" > "\$state_file" ;;
  *"shell input text"*) echo "dialog_full" > "\$state_file" ;;
  *"shell input tap 40 40"*) echo "dialog_error" > "\$state_file" ;;
  *"exec-out cat /sdcard/cctv-ui.xml"*)
    st=\$(cat "\$state_file")
    case "\$st" in
      home)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/nav.library\" bounds=\"[0,0][20,20]\" /></hierarchy>" ;;
      library)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/library.open-url\" bounds=\"[10,10][30,30]\" /></hierarchy>" ;;
      dialog)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/open-url.field\" text=\"\" bounds=\"[20,20][40,40]\" /><node resource-id=\"dev.mike.couchtour.beta:id/open-url.confirm\" bounds=\"[30,30][50,50]\" /></hierarchy>" ;;
      dialog_full)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/open-url.field\" text=\"https://archive.org/details/stnickspicks2024.flac16\" bounds=\"[20,20][40,40]\" /><node resource-id=\"dev.mike.couchtour.beta:id/open-url.confirm\" bounds=\"[30,30][50,50]\" /></hierarchy>" ;;
      dialog_error)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/open-url.field\" text=\"https://archive.org/details/stnickspicks2024.flac16\" bounds=\"[20,20][40,40]\" /><node resource-id=\"dev.mike.couchtour.beta:id/open-url.error\" text=\"Bad URL\" bounds=\"[20,40][40,60]\" /><node resource-id=\"dev.mike.couchtour.beta:id/open-url.confirm\" bounds=\"[30,30][50,50]\" /></hierarchy>" ;;
    esac
    ;;
  *) exit 0 ;;
esac
exit 0
STUB_ADB
  chmod +x "'"$TMP"'/o3/adb"
  PATH="'"$TMP"'/o3:$PATH" \
    "'"$DIR"'/run-android.sh" --serial stub-emu --apk "'"$TMP"'/o3/fake.apk" --journey open-url-plays-external --out "'"$TMP"'/o3/out.tsv" --timeout 1 >/dev/null 2>&1
  grep -q "open-url-plays-external	FAIL	open-url.error shown: Bad URL" "'"$TMP"'/o3/out.tsv"
'

# ==============================================================================
# (p) search-artist-hit search.field wait, text verification/retry, and IME dismissal
# ==============================================================================
check "p1: search-artist-hit retries text input when search.field drops chars, dismisses IME, and passes" bash -c '
  mkdir -p "'"$TMP"'/p1"
  touch "'"$TMP"'/p1/fake.apk"
  echo "home" > "'"$TMP"'/p1/state"
  echo "0" > "'"$TMP"'/p1/typed_count"
  echo "true" > "'"$TMP"'/p1/ime"
  cat > "'"$TMP"'/p1/adb" << STUB_ADB
#!/usr/bin/env bash
state_file="'"$TMP"'/p1/state"
typed_file="'"$TMP"'/p1/typed_count"
ime_file="'"$TMP"'/p1/ime"
case "\$*" in
  devices*) printf "List of devices attached\nstub-emu\tdevice\n" ;;
  *"install"*) echo "Success" ;;
  *"shell pm list packages"*) echo "package:dev.mike.couchtour.beta" ;;
  *"shell dumpsys input_method"*)
    if [[ "\$(cat "\$ime_file")" == "true" ]]; then
      echo "mInputShown=true"
    else
      echo "mInputShown=false"
    fi
    ;;
  *"shell input tap 10 10"*) echo "search" > "\$state_file" ;;
  *"shell input text"*)
    n=\$(cat "\$typed_file")
    n=\$((n + 1))
    echo "\$n" > "\$typed_file"
    if [[ \$n -eq 1 ]]; then
      echo "search_partial" > "\$state_file"
    else
      echo "search_results_ime" > "\$state_file"
    fi
    ;;
  *"shell input keyevent 4"*)
    echo "false" > "\$ime_file"
    if [[ "\$(cat "\$state_file")" == "search_results_ime" ]]; then
      echo "search_results_visible" > "\$state_file"
    fi
    ;;
  *"exec-out cat /sdcard/cctv-ui.xml"*)
    st=\$(cat "\$state_file")
    case "\$st" in
      home)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/nav.search\" bounds=\"[0,0][20,20]\" /></hierarchy>" ;;
      search)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/search.field\" text=\"\" bounds=\"[20,20][40,40]\" /></hierarchy>" ;;
      search_partial)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/search.field\" text=\"oe\" bounds=\"[20,20][40,40]\" /></hierarchy>" ;;
      search_results_ime)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/search.field\" text=\"moe\" bounds=\"[20,20][40,40]\" /><node resource-id=\"dev.mike.couchtour.beta:id/search.results\" bounds=\"[0,40][100,100]\" /></hierarchy>" ;;
      search_results_visible)
        echo "<hierarchy><node resource-id=\"dev.mike.couchtour.beta:id/search.field\" text=\"moe\" bounds=\"[20,20][40,40]\" /><node resource-id=\"dev.mike.couchtour.beta:id/search.results\" bounds=\"[0,40][100,200]\" /><node resource-id=\"dev.mike.couchtour.beta:id/search.section.artists\" bounds=\"[0,50][100,150]\" /></hierarchy>" ;;
    esac
    ;;
  *) exit 0 ;;
esac
exit 0
STUB_ADB
  chmod +x "'"$TMP"'/p1/adb"
  PATH="'"$TMP"'/p1:$PATH" \
    "'"$DIR"'/run-android.sh" --serial stub-emu --apk "'"$TMP"'/p1/fake.apk" --journey search-artist-hit --out "'"$TMP"'/p1/out.tsv" --timeout 2 >/dev/null 2>&1
  grep -q "search-artist-hit	PASS" "'"$TMP"'/p1/out.tsv" && test "$(cat "'"$TMP"'/p1/typed_count")" -eq 2
'

# ==============================================================================
# (q) mac::relaunch & mac_run_launch_cold_start cold-start budget, open retry, diagnostics (#1188)
# ==============================================================================
mac_relaunch_harness() {
  local work="$1"
  local wait_stub="$2"
  mkdir -p "$work/bin"
  cat > "$work/run.sh" << 'HARNESS'
#!/usr/bin/env bash
set -euo pipefail
WORK="$1"; shift
BIN="$WORK/bin"
PATH="$BIN:$PATH"
BUNDLE_ID="dev.mike.couchtour.mac.beta"
APP_NAME="Couch Tour Beta"
TIMEOUT="${TEST_TIMEOUT:-20}"
ALLOW_FOCUS="true"
NO_INPUT="false"
MAC_AX_TIMED_OUT=0
MAC_RELAUNCH_ERR=""
SMOKE_RELAUNCH_DELAY="${SMOKE_RELAUNCH_DELAY:-0}"

smoke::log() { echo "$*" >> "$WORK/log"; }
smoke::require_journeys_file() { :; }
smoke::result() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" >> "$WORK/results.tsv"; }
mac::focus() { :; }
mac_screenshot() { :; }
osascript() { echo "$*" >> "$WORK/osascript.calls"; return 0; }

eval "$(awk '/^mac::relaunch\(\)/{p=1} p{print} p&&/^}/{exit}' "$RUN_MAC_PATH")"
eval "$(awk '/^mac_run_launch_cold_start\(\)/{p=1} p{print} p&&/^}/{exit}' "$RUN_MAC_PATH")"
HARNESS
  printf '\n%s\n\nmac_run_launch_cold_start\n' "$wait_stub" >> "$work/run.sh"
  chmod +x "$work/run.sh"
}

check "q1: mac::relaunch retries transient open failure after quit, skips redundant wait, and uses >=40s budget" bash -c '
  work="'"$TMP"'/q1"
  mkdir -p "$work/bin"
  echo "0" > "$work/open_count"
  echo "0" > "$work/wait_count"
  cat > "$work/bin/pgrep" << STUB
#!/usr/bin/env bash
n=\$(cat "$work/open_count")
if [[ "\$n" -ge 2 ]]; then exit 0; fi
exit 1
STUB
  cat > "$work/bin/open" << STUB
#!/usr/bin/env bash
n=\$(( \$(cat "$work/open_count") + 1 ))
echo "\$n" > "$work/open_count"
echo "\$*" >> "$work/open.calls"
if [[ "\$n" -eq 1 ]]; then
  echo "LSOpenURLsWithRole() failed with error -600" >&2
  exit 1
fi
exit 0
STUB
  chmod +x "$work/bin/pgrep" "$work/bin/open"
  '"$(declare -f mac_relaunch_harness)"'
  mac_relaunch_harness "$work" "mac::wait_for_id() {
  local n=\$(( \$(cat \"$work/wait_count\") + 1 ))
  echo \"\$n\" > \"$work/wait_count\"
  echo \"\$1 \$2\" >> \"$work/wait.calls\"
  return 0
}"
  RUN_MAC_PATH="'"$DIR"'/run-mac.sh" "$work/run.sh" "$work" >/dev/null 2>&1
  grep -q "mac	launch-cold-start	PASS" "$work/results.tsv" \
    && test "$(cat "$work/open_count")" -eq 2 \
    && test "$(cat "$work/wait_count")" -eq 1 \
    && awk "{ exit (\$2 >= 40 ? 0 : 1) }" "$work/wait.calls"
'

check "q2: mac::relaunch preserves larger --timeout (60s) over 40s floor" bash -c '
  work="'"$TMP"'/q2"
  mkdir -p "$work/bin"
  cat > "$work/bin/pgrep" << STUB
#!/usr/bin/env bash
test -f "$work/opened"
STUB
  cat > "$work/bin/open" << STUB
#!/usr/bin/env bash
touch "$work/opened"
exit 0
STUB
  chmod +x "$work/bin/pgrep" "$work/bin/open"
  '"$(declare -f mac_relaunch_harness)"'
  mac_relaunch_harness "$work" "mac::wait_for_id() {
  echo \"\$1 \$2\" >> \"$work/wait.calls\"
  return 0
}"
  TEST_TIMEOUT=60 RUN_MAC_PATH="'"$DIR"'/run-mac.sh" "$work/run.sh" "$work" >/dev/null 2>&1
  grep -q "sidebar.nav.home 60" "$work/wait.calls"
'

check "q3: mac_run_launch_cold_start distinguishes MAC_AX_TIMED_OUT=1, absent id, and open failure" bash -c '
  # q3a: MAC_AX_TIMED_OUT=1
  work_a="'"$TMP"'/q3a"
  mkdir -p "$work_a/bin"
  cat > "$work_a/bin/pgrep" << STUB
#!/usr/bin/env bash
test -f "$work_a/opened"
STUB
  cat > "$work_a/bin/open" << STUB
#!/usr/bin/env bash
touch "$work_a/opened"
exit 0
STUB
  chmod +x "$work_a/bin/pgrep" "$work_a/bin/open"
  '"$(declare -f mac_relaunch_harness)"'
  mac_relaunch_harness "$work_a" "mac::wait_for_id() {
  MAC_AX_TIMED_OUT=1
  return 1
}"
  RUN_MAC_PATH="'"$DIR"'/run-mac.sh" "$work_a/run.sh" "$work_a" >/dev/null 2>&1
  grep -q "mac	launch-cold-start	FAIL	AX walk timed out" "$work_a/results.tsv" || exit 1

  # q3b: MAC_AX_TIMED_OUT=0 (sidebar.nav.home absent)
  work_b="'"$TMP"'/q3b"
  mkdir -p "$work_b/bin"
  cat > "$work_b/bin/pgrep" << STUB
#!/usr/bin/env bash
test -f "$work_b/opened"
STUB
  cat > "$work_b/bin/open" << STUB
#!/usr/bin/env bash
touch "$work_b/opened"
exit 0
STUB
  chmod +x "$work_b/bin/pgrep" "$work_b/bin/open"
  mac_relaunch_harness "$work_b" "mac::wait_for_id() {
  MAC_AX_TIMED_OUT=0
  return 1
}"
  RUN_MAC_PATH="'"$DIR"'/run-mac.sh" "$work_b/run.sh" "$work_b" >/dev/null 2>&1
  grep -q "mac	launch-cold-start	FAIL	sidebar.nav.home not present" "$work_b/results.tsv" || exit 1
  ! grep -q "AX walk timed out" "$work_b/results.tsv" || exit 1

  # q3c: open fails all attempts
  work_c="'"$TMP"'/q3c"
  mkdir -p "$work_c/bin"
  cat > "$work_c/bin/pgrep" << STUB
#!/usr/bin/env bash
exit 1
STUB
  cat > "$work_c/bin/open" << STUB
#!/usr/bin/env bash
echo "LSOpenURLsWithRole() failed" >&2
exit 1
STUB
  chmod +x "$work_c/bin/pgrep" "$work_c/bin/open"
  mac_relaunch_harness "$work_c" "mac::wait_for_id() { return 0; }"
  RUN_MAC_PATH="'"$DIR"'/run-mac.sh" "$work_c/run.sh" "$work_c" >/dev/null 2>&1
  grep -q "mac	launch-cold-start	FAIL	open .* failed" "$work_c/results.tsv"
'

# --help lists the new flags
help="$("$DIR/run-smoke.sh" --help)"
for flag in --allow-focus --apk --serial --avd --build-apk; do
  check "help lists $flag" grep -q -- "$flag" <<< "$help"
done

[[ $failures -eq 0 ]] && echo "all ok" || { echo "$failures failure(s)"; exit 1; }
