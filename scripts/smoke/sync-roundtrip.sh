#!/usr/bin/env bash
# scripts/smoke/sync-roundtrip.sh
# Two-client sync round trip against the isolated staging sync group (#359): an action on one
# client, an assertion on the other, in both directions, for favorites and listening progress,
# and mac->android for an M3U track like (#960).
# Emits one result line per direction (platform "sync") in the lib.sh contract format.
#
# Usage: scripts/smoke/sync-roundtrip.sh [--tag <tag>] [--out <file>] [--timeout <s>] [--no-reset] [--serial <id>] [--avd <name>] [--allow-focus]
#
# The Mac beta is restarted in an empty test profile first, so its real favorites, history and
# pairing are never touched; every direction SKIPs if that beta has none. Android must be an emulator:
# its beta is emptied first, and left with one favorite and one In Progress show.
# Pairs both betas automatically in a new staging group before running directions.
# Teardown always runs, even when a step fails: it deletes that one group from staging
# (other paired betas keep theirs) and reopens the Mac beta on its own data.
#
# Exit codes: 0 = ran (the result lines decide pass/fail), 1 = usage error,
# 2 = a platform could not be driven or the staging reset failed.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/smoke/lib.sh
source "${SCRIPT_DIR}/lib.sh"

# Overridable so the orchestration can be tested with stubs (test_sync_roundtrip.sh).
RUN_MAC="${CCTV_SMOKE_RUN_MAC:-$SCRIPT_DIR/run-mac.sh}"
RUN_ANDROID="${CCTV_SMOKE_RUN_ANDROID:-$SCRIPT_DIR/run-android.sh}"
RESET="${CCTV_SMOKE_SYNC_RESET:-$SCRIPT_DIR/../smoke-sync-reset.sh}"

TAG=""; OUT_FILE=""; TIMEOUT=30; DO_RESET=true; ALLOW_FOCUS=false
PAIR_CODE=""; PROFILE_OPENED=false
SERIAL="${CCTV_SMOKE_SERIAL:-}"; AVD="${CCTV_SMOKE_AVD:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tag) [[ -n "${2:-}" ]] || smoke::die 1 "--tag requires a value"; TAG="$2"; shift 2 ;;
    --out) [[ -n "${2:-}" ]] || smoke::die 1 "--out requires a file"; OUT_FILE="$2"; CCTV_SMOKE_RESULTS="$2"; export CCTV_SMOKE_RESULTS; shift 2 ;;
    --timeout) [[ "${2:-}" =~ ^[0-9]+$ ]] || smoke::die 1 "--timeout requires seconds"; TIMEOUT="$2"; shift 2 ;;
    --no-reset) DO_RESET=false; shift ;;
    --serial) [[ -n "${2:-}" ]] || smoke::die 1 "--serial requires an id"; SERIAL="$2"; shift 2 ;;
    --avd) [[ -n "${2:-}" ]] || smoke::die 1 "--avd requires a name"; AVD="$2"; shift 2 ;;
    --allow-focus) ALLOW_FOCUS=true; shift ;;
    -h|--help) sed -n '2,21p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) smoke::die 1 "Unknown argument: $1" ;;
  esac
done
[[ -z "$OUT_FILE" ]] || : > "$OUT_FILE"

ABORT=""      # set to a reason when a platform can't be driven (exit 2 after teardown)
PAIR_FAIL=""  # set to a reason when automatic pairing fails (directions SKIP, exit 0)

teardown() {
  local rc=$?
  trap - EXIT
  if [[ "$PROFILE_OPENED" == true && "$(step mac profile-close)" != OK ]]; then
    echo "WARNING: the Mac beta could not be reopened on its own data; quit and reopen it" >&2
  fi
  rm -f "$WHY_FILE"
  # No code means no group was created, so there is nothing of this run's on staging.
  if [[ "$DO_RESET" == true && -n "$PAIR_CODE" ]]; then
    smoke::log "Teardown: deleting this run's staging sync group"
    if ! "$RESET" --pair-code="$PAIR_CODE" --yes >&2; then
      echo "ERROR: staging reset failed; the staging group may hold test rows" >&2
      [[ $rc -ne 0 ]] || rc=2
    fi
  fi
  [[ -z "$ABORT" || $rc -ne 0 ]] || { echo "ERROR: $ABORT" >&2; rc=2; }
  exit "$rc"
}
trap teardown EXIT

step_status() {
  case "$1" in
    0) echo OK ;;
    "$SMOKE_STEP_TIMEOUT") echo TIMEOUT ;;
    "$SMOKE_STEP_UNAVAILABLE") echo UNAVAILABLE ;;
    2) echo ABORT ;;
    *) echo ERROR ;;
  esac
}

