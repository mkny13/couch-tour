#!/usr/bin/env bash
# scripts/smoke/test_sync_roundtrip.sh
# Headless test of sync-roundtrip.sh orchestration: stub runners and a stub reset script stand in
# for the Mac beta, the Android device, and the staging Worker. Needs no hardware or network.

set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
failures=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; failures=$((failures + 1)); }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

# Stub runner: exit code for "<platform> <step>" comes from $STUB_RC_<platform>_<step> (default 0,
# with '-' as '_'); exit 2 for every step when $STUB_PREFLIGHT_<platform> is set.
# On mac pair-start, prints ${STUB_PAIR_CODE-PAIR1234} to stdout.
# On android pair-join, records CCTV_SMOKE_PAIR_CODE to $TMP/calls.pair.
for plat in mac android; do
  cat > "$TMP/run-$plat.sh" << STUB
#!/usr/bin/env bash
raw_args="\$*"
step=""; while [[ \$# -gt 0 ]]; do [[ "\$1" == --sync-step ]] && step="\$2"; shift; done
[[ -z "\${STUB_PREFLIGHT_$plat:-}" ]] || { echo "ERROR: $plat not ready" >&2; exit 2; }
echo "$plat \$step" >> "$TMP/calls"
echo "$plat \$raw_args" >> "$TMP/calls.args"
if [[ "$plat" == android && "\$step" == pair-join ]]; then
  echo "\${CCTV_SMOKE_PAIR_CODE:-}" >> "$TMP/calls.pair"
fi
v="STUB_RC_${plat}_\${step//-/_}"
rc="\${!v:-0}"
if [[ "$plat" == mac && "\$step" == pair-start && "\$rc" -eq 0 ]]; then
  printf '%s\n' "\${STUB_PAIR_CODE-PAIR1234}"
fi
[[ "\$rc" -ne 4 ]] || echo "[12:00:00] sync step unavailable: sync.pair not shown" >&2
exit "\$rc"
STUB
  chmod +x "$TMP/run-$plat.sh"
done
cat > "$TMP/reset.sh" << STUB
#!/usr/bin/env bash
echo "reset \$*" >> "$TMP/calls"; exit "\${STUB_RESET_RC:-0}"
STUB
chmod +x "$TMP/reset.sh"

# run <name> [VAR=val...] [args...] -> exit code in $RC, results in $TMP/<name>.tsv, calls in $TMP/calls
run() {
  local name="$1"; shift; local envs=() args=()
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == *"="* ]]; then envs+=("$1"); else args+=("$1"); fi
    shift
  done
  : > "$TMP/calls"
  : > "$TMP/calls.pair"
  [[ " ${args[*]-} " == *" --serial "* || "$name" == no-device ]] || args+=(--serial emulator-5554)
  env CCTV_SMOKE_RUN_MAC="$TMP/run-mac.sh" CCTV_SMOKE_RUN_ANDROID="$TMP/run-android.sh" \
      CCTV_SMOKE_SYNC_RESET="$TMP/reset.sh" ${envs[@]+"${envs[@]}"} \
      "$DIR/sync-roundtrip.sh" --tag t --out "$TMP/$name.tsv" --timeout 5 ${args[@]+"${args[@]}"} >/dev/null 2>"$TMP/$name.err"
  RC=$?
}
status() { awk -F'\t' -v id="$2" '$2==id{print $3}' "$TMP/$1.tsv"; }
reset_called() { grep -qx 'reset --pair-code=PAIR1234 --yes' "$TMP/calls"; }
reset_not_called() { ! grep -q '^reset' "$TMP/calls"; }

# 1. Successful round trip: four PASS lines, reset after the last step.
run happy
check "happy: exit 0" test "$RC" = 0
for id in favorite-syncs-android-to-mac favorite-syncs-mac-to-android in-progress-syncs-android-to-mac in-progress-syncs-mac-to-android; do
  check "happy: $id PASS" test "$(status happy $id)" = PASS
