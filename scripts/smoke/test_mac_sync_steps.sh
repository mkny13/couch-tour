#!/usr/bin/env bash
# scripts/smoke/test_mac_sync_steps.sh
# Headless test of run-mac.sh's sync pairing steps (#997): runs the real mac_sync_step from
# run-mac.sh against a stubbed AX query/click layer. Needs no running app or desktop focus.

set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
failures=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; failures=$((failures + 1)); }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

extract() { awk -v n="$2" '$0 ~ "^"n"\\(\\)"{p=1} p{print} p&&/}$/{exit}' "$DIR/$1"; }
fn_defs=""
for fn in mac::row_present mac::row_absent mac_unavailable mac_open_settings_sync mac_sync_paired mac_clear_progress mac_profile_active mac_sync_step; do
  body="$(extract run-mac.sh "$fn")"
  if [[ -n "$body" ]]; then
    fn_defs+="$body"$'\n'
  fi
done

SMOKE_STEP_TIMEOUT=3
SMOKE_STEP_UNAVAILABLE=4
TIMEOUT=2
DEEP=14
LOG_FILE="$TMP/actions.log"
SMOKE_MAC_PROFILE="smoke"

smoke::log() { :; }
smoke::die() { echo "$2" >&2; exit "$1"; }
smoke::poll() {
  local timeout="$1"; shift
  local deadline=$(( $(date +%s) + timeout ))
  while true; do
    if "$@"; then return 0; fi
    [[ "$(date +%s)" -lt "$deadline" ]] || return 1
    sleep 0.2
  done
}

# settings.tab.sync is deliberately not stubbed: the running app never exposes it (v0.107).
# Stub AX state lives in $TMP/state:
#   settings_open (file), sync_tab (file), paired (file), code (file),
#   missing_pair (file), fail_pair (file)
S="$TMP/state"
mkdir -p "$S"

mac::ax_query() {
  local id="$1"
  case "$id" in
    sidebar.profile.smoke) [[ -z "${STUB_NO_PROFILE:-}" ]] && printf 'sidebar.profile.smoke\tAXStaticText\tTest profile: smoke\n' ;;
    settings.screen) [[ -e "$S/settings_open" ]] && printf 'settings.screen\tAXGroup\t\n' ;;
    sync.unlink) [[ -e "$S/settings_open" && -e "$S/sync_tab" && -e "$S/paired" ]] && printf 'sync.unlink\tAXButton\tUnlink this device\n' ;;
    sync.sync_now) [[ -e "$S/settings_open" && -e "$S/sync_tab" && -e "$S/paired" ]] && printf 'sync.sync_now\tAXButton\tSync now\n' ;;
    sync.pair) [[ -e "$S/settings_open" && -e "$S/sync_tab" && ! -e "$S/missing_pair" ]] && printf 'sync.pair\tAXButton\tPair this device\n' ;;
    sync.code)
      if [[ -e "$S/settings_open" && -e "$S/sync_tab" && -e "$S/code" ]]; then
        printf 'sync.code\tAXStaticText\t%s\n' "$(cat "$S/code")"
      fi
      ;;
    home.in_progress.card) [[ -e "$S/home_open" && -e "$S/in_progress" ]] && printf 'home.in_progress.card.show1\tAXGroup\t\n' ;;
    home.in_progress.menu) [[ -e "$S/home_open" && -e "$S/in_progress" ]] && printf 'home.in_progress.menu\tAXPopUpButton\t\n' ;;
    home.in_progress.clear) [[ -e "$S/home_open" && -e "$S/menu_open" ]] && printf 'home.in_progress.clear\tAXMenuItem\tRemove from in progress\n' ;;
    home.next_tour_stops.chip) [[ -e "$S/home_open" && -e "$S/next_stop" ]] && printf 'home.next_tour_stops.chip.phish.1\tAXButton\t\n' ;;
    home.discover) [[ -e "$S/home_open" && -e "$S/discover" ]] && printf 'home.discover\tAXGroup\t\n' ;;
    home.discover.link.date) [[ -e "$S/home_open" && -e "$S/discover" ]] && printf 'home.discover.link.date\tAXButton\t\n' ;;
    show.detail) [[ -e "$S/show_open" ]] && printf 'show.detail\tAXGroup\t\n' ;;
    show.play) [[ -e "$S/show_open" ]] && printf 'show.play\tAXButton\tPlay\n' ;;
  esac
}

mac::wait_for_id() {
  local id="$1"
  local matches
  matches="$(mac::ax_query "$id")"
  if [[ -n "$matches" ]]; then
    echo "$matches"
    return 0
  fi
  return 1
}

mac::select_settings_sync_tab() {
  : > "$S/sync_tab"
  echo "select_settings_sync_tab" >> "$LOG_FILE"
}

