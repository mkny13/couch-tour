#!/usr/bin/env bash
# scripts/smoke/run-mac.sh
# macOS smoke journey runner for Couch Tour Beta.
#
# Usage:
#   scripts/smoke/run-mac.sh [--journey <id>]... [--tag <tag>] [--out <file>] \
#       [--no-input] [--timeout <s>] [--allow-focus]
#
# Drives journeys defined in scripts/smoke/JOURNEYS.md against the installed
# Couch Tour Beta (dev.mike.couchtour.mac.beta) using System Events and JXA.
# Emits tab-separated result lines to stdout in the lib.sh contract format.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/smoke/lib.sh
source "${SCRIPT_DIR}/lib.sh"

BUNDLE_ID="dev.mike.couchtour.mac.beta"
APP_NAME="Couch Tour Beta"

RUN_JOURNEYS=()
SYNC_STEP=""
TAG=""
OUT_FILE=""
NO_INPUT="false"
TIMEOUT=20
ALLOW_FOCUS="false"

usage() {
  cat << 'EOF'
Usage: scripts/smoke/run-mac.sh [OPTIONS]

Options:
  --journey <id>    Specific journey ID from JOURNEYS.md to run (can be repeated)
  --tag <tag>       Release tag for screenshot reports (e.g. v0.87-beta)
  --out <file>      Output file for tab-separated result lines
  --no-input        Run read-only assertions only, skipping interactive actions
  --timeout <s>     Maximum seconds to wait for an identifier to appear (default: 20)
  --allow-focus     Allow activating Couch Tour Beta into the foreground
  --sync-step <s>   Run one half of a cross-client sync round trip (see sync-roundtrip.sh) and exit
  -h, --help        Print this usage message
EOF
}

# -----------------------------------------------------------------------------
# Argument Parsing
# -----------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --journey)
      if [[ -z "${2:-}" ]]; then
        smoke::die 1 "--journey requires an id argument"
      fi
      # Validate that journey exists in JOURNEYS.md immediately
      smoke::require_journeys_file "$2"
      RUN_JOURNEYS+=("$2")
      shift 2
      ;;
    --tag)
      if [[ -z "${2:-}" ]]; then
        smoke::die 1 "--tag requires a tag argument"
      fi
      TAG="$2"
      shift 2
      ;;
    --out)
      if [[ -z "${2:-}" ]]; then
        smoke::die 1 "--out requires a file argument"
      fi
      OUT_FILE="$2"
      CCTV_SMOKE_RESULTS="$2"
      export CCTV_SMOKE_RESULTS
      shift 2
      ;;
    --no-input)
      NO_INPUT="true"
      shift
      ;;
    --timeout)
      if [[ -z "${2:-}" ]]; then
        smoke::die 1 "--timeout requires a seconds argument"
      fi
      TIMEOUT="$2"
      shift 2
      ;;
    --allow-focus)
      ALLOW_FOCUS="true"
      shift
      ;;
    --sync-step)
      [[ -n "${2:-}" ]] || smoke::die 1 "--sync-step requires a step name"
      SYNC_STEP="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      smoke::die 1 "Unknown argument: $1"
      ;;
  esac
done

if [[ -z "$TAG" ]]; then
  TAG="$(git describe --tags --exact-match 2>/dev/null || git describe --tags 2>/dev/null || echo "dev")"
fi

# -----------------------------------------------------------------------------
# Preflight
# -----------------------------------------------------------------------------
# Verify that Couch Tour Beta is running and that Accessibility access is granted.
# Exits 2 if the beta app is not running or if permissions are missing.
smoke::preflight_macos_beta

# Rows nested in List/ScrollView content sit deeper than the default walk depth.
DEEP=14

# Native AX walker (#730): System Events walks ran ~150 ms/element and timed out on busy
# screens. Built once per source revision; swiftc ships with the Xcode the beta needs anyway.
AX_WALK_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ax-walk.swift"
AX_WALK="${TMPDIR:-/tmp}/couchtour-ax-walk-$(shasum "$AX_WALK_SRC" | cut -c1-12)"
if [[ ! -x "$AX_WALK" ]]; then
  swiftc -O "$AX_WALK_SRC" -o "$AX_WALK" >&2 || smoke::die 2 "could not build $AX_WALK_SRC with swiftc"
fi

# -----------------------------------------------------------------------------
# Query Layer
# -----------------------------------------------------------------------------
# Query elements matching AXIdentifier within Couch Tour Beta's window.
# Output format per line: <identifier>\t<role>\t<title-or-value>
# Note: "entire contents" is banned because it hangs on Couch Tour Beta.
# The walk is strictly bounded by max depth (default 6) and timeout (ms).
# A fourth argument "first" returns as soon as one element matches.
# When the time budget cuts the walk short, a line "ax_query: walk timed out ..." goes to
# stderr so a partial walk is not mistaken for an absent element; stdout is unchanged.
mac::ax_query() {
  local target_id="${1:-}"
  local max_depth="${2:-6}"
  local timeout_ms="${3:-}"
  local mode="${4:-all}"

  if [[ -z "$timeout_ms" ]]; then
    if (( max_depth >= ${DEEP:-14} )); then
      timeout_ms="${AX_DEEP_TIMEOUT_MS:-15000}"
    else
      timeout_ms=5000
    fi
  fi

  "$AX_WALK" query "$BUNDLE_ID" "$target_id" "$max_depth" "$timeout_ms" "$mode"
}

# Query direct children of element matching AXIdentifier.
# Output format per line: <identifier>\t<role>\t<title-or-value>
mac::ax_children() {
  local target_id="${1:-}"
  local timeout_ms="${2:-5000}"

  "$AX_WALK" children "$BUNDLE_ID" "$target_id" "$timeout_ms"
}