done
check "happy: all lines use platform 'sync'" test "$(cut -f1 "$TMP/happy.tsv" | sort -u)" = sync
check "happy: Mac opens the test profile first" test "$(head -1 "$TMP/calls")" = "mac profile-open"
check "happy: Mac goes back to its own data" grep -qx 'mac profile-close' "$TMP/calls"
check "happy: only this run's group is reset" reset_called
check "happy: reset ran last" test "$(tail -1 "$TMP/calls")" = "reset --pair-code=PAIR1234 --yes"
check "happy: pair-start -> pair-join -> pair-confirm ran before first direction" bash -c '
  expected="mac pair-start
android pair-join
mac pair-confirm
android pair-confirm"
  actual="$(grep -A3 -x "mac pair-start" "$1")"
  [[ "$actual" == "$expected" ]]
' _ "$TMP/calls"
check "happy: CCTV_SMOKE_PAIR_CODE passed to pair-join" test "$(cat "$TMP/calls.pair")" = "PAIR1234"

check "happy: the sender syncs before the receiver, then the receiver is checked" bash -c '
  [[ "$(grep -m1 -A3 -x "android favorite-add" "$1" | tr "\n" ";")" == "android favorite-add;android sync-now;mac sync-now;mac favorite-present;" ]]
' _ "$TMP/calls"
run no-sync-now STUB_RC_mac_sync_now=4
check "no-sync-now: all SKIP, never FAIL" test "$(grep -c "	SKIP	" "$TMP/no-sync-now.tsv")" = 5

# 2. Android->Mac favorite never arrives (the #351 shape): that direction FAILs, the dependent
#    Mac->Android removal SKIPs, progress directions are unaffected, and the reset still runs.
run fav-timeout STUB_RC_mac_favorite_present=3
check "fav-timeout: exit 0 (report decides)" test "$RC" = 0
check "fav-timeout: android->mac FAIL" test "$(status fav-timeout favorite-syncs-android-to-mac)" = FAIL
check "fav-timeout: evidence names the timeout" grep -q 'not satisfied within 5s' "$TMP/fav-timeout.tsv"
check "fav-timeout: dependent direction SKIP" test "$(status fav-timeout favorite-syncs-mac-to-android)" = SKIP
check "fav-timeout: progress android->mac still PASS" test "$(status fav-timeout in-progress-syncs-android-to-mac)" = PASS
check "fav-timeout: reset ran" reset_called

# 3. Per-direction attribution: only the Mac->Android removal times out.
run rm-timeout STUB_RC_android_favorite_absent=3
check "rm-timeout: android->mac PASS" test "$(status rm-timeout favorite-syncs-android-to-mac)" = PASS
check "rm-timeout: mac->android FAIL" test "$(status rm-timeout favorite-syncs-mac-to-android)" = FAIL

# 4. Missing control (exit 4) is a SKIP, never a PASS or FAIL.
run unavailable STUB_RC_android_progress_start=4
check "unavailable: SKIP" test "$(status unavailable in-progress-syncs-android-to-mac)" = SKIP
check "unavailable: no PASS for that direction" test "$(status unavailable in-progress-syncs-android-to-mac)" != PASS

# 5. Action failure is a FAIL attributed to the action.
run action-fail STUB_RC_android_favorite_add=1
check "action-fail: FAIL" test "$(status action-fail favorite-syncs-android-to-mac)" = FAIL
check "action-fail: evidence names the action" grep -q "android action 'favorite-add'" "$TMP/action-fail.tsv"

