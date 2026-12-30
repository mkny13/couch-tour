#!/usr/bin/env bash
# scripts/smoke/test_journey_routes.sh
# Headless test of the journey routes that broke the v0.107 smoke run (#1186, #1188, #1189): the
# real functions from run-mac.sh and run-android.sh run against stubbed query layers. Covers an
# `open` refused right after a quit, tag-browse reaching Phish's own show (not whichever artist a
# date search lists first), and Android playback when Home has no tour-stop or Discover row.
# Needs no app or device.

set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
failures=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; failures=$((failures + 1)); }
eq() { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1: want '$3', got '$2'"; fi; }

extract() { awk -v n="$2" '$0 ~ "^"n"\\(\\)"{p=1} p{print} p&&/^}/{exit}' "$DIR/$1"; }
load() { # <file> <function>
  local body; body="$(extract "$1" "$2")"
  [[ -n "$body" ]] || { bad "could not extract $2 from $1"; exit 1; }
  eval "$body"
}

RESULT="" CLICKS=""
smoke::require_journeys_file() { :; }
smoke::log() { :; }
smoke::result() { RESULT="$1|$3|$4"; }
mac_screenshot() { :; }
android_screenshot() { :; }
sleep() { :; }
TIMEOUT=1 DEEP=14 NO_INPUT=false BUNDLE_ID=beta.id

# --- mac::open_beta: LaunchServices refuses the first $REFUSE opens.
load run-mac.sh mac::open_beta
# Counts in a file, because open_beta captures open's output in a subshell.
OPENS="$(mktemp)"; trap 'rm -f "$OPENS"' EXIT
open() { echo "$*" >> "$OPENS"; (( $(wc -l < "$OPENS") > REFUSE )); }
opened() { echo "$(( $(wc -l < "$OPENS") )) $(tail -n1 "$OPENS")"; }
ALLOW_FOCUS=true REFUSE=2; : > "$OPENS"; mac::open_beta; rc=$?
eq "open refused twice still launches, with focus" "$rc/$(opened)" "0/3 -b beta.id"
ALLOW_FOCUS=false REFUSE=0; : > "$OPENS"; mac::open_beta
eq "open without focus stays in the background" "$(opened)" "1 -g -b beta.id"
REFUSE=99; : > "$OPENS"; mac::open_beta; rc=$?
eq "open that never works gives up" "$rc/$(opened)" "1/5 -g -b beta.id"
MAC_OPEN_PROFILE=smoke REFUSE=0; : > "$OPENS"; mac::open_beta; MAC_OPEN_PROFILE=""
eq "open with a test profile" "$(opened)" "1 -g --env COUCHTOUR_PROFILE=smoke -b beta.id"

# --- mac tag-browse: MISSING = an id that never appears.
load run-mac.sh mac_run_tag_browse
mac::close_auxiliary_windows() { :; }
mac::click() { CLICKS+="$1 "; }
mac::click_retry() { mac::click "$@"; }
# The identifiers a Phish 2024 list really exposes.
ROWS=(shows.row.2024-08-15-shows.link.venue shows.row.2024-08-14-shows.link.venue)
mac::ax_query() { local r; for r in "${ROWS[@]}"; do printf '%s\tAXUnknown\t\n' "$r"; done; }
mac::wait_for_id() {
  [[ "$1" != "$MISSING" ]] || return 1
  if [[ "$1" == show.link.tag ]]; then printf 'show.link.tag.sbd\tAXButton\tSBD\n'; else echo "$1"; fi
}
MISSING="" CLICKS=""; mac_run_tag_browse
eq "tag-browse opens Phish's show" "$CLICKS" \
  "sidebar.nav.artists artists.row.phishin.phish artist.period.row.2024 shows.row.2024-08-14-shows.link.venue show.link.tag.sbd "
[[ "$RESULT" == "mac|PASS|"* ]] && ok "tag-browse passes" || bad "tag-browse: $RESULT"
ROWS=(shows.row.2024-08-15-shows.link.venue); mac_run_tag_browse
[[ "$RESULT" == "mac|FAIL|"*"shows.row.2024-08-14"* ]] && ok "tag-browse names the missing step" || bad "tag-browse missing step: $RESULT"
ROWS=(shows.row.2024-08-14-shows.link.venue) MISSING="show.link.tag"; mac_run_tag_browse
[[ "$RESULT" == "mac|FAIL|"*"show.link.tag"* ]] && ok "tag-browse still fails with no tag" || bad "tag-browse no tag: $RESULT"

# --- android playback-reaches-playing: SCREEN = tags on screen; each tap moves to the next screen.
load run-android.sh android_open_catalog_show
load run-android.sh android_run_playback_reaches_playing
adb_cmd() { :; }
android::dump() { :; }
android::count() { local t n=0; for t in $SCREEN; do [[ "$t" == "$1"* ]] && n=$((n + 1)); done; echo "$n"; }
android::wait_for_tag() { [[ "$(android::count "$1")" -gt 0 ]]; }
android_scroll_to() { android::wait_for_tag "$1"; }
android_parse() { printf 'app:id/shows.row.2025-01-02\tx\n'; }
android_media_session_state() { [[ "$PLAYING" == true ]] && echo "PLAYING 3"; }
android::tap() {
  [[ "$(android::count "$1")" -gt 0 || "$1" == 2025-01-02 ]] || return 1
  case "$1" in
    home.section.next-tour-stops.row.) SCREEN="nav.home show.upcoming" ;;
    nav.home) SCREEN="$HOME_SCREEN" ;;
    home.browse-artists) SCREEN="nav.home artists.list artists.row.relisten.moe" ;;
    artists.row.relisten.moe) SCREEN="nav.home $PERIODS" ;;
    artist.period.row.) SCREEN="nav.home shows.row.2025-01-02" ;;
    2025-01-02) SCREEN="nav.home show.play" ;;
    show.play) PLAYING=true ;;
  esac
}
play() { # <name> <want status> <home screen tags> <period tags>
  HOME_SCREEN="nav.home home.browse-artists $3" SCREEN="nav.home home.browse-artists $3" PERIODS="$4" PLAYING=false RESULT=""
  CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG=show.play android_run_playback_reaches_playing
  if [[ "$RESULT" == "android|$2|"* ]]; then ok "$1"; else bad "$1: got $RESULT"; fi
}
play "playback with no show row on Home" PASS "" "artist.period.row.2025"
play "playback when the tour stop has nothing to play" PASS "home.section.next-tour-stops.row.x" "artist.period.row.2025"
play "playback fails when no show is reachable" FAIL "" ""