# Poll mac::ax_query until the identifier appears or timeout fires.
# Budget for one AX walk at depth >= $DEEP; a full Home walk costs ~40-45 ms per element.
AX_DEEP_TIMEOUT_MS="${AX_DEEP_TIMEOUT_MS:-15000}"

# Set to 1 when the last mac::wait_for_id gave up after an AX walk that ran out of time,
# so callers can report "AX walk timed out" instead of "missing".
MAC_AX_TIMED_OUT=0

mac::wait_for_id() {
  local id="$1"
  local to="${2:-$TIMEOUT}"
  local depth="${3:-6}"
  local start_ms now_ms remaining_ms walk_ms
  start_ms="$(( $(date +%s) * 1000 ))"
  MAC_AX_TIMED_OUT=0

  while true; do
    now_ms="$(( $(date +%s) * 1000 ))"
    remaining_ms=$(( start_ms + to * 1000 - now_ms ))
    walk_ms=5000
    if (( depth >= ${DEEP:-14} )); then walk_ms="$AX_DEEP_TIMEOUT_MS"; fi
    # One walk must not run past the overall deadline (but always gets a usable minimum).
    if (( remaining_ms < walk_ms )); then walk_ms=$(( remaining_ms > 1000 ? remaining_ms : 1000 )); fi

    local matches errfile
    errfile="$(mktemp)"
    matches="$(mac::ax_query "$id" "$depth" "$walk_ms" first 2>"$errfile")"
    if [[ -s "$errfile" ]]; then cat "$errfile" >&2; fi
    if grep -q "ax_query: walk timed out" "$errfile"; then
      MAC_AX_TIMED_OUT=1
    else
      MAC_AX_TIMED_OUT=0
    fi
    rm -f "$errfile"
    if [[ -n "$matches" ]]; then
      MAC_AX_TIMED_OUT=0
      echo "$matches"
      return 0
    fi
    smoke::log "wait_for_id: target=$id depth=$depth matches='$matches' remaining=${remaining_ms}ms"
    now_ms="$(( $(date +%s) * 1000 ))"
    if (( now_ms - start_ms >= to * 1000 )); then
      return 1
    fi
    sleep 0.25
  done
}

# -----------------------------------------------------------------------------
# Input Layer
# -----------------------------------------------------------------------------
# Assert frontmost process is Couch Tour Beta. Refuse to steal focus by default.
mac::focus() {
  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::die 2 "Input attempted while --no-input is set"
  fi

  local is_front=""
  is_front="$(osascript -l JavaScript - "$BUNDLE_ID" "$APP_NAME" << 'JXA'
function run(argv) {
    var bundleId = argv[0];
    var appName = argv[1];
    var se = Application("System Events");
    var front = se.applicationProcesses.whose({frontmost: true})[0];
    if (!front) return "false:none";
    var name = "";
    var bundle = "";
    try { name = front.name(); } catch(e) {}
    try { bundle = front.bundleIdentifier(); } catch(e) {}
    if (bundle === bundleId || name === appName) {
        return "true";
    }
    return "false:" + (name || bundle || "unknown");
}
JXA
)"

  if [[ "$is_front" == "true" ]]; then
    return 0
  fi

  if [[ "$ALLOW_FOCUS" == "true" ]]; then
    smoke::log "Activating Couch Tour Beta into foreground (--allow-focus)..."
    osascript -e "tell application id \"$BUNDLE_ID\" to activate" >/dev/null 2>&1 || \
    osascript -e "tell application \"$APP_NAME\" to activate" >/dev/null 2>&1 || true

    local attempts=0
    while [[ $attempts -lt 12 ]]; do
      local check
      check="$(osascript -l JavaScript - "$BUNDLE_ID" "$APP_NAME" << 'JXA'
function run(argv) {
    var bundleId = argv[0];
    var appName = argv[1];
    var se = Application("System Events");
    var front = se.applicationProcesses.whose({frontmost: true})[0];
    if (!front) return "false";
    try {
        if (front.bundleIdentifier() === bundleId || front.name() === appName) return "true";
    } catch(e) {}
    return "false";
}
JXA
)"
      if [[ "$check" == "true" ]]; then
        return 0
      fi
      sleep 0.25
      attempts=$((attempts + 1))
    done
  fi

  local current_front="${is_front#false:}"
  smoke::die 2 "Couch Tour Beta is not the frontmost process (currently: ${current_front:-unknown}). Refusing to steal focus; run in foreground or pass --allow-focus."
}

# Click element identified by AXIdentifier.
# Gated on confirming Couch Tour Beta is frontmost.
# Dispatched through System Events or synthesized at runtime-derived element center.
# No hardcoded screen coordinates anywhere.
mac::click() {
  local target_id="$1"
  local max_depth="${2:-6}"
  local timeout_ms="${3:-}"

  if [[ -z "$timeout_ms" ]]; then
    if (( max_depth >= ${DEEP:-14} )); then
      timeout_ms="${AX_DEEP_TIMEOUT_MS:-15000}"
    else
      timeout_ms=5000
    fi
  fi

  mac::focus

  local result
  result="$("$AX_WALK" press "$BUNDLE_ID" "$target_id" "$max_depth" "$timeout_ms")"

  if [[ "$result" == "CLICKED" || "$result" == "PRESSED" || "$result" == "FOCUSED" ]]; then
    return 0
  elif [[ "$result" =~ ^COORDS:([0-9]+):([0-9]+)$ ]]; then
    # Coordinates derived at runtime from the located element's frame.
    local cx="${BASH_REMATCH[1]}"
    local cy="${BASH_REMATCH[2]}"
    if ! swift - "$cx" "$cy" << 'SWIFTEOF' >/dev/null 2>&1
import CoreGraphics
import Foundation

if CommandLine.arguments.count >= 3,
   let x = Double(CommandLine.arguments[1]),
   let y = Double(CommandLine.arguments[2]) {
    let pt = CGPoint(x: x, y: y)
    guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left),
          let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left) else {
        exit(1)
    }
    down.post(tap: .cghidEventTap)
    usleep(50000)
    up.post(tap: .cghidEventTap)
} else {
    exit(1)
}
SWIFTEOF
    then
      return 0
    fi
    smoke::log "mac::click could not dispatch synthesized click for '$target_id'"
    return 1
  else
    smoke::log "mac::click could not locate or click element '$target_id' (status: $result)"
    return 1
  fi
}

