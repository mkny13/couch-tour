#!/usr/bin/env bash
# scripts/smoke/test_android_sync_steps.sh
# Headless test of run-android.sh's favorite sync steps (#533): a stub `adb` on PATH simulates a
# Home -> Browse artists -> Artists list UI with uiautomator dumps, so the runner's real
# navigation, scrolling and selectors run with no device. Neither CCTV_SMOKE_ANDROID_FAVORITE_TOGGLE
# nor CCTV_SMOKE_ANDROID_ARTIST_ENTRY_TAG is set: the defaults must be enough.

set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
failures=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; failures=$((failures + 1)); }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

mkdir -p "$TMP/bin" "$TMP/state"
: > "$TMP/apk.apk"
# Stub adb. State lives in $STUB_STATE: screen, hscroll/ascroll (swipes done on Home / Artists),
# fav (file exists when favorited), log (one line per input event). Home's "Browse artists" row
# appears after 2 swipes and the artist's star after 3, so the runner must scroll to find them.
cat > "$TMP/bin/adb" << 'STUB'
#!/usr/bin/env bash
S="$STUB_STATE"
[[ "${1:-}" == -s ]] && shift 2
read_n() { cat "$S/$1" 2>/dev/null || echo 0; }
node() { # <resource-id> <bounds> [content-desc]
  echo "<node index=\"0\" text=\"\" resource-id=\"dev.mike.couchtour.beta:id/$1\" class=\"android.view.View\" content-desc=\"${3:-}\" bounds=\"$2\" />"
}
case "$1" in
  devices) printf 'List of devices attached\n%s\tdevice\n' "$STUB_SERIAL" ;;
  install|uninstall) echo Success ;;
  exec-out)
    screen="$(cat "$S/screen")"
    echo "<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation=\"0\">"
    # The dialog's window hides the app's own nodes, as on a device.
    if [[ -e "$S/update" ]]; then
      echo '<node text="Skip this version" resource-id="" class="android.widget.TextView" content-desc="" bounds="[300,1500][600,1600]" />'
      echo '<node text="Dismiss" resource-id="" class="android.widget.TextView" content-desc="" bounds="[700,1500][900,1600]" />'
      echo "</hierarchy>"; exit 0
    fi
    node nav.home "[50,2186][200,2300]"
    node nav.settings "[850,2186][1000,2300]"
    if [[ "$screen" == home ]]; then
      [[ -e "$S/fav" ]] && node "favorites.row.$STUB_KEY" "[40,1950][200,2000]"
      [[ -e "$S/in_progress" ]] && node "home.section.in-progress.row.show1" "[40,500][1000,620]"
      [[ -e "$S/menu_open" ]] && node "home.section.in-progress.clear" "[400,600][900,700]"
      [[ -e "$S/next_stop" ]] && node "home.section.next-tour-stops.row.s1" "[40,800][500,900]"
      [[ -e "$S/discover" ]] && node "home.section.discover.row.d1" "[40,1000][500,1100]"
      (( $(read_n hscroll) >= 2 && $(read_n hscroll) <= 5 )) && node home.browse-artists "[0,1000][1080,1100]"
    elif [[ "$screen" == show ]]; then
      node "show.play" "[40,400][300,480]"
    elif [[ "$screen" == settings ]]; then
      node settings.sync.status "[50,700][700,760]"
      node settings.sync.action "[800,700][1000,760]"
    elif [[ "$screen" == sync ]]; then
      if [[ -e "$S/paired" ]]; then
        node sync.unlink "[0,400][1080,500]"
        node sync.now "[750,550][1000,650]"
      else
        node sync.code_input "[50,900][1000,1000]"
        node sync.join "[50,1100][300,1200]"
      fi
    else
      node artists.list "[0,200][1080,2100]"
      (( $(read_n ascroll) >= 3 )) && node "artists.favorite.$STUB_KEY" "[900,1000][1000,1100]" "$([[ -e "$S/fav" ]] && echo Unfavorite || echo Favorite) moe."
    fi
    echo "</hierarchy>" ;;
  shell)
    case "$2" in
      input)
        case "$3" in
          swipe) screen="$(cat "$S/screen")"
                 if [[ "$screen" == home && "$4" == "$6" && "$5" == "$7" && -e "$S/in_progress" ]]; then
                   : > "$S/menu_open"
                   echo "longpress home.section.in-progress.row.show1" >> "$S/log"
                 else
                   k=hscroll; [[ "$screen" == artists ]] && k=ascroll
                   # y2 < y1 is a finger moving up = list scrolls down; the reverse scrolls back up.
                   d=1; (( $7 > $5 )) && d=-1
                   n=$(( $(read_n $k) + d )); (( n < 0 )) && n=0
                   echo "$n" > "$S/$k"; echo "swipe $screen" >> "$S/log"
                 fi ;;
          keyevent) echo home > "$S/screen"; echo "back" >> "$S/log" ;;
          text)
            echo "$4" > "$S/typed"
            echo "text $4" >> "$S/log" ;;
          tap)
            screen="$(cat "$S/screen")"; xy="$4,$5"
            if [[ -e "$S/update" ]]; then
              if [[ "$xy" == 800,1550 ]]; then rm -f "$S/update"; echo "tap Dismiss" >> "$S/log"; fi
            elif [[ "$xy" == 125,2243 ]]; then echo home > "$S/screen"; echo "tap nav.home" >> "$S/log"
            elif [[ "$xy" == 925,2243 && "$screen" == sync ]]; then echo "tap nav.settings (no-op)" >> "$S/log"
            elif [[ "$xy" == 925,2243 ]]; then echo settings > "$S/screen"; echo "tap nav.settings" >> "$S/log"
            elif [[ "$screen" == settings && ( "$xy" == 375,730 || "$xy" == 900,730 ) ]]; then
              echo sync > "$S/screen"; echo "tap settings.sync" >> "$S/log"
            elif [[ "$screen" == sync && -e "$S/paired" && "$xy" == 540,450 ]]; then
              rm -f "$S/paired"; echo "tap sync.unlink" >> "$S/log"
            elif [[ "$screen" == sync && -e "$S/paired" && "$xy" == 875,600 ]]; then
              echo "tap sync.now" >> "$S/log"
            elif [[ "$screen" == sync && ! -e "$S/paired" && "$xy" == 525,950 ]]; then
              echo "tap sync.code_input" >> "$S/log"
            elif [[ "$screen" == sync && ! -e "$S/paired" && "$xy" == 175,1150 ]]; then
              if [[ -e "$S/typed" && ! -e "$S/fail_join" ]]; then : > "$S/paired"; fi
              echo "tap sync.join" >> "$S/log"
            elif [[ "$screen" == home && -e "$S/menu_open" && "$xy" == 650,650 ]]; then
              rm -f "$S/in_progress" "$S/menu_open"; echo "tap home.section.in-progress.clear" >> "$S/log"
            elif [[ "$screen" == home && -e "$S/next_stop" && "$xy" == 270,850 ]]; then
              echo show > "$S/screen"; echo "tap home.section.next-tour-stops.row.s1" >> "$S/log"
            elif [[ "$screen" == home && -e "$S/discover" && "$xy" == 270,1050 ]]; then
              echo show > "$S/screen"; echo "tap home.section.discover.row.d1" >> "$S/log"
            elif [[ "$screen" == show && "$xy" == 170,440 ]]; then
              : > "$S/in_progress"; echo "tap show.play" >> "$S/log"
            elif [[ "$screen" == home && "$xy" == 540,1050 && $(read_n hscroll) -ge 2 && $(read_n hscroll) -le 5 ]]; then
              echo artists > "$S/screen"; echo 0 > "$S/ascroll"; echo "tap home.browse-artists" >> "$S/log"
            elif [[ "$screen" == artists && "$xy" == 950,1050 && $(read_n ascroll) -ge 3 ]]; then
              if [[ -e "$S/fav" ]]; then rm "$S/fav"; else : > "$S/fav"; fi
              echo "tap artists.favorite.$STUB_KEY" >> "$S/log"
            else echo "tap miss $xy" >> "$S/log"; fi ;;
        esac ;;
      am) ;;
      pm) echo "pm $3" >> "$S/log"; echo "package:dev.mike.couchtour.beta" ;;
    esac ;;