# --- mac entity-links: fails when venue.list never appears on the venue page.
load run-mac.sh mac_run_entity_links
mac::close_auxiliary_windows() { :; }
mac::click() { :; }
mac::click_retry() { :; }
mac::ax_query() {
  case "$1" in
    playerbar.link.venue) echo "playerbar.link.venue" ;;
  esac
}
mac::wait_for_id() {
  [[ "$1" != "$MISSING" ]] || return 1
  echo "$1"
}
MISSING="" RESULT=""
mac_run_entity_links
[[ "$RESULT" == "mac|PASS|"* ]] && ok "mac entity-links passes when venue.list appears" || bad "mac entity-links pass: $RESULT"
MISSING="venue.list" RESULT=""
mac_run_entity_links
[[ "$RESULT" == "mac|FAIL|"*"venue page lists no shows"* ]] && ok "mac entity-links fails on empty venue page" || bad "mac entity-links empty venue: $RESULT"

# --- android entity-links: fails when no venue.row. appears on the venue page.
load run-android.sh android_run_entity_links
adb_cmd() { :; }
android::dump() { :; }
android::count() {
  case "$1" in
    Resume|Play) echo 0 ;;
    *) local t n=0; for t in $SCREEN; do [[ "$t" == "$1"* ]] && n=$((n + 1)); done; echo "$n" ;;
  esac
}
android::wait_for_tag() { [[ "$(android::count "$1")" -gt 0 ]]; }
android_parse() { printf 'app:id/home.section.in-progress.row.phish-2026-10-02\tx\n'; }
android::tap() {
  case "$1" in
    nav.home|home.section.in-progress.row.*) : ;;
    miniplayer.row) SCREEN="nowplaying.link.artist nowplaying.link.date nowplaying.link.venue" ;;
    nowplaying.link.artist) SCREEN="artist.screen" ;;
    nowplaying.link.date) SCREEN="show.link.artist" ;;
    nowplaying.link.venue) SCREEN="$VENUE_SCREEN" ;;
    *) return 1 ;;
  esac
}
VENUE_SCREEN="venue.screen venue.row.2026-10-02" RESULT=""
android_run_entity_links
[[ "$RESULT" == "android|PASS|"* ]] && ok "android entity-links passes when venue.row. appears" || bad "android entity-links pass: $RESULT"
VENUE_SCREEN="venue.screen" RESULT=""
android_run_entity_links
[[ "$RESULT" == "android|FAIL|"*"venue page lists no shows"* ]] && ok "android entity-links fails on empty venue page" || bad "android entity-links empty venue: $RESULT"

# --- android no-unfavorited-in-favorites
load run-android.sh android_run_no_unfavorited_in_favorites
android_is_signed_in() { [[ "$SIGNED_IN" == true ]]; }
android_scroll_to() { [[ "$HAS_FAV_LIST" == true ]]; }
android_parse() {
  if [[ "$1" == "query" && "$2" == "favorites.row." ]]; then
    printf '%s\n' "${FAV_QUERY_ROWS[@]}"
  fi
}
android::tap() { :; }
android::wait_for_tag() { :; }