# A single press can race the window still animating in or the app registering its handler
# (v0.91 search-artist-hit failed once, then passed unchanged), so retry before failing.
mac::click_retry() {
  local attempt max=3
  for ((attempt = 1; attempt <= max; attempt++)); do
    mac::click "$@" && return 0
    smoke::log "click $1 failed (attempt $attempt/$max)"
    ((attempt < max)) && sleep "${SMOKE_CLICK_RETRY_DELAY:-1}"
  done
  return 1
}

# Type text into currently focused element.
# Gated on confirming Couch Tour Beta is frontmost.
mac::type() {
  local text="$1"
  mac::focus

  osascript -l JavaScript - "$text" << 'JXA' >/dev/null 2>&1
function run(argv) {
    var text = argv[0];
    var se = Application("System Events");
    se.keystroke(text);
}
JXA
}

# Clear search.field and type a query, checking the field actually holds it. With the fast
# native walk the field can be focused before it is ready and the keystrokes go nowhere (#730).
mac::search_for() {
  local query="$1" attempt value
  for ((attempt = 1; attempt <= 3; attempt++)); do
    mac::click "search.field" "$DEEP" || true
    if [[ -n "$(mac::ax_query "search.clear" "$DEEP")" ]]; then
      mac::click "search.clear" "$DEEP" || true
      sleep 0.3
      mac::click "search.field" "$DEEP" || true
    fi
    sleep 0.3
    mac::type "$query"
    value="$(mac::ax_query "search.field" "$DEEP" "" first | cut -f3)"
    [[ "$value" == "$query" ]] && return 0
    smoke::log "search.field holds '$value' after typing '$query' (attempt $attempt/3)"
    sleep 1
  done
  return 1
}

# -----------------------------------------------------------------------------
# Screenshots & Relaunch
# -----------------------------------------------------------------------------
# Window-scoped capture of Couch Tour Beta window (no region capture).
# Captures window ID resolved dynamically via CoreGraphics.
mac::screenshot() {
  local path="$1"
  mkdir -p "$(dirname "$path")" 2>/dev/null || true

  local win_id
  win_id="$(swift - "$APP_NAME" << 'SWIFTEOF' 2>/dev/null || true
import CoreGraphics
import Foundation

let targetOwner = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Couch Tour Beta"
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
for win in list {
    let owner = win[kCGWindowOwnerName as String] as? String ?? ""
    if owner == targetOwner || owner.contains("Couch Tour") {
        if let wid = win[kCGWindowNumber as String] as? Int {
            print(wid)
            exit(0)
        }
    }
}
exit(1)
SWIFTEOF
)"

  if [[ -n "$win_id" ]]; then
    screencapture -o -l "$win_id" "$path" 2>/dev/null || screencapture -l "$win_id" "$path" 2>/dev/null || true
  else
    smoke::log "Could not determine window ID for $APP_NAME screenshot"
  fi
}

mac_screenshot() {
  local journey_id="$1"
  local screenshot_path="smoke-reports/${TAG}/mac-${journey_id}.png"
  mac::screenshot "$screenshot_path"
}

# Closes any auxiliary windows (e.g. Settings/Preferences) so the main Couch Tour window is frontmost.
mac::close_auxiliary_windows() {
  osascript -l JavaScript - "$BUNDLE_ID" "$APP_NAME" << 'JXA' >/dev/null 2>&1 || true
function run(argv) {
    var bundleId = argv[0];
    var appName = argv[1];
    var app = Application('System Events');
    var proc = null;
    var processes = app.applicationProcesses();
    for (var i = 0; i < processes.length; i++) {
        try {
            if (processes[i].bundleIdentifier() === bundleId || processes[i].name() === appName) {
                proc = processes[i];
                break;
            }
        } catch (e) {}
    }
    if (!proc) return;
    var wins = proc.windows();
    for (var i = 0; i < wins.length; i++) {
        if (wins[i].name() !== "Couch Tour") {
            try {
                var closeBtn = wins[i].buttons.whose({subrole: "AXCloseButton"})[0];
                if (closeBtn && closeBtn.exists()) {
                    closeBtn.click();
                }
            } catch(e) {}
        }
    }
}
JXA
}

# Quits and reopens Couch Tour Beta by bundle id, then waits for sidebar.nav.home.
mac::relaunch() {
  # Quitting Beta interrupts the owner's live session, so only do it when
  # Beta is frontmost (or --allow-focus lets us take focus). Dies otherwise.
  mac::focus

  smoke::log "Relaunching $APP_NAME ($BUNDLE_ID)..."

  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true

  local quit_started
  quit_started="$(date +%s)"
  while pgrep -x "$APP_NAME" >/dev/null 2>&1; do
    if (( $(date +%s) - quit_started >= 15 )); then
      smoke::log "$APP_NAME did not exit within 15s after quit"
      return 1
    fi
    sleep 0.25
  done

  # Preserve focus by default in case the owner switched apps while Beta quit.
  if [[ "$ALLOW_FOCUS" == "true" ]]; then
    open -b "$BUNDLE_ID"
  else
    open -g -b "$BUNDLE_ID"
  fi

  if ! mac::wait_for_id "sidebar.nav.home" "$TIMEOUT" >/dev/null; then
    # Don't abort: a broken cold start must surface as a journey FAIL.
    smoke::log "Failed to reach launch identifier (sidebar.nav.home) after relaunching $APP_NAME"
    return 1
  fi
}