esac
exit 0
STUB
chmod +x "$TMP/bin/adb"

# step <name> <sync-step> <initially-favorited yes|no>: runs the step; RC and $TMP/state/* hold results.
step() {
  local name="$1" syncstep="$2" fav="$3"
  rm -f "$TMP/state/"*; echo home > "$TMP/state/screen"; : > "$TMP/state/log"
  [[ "$fav" == yes ]] && : > "$TMP/state/fav"
  [[ -n "${H0:-}" ]] && echo "$H0" > "$TMP/state/hscroll"
  # No --apk, as sync-roundtrip.sh calls it: a sync step must not need one (#740).
  PATH="$TMP/bin:$PATH" STUB_STATE="$TMP/state" STUB_KEY=moe STUB_SERIAL="${SERIAL_ID:-stub}" CCTV_SMOKE_SERIAL="${SERIAL_ID:-stub}" \
    CCTV_SMOKE_SYNC_ARTIST_ANDROID=moe CCTV_SMOKE_ANDROID_MAX_SCROLLS=6 \
    env -u CCTV_SMOKE_ANDROID_FAVORITE_TOGGLE -u CCTV_SMOKE_ANDROID_ARTIST_ENTRY_TAG \
    "$DIR/run-android.sh" --timeout 3 --sync-step "$syncstep" >/dev/null 2>"$TMP/$name.err"
  RC=$?
}
faved() { [[ -e "$TMP/state/fav" ]]; }
tapped() { grep -qx "tap $1" "$TMP/state/log"; }