mac::click() {
  local id="$1"
  echo "click $id" >> "$LOG_FILE"
  case "$id" in
    sidebar.nav.settings) : > "$S/settings_open"; return 0 ;;
    sync.unlink)
      [[ -e "$S/paired" ]] || return 1
      rm -f "$S/paired"
      return 0 ;;
    sync.pair)
      [[ ! -e "$S/missing_pair" ]] || return 1
      if [[ ! -e "$S/fail_pair" ]]; then
        printf '%s' "${STUB_CODE:-ABCD1234}" > "$S/code"
      fi
      return 0 ;;
    sync.sync_now) [[ -e "$S/paired" ]]; return ;;
    sidebar.nav.home) rm -f "$S/show_open"; : > "$S/home_open"; return 0 ;;
    home.in_progress.menu)
      [[ -e "$S/home_open" && -e "$S/in_progress" ]] || return 1
      : > "$S/menu_open"
      return 0 ;;
    home.in_progress.clear)
      [[ -e "$S/home_open" && -e "$S/menu_open" && ! -e "$S/menu_title_only" ]] || return 1
      rm -f "$S/in_progress" "$S/menu_open"
      return 0 ;;
    home.next_tour_stops.chip*)
      [[ -e "$S/home_open" && -e "$S/next_stop" ]] || return 1
      rm -f "$S/home_open"; : > "$S/show_open"
      return 0 ;;
    home.discover|home.discover.link.date)
      [[ -e "$S/home_open" && -e "$S/discover" ]] || return 1
      rm -f "$S/home_open"; : > "$S/show_open"
      return 0 ;;
    show.play)
      [[ -e "$S/show_open" ]] || return 1
      : > "$S/in_progress"
      return 0 ;;
  esac
  return 1
}

mac::click_menu_item() {
  local title="$1"
  echo "click_menu_item $title" >> "$LOG_FILE"
  if [[ "$title" == "Remove from in progress" && -e "$S/menu_open" ]]; then
    rm -f "$S/in_progress" "$S/menu_open"
    return 0
  fi
  return 1
}

mac::relaunch() { echo "relaunch profile=${MAC_OPEN_PROFILE:-}" >> "$LOG_FILE"; }
mac::click_retry() { mac::click "$@"; }

if [[ -n "$fn_defs" ]]; then
  eval "$fn_defs"
fi

run_step() {
  local name="$1" step="$2" paired="${3:-no}" sync_open="${4:-no}" missing_pair="${5:-no}" fail_pair="${6:-no}" code="${7:-ABCD1234}"
  rm -f "$S/"* "$LOG_FILE"
  : > "$LOG_FILE"
  [[ "$paired" == yes ]] && : > "$S/paired"
  [[ "$sync_open" == yes ]] && { : > "$S/settings_open"; : > "$S/sync_tab"; }
  [[ "$missing_pair" == yes ]] && : > "$S/missing_pair"
  [[ "$fail_pair" == yes ]] && : > "$S/fail_pair"
  STUB_CODE="$code"
  if declare -f mac_sync_step >/dev/null; then
    (mac_sync_step "$step") >"$TMP/$name.out" 2>"$TMP/$name.err"
    RC=$?
  else
    RC=127
  fi
}

# 1. pair-start from unpaired state
run_step start_unpaired pair-start no no no no "PAIR9988"
check "pair-start (unpaired): exit 0" test "$RC" = 0
check "pair-start (unpaired): opened Settings" grep -qx "click sidebar.nav.settings" "$LOG_FILE"
check "pair-start (unpaired): selected Sync tab" grep -qx "select_settings_sync_tab" "$LOG_FILE"
check "pair-start (unpaired): clicked sync.pair" grep -qx "click sync.pair" "$LOG_FILE"
check "pair-start (unpaired): printed code to stdout" test "$(cat "$TMP/start_unpaired.out")" = "PAIR9988"

# 2. pair-start from already-paired state unlinks first
run_step start_paired pair-start yes no no no "WXYZ4321"
check "pair-start (stale paired): exit 0" test "$RC" = 0
check "pair-start (stale paired): unlinked first" grep -qx "click sync.unlink" "$LOG_FILE"
check "pair-start (stale paired): clicked sync.pair" grep -qx "click sync.pair" "$LOG_FILE"
check "pair-start (stale paired): printed code to stdout" test "$(cat "$TMP/start_paired.out")" = "WXYZ4321"

# 3. pair-start with missing sync.pair exits $SMOKE_STEP_UNAVAILABLE (4)
run_step start_missing pair-start no no yes no ""
check "pair-start (missing sync.pair): exit 4" test "$RC" = 4

# 4. pair-start with empty/missing sync.code exits $SMOKE_STEP_UNAVAILABLE (4)
run_step start_empty_code pair-start no no no yes ""
check "pair-start (missing sync.code): exit 4" test "$RC" = 4

# 5. pair-confirm when paired (and Settings not yet open) opens Settings > Sync and exits 0
run_step confirm_ok pair-confirm yes no
check "pair-confirm (paired): exit 0" test "$RC" = 0
check "pair-confirm (paired): opened Settings" grep -qx "click sidebar.nav.settings" "$LOG_FILE"