# -----------------------------------------------------------------------------
# Journey Implementations
# -----------------------------------------------------------------------------

mac_run_launch_cold_start() {
  local id="launch-cold-start"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "mac" "$id" "SKIP" "input disabled: cold launch requires quitting and reopening Beta"
    return 0
  fi

  # Preflight needs Beta already running, so a real cold start means quitting it.
  if ! mac::relaunch; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "sidebar.nav.home not present after relaunching $APP_NAME"
    return 0
  fi

  if mac::wait_for_id "sidebar.nav.home" "$TIMEOUT" >/dev/null; then
    smoke::result "mac" "$id" "PASS" "sidebar.nav.home present after cold relaunch"
  else
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "sidebar.nav.home not present within ${TIMEOUT}s"
  fi
}

mac_run_home_sections_after_relaunch() {
  local id="home-sections-after-relaunch"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  # Fixture: seeded-favorite (a track in progress). home.in_progress is the whole
  # shelf, including its empty state; home.in_progress.card.<queueKey> is one card.
  if [[ -z "$(mac::ax_query "home.in_progress.card" "$DEEP")" ]]; then
    smoke::result "mac" "$id" "SKIP" "seeded-favorite fixture unavailable: no home.in_progress.card present before relaunch"
    return 0
  fi

  if [[ "$NO_INPUT" != "true" ]]; then
    if ! mac::relaunch; then
      mac_screenshot "$id"
      smoke::result "mac" "$id" "FAIL" "sidebar.nav.home not present after relaunching $APP_NAME"
      return 0
    fi
  fi

  # A first-match walk reaches the later Home sections only after visiting the sidebar, top
  # bar and every in-progress card (~40 ms each), which overran the 20 s default budget on
  # v0.91 even though the identifiers were present. Give this journey a larger walk budget.
  local missing=() timed_out=false
  local section home_timeout="${HOME_SECTIONS_TIMEOUT:-60}"
  local AX_DEEP_TIMEOUT_MS="${AX_DEEP_TIMEOUT_MS_HOME:-55000}"
  for section in home.in_progress home.next_tour_stops home.discover home.in_progress.card; do
    if ! mac::wait_for_id "$section" "$home_timeout" "$DEEP" >/dev/null; then
      missing+=("$section")
      [[ "$MAC_AX_TIMED_OUT" == 1 ]] && timed_out=true
    fi
  done

  if [[ ${#missing[@]} -eq 0 ]]; then
    smoke::result "mac" "$id" "PASS" "all three Home sections and an in-progress card present"
  else
    mac_screenshot "$id"
    if [[ "$timed_out" == true ]]; then
      smoke::result "mac" "$id" "FAIL" "AX walk timed out (harness limit, not a confirmed app regression); missing after relaunch: ${missing[*]}"
    else
      smoke::result "mac" "$id" "FAIL" "missing after relaunch: ${missing[*]}"
    fi
  fi
}

mac_run_browse_artists_to_artist() {
  local id="browse-artists-to-artist"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "mac" "$id" "SKIP" "input disabled"
    return 0
  fi

  if ! mac::click "sidebar.nav.artists"; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "could not click sidebar.nav.artists"
    return 0
  fi

  if ! mac::wait_for_id "artists.list" "$TIMEOUT" "$DEEP" >/dev/null; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "artists.list not present within ${TIMEOUT}s"
    return 0
  fi

  # The artist name is the row's value; select the moe. row by it.
  local moe_row=""
  local start_s
  start_s="$(date +%s)"
  while [[ -z "$moe_row" ]]; do
    moe_row="$(mac::ax_query "artists.row.relisten.moe" "$DEEP" "" first | head -n1 | cut -f1)"
    if [[ -n "$moe_row" ]]; then break; fi
    moe_row="$(mac::ax_query "artists.row" "$DEEP" | awk -F'\t' '$3 == "moe." { print $1; exit }')"
    if [[ -n "$moe_row" ]]; then break; fi
    if (( $(date +%s) - start_s >= TIMEOUT )); then break; fi
    sleep 0.5
  done

  if [[ -z "$moe_row" ]]; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "no artists.row.* with name moe. in artists.list"
    return 0
  fi

  if ! mac::click "$moe_row" "$DEEP"; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "could not click $moe_row"
    return 0
  fi

  if mac::wait_for_id "artist.screen" "$TIMEOUT" "$DEEP" >/dev/null; then
    smoke::result "mac" "$id" "PASS" "artists.list -> $moe_row opened artist.screen"
  else
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "artist.screen not present after selecting $moe_row"
  fi
}

mac_run_search_artist_hit() {
  local id="search-artist-hit"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "mac" "$id" "SKIP" "input disabled"
    return 0
  fi

  if ! mac::click_retry "sidebar.nav.search"; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "could not click sidebar.nav.search"
    return 0
  fi

  if ! mac::wait_for_id "search.field" "$TIMEOUT" "$DEEP" >/dev/null; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "search.field not rendered within ${TIMEOUT}s"
    return 0
  fi

  if ! mac::search_for "moe"; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "query 'moe' did not reach search.field"
    return 0
  fi

  # Wait for search tab artists to appear with positive count
  local start_time
  start_time="$(date +%s)"
  local hit_found="false"

  while true; do
    local artist_tab
    artist_tab="$(mac::ax_query "search.tab.artists" "$DEEP")"
    if [[ -n "$artist_tab" ]]; then
      # Expect "Artists <N>" where N > 0
      local count
      count="$(echo "$artist_tab" | grep -o -E '[0-9]+' | tail -n1 || true)"
      if [[ -n "$count" && "$count" -gt 0 ]]; then
        hit_found="true"
        break
      fi
    fi

    local now
    now="$(date +%s)"
    if (( now - start_time >= TIMEOUT )); then
      break
    fi
    sleep 0.25
  done

  if [[ "$hit_found" == "true" ]]; then
    smoke::result "mac" "$id" "PASS" "search.field received query and search.tab.artists has hits > 0"
  else
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "search.tab.artists did not display positive hits for query 'moe'"
  fi
}

mac_run_favorite_persists_across_relaunch() {
  local id="favorite-persists-across-relaunch"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  # Fixture: signed-in (requires favorited artist in favorites list)
  local fav_rows
  fav_rows="$(mac::ax_query "sidebar.favorites.row")"

  if [[ -z "$fav_rows" ]]; then
    smoke::result "mac" "$id" "SKIP" "signed-in fixture unavailable: no favorited artists in sidebar.favorites.list"
    return 0
  fi

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "mac" "$id" "SKIP" "input disabled"
    return 0
  fi

  local row_id
  row_id="$(echo "$fav_rows" | head -n1 | cut -f1)"

  if ! mac::relaunch; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "sidebar.nav.home not present after relaunching $APP_NAME"
    return 0
  fi

  if mac::wait_for_id "$row_id" "$TIMEOUT" >/dev/null; then
    smoke::result "mac" "$id" "PASS" "a favorited artist row persisted across relaunch"
  else
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "no favorited artist row found in sidebar.favorites.list after relaunch"
  fi
}

# Audits the favorites sidebar: prints "<valid rows> <invalid elements>". Inspects the list's
# children and the wider sidebar.favorites scope so a filtered query can't hide stray elements.
mac_audit_favorites_rows() {
  # Query broader scope to inspect all children and prevent tautological filtering
  local invalid_rows=0
  local total_rows=0

  # 1. Inspect direct UI children of sidebar.favorites.list container
  local list_children
  list_children="$(mac::ax_children "sidebar.favorites.list")"

  if [[ -n "$list_children" ]]; then
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      local child_id child_role child_val
      child_id="$(echo "$line" | cut -f1)"
      child_role="$(echo "$line" | cut -f2)"
      child_val="$(echo "$line" | cut -f3)"

      # Header is expected
      if [[ "$child_id" == "sidebar.favorites.header" ]]; then
        continue
      fi

      # Each row in the favorites list must have a valid favorited artist identifier
      if [[ "$child_id" =~ ^sidebar\.favorites\.row\.([a-z0-9_]+)\.([a-z0-9_-]+)$ ]]; then
        total_rows=$((total_rows + 1))
      else
        smoke::log "Invalid favorite child element: id='$child_id', role='$child_role', val='$child_val'"
        invalid_rows=$((invalid_rows + 1))
      fi
    done <<< "$list_children"
  fi

  # 2. Query broader scope sidebar.favorites for any unexpected elements
  local fav_scope
  fav_scope="$(mac::ax_query "sidebar.favorites")"
  if [[ -n "$fav_scope" ]]; then
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      local ax_id
      ax_id="$(echo "$line" | cut -f1)"
      if [[ "$ax_id" == "sidebar.favorites.list" || "$ax_id" == "sidebar.favorites.header" ]]; then
        continue
      fi
      if [[ ! "$ax_id" =~ ^sidebar\.favorites\.row\.([a-z0-9_]+)\.([a-z0-9_-]+)$ ]]; then
        smoke::log "Unexpected element in sidebar.favorites scope: '$ax_id'"
        invalid_rows=$((invalid_rows + 1))
      fi
    done <<< "$fav_scope"
  fi
  echo "$total_rows $invalid_rows"
}

mac_run_no_unfavorited_in_favorites() {
  local id="no-unfavorited-in-favorites"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  # Fixture: signed-in (requires favorited artists in favorites list)
  local fav_rows
  fav_rows="$(mac::ax_query "sidebar.favorites.row")"

  if [[ -z "$fav_rows" ]]; then
    smoke::result "mac" "$id" "SKIP" "signed-in fixture unavailable: no favorited artists in sidebar.favorites.list"
    return 0
  fi

  local total_rows invalid_rows
  read -r total_rows invalid_rows <<< "$(mac_audit_favorites_rows)"

  if [[ $invalid_rows -eq 0 && $total_rows -gt 0 ]]; then
    smoke::result "mac" "$id" "PASS" "all $total_rows rows in sidebar.favorites.list match confirmed favorites"
  elif [[ $invalid_rows -gt 0 ]]; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "detected $invalid_rows unconfirmed or malformed rows in sidebar.favorites.list"
  else
    smoke::result "mac" "$id" "SKIP" "signed-in fixture unavailable: no favorite rows found in sidebar.favorites.list"
  fi
}

mac_run_next_stop_chip_focus() {
  local id="next-stop-chip-focus"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "mac" "$id" "SKIP" "input disabled"
    return 0
  fi

  # Settle the app: close any auxiliary windows from previous journeys so the main window is frontmost
  mac::close_auxiliary_windows

  # Confirm the sidebar is present before attempting to click
  if ! mac::wait_for_id "sidebar.nav.home" "$TIMEOUT" >/dev/null; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "sidebar.nav.home not present within ${TIMEOUT}s"
    return 0
  fi

  # Retry the click: a single click can race window animation or focus settling
  if ! mac::click_retry "sidebar.nav.home"; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "could not click sidebar.nav.home"
    return 0
  fi

  mac::wait_for_id "home.screen" "$TIMEOUT" "$DEEP" >/dev/null || true
  mac::wait_for_id "home.next_tour_stops" "$TIMEOUT" "$DEEP" >/dev/null || true
  local chip
  chip="$(mac::ax_query "home.next_tour_stops.chip" "$DEEP" | head -n1 | cut -f1)"
  if [[ -z "$chip" ]]; then
    smoke::result "mac" "$id" "SKIP" "fixture unavailable: no upcoming tour stop chip in home.next_tour_stops"
    return 0
  fi

  if ! mac::click "$chip" "$DEEP"; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "could not click $chip"
    return 0
  fi

  # The row navigates (Route.show); the tour picker sheet must not open.
  if mac::wait_for_id "show.detail" "$TIMEOUT" "$DEEP" >/dev/null; then
    smoke::result "mac" "$id" "PASS" "$chip navigated to show.detail; tour picker not opened"
  else
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "show.detail not present after clicking $chip (tour picker may have opened)"
  fi
}

# A visible note card is not enough: the journey requires the phish.in source link too.
mac_run_jam_chart_note_details() {
  local id="jam-chart-note-details"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  # The note card only renders while a jam-chart track is playing with its note expanded.
  if [[ -z "$(mac::ax_query "jam_chart.note" "$DEEP")" ]]; then
    smoke::result "mac" "$id" "SKIP" "fixture unavailable: no jam_chart.note visible (needs a jam-chart track playing with its note open)"
    return 0
  fi

  if [[ -n "$(mac::ax_query "jam_chart.source" "$DEEP")" ]]; then
    smoke::result "mac" "$id" "PASS" "jam_chart.note and jam_chart.source both present"
  else
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "jam_chart.note present but jam_chart.source link missing"
  fi
}

# Player-bar links (#909): start playback, then click artist, venue and date and assert the
# destination by identifier. The bar outlives navigation, so there is no Back between clicks.
mac_run_entity_links() {
  local id="entity-links"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "mac" "$id" "SKIP" "input disabled"
    return 0
  fi

  mac::close_auxiliary_windows

  if [[ -z "$(mac::ax_query "playerbar.link.artist" "$DEEP")" ]]; then
    # Nothing playing yet: open the first upcoming tour stop's show and press Play Show.
    mac::click_retry "sidebar.nav.home" || true
    mac::wait_for_id "home.next_tour_stops" "$TIMEOUT" "$DEEP" >/dev/null || true
    local chip
    chip="$(mac::ax_query "home.next_tour_stops.chip" "$DEEP" | head -n1 | cut -f1)"
    if [[ -z "$chip" ]]; then
      smoke::result "mac" "$id" "SKIP" "fixture unavailable: no upcoming tour stop to start playback from"
      return 0
    fi
    mac::click "$chip" "$DEEP" || { smoke::result "mac" "$id" "FAIL" "could not click $chip"; return 0; }
    mac::wait_for_id "show.detail" "$TIMEOUT" "$DEEP" >/dev/null || true
    if ! mac::click "show.play" "$DEEP"; then
      mac_screenshot "$id"
      smoke::result "mac" "$id" "SKIP" "fixture unavailable: show.play not clickable (upcoming show may have no recording)"
      return 0
    fi
  fi

  if ! mac::wait_for_id "playerbar.link.artist" "$TIMEOUT" "$DEEP" >/dev/null; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "playerbar.link.artist not present after starting playback"
    return 0
  fi

  local step link screen
  for step in "artist:artist.screen" "venue:venue.screen" "date:show.detail"; do
    link="playerbar.link.${step%%:*}"
    screen="${step##*:}"
    if ! mac::click "$link" "$DEEP"; then
      mac_screenshot "$id"
      smoke::result "mac" "$id" "FAIL" "could not click $link"
      return 0
    fi
    if ! mac::wait_for_id "$screen" "$TIMEOUT" "$DEEP" >/dev/null; then
      mac_screenshot "$id"
      smoke::result "mac" "$id" "FAIL" "$screen not present after clicking $link"
      return 0
    fi
  done
  smoke::result "mac" "$id" "PASS" "player-bar artist, venue and date links opened artist.screen, venue.screen and show.detail"
}

mac_run_library_phishin_playlists() {
  local id="library-phishin-playlists"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  # Fixture: signed-in
  local fav_rows
  fav_rows="$(mac::ax_query "sidebar.favorites.row")"
  if [[ -z "$fav_rows" ]]; then
    smoke::result "mac" "$id" "SKIP" "signed-in fixture unavailable: no favorited artist in sidebar.favorites.list"
    return 0
  fi

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "mac" "$id" "SKIP" "input disabled"
    return 0
  fi

  if ! mac::click "sidebar.nav.library"; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "could not click sidebar.nav.library"
    return 0
  fi

  if ! mac::wait_for_id "library.screen" "$TIMEOUT" "$DEEP" >/dev/null; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "library.screen not present within ${TIMEOUT}s"
    return 0
  fi

  # Local playlist/track/liked rows share the library.row.* prefix, so only the account-playlist
  # prefix proves the phish.in account content path works (#547).
  local start_time now found=false
  start_time="$(date +%s)"
  while true; do
    if mac::ax_query "library.row" "$DEEP" | grep -q "^library\.row\.account-playlist-"; then
      found=true
      break
    fi
    now="$(date +%s)"
    if (( now - start_time >= TIMEOUT )); then
      break
    fi
    sleep 0.25
  done

  if [[ "$found" == "true" ]]; then
    smoke::result "mac" "$id" "PASS" "library.screen lists a phish.in account playlist row (library.row.account-playlist-*)"
  else
    smoke::result "mac" "$id" "SKIP" "fixture unavailable: signed-in account has no library.row.account-playlist-* item (local-only rows do not count)"
  fi
}

mac_run_nav_reaches_every_destination() {
  local id="nav-reaches-every-destination"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "mac" "$id" "SKIP" "input disabled"
    return 0
  fi

  local nav screen failed=()
  for pair in \
    sidebar.nav.home:home.screen \
    sidebar.nav.artists:artists.screen \
    sidebar.nav.search:search.screen \
    sidebar.nav.library:library.screen \
    sidebar.nav.history:history.screen \
    sidebar.nav.settings:settings.screen; do
    nav="${pair%%:*}"
    screen="${pair##*:}"
    if ! mac::click_retry "$nav"; then
      failed+=("$nav (click)")
    elif ! mac::wait_for_id "$screen" "$TIMEOUT" "$DEEP" >/dev/null; then
      failed+=("$nav -> $screen")
    fi
  done

  # Close auxiliary windows (like Settings) opened during destination checks
  # and return to home so subsequent journeys operate cleanly on the main window.
  mac::close_auxiliary_windows
  mac::click "sidebar.nav.home" 2>/dev/null || true

  if [[ ${#failed[@]} -eq 0 ]]; then
    smoke::result "mac" "$id" "PASS" "all six sidebar destinations reached and showed their screen identifier"
  else
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "destinations not reached: ${failed[*]}"
  fi
}

mac_run_search_result_sections() {
  local id="search-result-sections"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "mac" "$id" "SKIP" "input disabled"
    return 0
  fi

  mac::close_auxiliary_windows

  if ! mac::click_retry "sidebar.nav.search"; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "could not click sidebar.nav.search"
    return 0
  fi

  if ! mac::wait_for_id "search.field" "$TIMEOUT" "$DEEP" >/dev/null; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "search.field not present"
    return 0
  fi

  if ! mac::search_for "ghost"; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "query 'ghost' did not reach search.field"
    return 0
  fi

  local start_time
  start_time="$(date +%s)"
  local sections_ok="false"
  local missing=()

  while true; do
    missing=()
    local artists_tab shows_tab tracks_tab
    artists_tab="$(mac::ax_query "search.tab.artists" "$DEEP")"
    shows_tab="$(mac::ax_query "search.tab.shows" "$DEEP")"
    tracks_tab="$(mac::ax_query "search.tab.tracks" "$DEEP")"

    local a_cnt s_cnt t_cnt
    a_cnt="$(echo "$artists_tab" | grep -o -E '[0-9]+' | tail -n1 || true)"
    s_cnt="$(echo "$shows_tab" | grep -o -E '[0-9]+' | tail -n1 || true)"
    t_cnt="$(echo "$tracks_tab" | grep -o -E '[0-9]+' | tail -n1 || true)"

    [[ -z "$a_cnt" || "$a_cnt" -le 0 ]] && missing+=("search.tab.artists")
    [[ -z "$s_cnt" || "$s_cnt" -le 0 ]] && missing+=("search.tab.shows")
    [[ -z "$t_cnt" || "$t_cnt" -le 0 ]] && missing+=("search.tab.tracks")

    if [[ ${#missing[@]} -eq 0 ]]; then
      sections_ok="true"
      break
    fi

    local now
    now="$(date +%s)"
    if (( now - start_time >= TIMEOUT )); then
      break
    fi
    sleep 0.25
  done

  if [[ "$sections_ok" == "true" ]]; then
    smoke::result "mac" "$id" "PASS" "artists, shows, and tracks search tabs render with positive result counts"
  else
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "missing positive count in search tabs: ${missing[*]}"
  fi
}

mac_run_live_data_not_mockup() {
  local id="live-data-not-mockup"
  smoke::require_journeys_file "$id"
  smoke::log "Executing journey $id..."

  # Fixture: signed-in
  local fav_rows
  fav_rows="$(mac::ax_query "sidebar.favorites.row")"

  if [[ -z "$fav_rows" ]]; then
    smoke::result "mac" "$id" "SKIP" "signed-in fixture unavailable: no favorited artist in sidebar.favorites.list"
    return 0
  fi

  if [[ "$NO_INPUT" == "true" ]]; then
    smoke::result "mac" "$id" "SKIP" "input disabled"
    return 0
  fi

  local row_id
  row_id="$(echo "$fav_rows" | head -n1 | cut -f1)"

  mac::click "sidebar.nav.home" || true
  if ! mac::click "$row_id"; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "could not click $row_id"
    return 0
  fi

  if ! mac::wait_for_id "artist.screen" "$TIMEOUT" "$DEEP" >/dev/null; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "artist.screen not present after selecting $row_id"
    return 0
  fi

  local period
  period="$(mac::wait_for_id "artist.period.row" "$TIMEOUT" "$DEEP" | head -n1 | cut -f1 || true)"
  if [[ -z "$period" ]] || ! mac::click "$period" "$DEEP"; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "no clickable artist.period.row.* on artist.screen"
    return 0
  fi

  local show
  show="$(mac::wait_for_id "shows.row" "$TIMEOUT" "$DEEP" | head -n1 | cut -f1 || true)"
  if [[ -z "$show" ]]; then
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "no shows.row.<date> loaded in shows.list"
    return 0
  fi

  if mac::click "$show" "$DEEP" && mac::wait_for_id "show.detail" "$TIMEOUT" "$DEEP" >/dev/null; then
    smoke::result "mac" "$id" "PASS" "$row_id -> $show loaded live show.detail"
  else
    mac_screenshot "$id"
    smoke::result "mac" "$id" "FAIL" "show.detail not present after opening $show"
  fi
}

# Sync steps (--sync-step), driven by sync-roundtrip.sh. Each step is one half of a cross-client
# round trip: an action on this client, or an assertion that the other client's change arrived.
# Exit 0 satisfied, 3 assertion timed out, 4 needed control/fixture unavailable.

mac::row_present() { [[ -n "$(mac::ax_query "$1" "$DEEP")" ]]; }
mac::row_absent() { [[ -z "$(mac::ax_query "$1" "$DEEP")" ]]; }

mac_unavailable() { smoke::log "sync step unavailable: $*"; exit "$SMOKE_STEP_UNAVAILABLE"; }

# The only Mac favorite toggle is the star on the artist's row in the Artists list
# (artists.favorite.<backend>.<id>); the artist screen and sidebar rows have none.
mac_toggle_favorite() {
  local art="$1"
  mac::click "sidebar.nav.artists" || mac_unavailable "cannot click sidebar.nav.artists"
  mac::wait_for_id "artists.list" "$TIMEOUT" "$DEEP" >/dev/null || mac_unavailable "artists.list not shown"
  mac::click "artists.favorite.$art" "$DEEP" || mac_unavailable "cannot click artists.favorite.$art"
}

mac_clear_progress() {
  local clear="${CCTV_SMOKE_MAC_PROGRESS_CLEAR_ID:-}"
  [[ -n "$clear" ]] || mac_unavailable "CCTV_SMOKE_MAC_PROGRESS_CLEAR_ID (a control that clears In Progress) not set"
  mac::click "sidebar.nav.home" >/dev/null 2>&1 || true
  mac::click "$clear" "$DEEP" || mac_unavailable "cannot click $clear"
}

mac_sync_step() {
  local step="$1" art="${CCTV_SMOKE_SYNC_ARTIST_MAC:-}"
  # bash 3.2 (macOS) has no ;;& fall-through, so the shared favorite-step preamble lives here.
  case "$step" in
    favorite-*)
      [[ -n "$art" ]] || mac_unavailable "CCTV_SMOKE_SYNC_ARTIST_MAC (<backend>.<id>) not set"
      mac::click "sidebar.nav.home" >/dev/null 2>&1 || true ;;
  esac
  case "$step" in
    favorite-add|favorite-remove) mac_toggle_favorite "$art" ;;
    favorite-ensure-absent)
      # Known starting state: drop a leftover favorite so favorite-add can't toggle it off.
      if mac::row_present "sidebar.favorites.row.$art"; then mac_toggle_favorite "$art"; fi
      smoke::poll "$TIMEOUT" mac::row_absent "sidebar.favorites.row.$art" || exit "$SMOKE_STEP_TIMEOUT" ;;
    favorite-present) smoke::poll "$TIMEOUT" mac::row_present "sidebar.favorites.row.$art" || exit "$SMOKE_STEP_TIMEOUT" ;;
    favorite-absent) smoke::poll "$TIMEOUT" mac::row_absent "sidebar.favorites.row.$art" || exit "$SMOKE_STEP_TIMEOUT" ;;
    progress-start)
      local seed="${CCTV_SMOKE_MAC_PROGRESS_SEED_ID:-}"
      [[ -n "$seed" ]] || mac_unavailable "CCTV_SMOKE_MAC_PROGRESS_SEED_ID (a track row to play) not set"
      mac::click "$seed" "$DEEP" || mac_unavailable "cannot click $seed"
      sleep 5 ;;
    progress-clear) mac_clear_progress ;;
    progress-ensure-absent)
      mac::click "sidebar.nav.home" >/dev/null 2>&1 || true
      if mac::row_present "home.in_progress.card"; then mac_clear_progress; fi
      smoke::poll "$TIMEOUT" mac::row_absent "home.in_progress.card" || exit "$SMOKE_STEP_TIMEOUT" ;;
    progress-present)
      mac::click "sidebar.nav.home" >/dev/null 2>&1 || true
      smoke::poll "$TIMEOUT" mac::row_present "home.in_progress.card" || exit "$SMOKE_STEP_TIMEOUT" ;;
    progress-absent)
      mac::click "sidebar.nav.home" >/dev/null 2>&1 || true
      smoke::poll "$TIMEOUT" mac::row_absent "home.in_progress.card" || exit "$SMOKE_STEP_TIMEOUT" ;;
    *) smoke::die 1 "Unknown --sync-step: $step" ;;
  esac
  exit 0
}