step add favorite-add no
check "favorite-add: exit 0" test "$RC" = 0
check "favorite-add: scrolled Home and tapped home.browse-artists" tapped home.browse-artists
check "favorite-add: scrolled the Artists list and tapped the star" tapped artists.favorite.moe
check "favorite-add: artist is now favorited" faved

# Home retained a scroll position below the "Browse artists" row: the runner must swipe back up.
H0=9 step below favorite-add no
check "Home scrolled past the row: exit 0" test "$RC" = 0
check "Home scrolled past the row: tapped home.browse-artists" tapped home.browse-artists
check "Home scrolled past the row: artist is now favorited" faved

step remove favorite-remove yes
check "favorite-remove: exit 0" test "$RC" = 0
check "favorite-remove: tapped the star" tapped artists.favorite.moe
check "favorite-remove: artist is no longer favorited" bash -c "! test -e '$TMP/state/fav'"

step ensure-fav favorite-ensure-absent yes
check "ensure-absent (stale favorite): exit 0" test "$RC" = 0
check "ensure-absent (stale favorite): tapped the star" tapped artists.favorite.moe
check "ensure-absent (stale favorite): favorite dropped" bash -c "! test -e '$TMP/state/fav'"

step ensure-none favorite-ensure-absent no
check "ensure-absent (already absent): exit 0" test "$RC" = 0
check "ensure-absent (already absent): no taps on the star" bash -c "! grep -q 'artists.favorite' '$TMP/state/log'"

step present favorite-present yes
check "favorite-present: read from the star, not Home's list" test "$RC" = 0
step not-present favorite-present no
check "favorite-present (not favorited): exit 3" test "$RC" = 3
step absent favorite-absent no
check "favorite-absent: exit 0" test "$RC" = 0
step not-absent favorite-absent yes
check "favorite-absent (still favorited): exit 3" test "$RC" = 3

step fresh-phone fresh-start no
check "fresh-start on a phone: exit 4" test "$RC" = 4
check "fresh-start on a phone: nothing erased" bash -c "! grep -qx 'pm clear' '$TMP/state/log'"
SERIAL_ID=emulator-5554 step fresh-emu fresh-start no
check "fresh-start on an emulator: exit 0" test "$RC" = 0
check "fresh-start on an emulator: data erased" grep -qx 'pm clear' "$TMP/state/log"

# A star that never shows up is "control unavailable" (exit 4), never a PASS.
sed -i.bak 's/>= 3/>= 99/' "$TMP/bin/adb"
step nostar favorite-add no
check "missing star: exit 4 (unavailable)" test "$RC" = 4
check "missing star: error names the tag" grep -q 'artists.favorite.moe' "$TMP/nostar.err"

# Pairing steps (#998).
pair_step() {
  local name="$1" syncstep="$2" code="${3:-}" paired="${4:-no}" fail_join="${5:-no}"
  rm -f "$TMP/state/"*; echo "${START_SCREEN:-home}" > "$TMP/state/screen"; : > "$TMP/state/log"
  [[ "$paired" == yes ]] && : > "$TMP/state/paired"
  [[ "$fail_join" == yes ]] && : > "$TMP/state/fail_join"
  [[ -n "${UPDATE_DIALOG:-}" ]] && : > "$TMP/state/update"
  PATH="$TMP/bin:$PATH" STUB_STATE="$TMP/state" STUB_KEY=moe STUB_SERIAL="${SERIAL_ID:-stub}" CCTV_SMOKE_SERIAL="${SERIAL_ID:-stub}" \
    CCTV_SMOKE_PAIR_CODE="$code" \
    "$DIR/run-android.sh" --timeout 2 --sync-step "$syncstep" >/dev/null 2>"$TMP/$name.err"
  RC=$?
}

pair_step pair_nocode pair-join "" no
check "pair-join without CCTV_SMOKE_PAIR_CODE: exit 4 (unavailable)" test "$RC" = 4

pair_step pair_fresh pair-join "ABCD1234" no
check "pair-join (unpaired): exit 0" test "$RC" = 0
check "pair-join (unpaired): entered pairing code" grep -qx "text ABCD1234" "$TMP/state/log"
check "pair-join (unpaired): tapped sync.join" tapped sync.join
check "pair-join (unpaired): paired state reached" test -e "$TMP/state/paired"