# What the last step said stopped it, as ": <reason>" (empty if it gave none), so a SKIP row
# says why. A file, because step runs in a subshell.
WHY_FILE="$(mktemp)"
note_why() { sed -nE 's/.*sync step unavailable: /: /p; s/^ERROR: /: /p' "$1" | tail -n1 > "$WHY_FILE"; }
why() { cat "$WHY_FILE"; }

# step <mac|android> <step> -> echoes OK | TIMEOUT | UNAVAILABLE | ABORT (runner exit 2) | ERROR.
# Runs in a subshell, so the caller (not step) records the abort.
step() {
  local plat="$1" name="$2" runner rc=0 extra=() errfile
  runner="$RUN_MAC"
  if [[ "$plat" == android ]]; then
    runner="$RUN_ANDROID"
    [[ -z "$SERIAL" ]] || extra+=(--serial "$SERIAL")
    [[ -z "$AVD" ]] || extra+=(--avd "$AVD")
  elif [[ "$ALLOW_FOCUS" == true ]]; then
    extra+=(--allow-focus)
  fi
  errfile="$(mktemp)"
  "$runner" --tag "${TAG:-dev}" --timeout "$TIMEOUT" --sync-step "$name" ${extra[@]+"${extra[@]}"} >/dev/null 2>"$errfile" || rc=$?
  note_why "$errfile"; rm -f "$errfile"
  step_status "$rc"
}

# pair_clients -> pairs Mac (pair-start) and Android (pair-join) and confirms both (pair-confirm).
# Sets ABORT on runner exit 2, or PAIR_FAIL on any other failure so all directions SKIP.
pair_clients() {
  local code rc=0 r plat errfile extra=()
  [[ "$ALLOW_FOCUS" != true ]] || extra+=(--allow-focus)
  errfile="$(mktemp)"
  code="$("$RUN_MAC" ${extra[@]+"${extra[@]}"} --tag "${TAG:-dev}" --timeout "$TIMEOUT" --sync-step pair-start 2>"$errfile")" || rc=$?
  cat "$errfile" >&2
  note_why "$errfile"; rm -f "$errfile"
  r="$(step_status "$rc")"
  if [[ "$r" == ABORT ]]; then
    ABORT="mac runner failed preflight during sync step 'pair-start'$(why)"
    return 0
  fi
  if [[ "$r" != OK ]]; then
    PAIR_FAIL="pairing failed: mac pair-start ($r$(why))"
    return 0
  fi
  code="$(printf '%s' "$code" | tr -d '[:space:]')"
  if [[ -z "$code" ]]; then
    PAIR_FAIL="pairing failed: mac pair-start returned empty code"
    return 0
  fi

  PAIR_CODE="$code"

  r="$(CCTV_SMOKE_PAIR_CODE="$code" step android pair-join)"
  if [[ "$r" == ABORT ]]; then
    ABORT="android runner failed preflight during sync step 'pair-join'$(why)"
    return 0
  fi
  if [[ "$r" != OK ]]; then
    PAIR_FAIL="pairing failed: android pair-join ($r$(why))"
    return 0
  fi

  for plat in mac android; do
    r="$(step "$plat" pair-confirm)"
    if [[ "$r" == ABORT ]]; then
      ABORT="$plat runner failed preflight during sync step 'pair-confirm'$(why)"
      return 0
    fi
    if [[ "$r" != OK ]]; then
      PAIR_FAIL="pairing failed: $plat pair-confirm ($r$(why))"
      return 0
    fi
  done
}