# -----------------------------------------------------------------------------
# Main Runner Dispatch
# -----------------------------------------------------------------------------
ALL_JOURNEYS=(
  launch-cold-start
  home-sections-after-relaunch
  browse-artists-to-artist
  search-artist-hit
  favorite-persists-across-relaunch
  no-unfavorited-in-favorites
  next-stop-chip-focus
  jam-chart-note-details
  library-phishin-playlists
  nav-reaches-every-destination
  search-result-sections
  live-data-not-mockup
  entity-links
)

if [[ -n "$SYNC_STEP" ]]; then
  mac_sync_step "$SYNC_STEP"
fi

if [[ ${#RUN_JOURNEYS[@]} -gt 0 ]]; then
  TARGET_JOURNEYS=("${RUN_JOURNEYS[@]}")
else
  TARGET_JOURNEYS=("${ALL_JOURNEYS[@]}")
fi

smoke::log "Starting macOS smoke suite for tag $TAG (${#TARGET_JOURNEYS[@]} journeys)..."
for journey in "${TARGET_JOURNEYS[@]}"; do
  func_name="mac_run_${journey//-/_}"
  if declare -f "$func_name" >/dev/null; then
    "$func_name"
  else
    smoke::die 1 "No runner implementation found for journey: $journey"
  fi
done

smoke::log "macOS smoke run complete."
exit 0