# 5b. Preconditions: each direction starts from a known state, and a stale one is never a PASS.
run pre-ok
check "pre: favorite add preceded by ensure-absent on both clients" grep -qx 'android favorite-ensure-absent' "$TMP/calls"
check "pre: mac ensure-absent ran" grep -qx 'mac favorite-ensure-absent' "$TMP/calls"
check "pre: removal checks both clients hold the favorite first" test "$(grep -B2 -x 'mac favorite-remove' "$TMP/calls" | head -2 | tr '\n' ' ')" = "android favorite-present mac favorite-present "
check "pre: progress ensure-absent ran" grep -qx 'mac progress-ensure-absent' "$TMP/calls"
run pre-stale STUB_RC_mac_favorite_ensure_absent=3
check "pre-stale: SKIP, not PASS" test "$(status pre-stale favorite-syncs-android-to-mac)" = SKIP
check "pre-stale: action never ran" bash -c "test \$(grep -cx 'android favorite-add' '$TMP/calls') = 1"
run pre-nohold STUB_RC_android_favorite_present=3
check "pre-nohold: removal SKIP" test "$(status pre-nohold favorite-syncs-mac-to-android)" = SKIP
check "pre-nohold: removal never ran" bash -c "! grep -qx 'mac favorite-remove' '$TMP/calls'"

# 6. Preflight failure: exit 2, later directions SKIP, teardown still runs.
run preflight STUB_PREFLIGHT_mac=1
check "preflight: exit 2" test "$RC" = 2
check "preflight: says why the runner refused" grep -q "'profile-open': mac not ready" "$TMP/preflight.err"
check "preflight: nothing was paired, so nothing is reset" reset_not_called
check "preflight: no PASS lines" test "$(grep -c "	PASS	" "$TMP/preflight.tsv")" = 0

# 7. Reset failure after a clean run surfaces as exit 2.
run reset-fail STUB_RESET_RC=1
check "reset-fail: exit 2" test "$RC" = 2
check "reset-fail: error names the staging group" grep -q 'staging reset failed' "$TMP/reset-fail.err"

# 8. Usage errors exit 1 and never touch staging.
: > "$TMP/calls"
CCTV_SMOKE_SYNC_RESET="$TMP/reset.sh" "$DIR/sync-roundtrip.sh" --bogus >/dev/null 2>&1; rc=$?
check "usage: unknown flag exits 1" test "$rc" = 1
check "usage: reset not called" test ! -s "$TMP/calls"

# 9. Result lines are accepted by the report writer.
"$DIR/report.sh" --results "$TMP/happy.tsv" --tag t --out "$TMP/report.md" --commit testsha >/dev/null 2>&1
check "report.sh accepts sync result lines" grep -q '^Smoke: PASS$' "$TMP/report.md"

# 10. Flag forwarding: --serial and --avd reach the android runner only (#741)
: > "$TMP/calls.args"
run flags --serial emulator-5556 --avd avd-test
check "flags: mac doesn't take focus unasked" bash -c "! grep -q -- '--allow-focus' '$TMP/calls.args'"
check "flags: exit 0" test "$RC" = 0
check "flags: android gets --serial" grep -q -- '--serial emulator-5556' "$TMP/calls.args"
check "flags: android gets --avd" grep -q -- '--avd avd-test' "$TMP/calls.args"
check "flags: mac does not get --serial" bash -c "! grep '^mac ' '$TMP/calls.args' | grep -q -- '--serial'"
check "flags: mac does not get --avd" bash -c "! grep '^mac ' '$TMP/calls.args' | grep -q -- '--avd'"

: > "$TMP/calls.args"
run focus --allow-focus
check "focus: every mac step gets --allow-focus" bash -c "! grep '^mac ' '$TMP/calls.args' | grep -vq -- '--allow-focus'"
check "focus: android does not" bash -c "! grep '^android ' '$TMP/calls.args' | grep -q -- '--allow-focus'"

# 11. Pairing failures: every direction SKIPs with reason, zero PASS lines, reset still runs.
all_directions_skipped() {
  local name="$1"
  test "$(grep -c "	PASS	" "$TMP/$name.tsv")" = 0 &&
  test "$(grep -c "	SKIP	" "$TMP/$name.tsv")" = 5
}