pair_step pair_stale pair-join "WXYZ5678" yes
check "pair-join (stale pairing): exit 0" test "$RC" = 0
check "pair-join (stale pairing): unlinked first" tapped sync.unlink
check "pair-join (stale pairing): entered new pairing code" grep -qx "text WXYZ5678" "$TMP/state/log"
check "pair-join (stale pairing): paired state reached" test -e "$TMP/state/paired"

pair_step pair_timeout pair-join "BAD12345" no yes
check "pair-join (timeout waiting for paired state): exit 3" test "$RC" = 3

pair_step confirm_ok pair-confirm "" yes
check "pair-confirm (paired): exit 0" test "$RC" = 0

# pair-join leaves the app on the Sync screen, where nav.settings is a no-op.
START_SCREEN=sync pair_step confirm_on_sync pair-confirm "" yes
check "pair-confirm (already on the Sync screen): exit 0" test "$RC" = 0

export CCTV_SMOKE_SYNC_SETTLE=0
pair_step sync_now sync-now "" yes
check "sync-now (paired): exit 0 and tapped Sync now" bash -c "test $RC = 0 && grep -qx 'tap sync.now' '$TMP/state/log'"
pair_step sync_now_unpaired sync-now "" no
check "sync-now (unpaired): exit 4" test "$RC" = 4

UPDATE_DIALOG=1 pair_step confirm_update pair-confirm "" yes
check "'Update available' dialog: dismissed, then the step runs" bash -c "test $RC = 0 && grep -qx 'tap Dismiss' '$TMP/state/log'"

pair_step confirm_fail pair-confirm "" no
check "pair-confirm (unpaired timeout): exit 3" test "$RC" = 3

# In-progress seed & clear steps (#1068).
progress_step() {
  local name="$1" syncstep="$2" in_prog="${3:-no}" next_stop="${4:-no}" discover="${5:-no}"
  rm -f "$TMP/state/"*; echo home > "$TMP/state/screen"; : > "$TMP/state/log"
  [[ "$in_prog" == yes ]] && : > "$TMP/state/in_progress"
  [[ "$next_stop" == yes ]] && : > "$TMP/state/next_stop"
  [[ "$discover" == yes ]] && : > "$TMP/state/discover"
  PATH="$TMP/bin:$PATH" STUB_STATE="$TMP/state" STUB_KEY=moe STUB_SERIAL="${SERIAL_ID:-stub}" CCTV_SMOKE_SERIAL="${SERIAL_ID:-stub}" \
    CCTV_SMOKE_ANDROID_PROGRESS_SEED_TAG="show.play" \
    CCTV_SMOKE_ANDROID_PROGRESS_CLEAR_TAG="home.section.in-progress.clear" \
    "$DIR/run-android.sh" --timeout 2 --sync-step "$syncstep" >/dev/null 2>"$TMP/$name.err"
  RC=$?
}

progress_step prog_start_next progress-start no yes no
check "progress-start (from Home via next-tour-stops): exit 0" test "$RC" = 0
check "progress-start (from Home via next-tour-stops): opened show" tapped home.section.next-tour-stops.row.s1
check "progress-start (from Home via next-tour-stops): tapped show.play" tapped show.play
check "progress-start (from Home via next-tour-stops): progress created" test -e "$TMP/state/in_progress"

progress_step prog_start_disc progress-start no no yes
check "progress-start (from Home fallback discover): exit 0" test "$RC" = 0
check "progress-start (from Home fallback discover): opened discover show" tapped home.section.discover.row.d1
check "progress-start (from Home fallback discover): tapped show.play" tapped show.play

progress_step prog_clear progress-clear yes no no
check "progress-clear: exit 0" test "$RC" = 0
check "progress-clear: long-pressed in-progress row" grep -qx "longpress home.section.in-progress.row.show1" "$TMP/state/log"
check "progress-clear: tapped clear menu item" tapped home.section.in-progress.clear
check "progress-clear: progress cleared" bash -c "! test -e '$TMP/state/in_progress'"

progress_step prog_ensure_present progress-ensure-absent yes no no
check "progress-ensure-absent (present): exit 0" test "$RC" = 0
check "progress-ensure-absent (present): cleared via long-press" tapped home.section.in-progress.clear
check "progress-ensure-absent (present): progress absent" bash -c "! test -e '$TMP/state/in_progress'"

progress_step prog_ensure_absent progress-ensure-absent no no no
check "progress-ensure-absent (already absent): exit 0" test "$RC" = 0
check "progress-ensure-absent (already absent): no clear taps" bash -c "! grep -q 'home.section.in-progress.clear' '$TMP/state/log'"

if [[ $failures -eq 0 ]]; then echo "All android sync-step tests passed."; else echo "$failures failure(s)."; exit 1; fi