# direction <id> <action-plat> <action-step> <assert-plat> <assert-step> [depends-on-id]
# Records PASS/FAIL/SKIP for one direction; evidence is identifier-level only.
# The apps only sync on their own schedule (up to 15 minutes), so each side is told to sync after the
# action: this checks that a change crosses over, not how soon the apps would send it by themselves.
# $PRE ("plat:step ..." words) run first and must all succeed: the staging group can't be wiped
# up front (reset also drops the pairings), so each direction instead forces both clients into a
# known starting state, and a PASS then means this run's action synced, not that a stale or
# locally-toggled row happened to match.
declare -a FAILED_IDS=()
PRE=""
SYNC_BOTH="android:sync-now mac:sync-now"
direction() {
  local id="$1" ap="$2" as="$3" bp="$4" bs="$5" dep="${6:-}" r pre pp ps sp
  [[ -z "$ABORT" ]] || { smoke::result sync "$id" SKIP "not run: $ABORT"; return 0; }
  [[ -z "$PAIR_FAIL" ]] || { smoke::result sync "$id" SKIP "$PAIR_FAIL"; return 0; }
  if [[ -n "$dep" ]] && printf '%s\n' ${FAILED_IDS[@]+"${FAILED_IDS[@]}"} | grep -qx "$dep"; then
    smoke::result sync "$id" SKIP "needs state from $dep, which failed"; return 0
  fi
  for pre in $PRE; do
    pp="${pre%%:*}"; ps="${pre#*:}"
    r="$(step "$pp" "$ps")"
    [[ "$r" != ABORT ]] || ABORT="$pp runner failed preflight during sync step '$ps'$(why)"
    [[ "$r" == OK ]] || { smoke::result sync "$id" SKIP "precondition $pp '$ps' not met ($r$(why)); starting state unknown"; return 0; }
  done
  r="$(step "$ap" "$as")"
  [[ "$r" != ABORT ]] || ABORT="$ap runner failed preflight during sync step '$as'$(why)"
  case "$r" in
    OK) ;;
    UNAVAILABLE) smoke::result sync "$id" SKIP "$ap $as: control or fixture unavailable (see $ap runner log)$(why)"; return 0 ;;
    ABORT) smoke::result sync "$id" SKIP "not run: $ABORT"; return 0 ;;
    *) FAILED_IDS+=("$id"); smoke::result sync "$id" FAIL "$ap action '$as' did not complete ($r)"; return 0 ;;
  esac
  for sp in "$ap" "$bp"; do
    r="$(step "$sp" sync-now)"
    [[ "$r" != ABORT ]] || ABORT="$sp runner failed preflight during sync step 'sync-now'$(why)"
    [[ "$r" == OK ]] || { smoke::result sync "$id" SKIP "could not start a sync on $sp ($r$(why))"; return 0; }
  done
  r="$(step "$bp" "$bs")"
  [[ "$r" != ABORT ]] || ABORT="$bp runner failed preflight during sync step '$bs'$(why)"
  case "$r" in
    OK) smoke::result sync "$id" PASS "$ap '$as' observed on $bp via '$bs' within ${TIMEOUT}s" ;;
    TIMEOUT) FAILED_IDS+=("$id"); smoke::result sync "$id" FAIL "$bp '$bs' not satisfied within ${TIMEOUT}s of $ap '$as'" ;;
    UNAVAILABLE) smoke::result sync "$id" SKIP "$bp $bs: control or fixture unavailable (see $bp runner log)$(why)" ;;
    ABORT) smoke::result sync "$id" SKIP "not run: $ABORT" ;;
    *) FAILED_IDS+=("$id"); smoke::result sync "$id" FAIL "$bp '$bs' errored ($r)" ;;
  esac
}

FRESH=false
if [[ "$SERIAL" != emulator-* && ( -n "$SERIAL" || -z "$AVD" ) ]]; then
  PAIR_FAIL="not run: ${SERIAL:-the attached device} is not known to be an emulator (pass --serial emulator-N or --avd), and the sync steps clear its favorites and history"
else
  r="$(step mac profile-open)"
  PROFILE_OPENED=true
  if [[ "$r" == ABORT ]]; then
    ABORT="mac runner failed preflight during sync step 'profile-open'$(why)"
  elif [[ "$r" != OK ]]; then
    PAIR_FAIL="not run: could not open the Mac beta's test profile ($r$(why))"
  else
    r="$(step android fresh-start)"
    if [[ "$r" == ABORT ]]; then
      ABORT="android runner failed preflight during sync step 'fresh-start'$(why)"
    elif [[ "$r" != OK ]]; then
      PAIR_FAIL="not run: could not empty the emulator's beta ($r$(why))"
    else
      FRESH=true
      pair_clients
    fi
  fi
fi

PRE="android:favorite-ensure-absent $SYNC_BOTH mac:favorite-ensure-absent"
direction favorite-syncs-android-to-mac android favorite-add    mac     favorite-present
# The removal must start from a favorite both clients hold, or Android's own local removal would pass it.
PRE="android:favorite-present mac:favorite-present"
direction favorite-syncs-mac-to-android mac     favorite-remove android favorite-absent favorite-syncs-android-to-mac
PRE="android:progress-ensure-absent $SYNC_BOTH mac:progress-ensure-absent"
direction in-progress-syncs-android-to-mac android progress-start mac     progress-present
PRE="android:progress-present mac:progress-present"
direction in-progress-syncs-mac-to-android mac     progress-clear  android progress-absent in-progress-syncs-android-to-mac
PRE="android:like-ensure-absent $SYNC_BOTH mac:like-ensure-absent"
direction track-like-syncs-mac-to-android mac     like-add        android like-present

# The emulator's own journeys need a favorite and an In Progress row (seeded-favorite), so leave it
# with just those rather than with whatever the directions above ended on.
if [[ "$FRESH" == true && -z "$ABORT" ]]; then
  for seed in fresh-start favorite-add progress-start; do
    [[ "$(step android "$seed")" == OK ]] || smoke::log "could not reseed the emulator: $seed$(why)"
  done
fi
exit 0