SIGNED_IN=true HAS_FAV_LIST=true NO_INPUT=false
FAV_QUERY_ROWS=(
  $'dev.mike.couchtour.beta:id/favorites.row.phishin:phish\t[0,0][100,100]\tandroid.view.View\tPhish\t'
  $'dev.mike.couchtour.beta:id/favorites.row.relisten:moe\t[0,100][100,200]\tandroid.view.View\tmoe.\t'
)
RESULT=""
android_run_no_unfavorited_in_favorites
[[ "$RESULT" == "android|PASS|"* ]] && ok "android no-unfavorited-in-favorites passes for valid rows" || bad "android no-unfavorited-in-favorites pass: $RESULT"

FAV_QUERY_ROWS=(
  $'dev.mike.couchtour.beta:id/favorites.row.phishin:phish\t[0,0][100,100]\tandroid.view.View\tPhish\t'
  $'dev.mike.couchtour.beta:id/favorites.row.mockup_band\t[0,100][100,200]\tandroid.view.View\tMockup Band\t'
)
RESULT=""
android_run_no_unfavorited_in_favorites
[[ "$RESULT" == "android|FAIL|"* ]] && ok "android no-unfavorited-in-favorites fails on malformed/mockup row" || bad "android no-unfavorited-in-favorites fail: $RESULT"

SIGNED_IN=false RESULT=""
android_run_no_unfavorited_in_favorites
[[ "$RESULT" == "android|SKIP|"* ]] && ok "android no-unfavorited-in-favorites skips when signed out" || bad "android no-unfavorited-in-favorites signed-out: $RESULT"

SIGNED_IN=true NO_INPUT=true RESULT=""
android_run_no_unfavorited_in_favorites
[[ "$RESULT" == "android|SKIP|"* ]] && ok "android no-unfavorited-in-favorites skips when --no-input" || bad "android no-unfavorited-in-favorites no-input: $RESULT"

# --- android live-data-not-mockup
load run-android.sh android_run_live_data_not_mockup
NO_INPUT=false
android_is_signed_in() { [[ "$SIGNED_IN" == true ]]; }
android_scroll_to() { [[ "$HAS_FAV_LIST" == true ]]; }
android_parse() {
  case "$1:$2" in
    query:favorites.row.) printf 'dev.mike.couchtour.beta:id/favorites.row.phishin:phish\t[0,0][100,100]\tandroid.view.View\tPhish\t\n' ;;
    query:shows.row.) [[ "$HAS_SHOWS" == true ]] && printf 'dev.mike.couchtour.beta:id/shows.row.2024-08-14\t[0,0][100,100]\tandroid.view.View\t2024-08-14\t\n' ;;
  esac
}
android::wait_for_tag() {
  case "$1" in
    nav.home) return 0 ;;
    artist.screen) [[ "$HAS_ARTIST" == true ]] ;;
    artist.period.row.) [[ "$HAS_PERIOD" == true ]] ;;
    shows.row.) [[ "$HAS_SHOWS" == true ]] ;;
    show.link.artist) [[ "$HAS_SHOW_LINK" == true ]] ;;
    *) return 1 ;;
  esac
}
android::tap() { :; }

SIGNED_IN=true HAS_FAV_LIST=true HAS_ARTIST=true HAS_PERIOD=true HAS_SHOWS=true HAS_SHOW_LINK=true RESULT=""
android_run_live_data_not_mockup
[[ "$RESULT" == "android|PASS|"* ]] && ok "android live-data-not-mockup passes when live show loads" || bad "android live-data-not-mockup pass: $RESULT"

HAS_SHOW_LINK=false RESULT=""
android_run_live_data_not_mockup
[[ "$RESULT" == "android|FAIL|"* ]] && ok "android live-data-not-mockup fails when show.link.artist missing" || bad "android live-data-not-mockup fail show.link.artist: $RESULT"

HAS_SHOW_LINK=true HAS_SHOWS=false RESULT=""
android_run_live_data_not_mockup
[[ "$RESULT" == "android|FAIL|"* ]] && ok "android live-data-not-mockup fails when shows.row. missing" || bad "android live-data-not-mockup fail shows.row: $RESULT"

SIGNED_IN=false RESULT=""
android_run_live_data_not_mockup
[[ "$RESULT" == "android|SKIP|"* ]] && ok "android live-data-not-mockup skips when signed out" || bad "android live-data-not-mockup signed-out: $RESULT"

SIGNED_IN=true NO_INPUT=true RESULT=""
android_run_live_data_not_mockup
[[ "$RESULT" == "android|SKIP|"* ]] && ok "android live-data-not-mockup skips when --no-input" || bad "android live-data-not-mockup no-input: $RESULT"

if [[ $failures -gt 0 ]]; then echo "$failures failure(s)"; exit 1; fi
echo "all journey route checks passed"