# 6. pair-confirm when unpaired times out with exit $SMOKE_STEP_TIMEOUT (3)
run_step confirm_timeout pair-confirm no yes
check "pair-confirm (unpaired timeout): exit 3" test "$RC" = 3

# 6b. sync-now presses the button on the Sync tab.
CCTV_SMOKE_SYNC_SETTLE=0
run_step sync_now sync-now yes
check "sync-now (paired): exit 0" test "$RC" = 0
check "sync-now (paired): pressed Sync now" grep -qx "click sync.sync_now" "$LOG_FILE"
run_step sync_now_unpaired sync-now no
check "sync-now (unpaired): exit 4" test "$RC" = 4

# 7. In-progress seed & clear steps (#1068)
run_progress_step() {
  local name="$1" step="$2" in_prog="${3:-no}" next_stop="${4:-no}" discover="${5:-no}" title_only="${6:-no}"
  rm -f "$S/"* "$LOG_FILE"
  : > "$LOG_FILE"
  : > "$S/home_open"
  [[ "$in_prog" == yes ]] && : > "$S/in_progress"
  [[ "$next_stop" == yes ]] && : > "$S/next_stop"
  [[ "$discover" == yes ]] && : > "$S/discover"
  [[ "$title_only" == yes ]] && : > "$S/menu_title_only"
  (
    export CCTV_SMOKE_MAC_PROGRESS_SEED_ID="show.play"
    export CCTV_SMOKE_MAC_PROGRESS_CLEAR_ID="home.in_progress.clear"
    mac_sync_step "$step"
  ) >"$TMP/$name.out" 2>"$TMP/$name.err"
  RC=$?
}

run_progress_step prog_start_next progress-start no yes no
check "progress-start (from Home via chip): exit 0" test "$RC" = 0
check "progress-start (from Home via chip): clicked chip" grep -qx "click home.next_tour_stops.chip.phish.1" "$LOG_FILE"
check "progress-start (from Home via chip): clicked show.play" grep -qx "click show.play" "$LOG_FILE"
check "progress-start (from Home via chip): progress created" test -e "$S/in_progress"

run_progress_step prog_start_disc progress-start no no yes
check "progress-start (from Home fallback discover): exit 0" test "$RC" = 0
check "progress-start (from Home fallback discover): clicked show.play" grep -qx "click show.play" "$LOG_FILE"

run_progress_step prog_clear_id progress-clear yes no no no
check "progress-clear (by AXIdentifier): exit 0" test "$RC" = 0
check "progress-clear (by AXIdentifier): clicked menu" grep -qx "click home.in_progress.menu" "$LOG_FILE"
check "progress-clear (by AXIdentifier): clicked clear" grep -qx "click home.in_progress.clear" "$LOG_FILE"
check "progress-clear (by AXIdentifier): progress cleared" bash -c "! test -e '$S/in_progress'"

run_progress_step prog_clear_title progress-clear yes no no yes
check "progress-clear (fallback menu item title): exit 0" test "$RC" = 0
check "progress-clear (fallback menu item title): clicked menu item by title" grep -qx "click_menu_item Remove from in progress" "$LOG_FILE"
check "progress-clear (fallback menu item title): progress cleared" bash -c "! test -e '$S/in_progress'"

run_progress_step prog_ensure_present progress-ensure-absent yes no no no
check "progress-ensure-absent (present): exit 0" test "$RC" = 0
check "progress-ensure-absent (present): progress absent" bash -c "! test -e '$S/in_progress'"

run_progress_step prog_ensure_absent progress-ensure-absent no no no no
check "progress-ensure-absent (already absent): exit 0" test "$RC" = 0
check "progress-ensure-absent (already absent): no menu clicks" bash -c "! grep -q 'home.in_progress.menu' '$LOG_FILE'"

# 8. The test profile: steps refuse to act on the owner's own data.
run_step profile_open profile-open
check "profile-open: exit 0" test "$RC" = 0
check "profile-open: reopened in the smoke profile" grep -qx "relaunch profile=smoke" "$LOG_FILE"
run_step profile_close profile-close
check "profile-close: reopened without a profile" grep -qx "relaunch profile=" "$LOG_FILE"
STUB_NO_PROFILE=1
run_step old_beta profile-open
check "profile-open (beta without profiles): exit 4" test "$RC" = 4
for refused in pair-start favorite-remove progress-clear like-add; do
  run_step "refuse_$refused" "$refused" yes yes
  check "$refused outside the profile: exit 4" test "$RC" = 4
  check "$refused outside the profile: clicked nothing" test ! -s "$LOG_FILE"
done
unset STUB_NO_PROFILE

if [[ $failures -eq 0 ]]; then echo "All mac sync-step tests passed."; else echo "$failures failure(s)."; exit 1; fi