run pair-start-unavail STUB_RC_mac_pair_start=4
check "pair-start-unavail: exit 0" test "$RC" = 0
check "pair-start-unavail: all directions SKIP" all_directions_skipped pair-start-unavail
check "pair-start-unavail: reason mentions pair-start" grep -q "pairing failed: mac pair-start" "$TMP/pair-start-unavail.tsv"
check "pair-start-unavail: reason names the missing control" grep -q "UNAVAILABLE: sync.pair not shown" "$TMP/pair-start-unavail.tsv"
check "pair-start-unavail: pair-join never called" bash -c "! grep -qx 'android pair-join' '$TMP/calls'"
check "pair-start-unavail: no group, so no reset" reset_not_called

# 12. The owner's data: no test profile means nothing is paired, driven or reset.
run no-profile STUB_RC_mac_profile_open=4
check "no-profile: exit 0" test "$RC" = 0
check "no-profile: all directions SKIP" all_directions_skipped no-profile
check "no-profile: only the profile was opened and closed" test "$(cat "$TMP/calls")" = "mac profile-open
mac profile-close"

run real-phone --serial R5CT1234
check "real-phone: all directions SKIP" all_directions_skipped real-phone
check "real-phone: nothing driven or reset" test ! -s "$TMP/calls"

run no-device
check "no-device: an unnamed device may be a real phone, so all SKIP" all_directions_skipped no-device
check "no-device: nothing driven or reset" test ! -s "$TMP/calls"

# 13. The emulator starts empty and ends with only its own fixtures.
run reseed
check "reseed: emptied before pairing" test "$(sed -n 2,3p "$TMP/calls" | tr '\n' ' ')" = "android fresh-start mac pair-start "
check "reseed: ends emptied, then favorite and progress" test "$(grep '^android' "$TMP/calls" | tail -3 | tr '\n' ' ')" = "android fresh-start android favorite-add android progress-start "
run no-fresh STUB_RC_android_fresh_start=4
check "no-fresh: all SKIP" all_directions_skipped no-fresh
check "no-fresh: never paired" bash -c "! grep -q pair- '$TMP/calls'"

run confirm-unavail STUB_RC_android_pair_confirm=4
check "confirm-unavail: reason names the missing control" grep -q "android pair-confirm (UNAVAILABLE: sync.pair not shown)" "$TMP/confirm-unavail.tsv"

run pair-empty-code STUB_PAIR_CODE=""
check "pair-empty-code: exit 0" test "$RC" = 0
check "pair-empty-code: all directions SKIP" all_directions_skipped pair-empty-code
check "pair-empty-code: reason mentions empty code" grep -q "empty code" "$TMP/pair-empty-code.tsv"
check "pair-empty-code: pair-join never called" bash -c "! grep -qx 'android pair-join' '$TMP/calls'"
check "pair-empty-code: no group, so no reset" reset_not_called

run pair-join-fail STUB_RC_android_pair_join=3
check "pair-join-fail: exit 0" test "$RC" = 0
check "pair-join-fail: all directions SKIP" all_directions_skipped pair-join-fail
check "pair-join-fail: reason mentions pair-join" grep -q "pairing failed: android pair-join" "$TMP/pair-join-fail.tsv"
check "pair-join-fail: pair-confirm never called" bash -c "! grep -q 'pair-confirm' '$TMP/calls'"
check "pair-join-fail: reset still ran" reset_called

run pair-confirm-fail STUB_RC_android_pair_confirm=3
check "pair-confirm-fail: exit 0" test "$RC" = 0
check "pair-confirm-fail: all directions SKIP" all_directions_skipped pair-confirm-fail
check "pair-confirm-fail: reason mentions pair-confirm" grep -q "pairing failed: android pair-confirm" "$TMP/pair-confirm-fail.tsv"
check "pair-confirm-fail: reset still ran" reset_called

if [[ $failures -eq 0 ]]; then echo "All sync-roundtrip tests passed."; else echo "$failures failure(s)."; exit 1; fi
